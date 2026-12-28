import AppKit
import Darwin
import MediaPlayer

/// Pure decision helper for the macOS transient-popover click race.
///
/// Clicking the menu bar icon while a `.transient` popover is open closes the
/// popover as an outside-click and then delivers the button click. Without a
/// guard the click would immediately reopen the popover. If the popover closed
/// within `raceWindow` seconds, a status-button click is treated as the tail of
/// that dismissal. Hotkey toggles are exempt from the guard.
struct PopoverToggleGuard: Equatable, Sendable {
    let raceWindow: TimeInterval

    init(raceWindow: TimeInterval = 0.2) {
        self.raceWindow = raceWindow
    }

    func isRecentDismissal(lastCloseDate: Date?, now: Date) -> Bool {
        guard let lastCloseDate else { return false }
        let elapsed = now.timeIntervalSince(lastCloseDate)
        return elapsed >= 0 && elapsed < raceWindow
    }

    func allowsToggle(isShown: Bool, fromStatusButton: Bool, lastCloseDate: Date?, now: Date) -> Bool {
        if isShown { return true }
        guard fromStatusButton else { return true }
        return !isRecentDismissal(lastCloseDate: lastCloseDate, now: now)
    }
}

/// Plain-language notice for a global hotkey that could not be registered.
enum HotkeyConflictNotice {
    static func message(shortcut: String) -> String {
        "\(shortcut) is already in use by another app or Siri. Click the menu bar icon instead."
    }
}

/// Coalesces rapid like/unlike toggles on the same track into a single trailing
/// API mutation. Each pending track keeps its desired state, the confirmed
/// baseline for rollback, and a generation token so stale tasks can never win.
@MainActor
final class LikeCoalescer {
    typealias Mutation = @MainActor (_ trackID: String, _ desired: Bool) async -> Bool

    struct Result: Equatable {
        let trackID: String
        let desired: Bool
        let baseline: Bool
        let succeeded: Bool
        let generation: Int
    }

    private struct Pending {
        var desired: Bool
        let baseline: Bool
        var completions: [(Bool) -> Void]
        var mutation: Mutation
        var onResult: (Result) -> Void
        var generation: Int
        var task: Task<Void, Never>?
    }

    private let debounce: Duration
    private var pending: [String: Pending] = [:]
    private var latestGeneration: [String: Int] = [:]
    private var nextGeneration = 0

    struct Dispatch: Equatable {
        let trackID: String
        let desired: Bool
    }

    /// Test hooks: counts API mutations actually dispatched.
    private(set) var dispatchCount = 0
    private(set) var lastDispatched: Dispatch?

    init(debounce: Duration = .milliseconds(250)) {
        self.debounce = debounce
    }

    func baseline(for trackID: String) -> Bool? {
        pending[trackID]?.baseline
    }

    func isLatest(trackID: String, generation: Int) -> Bool {
        latestGeneration[trackID] == generation
    }

    func request(trackID: String,
                 desired: Bool,
                 baseline: Bool,
                 completion: @escaping (Bool) -> Void = { _ in },
                 mutation: @escaping Mutation,
                 onResult: @escaping (Result) -> Void = { _ in }) {
        nextGeneration += 1
        let generation = nextGeneration
        latestGeneration[trackID] = generation

        var state = pending[trackID] ?? Pending(
            desired: desired,
            baseline: baseline,
            completions: [],
            mutation: mutation,
            onResult: onResult,
            generation: generation,
            task: nil
        )
        state.task?.cancel()
        state.desired = desired
        state.completions.append(completion)
        state.mutation = mutation
        state.onResult = onResult
        state.generation = generation

        let delay = debounce
        state.task = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            await self?.flush(trackID: trackID, generation: generation)
        }
        pending[trackID] = state
    }

    private func flush(trackID: String, generation: Int) async {
        guard let state = pending[trackID], state.generation == generation else { return }
        pending[trackID] = nil
        dispatchCount += 1
        lastDispatched = Dispatch(trackID: trackID, desired: state.desired)

        let succeeded = await state.mutation(trackID, state.desired)
        for completion in state.completions {
            completion(succeeded)
        }
        state.onResult(Result(
            trackID: trackID,
            desired: state.desired,
            baseline: state.baseline,
            succeeded: succeeded,
            generation: state.generation
        ))
    }

    func cancelAll() {
        for state in pending.values {
            state.task?.cancel()
        }
        pending.removeAll()
        latestGeneration.removeAll()
    }
}

/// Preserves user-enabled shuffle across `PUT /v1/me/player/play` and Soloist
/// `play` transitions. Spotify Connect resets shuffle when starting a new play
/// request and pushes a transient `options_changed { shuffle: false }` before
/// the follow-up `setShuffle(true)` settles; this coordinator suppresses that
/// transient dip while still respecting explicit user toggles and external
/// changes outside a playback transition.
@MainActor
final class ShufflePersistenceCoordinator {
    struct PlaybackToken: Equatable {
        let id: UInt64
        let shouldRestoreShuffle: Bool
        let generation: UInt64
    }

