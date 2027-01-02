import AppKit
import Darwin
import MediaPlayer

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let artworkCache = ArtworkCache.shared
    private let auth: AuthManager
    private let api: SpotifyWebAPIClient
    private let mediaKeys = MediaKeyController()
    private let likeCoalescer = LikeCoalescer()
    private let albumLikeCoalescer = LikeCoalescer()
    private let shuffleCoordinator = ShufflePersistenceCoordinator()
    private let activationCoordinator = SoloistActivationCoordinator()
    private let popoverToggleGuard = PopoverToggleGuard()

    private var engine: EngineBridge?
    private var statusBar: StatusBarController!
    private var hotkey: GlobalHotkeyManager?
    private let popover = NSPopover()
    private var popoverVC: PopoverViewController!

    private var isSignedIn = false
    private var deviceID: String?
    private var likedSongsCollectionURI: String?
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
    private var hotkeyConflictNotice: String?
    private var lastPopoverCloseDate: Date?
    private var soloistFound: Bool {
        EngineConfiguration.default.binaryURL != nil || EngineBridge.findSoloistBinary() != nil
    }
    private var artworkTask: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var signInGeneration = 0
    private var likedCheckTask: Task<Void, Never>?
    private var likedGeneration = 0
    private var playTask: Task<Void, Never>?
    private var playGeneration = 0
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
        statusBar.onTogglePopover = { [weak self] in self?.togglePopover(fromStatusButton: true) }
        statusBar.onPlayPause = { [weak self] in self?.engine?.playPause() }
        statusBar.onPrevious = { [weak self] in self?.engine?.previous() }
        statusBar.onNext = { [weak self] in self?.engine?.next() }
        statusBar.onCopyDiagnostics = { [weak self] in self?.copyDiagnostics() }
        statusBar.onReconnectEngine = { [weak self] in self?.reconnectEngine() }
        statusBar.onSetSoloistKey = { [weak self] in self?.promptForSoloistAPIKey() }
        statusBar.onInstallSoloist = { [weak self] in self?.promptToInstallSoloist() }
        statusBar.onSignOut = { [weak self] in self?.forceSignOut(message: nil, preserveClientID: false) }
        statusBar.onSignInAgain = { [weak self] in
            guard let self else { return }
            self.popoverVC.showOnboarding()
            if self.popover.isShown {
                self.popoverVC.focusSearch()
            } else {
                self.showPopover()
            }
        }
        statusBar.onQuit = { NSApp.terminate(nil) }
        statusBar.setSignedIn(false)

        let hotkey = GlobalHotkeyManager()
        hotkey.onHotkey = { [weak self] in self?.togglePopover(fromStatusButton: false) }
        self.hotkey = hotkey
        if hotkey.hasConflict {
            let notice = HotkeyConflictNotice.message(shortcut: hotkey.shortcutDisplayString)
            hotkeyConflictNotice = notice
            fputs("[PicoSpot] \(notice)\n", stderr)
        }

        popoverVC = PopoverViewController(api: api, artworkCache: artworkCache, actions: makeActions())
        popoverVC.loadViewIfNeeded()
        let found = soloistFound
        popoverVC.setSoloistBinaryMissing(!found)
        statusBar.setEngineState(found ? .idle : .missing)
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
        playTask?.cancel()
        playTask = nil
        playGeneration += 1
        activationCoordinator.reset()
        likeCoalescer.cancelAll()
        albumLikeCoalescer.cancelAll()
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
        mediaKeys.onToggleLike = { [weak self] in
            guard let self, let trackID = self.currentTrack?.trackID else { return false }
            let desired = !self.isLiked
            self.setSaved(trackID: trackID, saved: desired)
            return desired
        }
        mediaKeys.onSetShuffle = { [weak self] enabled in
            guard let self else { return false }
            self.setShuffle(enabled)
            return true
        }
        mediaKeys.onSetRepeat = { [weak self] mode in
            guard let self else { return false }
            self.setRepeat(mode)
            return true
        }
    }

    private func makeActions() -> PopoverActions {
        PopoverActions(
            onSignIn: { [weak self] clientID, soloistKey in
                self?.beginSignIn(clientID: clientID, soloistAPIKey: soloistKey)
            },
            onCancelSignIn: { [weak self] in
                guard let self else { return }
                self.signInTask?.cancel()
                self.signInTask = nil
                self.signInGeneration += 1
                self.popoverVC.setOnboardingBusy(false)
            },
            onPlayTrack: { [weak self] track, contextURI, uris, offsetPosition, onFailure in
                self?.playTrack(track, contextURI: contextURI, uris: uris, offsetPosition: offsetPosition, onFailure: onFailure)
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
            onInstallSoloist: { [weak self] in self?.promptToInstallSoloist() },
            onAddToQueue: { [weak self] in self?.addToQueue($0) },
            onLikeTrack: { [weak self] track, completion in
                guard let self else { completion(false); return }
                self.setSaved(track, saved: true, completion: completion)
            },
            onUnlikeTrack: { [weak self] track, completion in
                guard let self else { completion(false); return }
                self.setSaved(track, saved: false, completion: completion)
            },
            onSaveAlbum: { [weak self] album, completion in
                guard let self else { completion(false); return }
                self.setAlbumSaved(album, saved: true, completion: completion)
            },
            onUnsaveAlbum: { [weak self] album, completion in
                guard let self else { completion(false); return }
                self.setAlbumSaved(album, saved: false, completion: completion)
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
                self.statusBar.setSessionExpired(false)
                self.statusBar.setSignedIn(true)
                self.popoverVC.clearOnboardingDraft()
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
                self.popoverVC.showOnboardingError(ErrorPresenter.presentOAuth(error).message)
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
            popoverVC.showToast("Diagnostics copied", autoDismissSeconds: 1.8)
        }
    }

    private func reconnectEngine() {
        disconnectEngine()
        Task { [weak self] in
            await self?.startSoloistIfConfigured()
        }
    }

    private func showEngineNotice() {
        switch engineNotice {
        case .needsKey:
            popoverVC.showPersistentNotice(
                "Add a Soloist API key to play music.",
                style: .info,
                actionTitle: "Set Key…"
            ) { [weak self] in
                self?.promptForSoloistAPIKey()
            }
        case .pairing:
            popoverVC.showPersistentNotice(
                "Open Spotify on your phone once and select \"PicoSpot\" in Connect devices to pair audio.",
                style: .info
            )
        case .error(let message):
            guard !message.isEmpty else {
                popoverVC.clearPersistentNotice()
                return
            }
            if isSignedIn, !soloistFound {
                popoverVC.showPersistentNotice(message, actionTitle: "Install…") { [weak self] in
                    self?.promptToInstallSoloist()
                }
            } else if isSignedIn, soloistFound {
                popoverVC.showPersistentNotice(message, actionTitle: "Reconnect") { [weak self] in
                    self?.reconnectEngine()
                }
            } else {
                popoverVC.showPersistentNotice(message)
            }
        case nil:
            popoverVC.clearPersistentNotice()
        }
    }

    private func disconnectEngine() {
        playTask?.cancel()
        playTask = nil
        playGeneration += 1
        activationCoordinator.reset()
        engine?.disconnect()
        deviceID = nil
        soloistLoggedIn = false
        playbackState = .stopped
        positionMs = 0
        popoverVC.setPlaybackState(.stopped, positionMs: 0, durationMs: durationMs)
        mediaKeys.setPlaybackState(.stopped)
        mediaKeys.clear()
        statusBar.setPlaybackState(.stopped)
        statusBar.setEngineState(soloistFound ? .idle : .missing)
    }

    private func startSoloistIfConfigured() async {
        let key = await auth.storedSoloistAPIKey()
        guard isSignedIn else {
            popoverVC.setSoloistBinaryMissing(!soloistFound)
            return
        }
        guard soloistFound else {
            statusBar.setEngineState(.missing)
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
            statusBar.setEngineState(.idle)
            engineNotice = .needsKey
            showEngineNotice()
        }
    }

    private func promptToInstallSoloist() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "Select Spotify Soloist Binary or Archive"
        panel.message = "Choose the downloaded `soloist` binary (or .tar.gz / .zip archive) from developer.spotify.com/documentation/soloist/downloads."
        panel.prompt = "Install Soloist"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }

        do {
            let wasConnected = engine?.isConnected == true
            if wasConnected {
                disconnectEngine()
            }
            _ = try SoloistInstaller.install(from: selectedURL)
            popoverVC.setSoloistBinaryMissing(false)
            statusBar.setEngineState(.idle)
            if isSignedIn {
                engineNotice = nil
                showEngineNotice()
                if popover.isShown {
                    popoverVC.showToast("Soloist installed", autoDismissSeconds: 2.2)
                }
                Task { [weak self] in
                    await self?.startSoloistIfConfigured()
                }
            } else {
                popoverVC.showOnboardingError("")
            }
        } catch {
            let message = error.localizedDescription
            if isSignedIn {
                popoverVC.showError(message)
            } else {
                popoverVC.showOnboardingError(message)
            }
        }
    }

    private func promptForSoloistAPIKey() {
        NSApp.activate()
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
                self.popoverVC.showError(ErrorPresenter.present(error).message)
            }
        }
    }

    private func forceSignOut(message: String?, preserveClientID: Bool) {
        signInTask?.cancel()
        signInTask = nil
        signInGeneration += 1
        isSignedIn = false
        deviceID = nil
        likedSongsCollectionURI = nil
        soloistLoggedIn = false
        currentTrack = nil
        playbackState = .stopped
        positionMs = 0
        durationMs = 0
        shuffle = false
        shuffleCoordinator.reset()
        isLiked = false
        engineNotice = nil
        likedCheckTask?.cancel()
        likedCheckTask = nil
        likedGeneration += 1
        playTask?.cancel()
        playTask = nil
        playGeneration += 1
        activationCoordinator.reset()
        likeCoalescer.cancelAll()
        albumLikeCoalescer.cancelAll()
        artworkTask?.cancel()
        artworkTask = nil

        disconnectEngine()
        statusBar.setSignedIn(false)
        statusBar.setSessionExpired(preserveClientID)
        statusBar.setPlaybackState(.stopped)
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
                statusBar.setEngineState(soloistLoggedIn ? .connected : .pairing)
                if let device, !device.isEmpty {
                    deviceID = device
                }
            case .connecting:
                statusBar.setEngineState(.connecting)
                soloistLoggedIn = false
                deviceID = nil
                activationCoordinator.reset()
            case .disconnected:
                statusBar.setEngineState(soloistFound ? .idle : .missing)
                deviceID = nil
                soloistLoggedIn = false
                activationCoordinator.reset()
                playbackState = .stopped
                positionMs = 0
                popoverVC.setPlaybackState(.stopped, positionMs: 0, durationMs: durationMs)
                mediaKeys.setPlaybackState(.stopped)
                mediaKeys.clear()
                statusBar.setPlaybackState(.stopped)
            }

        case .authStateChanged(let loggedIn):
            soloistLoggedIn = loggedIn
            statusBar.setEngineState(loggedIn ? .connected : .pairing)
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
            let initialLiked = popoverVC.isKnownSavedTrack(uri: track.uri) ?? false
            isLiked = initialLiked
            likedCheckTask?.cancel()
            likedCheckTask = nil
            likedGeneration += 1
            popoverVC.setNowPlayingTrack(track)
            popoverVC.setLiked(initialLiked)
            statusBar.updateNowPlaying(title: track.title, artist: track.artist)
            loadArtwork(for: track, initialLiked: initialLiked)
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
            let effectiveShuffle = shuffleCoordinator.reconcileEngineShuffle(newShuffle) ?? shuffle
            shuffle = effectiveShuffle
            repeatMode = newRepeat
            popoverVC.setShuffleRepeat(shuffle: effectiveShuffle, repeatMode: newRepeat)
            mediaKeys.setShuffle(effectiveShuffle)
            mediaKeys.setRepeatMode(newRepeat)

        case .deviceChanged(let deviceName, let isActive):
            activationCoordinator.updateActive(isActive)
            popoverVC.setActiveDeviceName(isActive ? "This Mac" : deviceName)
            if !isActive,
               let deviceName,
               !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                popoverVC.showToast("Playing on \(deviceName). Playback stays on that device.", autoDismissSeconds: 3.5)
            }

        case .error(let code, let message):
            let presented = ErrorPresenter.presentEngineError(code: code, rawMessage: message)
            statusBar.setEngineState(.error(presented.message))
            fputs("[PicoSpot] engine error (\(code)): \(message)\n", stderr)
            if isSignedIn {
                engineNotice = .error(presented.message)
                showEngineNotice()
            } else {
                popoverVC.showOnboardingError(presented.message)
            }
        }
    }

    // MARK: Playback Actions

    private func resolveLikedSongsCollectionURI() async -> String? {
        if let cached = likedSongsCollectionURI, !cached.isEmpty {
            return cached
        }
        do {
            let profile = try await api.currentUser()
            if let uri = profile.likedSongsCollectionURI {
                likedSongsCollectionURI = uri
                return uri
            }
        } catch {
            fputs("[PicoSpot] Failed to resolve current user profile for Liked Songs collection: \(error.localizedDescription)\n", stderr)
        }
        return nil
    }

    private func restoreShuffleAfterWebAPIPlay(token: ShufflePersistenceCoordinator.PlaybackToken,
                                               deviceID: String) async {
        guard shuffleCoordinator.shouldRestoreShuffle(for: token) else {
            shuffleCoordinator.finishPlaybackRestore(for: token, succeeded: false)
            return
        }
        var restored = false
        do {
            try await api.setShuffle(true, deviceID: deviceID)
            restored = true
        } catch {
            fputs("[PicoSpot] Web API shuffle restore failed (\(error.localizedDescription)); falling back to Soloist WS\n", stderr)
            if shuffleCoordinator.shouldRestoreShuffle(for: token) {
                restored = engine?.setShuffle(true) ?? false
            }
        }
        shuffleCoordinator.finishPlaybackRestore(for: token, succeeded: restored)
    }

    private func playTrack(_ track: SpotifyTrack, contextURI: String?, uris: [String]?,
                           offsetPosition: Int? = nil,
                           onFailure: @escaping () -> Void) {
        playTask?.cancel()
        playTask = nil
        playGeneration += 1
        let generation = playGeneration
        let uri = track.uri
        let shuffleToken = shuffleCoordinator.beginPlayback()
        let targetDeviceID = (deviceID?.isEmpty == false ? deviceID : nil) ?? engine?.deviceID
        if let activeDeviceID = targetDeviceID, !activeDeviceID.isEmpty, soloistLoggedIn {
            playTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.playGeneration == generation {
                        self.playTask = nil
                    }
                }
                do {
                    let playedViaAPI = try await PlaybackStarter.playTrackViaWebAPI(
                        trackURI: uri,
                        contextURI: contextURI,
                        fallbackURIs: uris,
                        offsetPosition: offsetPosition,
                        activateDevice: { [weak self] in
                            guard let self, !Task.isCancelled, self.playGeneration == generation else { return false }
                            return await self.activationCoordinator.activateAndWait {
                                self.engine?.activate() ?? false
                            }
                        },
                        resolveCollectionURI: { [weak self] in
                            await self?.resolveLikedSongsCollectionURI()
                        },
                        playContextWithURI: { context, offsetURI in
                            try await self.api.play(deviceID: activeDeviceID, contextURI: context, offsetURI: offsetURI)
                        },
                        playContextWithPosition: { context, position in
                            try await self.api.play(deviceID: activeDeviceID, contextURI: context, offsetPosition: position)
                        },
                        playURIs: { uris in
                            try await self.api.play(deviceID: activeDeviceID, uris: uris)
                        }
                    )
                    guard !Task.isCancelled, self.playGeneration == generation else { return }
                    if playedViaAPI {
                        await self.restoreShuffleAfterWebAPIPlay(token: shuffleToken, deviceID: activeDeviceID)
                    } else {
                        self.playDirectly(uri: uri, shuffleToken: shuffleToken, onFailure: onFailure)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, self.playGeneration == generation else { return }
                    fputs("[PicoSpot] Web API play failed (\(error.localizedDescription)); falling back to Soloist WS\n", stderr)
                    self.playDirectly(uri: uri, shuffleToken: shuffleToken, onFailure: onFailure)
                }
            }
        } else {
            playDirectly(uri: uri, shuffleToken: shuffleToken, onFailure: onFailure)
        }
    }

    private func playContext(_ uri: String) {
        playTask?.cancel()
        playTask = nil
        playGeneration += 1
        let generation = playGeneration
        let shuffleToken = shuffleCoordinator.beginPlayback()
        let targetDeviceID = (deviceID?.isEmpty == false ? deviceID : nil) ?? engine?.deviceID
        if let activeDeviceID = targetDeviceID, !activeDeviceID.isEmpty, soloistLoggedIn {
            playTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.playGeneration == generation {
                        self.playTask = nil
                    }
                }
                do {
                    try await PlaybackStarter.playContextViaWebAPI(
                        contextURI: uri,
                        activateDevice: { [weak self] in
                            guard let self, !Task.isCancelled, self.playGeneration == generation else { return false }
                            return await self.activationCoordinator.activateAndWait {
                                self.engine?.activate() ?? false
                            }
                        },
                        playContext: { contextURI in
                            try await self.api.play(deviceID: activeDeviceID, contextURI: contextURI)
                        }
                    )
                    guard !Task.isCancelled, self.playGeneration == generation else { return }
                    await self.restoreShuffleAfterWebAPIPlay(token: shuffleToken, deviceID: activeDeviceID)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, self.playGeneration == generation else { return }
                    fputs("[PicoSpot] Web API context play failed (\(error.localizedDescription)); falling back to Soloist WS\n", stderr)
                    self.playDirectly(uri: uri, shuffleToken: shuffleToken)
                }
            }
        } else {
            playDirectly(uri: uri, shuffleToken: shuffleToken)
        }
    }

    private func playDirectly(uri: String,
                              shuffleToken: ShufflePersistenceCoordinator.PlaybackToken? = nil,
                              onFailure: (() -> Void)? = nil) {
        guard let engine, engine.isConnected else {
            if let shuffleToken {
                shuffleCoordinator.finishPlaybackRestore(for: shuffleToken, succeeded: false)
            }
            if engineNotice == nil { engineNotice = .needsKey }
            showEngineNotice()
            onFailure?()
            return
        }
        guard soloistLoggedIn else {
            if let shuffleToken {
                shuffleCoordinator.finishPlaybackRestore(for: shuffleToken, succeeded: false)
            }
            engineNotice = .pairing
            showEngineNotice()
            onFailure?()
            return
        }
        if !engine.playURI(uri) {
            if let shuffleToken {
                shuffleCoordinator.finishPlaybackRestore(for: shuffleToken, succeeded: false)
            }
            popoverVC.showError("Could not send playback command to Soloist.")
            onFailure?()
            return
        }
        if let shuffleToken {
            if shuffleCoordinator.shouldRestoreShuffle(for: shuffleToken) {
                let restored = engine.setShuffle(true)
                shuffleCoordinator.finishPlaybackRestore(for: shuffleToken, succeeded: restored)
            } else {
                shuffleCoordinator.finishPlaybackRestore(for: shuffleToken, succeeded: false)
            }
        }
    }

    @discardableResult
    private func seek(to ms: UInt32) -> Bool {
        positionMs = ms
        let sent = engine?.seek(positionMs: ms) ?? false
        mediaKeys.setPosition(ms, durationMs: durationMs, force: true)
        return sent
    }

    private func setShuffle(_ enabled: Bool) {
        shuffleCoordinator.userDidSetShuffle(enabled)
        shuffle = enabled
        popoverVC.setShuffleRepeat(shuffle: enabled, repeatMode: repeatMode)
        mediaKeys.setShuffle(enabled)
        if engine?.setShuffle(enabled) != true, isSignedIn {
            let deviceID = self.deviceID
            Task { [weak self] in
                guard let self else { return }
                try? await self.api.setShuffle(enabled, deviceID: deviceID)
            }
        }
    }

    private func toggleShuffle() {
        setShuffle(!shuffle)
    }

    private func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        popoverVC.setShuffleRepeat(shuffle: shuffle, repeatMode: mode)
        mediaKeys.setRepeatMode(mode)
        engine?.setRepeat(mode)
    }

    private func cycleRepeat() {
        let next: RepeatMode
        switch repeatMode {
        case .off: next = .context
        case .context: next = .track
        case .track: next = .off
        }
        setRepeat(next)
    }

    private func addToQueue(_ track: SpotifyTrack) {
        Task { [weak self, api, deviceID] in
            do {
                try await api.addToQueue(uri: track.uri, deviceID: deviceID)
                guard let self, self.isSignedIn, self.popover.isShown else { return }
                self.popoverVC.refreshQueueIfVisible()
                self.popoverVC.showToast("Added to queue", autoDismissSeconds: 1.8)
            } catch {
                guard let self, self.isSignedIn, self.popover.isShown else { return }
                self.popoverVC.showError(ErrorPresenter.present(error).message)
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

        let isCurrent = currentTrack?.trackID == trackID
        let baseline: Bool
        if let pendingBaseline = likeCoalescer.baseline(for: trackID) {
            baseline = pendingBaseline
        } else if isCurrent {
            baseline = isLiked
        } else {
            baseline = popoverVC.isKnownSavedTrack(uri: "spotify:track:\(trackID)") ?? false
        }
        if isCurrent {
            isLiked = saved
            popoverVC.setLiked(saved)
            mediaKeys.setLiked(saved)
        }
        likeCoalescer.request(
            trackID: trackID,
            desired: saved,
            baseline: baseline,
            completion: completion,
            mutation: { [weak self] trackID, desired in
                guard let self else { return false }
                do {
                    if desired {
                        try await self.api.likeTrack(trackID: trackID)
                    } else {
                        try await self.api.unlikeTrack(trackID: trackID)
                    }
                    return true
                } catch {
                    if self.isSignedIn, self.popover.isShown {
                        self.popoverVC.showError(ErrorPresenter.present(error).message)
                    }
                    return false
                }
            },
            onResult: { [weak self] result in
                self?.handleLikeMutationResult(result)
            }
        )
    }

    private func handleLikeMutationResult(_ result: LikeCoalescer.Result) {
        guard isSignedIn,
              likeCoalescer.isLatest(trackID: result.trackID, generation: result.generation) else {
            return
        }
        if result.succeeded {
            popoverVC.invalidateLikedSongsCache()
            if currentTrack?.trackID == result.trackID {
                mediaKeys.setLiked(result.desired)
            }
            guard !result.desired, popover.isShown else { return }
            popoverVC.showToast(
                "Removed from Liked Songs",
                actionTitle: "Undo",
                action: { [weak self] in
                    guard let self else { return }
                    let uri = "spotify:track:\(result.trackID)"
                    self.popoverVC.syncSavedTrackState(uri: uri, saved: true)
                    self.setSaved(trackID: result.trackID, saved: true) { [weak self] succeeded in
                        guard !succeeded else { return }
                        self?.popoverVC.revertLikedState(uri: uri, intendedSaved: true)
                    }
                },
                autoDismissSeconds: 6.0
            )
        } else if currentTrack?.trackID == result.trackID {
            isLiked = result.baseline
            popoverVC.setLiked(result.baseline)
            mediaKeys.setLiked(result.baseline)
        }
    }

    private func setAlbumSaved(_ album: SpotifyAlbum, saved: Bool,
                               completion: @escaping (Bool) -> Void) {
        guard let id = album.id ?? album.albumIDFromURI else {
            completion(false)
            return
        }
        setAlbumSaved(albumID: id, saved: saved, completion: completion)
    }

    private func setAlbumSaved(albumID: String, saved: Bool,
                               completion: @escaping (Bool) -> Void = { _ in }) {
        let baseline = albumLikeCoalescer.baseline(for: albumID)
            ?? popoverVC.isKnownSavedAlbum(uri: "spotify:album:\(albumID)")
            ?? false
        albumLikeCoalescer.request(
            trackID: albumID,
            desired: saved,
            baseline: baseline,
            completion: completion,
            mutation: { [weak self] albumID, desired in
                guard let self else { return false }
                do {
                    if desired {
                        try await self.api.saveAlbum(albumID: albumID)
                    } else {
                        try await self.api.unsaveAlbum(albumID: albumID)
                    }
                    return true
                } catch {
                    if self.isSignedIn, self.popover.isShown {
                        self.popoverVC.showError(ErrorPresenter.present(error).message)
                    }
                    return false
                }
            },
            onResult: { [weak self] result in
                self?.handleAlbumLikeMutationResult(result)
            }
        )
    }

    private func handleAlbumLikeMutationResult(_ result: LikeCoalescer.Result) {
        guard isSignedIn,
              albumLikeCoalescer.isLatest(trackID: result.trackID, generation: result.generation) else {
            return
        }
        guard result.succeeded else { return }
        popoverVC.invalidateLikedAlbumsCache()
        guard !result.desired, popover.isShown else { return }
        popoverVC.showToast(
            "Removed from Liked Albums",
            actionTitle: "Undo",
            action: { [weak self] in
                guard let self else { return }
                let uri = "spotify:album:\(result.trackID)"
                self.popoverVC.syncSavedAlbumState(uri: uri, saved: true)
                self.setAlbumSaved(albumID: result.trackID, saved: true) { [weak self] succeeded in
                    guard !succeeded else { return }
                    self?.popoverVC.revertSavedAlbumState(uri: uri, intendedSaved: true)
                }
            },
            autoDismissSeconds: 6.0
        )
    }

    private func checkLiked(track: EngineTrack) {
        likedCheckTask?.cancel()
        likedCheckTask = nil
        likedGeneration += 1
        let generation = likedGeneration
        guard let trackID = track.trackID else {
            popoverVC.setLiked(false)
            mediaKeys.setLiked(false)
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
                self.mediaKeys.setLiked(liked)
            } catch {
                // Non-fatal: heart simply stays unset if the API is unavailable.
            }
        }
    }

    private func loadArtwork(for track: EngineTrack, initialLiked: Bool) {
        artworkTask?.cancel()
        artworkTask = nil
        popoverVC.setNowPlayingArtwork(nil)

        let url: URL? = track.artworkURL.isEmpty ? nil : URL(string: track.artworkURL)
        artworkCache.setProtectedNowPlaying(artworkURL: url)
        if !popover.isShown {
            artworkCache.purgeKeepingOnlyNowPlaying(artworkURL: url)
        }
        guard let url else {
            mediaKeys.updateTrack(track, artwork: nil, isLiked: initialLiked)
            return
        }
        let cached = artworkCache.cachedImage(for: url, maxPixelSize: 128)
        mediaKeys.updateTrack(track, artwork: cached, isLiked: initialLiked)
        if let cached {
            popoverVC.setNowPlayingArtwork(cached)
            return
        }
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

    private func togglePopover(fromStatusButton: Bool = false) {
        let now = Date()
        guard popoverToggleGuard.allowsToggle(
            isShown: popover.isShown,
            fromStatusButton: fromStatusButton,
            lastCloseDate: lastPopoverCloseDate,
            now: now
        ) else {
            return
        }
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusBar.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        // `popoverWillShow` -> `handlePopoverWillShow()` owns focus assignment
        // exactly once; don't focus here a second time.
    }

    private func showHotkeyConflictNoticeIfNeeded() {
        guard let notice = hotkeyConflictNotice, isSignedIn else { return }
        hotkeyConflictNotice = nil
        popoverVC.showToast(notice, autoDismissSeconds: 5.0)
    }

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown {
            showPopover()
        }
        return false
    }

    func popoverWillShow(_ notification: Notification) {
        popoverVC.handlePopoverWillShow()
        if isSignedIn, engineNotice != nil {
            showEngineNotice()
        } else {
            showHotkeyConflictNoticeIfNeeded()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        lastPopoverCloseDate = Date()
        popoverVC.handlePopoverClosed()
    }
}
