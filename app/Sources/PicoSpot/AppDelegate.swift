import AppKit
import MediaPlayer

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let artworkCache = ArtworkCache.shared
    private let auth: AuthManager
    private let api: SpotifyWebAPIClient
    private let mediaKeys = MediaKeyController()

    private var engine: EngineBridge?
    private var statusBar: StatusBarController!
    private var hotkey: GlobalHotkeyManager?
    private let popover = NSPopover()
    private var popoverVC: PopoverViewController!

    private var isSignedIn = false
    private var deviceID: String?
    private var currentTrack: EngineTrack?
    private var playbackState: PlaybackState = .stopped
    private var positionMs: UInt32 = 0
    private var durationMs: UInt32 = 0
    private var volume: UInt16 = 32768
    private var shuffle = false
    private var repeatMode: RepeatMode = .off
    private var isLiked = false
    private var isReconnecting = false
    private var reconnectAttempts = 0
    private var artworkTask: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?

    override init() {
        let keychain = KeychainStore()
        let auth = AuthManager(keychain: keychain)
        self.auth = auth
        self.api = SpotifyWebAPIClient(tokens: SpotifyTokenProvider(auth: auth))
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusBar = StatusBarController()
        statusBar.onTogglePopover = { [weak self] in self?.togglePopover() }
        statusBar.onSignOut = { [weak self] in self?.forceSignOut(message: nil, preserveClientID: false) }
        statusBar.onQuit = { NSApp.terminate(nil) }
        statusBar.setSignedIn(false)

        let hotkey = GlobalHotkeyManager()
        hotkey.onHotkey = { [weak self] in self?.togglePopover() }
        self.hotkey = hotkey

        popoverVC = PopoverViewController(api: api, artworkCache: artworkCache, actions: makeActions())
        popoverVC.loadViewIfNeeded()
        popover.contentViewController = popoverVC
        popover.contentSize = NSSize(width: 340, height: 480)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        wireMediaKeys()

        do {
            let configuration = EngineConfiguration(
                deviceName: "PicoSpot",
                cacheDir: nil,
                initialVolume: volume
            )
            engine = try EngineBridge(configuration: configuration) { [weak self] event in
                self?.handleEngineEvent(event)
            }
        } catch {
            popoverVC.showOnboarding(message: error.localizedDescription)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        Task { [weak self] in
            await self?.bootstrapAuth()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        signInTask?.cancel()
        artworkTask?.cancel()
        popoverVC.handlePopoverClosed()
        engine?.shutdown()
        engine = nil
        hotkey?.unregister()
        hotkey = nil
        mediaKeys.unregisterCommands()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func wireMediaKeys() {
        mediaKeys.onPlay = { [weak self] in self?.engine?.play() }
        mediaKeys.onPause = { [weak self] in self?.engine?.pause() }
        mediaKeys.onPlayPause = { [weak self] in self?.engine?.playPause() }
        mediaKeys.onNext = { [weak self] in self?.engine?.next() }
        mediaKeys.onPrevious = { [weak self] in self?.engine?.previous() }
        mediaKeys.onSeek = { [weak self] ms in
            self?.seek(to: ms)
        }
    }

    private func makeActions() -> PopoverActions {
        PopoverActions(
            onSignIn: { [weak self] clientID in self?.beginSignIn(clientID: clientID) },
            onPlayTrack: { [weak self] track, contextURI in
                self?.playTrack(track, contextURI: contextURI)
            },
            onPlayContext: { [weak self] uri in self?.playContext(uri) },
            onPlayPause: { [weak self] in self?.engine?.playPause() },
            onPrevious: { [weak self] in self?.engine?.previous() },
            onNext: { [weak self] in self?.engine?.next() },
            onSeek: { [weak self] ms in self?.seek(to: ms) },
            onSetVolume: { [weak self] volume in
                self?.volume = volume
                self?.engine?.setVolume(volume)
            },
            onToggleShuffle: { [weak self] in self?.toggleShuffle() },
            onCycleRepeat: { [weak self] in self?.cycleRepeat() },
            onToggleLike: { [weak self] in self?.toggleLike() },
            onSettings: { [weak self] in self?.statusBar.showMenu() },
            onRequestClose: { [weak self] in self?.closePopover() }
        )
    }

    // MARK: Auth / Connection

    private func bootstrapAuth() async {
        if let storedClientID = await auth.storedClientID(),
           storedClientID == OAuthPKCEClient.defaultClientID {
            // Migrate away from the globally rate-limited shared librespot Client ID.
            forceSignOut(
                message: "Spotify rate-limits the shared Client ID. Paste your own Client ID from developer.spotify.com/dashboard to load playlists, liked songs, and search.",
                preserveClientID: false
            )
            return
        }
        if await auth.hasCredentials() {
            isSignedIn = true
            statusBar.setSignedIn(true)
            popoverVC.showMain()
            if await auth.hasStreamingCredentials() {
                await connectWithStoredToken(forceRefresh: false)
            } else {
                await authorizeStreamingAndConnect()
            }
        } else {
            isSignedIn = false
            statusBar.setSignedIn(false)
            popoverVC.showOnboarding()
            if let storedClientID = await auth.storedClientID() {
                popoverVC.prefillClientID(storedClientID)
            }
        }
    }

    private func beginSignIn(clientID: String) {
        signInTask?.cancel()
        signInTask = nil
        popoverVC.setOnboardingBusy(true)
        signInTask = Task { [weak self] in
            // Brief yield so a cancelled previous listener finishes tearing down its socket.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            do {
                let token = try await self.auth.signIn(clientID: clientID)
                guard !Task.isCancelled else { return }
                self.signInTask = nil
                self.isSignedIn = true
                self.reconnectAttempts = 0
                self.statusBar.setSignedIn(true)
                self.popoverVC.setOnboardingBusy(false)
                self.popoverVC.showMain()
                self.engine?.connectWithToken(token)
            } catch is CancellationError {
                return
            } catch {
                self.signInTask = nil
                self.popoverVC.setOnboardingBusy(false)
                self.popoverVC.showOnboardingError(error.localizedDescription)
            }
        }
    }

    private func authorizeStreamingAndConnect() async {
        do {
            let streamingToken = try await auth.signInStreaming()
            engine?.connectWithToken(streamingToken)
        } catch is CancellationError {
            return
        } catch {
            popoverVC.showError("Audio engine sign-in failed: \(error.localizedDescription)")
        }
    }

    private func connectWithStoredToken(forceRefresh: Bool) async {
        do {
            let token = forceRefresh
                ? try await auth.forceRefreshStreamingAccessToken()
                : try await auth.validStreamingAccessToken()
            engine?.connectWithToken(token)
        } catch {
            if Self.isInvalidGrant(error) {
                forceSignOut(
                    message: "Spotify session expired. Please sign in again.",
                    preserveClientID: true
                )
            } else {
                // Transient network/keychain failure: keep credentials intact
                // and let a later wake/manual open retry.
                popoverVC.showError("Could not reach Spotify: \(error.localizedDescription)")
            }
        }
    }

    private static func isInvalidGrant(_ error: Error) -> Bool {
        if case OAuthError.notAuthenticated = error {
            return true
        }
        if case OAuthError.tokenExchangeFailed(let status, let body) = error {
            let lower = body.lowercased()
            return status == 400 || status == 401
                || lower.contains("invalid_grant")
                || lower.contains("invalid_client")
                || lower.contains("invalid_token")
        }
        return false
    }

    private func scheduleReconnect() {
        guard isSignedIn, !isReconnecting, reconnectAttempts < 2 else { return }
        isReconnecting = true
        reconnectAttempts += 1
        Task { [weak self] in
            guard let self else { return }
            defer { self.isReconnecting = false }
            await self.connectWithStoredToken(forceRefresh: false)
        }
    }

    private func forceSignOut(message: String?, preserveClientID: Bool) {
        isSignedIn = false
        deviceID = nil
        reconnectAttempts = 0
        isReconnecting = false
        currentTrack = nil
        playbackState = .stopped
        positionMs = 0
        durationMs = 0
        isLiked = false
        artworkTask?.cancel()
        artworkTask = nil

        engine?.disconnect()
        statusBar.setSignedIn(false)
        statusBar.setPlaying(false)
        statusBar.updateNowPlaying(title: nil, artist: nil)
        mediaKeys.clear()
        artworkCache.clearAll()
        popoverVC.clearLibraryCache()
        popoverVC.setNowPlayingTrack(nil)
        popoverVC.setPlaybackState(.stopped, positionMs: 0, durationMs: 0)
        popoverVC.setLiked(false)
        popoverVC.showOnboarding(message: message)

        let auth = self.auth
        let vc = self.popoverVC
        Task { @MainActor in
            if preserveClientID {
                await auth.clearTokens()
                if let stored = await auth.storedClientID() {
                    vc?.prefillClientID(stored)
                }
            } else {
                await auth.signOut()
            }
        }
    }

    @objc private func handleDidWake() {
        guard isSignedIn else { return }
        // Re-check session health after sleep: reconnect even if we still have
        // a stale device ID from before the Mac slept.
        reconnectAttempts = 0
        scheduleReconnect()
    }

    // MARK: Engine Events

    private func handleEngineEvent(_ event: EngineEvent) {
        switch event {
        case .connectionChanged(let state, let device):
            switch state {
            case .connected:
                deviceID = device
                isReconnecting = false
                reconnectAttempts = 0
            case .connecting:
                deviceID = nil
            case .disconnected:
                deviceID = nil
                if isSignedIn {
                    scheduleReconnect()
                }
            }

        case .playbackState(let state, let position, let duration):
            playbackState = state
            positionMs = position
            if duration > 0 {
                durationMs = duration
            }
            popoverVC.setPlaybackState(state, positionMs: position, durationMs: duration)
            mediaKeys.setPlaybackState(state)
            mediaKeys.setPosition(position, durationMs: durationMs)
            statusBar.setPlaying(state == .playing)

        case .trackChanged(let track):
            currentTrack = track
            durationMs = track.durationMs
            positionMs = 0
            isLiked = false
            popoverVC.setNowPlayingTrack(track)
            popoverVC.setLiked(false)
            statusBar.updateNowPlaying(title: track.title, artist: track.artist)
            mediaKeys.updateTrack(track)
            loadArtwork(for: track)
            checkLiked(track: track)

        case .positionSync(let position, let duration):
            positionMs = position
            if duration > 0 {
                durationMs = duration
            }
            popoverVC.setPosition(positionMs: position, durationMs: duration)
            mediaKeys.setPosition(position, durationMs: durationMs)

        case .volumeChanged(let newVolume):
            volume = newVolume
            popoverVC.setVolume(newVolume)

        case .modesChanged(let newShuffle, let newRepeat):
            shuffle = newShuffle
            repeatMode = newRepeat
            popoverVC.setShuffleRepeat(shuffle: newShuffle, repeatMode: newRepeat)

        case .error(let code, let message):
            fputs("[PicoSpot] engine error (\(code)): \(message)\n", stderr)
            if isSignedIn {
                popoverVC.showError(message)
            } else {
                popoverVC.showOnboardingError(message)
            }
        }
    }

    // MARK: Playback Actions

    private func playTrack(_ track: SpotifyTrack, contextURI: String?) {
        if let deviceID, let contextURI, !deviceID.isEmpty {
            let uri = track.uri
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.api.play(deviceID: deviceID, contextURI: contextURI, offsetURI: uri)
                } catch {
                    self.engine?.playURI(uri)
                }
            }
        } else {
            engine?.playURI(track.uri)
        }
    }

    private func playContext(_ uri: String) {
        if let deviceID, !deviceID.isEmpty {
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.api.play(deviceID: deviceID, contextURI: uri)
                } catch {
                    self.engine?.playURI(uri)
                }
            }
        } else {
            engine?.playURI(uri)
        }
    }

    private func seek(to ms: UInt32) {
        positionMs = ms
        engine?.seek(positionMs: ms)
        mediaKeys.setPosition(ms, durationMs: durationMs)
    }

    private func toggleShuffle() {
        shuffle.toggle()
        popoverVC.setShuffleRepeat(shuffle: shuffle, repeatMode: repeatMode)
        engine?.setShuffle(shuffle)
    }

    private func cycleRepeat() {
        let next: RepeatMode
        switch repeatMode {
        case .off: next = .context
        case .context: next = .track
        case .track: next = .off
        }
        repeatMode = next
        popoverVC.setShuffleRepeat(shuffle: shuffle, repeatMode: next)
        engine?.setRepeat(next)
    }

    private func toggleLike() {
        guard let trackID = currentTrack?.trackID else { return }
        let targetValue = !isLiked
        isLiked = targetValue
        popoverVC.setLiked(targetValue)
        Task { [weak self] in
            guard let self else { return }
            do {
                if targetValue {
                    try await self.api.likeTrack(trackID: trackID)
                } else {
                    try await self.api.unlikeTrack(trackID: trackID)
                }
            } catch {
                if self.currentTrack?.trackID == trackID {
                    self.isLiked = !targetValue
                    self.popoverVC.setLiked(!targetValue)
                    self.popoverVC.showError(error.localizedDescription)
                }
            }
        }
    }

    private func checkLiked(track: EngineTrack) {
        guard let trackID = track.trackID else {
            popoverVC.setLiked(false)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let liked = try await self.api.trackIsLiked(trackID: trackID)
                guard self.currentTrack?.trackID == trackID else { return }
                self.isLiked = liked
                self.popoverVC.setLiked(liked)
            } catch {
                // Non-fatal: heart simply stays unset if the API is unavailable.
            }
        }
    }

    private func loadArtwork(for track: EngineTrack) {
        artworkTask?.cancel()
        artworkTask = nil
        mediaKeys.setArtwork(nil)
        popoverVC.setNowPlayingArtwork(nil)

        guard let url = URL(string: track.artworkURL), !track.artworkURL.isEmpty else { return }
        let cache = artworkCache
        if !popover.isShown {
            // Keep closed-popover memory bounded to the current track's art.
            cache.purgeKeepingOnlyNowPlaying(artworkURL: url)
        }
        artworkTask = Task { [weak self] in
            let image = await cache.image(for: url, maxPixelSize: 128)
            guard !Task.isCancelled, let self else { return }
            guard self.currentTrack?.uri == track.uri else { return }
            self.popoverVC.setNowPlayingArtwork(image)
            self.mediaKeys.setArtwork(image)
        }
    }

    // MARK: Popover

    private func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusBar.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popoverVC.focusSearch()
        if isSignedIn, deviceID == nil {
            reconnectAttempts = 0
            scheduleReconnect()
        }
    }

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func popoverWillShow(_ notification: Notification) {
        popoverVC.handlePopoverWillShow()
    }

    func popoverDidClose(_ notification: Notification) {
        popoverVC.handlePopoverClosed()
    }
}