    private struct PendingRestore {
        let tokenID: UInt64
        let generation: UInt64
    }

    private let settleWindow: Duration
    private(set) var isShuffleEnabled = false
    private var userToggleGeneration: UInt64 = 0
    private var nextTokenID: UInt64 = 0
    private var pendingRestore: PendingRestore?
    private var settleTask: Task<Void, Never>?

    var hasPendingRestore: Bool { pendingRestore != nil }

    init(settleWindow: Duration = .milliseconds(1500)) {
        self.settleWindow = settleWindow
    }

    func userDidSetShuffle(_ enabled: Bool) {
        userToggleGeneration += 1
        settleTask?.cancel()
        settleTask = nil
        pendingRestore = nil
        isShuffleEnabled = enabled
    }

    func beginPlayback() -> PlaybackToken {
        nextTokenID += 1
        let id = nextTokenID
        let generation = userToggleGeneration
        guard isShuffleEnabled else {
            return PlaybackToken(id: id, shouldRestoreShuffle: false, generation: generation)
        }
        settleTask?.cancel()
        settleTask = nil
        pendingRestore = PendingRestore(tokenID: id, generation: generation)
        return PlaybackToken(id: id, shouldRestoreShuffle: true, generation: generation)
    }

    func shouldRestoreShuffle(for token: PlaybackToken) -> Bool {
        token.shouldRestoreShuffle && token.generation == userToggleGeneration
    }

    func finishPlaybackRestore(for token: PlaybackToken, succeeded: Bool) {
        guard pendingRestore?.tokenID == token.id else { return }
        settleTask?.cancel()
        settleTask = nil
        guard succeeded, token.generation == userToggleGeneration else {
            pendingRestore = nil
            return
        }
        let delay = settleWindow
        let tokenID = token.id
        settleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            self?.clearPendingRestoreIfMatching(tokenID: tokenID)
        }
    }

    /// Reconciles an incoming engine shuffle state. Returns `nil` when a
    /// transient `false` during an active playback restore should be ignored.
    func reconcileEngineShuffle(_ engineShuffle: Bool) -> Bool? {
        if let pending = pendingRestore, pending.generation == userToggleGeneration {
            if !engineShuffle {
                return nil
            }
            settleTask?.cancel()
            settleTask = nil
            pendingRestore = nil
            isShuffleEnabled = true
            return true
        }
        isShuffleEnabled = engineShuffle
        return engineShuffle
    }

    func reset() {
        userToggleGeneration += 1
        settleTask?.cancel()
        settleTask = nil
        pendingRestore = nil
        isShuffleEnabled = false
    }

    private func clearPendingRestoreIfMatching(tokenID: UInt64) {
        guard pendingRestore?.tokenID == tokenID else { return }
        pendingRestore = nil
        settleTask = nil
    }
}

/// Coordinates activating Soloist on Spotify Connect and awaiting the push
/// `device_changed(isActive: true)` event (zero polling, bounded timeout,
/// cancellation-safe).
@MainActor
final class SoloistActivationCoordinator {
    private(set) var isActive = false
    private let timeout: Duration
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]

    init(timeout: Duration = .milliseconds(1500)) {
        self.timeout = timeout
    }

    func updateActive(_ active: Bool) {
        isActive = active
        guard active else { return }
        resolveAll(with: true)
    }

    func reset() {
        isActive = false
        resolveAll(with: false)
    }

    func activateAndWait(sendActivate: () -> Bool) async -> Bool {
        guard sendActivate() else { return false }
        if isActive { return true }
        let id = UUID()
        let timeout = self.timeout
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if self.isActive {
                    continuation.resume(returning: true)
                    return
                }
                self.waiters[id] = continuation
                self.timeoutTasks[id] = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    // `activate` was sent and we are still connected; allow the
                    // post-activate Web API retry even if Soloist did not emit
                    // a fresh `device_changed` frame within the timeout.
                    self?.resolveWaiter(id: id, result: true)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveWaiter(id: id, result: false)
            }
        }
    }

    private func resolveWaiter(id: UUID, result: Bool) {
        timeoutTasks.removeValue(forKey: id)?.cancel()
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        continuation.resume(returning: result)
    }

    private func resolveAll(with result: Bool) {
        let pendingTasks = timeoutTasks
        timeoutTasks.removeAll()
        for task in pendingTasks.values {
            task.cancel()
        }
        let pending = waiters
        waiters.removeAll()
        for continuation in pending.values {
            continuation.resume(returning: result)
        }
    }
}

