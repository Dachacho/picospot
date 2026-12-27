import AppKit
import Darwin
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
    private var soloistLoggedIn = false
    private var currentTrack: EngineTrack?
    private var playbackState: PlaybackState = .stopped
    private var positionMs: UInt32 = 0
    private var durationMs: UInt32 = 0
    private var volume: UInt16 = 52428
    private var shuffle = false
    private var repeatMode: RepeatMode = .off
    private var isLiked = false
    private enum EngineNotice {
        case needsKey, pairing, error(String)
    }
    private var engineNotice: EngineNotice?
    private var soloistFound: Bool {
        EngineConfiguration.default.binaryURL != nil || EngineBridge.findSoloistBinary() != nil
    }
    private var artworkTask: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var signInGeneration = 0
    private var likedCheckTask: Task<Void, Never>?
    private var likedGeneration = 0
    private var sigtermSource: DispatchSourceSignal?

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
        statusBar.onPlayPause = { [weak self] in self?.engine?.playPause() }
        statusBar.onPrevious = { [weak self] in self?.engine?.previous() }
        statusBar.onNext = { [weak self] in self?.engine?.next() }
        statusBar.onCopyDiagnostics = { [weak self] in self?.copyDiagnostics() }
        statusBar.onReconnectEngine = { [weak self] in
            self?.disconnectEngine()
            Task { [weak self] in await self?.startSoloistIfConfigured() }
        }
        statusBar.onSetSoloistKey = { [weak self] in self?.promptForSoloistAPIKey() }
        statusBar.onSignOut = { [weak self] in self?.forceSignOut(message: nil, preserveClientID: false) }
        statusBar.onQuit = { NSApp.terminate(nil) }
        statusBar.setSignedIn(false)

        let hotkey = GlobalHotkeyManager()
        hotkey.onHotkey = { [weak self] in self?.togglePopover() }
        self.hotkey = hotkey

        popoverVC = PopoverViewController(api: api, artworkCache: artworkCache, actions: makeActions())
        popoverVC.loadViewIfNeeded()
        let found = soloistFound
        popoverVC.setSoloistBinaryMissing(!found)
        statusBar.setEngineStatus(found ? "Disconnected" : "Soloist Missing")
        popover.contentViewController = popoverVC
        popover.contentSize = NSSize(width: 340, height: 480)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        wireMediaKeys()

        var config = EngineConfiguration.default
        config.initialVolume = volume
        engine = EngineBridge(configuration: config) { [weak self] event in
            self?.handleEngineEvent(event)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        signal(SIGTERM, SIG_IGN)
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSource.setEventHandler {
            NSApp.terminate(nil)
        }
        termSource.resume()
        sigtermSource = termSource

        Task { [weak self] in
            await self?.bootstrapAuth()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        sigtermSource?.cancel()
        sigtermSource = nil
        signInTask?.cancel()
        signInGeneration += 1
        likedCheckTask?.cancel()
        likedCheckTask = nil
        likedGeneration += 1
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
        mediaKeys.onPlay = { [weak self] in self?.engine?.play() ?? false }
        mediaKeys.onPause = { [weak self] in self?.engine?.pause() ?? false }
        mediaKeys.onPlayPause = { [weak self] in self?.engine?.playPause() ?? false }
        mediaKeys.onNext = { [weak self] in self?.engine?.next() ?? false }
        mediaKeys.onPrevious = { [weak self] in self?.engine?.previous() ?? false }
        mediaKeys.onSeek = { [weak self] ms in self?.seek(to: ms) ?? false }
    }

    private func makeActions() -> PopoverActions {
        PopoverActions(
            onSignIn: { [weak self] clientID, soloistKey in
                self?.beginSignIn(clientID: clientID, soloistAPIKey: soloistKey)
            },
            onPlayTrack: { [weak self] track, contextURI, uris, onFailure in
                self?.playTrack(track, contextURI: contextURI, uris: uris, onFailure: onFailure)
            },
            onPlayContext: { [weak self] uri in self?.playContext(uri) },
            onPlayPause: { [weak self] in self?.engine?.playPause() },
            onPrevious: { [weak self] in self?.engine?.previous() },
            onNext: { [weak self] in self?.engine?.next() },
            onSeek: { [weak self] ms in _ = self?.seek(to: ms) },
            onSetVolume: { [weak self] volume in
                self?.volume = volume
                self?.engine?.setVolume(volume)
                self?.engine?.updateInitialVolume(volume)
            },
            onToggleShuffle: { [weak self] in self?.toggleShuffle() },
            onCycleRepeat: { [weak self] in self?.cycleRepeat() },
            onToggleLike: { [weak self] in self?.toggleLike() },
            onSettings: { [weak self] in self?.statusBar.showMenu() },
            onSetSoloistKey: { [weak self] in self?.promptForSoloistAPIKey() },
            onAddToQueue: { [weak self] in self?.addToQueue($0) },
            onLikeTrack: { [weak self] track, completion in
                guard let self else { completion(false); return }
                self.setSaved(track, saved: true, completion: completion)
            },
            onUnlikeTrack: { [weak self] track, completion in
                guard let self else { completion(false); return }
                self.setSaved(track, saved: false, completion: completion)
            },
            onRequestClose: { [weak self] in self?.closePopover() }
        )
    }

    // MARK: Auth / Soloist Startup

    private func bootstrapAuth() async {
        await auth.setOnSessionExpired { [weak self] in
            await MainActor.run {
                self?.forceSignOut(
                    message: "Spotify session expired. Please sign in again.",
                    preserveClientID: true
                )
            }
        }
        if await auth.hasCredentials() {
            isSignedIn = true
            statusBar.setSignedIn(true)
            popoverVC.showMain()
            await startSoloistIfConfigured()
        } else {
            isSignedIn = false
            statusBar.setSignedIn(false)
            popoverVC.showOnboarding()
            if let storedClientID = await auth.storedClientID() {
                popoverVC.prefillClientID(storedClientID)
            }
            if let storedKey = await auth.storedSoloistAPIKey() {
                popoverVC.prefillSoloistKey(storedKey)
            }
        }
    }

    private func beginSignIn(clientID: String, soloistAPIKey: String) {
        signInTask?.cancel()
        signInTask = nil
        signInGeneration += 1
        let generation = signInGeneration
        popoverVC.setOnboardingBusy(true)
        signInTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self, self.signInGeneration == generation else { return }
            do {
                _ = try await self.auth.signIn(clientID: clientID, soloistAPIKey: soloistAPIKey)
                guard !Task.isCancelled, self.signInGeneration == generation else { return }
                self.signInTask = nil
                self.isSignedIn = true
                self.statusBar.setSignedIn(true)
                self.popoverVC.setOnboardingBusy(false)
                self.popoverVC.showMain()
                await self.startSoloistIfConfigured()
            } catch is CancellationError {
                guard self.signInGeneration == generation else { return }
                self.signInTask = nil
                self.popoverVC.setOnboardingBusy(false)
            } catch {
                guard self.signInGeneration == generation else { return }
                self.signInTask = nil
                self.popoverVC.setOnboardingBusy(false)
                self.popoverVC.showOnboardingError(error.localizedDescription)
            }
        }
    }

    private func copyDiagnostics() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let summary = """
        PicoSpot \(version)
        macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        Signed in: \(isSignedIn)
        Soloist binary found: \(soloistFound)
        Engine connected: \(engine?.isConnected == true)
        Soloist logged in: \(soloistLoggedIn)
        """
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(summary, forType: .string), popover.isShown {
            popoverVC.showInfo("Diagnostics copied", autoDismissSeconds: 1.8)
        }
    }

    private func showEngineNotice() {
        switch engineNotice {
        case .needsKey:
            popoverVC.showInfo("Add a Soloist API key to play music.", actionTitle: "Set Key…") { [weak self] in
                self?.promptForSoloistAPIKey()
            }
        case .pairing:
            popoverVC.showInfo("Open Spotify on your phone once and select \"PicoSpot\" in Connect devices to pair audio.")
        case .error(let message):
            popoverVC.showError(message)
        case nil:
            popoverVC.showError("")
        }
    }

    private func disconnectEngine() {
        engine?.disconnect()
        deviceID = nil
        soloistLoggedIn = false
        playbackState = .stopped
        positionMs = 0
        popoverVC.setPlaybackState(.stopped, positionMs: 0, durationMs: durationMs)
        mediaKeys.setPlaybackState(.stopped)
        statusBar.setPlaying(false)
        statusBar.setEngineStatus(soloistFound ? "Disconnected" : "Soloist Missing")
    }

    private func startSoloistIfConfigured() async {
        let key = await auth.storedSoloistAPIKey()
        guard isSignedIn else {
            popoverVC.setSoloistBinaryMissing(!soloistFound)
            return
        }
        guard soloistFound else {
            statusBar.setEngineStatus("Soloist Missing")
            popoverVC.setSoloistBinaryMissing(true)
            engineNotice = .error("Install Soloist to enable playback.")
            showEngineNotice()
            return
        }
        if let key, !key.isEmpty {
            engineNotice = nil
            showEngineNotice()
            engine?.start(apiKey: key)
        } else {
            statusBar.setEngineStatus("Disconnected")
            engineNotice = .needsKey
            showEngineNotice()
        }
    }

    private func promptForSoloistAPIKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Spotify Soloist API Key"
        alert.informativeText = "Generate a free Soloist API Key at developer.spotify.com/dashboard (Premium required) and paste it below:"
        alert.addButton(withTitle: "Save & Connect")
        alert.addButton(withTitle: "Cancel")

        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        input.placeholderString = "Paste Soloist API Key"
        alert.accessoryView = input

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }
        let key = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.auth.saveSoloistAPIKey(key)
                await self.startSoloistIfConfigured()
            } catch {
                self.popoverVC.showError(error.localizedDescription)
            }
        }
    }

    private func forceSignOut(message: String?, preserveClientID: Bool) {
        signInTask?.cancel()
        signInTask = nil
        signInGeneration += 1
        isSignedIn = false
        deviceID = nil
        soloistLoggedIn = false
        currentTrack = nil
        playbackState = .stopped
        positionMs = 0
        durationMs = 0
        isLiked = false
        engineNotice = nil
        likedCheckTask?.cancel()
        likedCheckTask = nil
        likedGeneration += 1
        artworkTask?.cancel()
        artworkTask = nil

        disconnectEngine()
        statusBar.setSignedIn(false)
        statusBar.setPlaying(false)
        statusBar.updateNowPlaying(title: nil, artist: nil)
        mediaKeys.clear()
        artworkCache.clearAll()
        popoverVC.clearLibraryCache()
        popoverVC.setNowPlayingTrack(nil)
        popoverVC.setPlaybackState(.stopped, positionMs: 0, durationMs: 0)
        popoverVC.setLiked(false)
        if !preserveClientID {
            popoverVC.clearOnboardingFields()
        }
        popoverVC.showOnboarding(message: message)
        if !soloistFound { popoverVC.setSoloistBinaryMissing(true) }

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
        if engine?.isConnected != true {
            Task { [weak self] in
                await self?.startSoloistIfConfigured()
            }
        }
    }

    // MARK: Engine Events

    private func handleEngineEvent(_ event: EngineEvent) {
        switch event {
        case .connectionChanged(let state, let device):
            switch state {
            case .connected:
                statusBar.setEngineStatus(soloistLoggedIn ? "Connected" : "Connected (Pairing…)")
                if let device, !device.isEmpty {
                    deviceID = device
                }
            case .connecting:
                statusBar.setEngineStatus("Connecting…")
                soloistLoggedIn = false
                deviceID = nil
            case .disconnected:
                statusBar.setEngineStatus(soloistFound ? "Disconnected" : "Soloist Missing")
                deviceID = nil
                soloistLoggedIn = false
                playbackState = .stopped
                positionMs = 0
                popoverVC.setPlaybackState(.stopped, positionMs: 0, durationMs: durationMs)
                mediaKeys.setPlaybackState(.stopped)
                statusBar.setPlaying(false)
            }

        case .authStateChanged(let loggedIn):
            soloistLoggedIn = loggedIn
            statusBar.setEngineStatus(loggedIn ? "Connected" : "Connected (Pairing…)")
            if isSignedIn {
                engineNotice = loggedIn ? nil : .pairing
                showEngineNotice()
            }

        case .playbackState(let state, let position, let duration):
            playbackState = state
            if let position {
                positionMs = position
            }
            if duration > 0 {
                durationMs = duration
            }
            popoverVC.setPlaybackState(state, positionMs: position, durationMs: duration)
            mediaKeys.setPlaybackState(state)
            if let position {
                mediaKeys.setPosition(position, durationMs: durationMs)
            }
            statusBar.setPlaying(state == .playing)

        case .trackChanged(let track):
            currentTrack = track
            durationMs = track.durationMs
            positionMs = 0
            isLiked = false
            likedCheckTask?.cancel()
            likedCheckTask = nil
            likedGeneration += 1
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
            engine?.updateInitialVolume(newVolume)

        case .modesChanged(let newShuffle, let newRepeat):
            shuffle = newShuffle
            repeatMode = newRepeat
            popoverVC.setShuffleRepeat(shuffle: newShuffle, repeatMode: newRepeat)

        case .deviceChanged:
            break

        case .error(let code, let message):
            statusBar.setEngineStatus(soloistFound ? "Engine Error" : "Soloist Missing")
            fputs("[PicoSpot] engine error (\(code)): \(message)\n", stderr)
            if isSignedIn {
                engineNotice = .error(message)
                popoverVC.showError(message)
            } else {
                popoverVC.showOnboardingError(message)
            }
        }
    }

    // MARK: Playback Actions

    private func playTrack(_ track: SpotifyTrack, contextURI: String?, uris: [String]?,
                           onFailure: @escaping () -> Void) {
        let uri = track.uri
        if let deviceID, !deviceID.isEmpty, soloistLoggedIn {
            Task { [weak self] in
                guard let self else { return }
                do {
                    if let contextURI {
                        try await self.api.play(deviceID: deviceID, contextURI: contextURI, offsetURI: uri)
                    } else if let uris, uris.count > 1 {
                        try await self.api.play(deviceID: deviceID, uris: uris)
                    } else {
                        self.playDirectly(uri: uri, onFailure: onFailure)
                    }
                } catch {
                    fputs("[PicoSpot] Web API play failed (\(error.localizedDescription)); falling back to Soloist WS\n", stderr)
                    self.playDirectly(uri: uri, onFailure: onFailure)
                }
            }
        } else {
            playDirectly(uri: uri, onFailure: onFailure)
        }
    }

    private func playContext(_ uri: String) {
        if let deviceID, !deviceID.isEmpty, soloistLoggedIn {
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.api.play(deviceID: deviceID, contextURI: uri)
                } catch {
                    fputs("[PicoSpot] Web API context play failed (\(error.localizedDescription)); falling back to Soloist WS\n", stderr)
                    self.playDirectly(uri: uri)
                }
            }
        } else {
            playDirectly(uri: uri)
        }
    }

    private func playDirectly(uri: String, onFailure: (() -> Void)? = nil) {
        guard let engine, engine.isConnected else {
            if engineNotice == nil { engineNotice = .needsKey }
            showEngineNotice()
            onFailure?()
            return
        }
        guard soloistLoggedIn else {
            engineNotice = .pairing
            showEngineNotice()
            onFailure?()
            return
        }
        if !engine.playURI(uri) {
            popoverVC.showError("Could not send playback command to Soloist.")
            onFailure?()
        }
    }

    @discardableResult
    private func seek(to ms: UInt32) -> Bool {
        positionMs = ms
        let sent = engine?.seek(positionMs: ms) ?? false
        mediaKeys.setPosition(ms, durationMs: durationMs)
        return sent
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

    private func addToQueue(_ track: SpotifyTrack) {
        Task { [weak self, api, deviceID] in
            do {
                try await api.addToQueue(uri: track.uri, deviceID: deviceID)
                guard let self, self.isSignedIn, self.popover.isShown else { return }
                self.popoverVC.refreshQueueIfVisible()
                self.popoverVC.showInfo("Added to queue", autoDismissSeconds: 1.8)
            } catch {
                guard let self, self.isSignedIn, self.popover.isShown else { return }
                self.popoverVC.showError(error.localizedDescription)
            }
        }
    }

    private func toggleLike() {
        guard let trackID = currentTrack?.trackID else { return }
        setSaved(trackID: trackID, saved: !isLiked)
    }

    private func setSaved(_ track: SpotifyTrack, saved: Bool,
                          completion: @escaping (Bool) -> Void) {
        guard let id = track.id ?? track.trackIDFromURI else {
            completion(false)
            return
        }
        setSaved(trackID: id, saved: saved, completion: completion)
    }

    private func setSaved(trackID: String, saved: Bool,
                          completion: @escaping (Bool) -> Void = { _ in }) {
        likedCheckTask?.cancel()
        likedCheckTask = nil
        likedGeneration += 1
        let previous = isLiked
        let isCurrent = currentTrack?.trackID == trackID
        if isCurrent {
            isLiked = saved
            popoverVC.setLiked(saved)
        }
        Task { [weak self, api] in
            do {
                if saved {
                    try await api.likeTrack(trackID: trackID)
                } else {
                    try await api.unlikeTrack(trackID: trackID)
                }
                completion(true)
                guard let self, self.isSignedIn else { return }
                self.popoverVC.invalidateLikedSongsCache()
                if self.popover.isShown {
                    self.popoverVC.showInfo(saved ? "Added to Liked Songs" : "Removed from Liked Songs",
                                            autoDismissSeconds: 1.8)
                }
            } catch {
                completion(false)
                guard let self, self.isSignedIn else { return }
                if isCurrent, self.currentTrack?.trackID == trackID, self.isLiked == saved {
                    self.isLiked = previous
                    self.popoverVC.setLiked(previous)
                }
                if self.popover.isShown { self.popoverVC.showError(error.localizedDescription) }
            }
        }
    }

    private func checkLiked(track: EngineTrack) {
        likedCheckTask?.cancel()
        likedCheckTask = nil
        likedGeneration += 1
        let generation = likedGeneration
        guard let trackID = track.trackID else {
            popoverVC.setLiked(false)
            return
        }
        likedCheckTask = Task { [weak self] in
            guard let self else { return }
            do {
                let liked = try await self.api.trackIsLiked(trackID: trackID)
                guard !Task.isCancelled,
                      self.likedGeneration == generation,
                      self.currentTrack?.trackID == trackID else { return }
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

        let url: URL? = track.artworkURL.isEmpty ? nil : URL(string: track.artworkURL)
        artworkCache.setProtectedNowPlaying(artworkURL: url)
        if !popover.isShown {
            artworkCache.purgeKeepingOnlyNowPlaying(artworkURL: url)
        }
        guard let url else { return }
        let cache = artworkCache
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
    }

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func popoverWillShow(_ notification: Notification) {
        popoverVC.handlePopoverWillShow()
        if isSignedIn, engineNotice != nil { showEngineNotice() }
    }

    func popoverDidClose(_ notification: Notification) {
        popoverVC.handlePopoverClosed()
    }
}
