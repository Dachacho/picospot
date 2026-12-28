import Foundation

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