/// Pure coordinator for starting track/context playback via the Spotify Web API
/// with native Liked Songs collection context resolution (`spotify:user:<id>:collection`),
/// automatic Soloist device activation + retry on recoverable Connect device errors
/// (e.g. HTTP 404 right after launch/wake before Soloist is active), and graceful
/// fallback to `offset.position` and `uris`.
@MainActor
enum PlaybackStarter {
    static func isRecoverableDeviceError(_ error: Error) -> Bool {
        guard case SpotifyAPIError.httpError(let status, _) = error else {
            return false
        }
        return status == 404 || status == 502 || status == 503 || status == 504
    }

    private static func performWithDeviceActivationRetry(
        hasAttemptedActivation: inout Bool,
        postActivateRetryDelay: Duration,
        activateDevice: (() async -> Bool)?,
        operation: () async throws -> Void
    ) async throws {
        do {
            try await operation()
        } catch {
            guard !hasAttemptedActivation,
                  isRecoverableDeviceError(error),
                  let activateDevice else {
                throw error
            }
            hasAttemptedActivation = true
            guard await activateDevice() else {
                throw error
            }
            do {
                try await operation()
            } catch let retryError {
                guard isRecoverableDeviceError(retryError) else {
                    throw retryError
                }
                if postActivateRetryDelay > .zero {
                    try await Task.sleep(for: postActivateRetryDelay)
                }
                try await operation()
            }
        }
    }

    static func playTrackViaWebAPI(
        trackURI: String,
        contextURI: String?,
        fallbackURIs: [String]?,
        offsetPosition: Int?,
        postActivateRetryDelay: Duration = .milliseconds(350),
        activateDevice: (() async -> Bool)? = nil,
        resolveCollectionURI: () async -> String?,
        playContextWithURI: (_ contextURI: String, _ offsetURI: String) async throws -> Void,
        playContextWithPosition: (_ contextURI: String, _ offsetPosition: Int) async throws -> Void,
        playURIs: (_ uris: [String]) async throws -> Void
    ) async throws -> Bool {
        var hasAttemptedActivation = false

        if contextURI == SpotifyWebAPIClient.likedSongsContextSentinel {
            if let collectionURI = await resolveCollectionURI(), !collectionURI.isEmpty {
                do {
                    try await performWithDeviceActivationRetry(
                        hasAttemptedActivation: &hasAttemptedActivation,
                        postActivateRetryDelay: postActivateRetryDelay,
                        activateDevice: activateDevice
                    ) {
                        try await playContextWithURI(collectionURI, trackURI)
                    }
                    return true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if let offsetPosition {
                        do {
                            try await performWithDeviceActivationRetry(
                                hasAttemptedActivation: &hasAttemptedActivation,
                                postActivateRetryDelay: postActivateRetryDelay,
                                activateDevice: activateDevice
                            ) {
                                try await playContextWithPosition(collectionURI, offsetPosition)
                            }
                            return true
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            fputs("[PicoSpot] Liked Songs collection play failed (\(error.localizedDescription)); falling back to URIs\n", stderr)
                        }
                    } else {
                        fputs("[PicoSpot] Liked Songs collection play failed (\(error.localizedDescription)); falling back to URIs\n", stderr)
                    }
                }
            }
            if let fallbackURIs, fallbackURIs.count > 1 {
                try await performWithDeviceActivationRetry(
                    hasAttemptedActivation: &hasAttemptedActivation,
                    postActivateRetryDelay: postActivateRetryDelay,
                    activateDevice: activateDevice
                ) {
                    try await playURIs(fallbackURIs)
                }
                return true
            }
            return false
        }

        if let contextURI {
            try await performWithDeviceActivationRetry(
                hasAttemptedActivation: &hasAttemptedActivation,
                postActivateRetryDelay: postActivateRetryDelay,
                activateDevice: activateDevice
            ) {
                try await playContextWithURI(contextURI, trackURI)
            }
            return true
        }
        if let fallbackURIs, fallbackURIs.count > 1 {
            try await performWithDeviceActivationRetry(
                hasAttemptedActivation: &hasAttemptedActivation,
                postActivateRetryDelay: postActivateRetryDelay,
                activateDevice: activateDevice
            ) {
                try await playURIs(fallbackURIs)
            }
            return true
        }
        return false
    }

    static func playContextViaWebAPI(
        contextURI: String,
        postActivateRetryDelay: Duration = .milliseconds(350),
        activateDevice: (() async -> Bool)? = nil,
        playContext: (_ contextURI: String) async throws -> Void
    ) async throws {
        var hasAttemptedActivation = false
        try await performWithDeviceActivationRetry(
            hasAttemptedActivation: &hasAttemptedActivation,
            postActivateRetryDelay: postActivateRetryDelay,
            activateDevice: activateDevice
        ) {
            try await playContext(contextURI)
        }
    }
}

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
            if isSignedIn, soloistFound {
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
