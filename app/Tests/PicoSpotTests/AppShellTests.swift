import Foundation
import Testing
@testable import PicoSpot

@Suite(.serialized) @MainActor
struct AppShellTests {
    // MARK: - Transient status-item click race guard (UX-01)

    @Test func statusClickWithinRaceWindowIsTreatedAsDismissal() {
        let toggleGuard = PopoverToggleGuard()
        let closedAt = Date(timeIntervalSinceReferenceDate: 1_000)

        #expect(toggleGuard.raceWindow == 0.2)
        #expect(toggleGuard.isRecentDismissal(lastCloseDate: closedAt, now: closedAt.addingTimeInterval(0.05)))
        #expect(toggleGuard.isRecentDismissal(lastCloseDate: closedAt, now: closedAt.addingTimeInterval(0.199)))
        #expect(!toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: true,
            lastCloseDate: closedAt,
            now: closedAt.addingTimeInterval(0.05)
        ))
        #expect(!toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: true,
            lastCloseDate: closedAt,
            now: closedAt.addingTimeInterval(0.199)
        ))
    }

    @Test func statusClickAtOrAfterRaceWindowReopens() {
        let toggleGuard = PopoverToggleGuard()
        let closedAt = Date(timeIntervalSinceReferenceDate: 1_000)

        #expect(!toggleGuard.isRecentDismissal(lastCloseDate: closedAt, now: closedAt.addingTimeInterval(0.2)))
        #expect(toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: true,
            lastCloseDate: closedAt,
            now: closedAt.addingTimeInterval(0.2)
        ))
        #expect(toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: true,
            lastCloseDate: closedAt,
            now: closedAt.addingTimeInterval(2.0)
        ))
        // Never closed before: the first click opens immediately.
        #expect(toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: true,
            lastCloseDate: nil,
            now: closedAt
        ))
    }

    @Test func hotkeyToggleAndOpenPopoverAreNotBlockedByRecentClose() {
        let toggleGuard = PopoverToggleGuard()
        let closedAt = Date(timeIntervalSinceReferenceDate: 2_000)
        let justAfter = closedAt.addingTimeInterval(0.01)

        // The global hotkey must still reopen right away.
        #expect(toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: false,
            lastCloseDate: closedAt,
            now: justAfter
        ))
        // While shown, a status click always closes (never swallowed).
        #expect(toggleGuard.allowsToggle(
            isShown: true,
            fromStatusButton: true,
            lastCloseDate: closedAt,
            now: justAfter
        ))
    }

    @Test func clockSkewDoesNotSwallowStatusClick() {
        let toggleGuard = PopoverToggleGuard()
        let closedAt = Date(timeIntervalSinceReferenceDate: 1_000)
        let skewedNow = closedAt.addingTimeInterval(-0.05)

        #expect(!toggleGuard.isRecentDismissal(lastCloseDate: closedAt, now: skewedNow))
        #expect(toggleGuard.allowsToggle(
            isShown: false,
            fromStatusButton: true,
            lastCloseDate: closedAt,
            now: skewedNow
        ))
    }

    // MARK: - Like coalescing & rollback (UX-10)

    private func waitUntil(_ ready: () -> Bool) async throws {
        if ready() { return }
        let deadline = Date().addingTimeInterval(2)
        while !ready(), Date() < deadline {
            await Task.yield()
            if ready() { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(ready())
    }

    @Test func rapidLikeTogglesCoalesceToFinalDesiredMutation() async throws {
        let coalescer = LikeCoalescer(debounce: .milliseconds(30))
        var dispatched: [(String, Bool)] = []
        var completionResults: [Bool] = []
        var results: [LikeCoalescer.Result] = []

        // Four rapid heart taps starting from unsaved: like/unlike/like/unlike.
        for desired in [true, false, true, false] {
            coalescer.request(
                trackID: "track-1",
                desired: desired,
                baseline: false,
                completion: { completionResults.append($0) },
                mutation: { trackID, desired in
                    dispatched.append((trackID, desired))
                    return true
                },
                onResult: { results.append($0) }
            )
        }

        // The confirmed baseline stays fixed for the whole gesture.
        #expect(coalescer.baseline(for: "track-1") == false)

        try await waitUntil { coalescer.dispatchCount == 1 }

        #expect(dispatched.count == 1)
        #expect(dispatched.first?.0 == "track-1")
        #expect(dispatched.first?.1 == false)
        #expect(coalescer.lastDispatched == LikeCoalescer.Dispatch(trackID: "track-1", desired: false))
        #expect(completionResults == [true, true, true, true])
        #expect(results.count == 1)
        #expect(results.first?.trackID == "track-1")
        #expect(results.first?.desired == false)
        #expect(results.first?.baseline == false)
        #expect(results.first?.succeeded == true)

        // Trailing debounce: no duplicate mutation after the window.
        try await Task.sleep(for: .milliseconds(60))
        #expect(coalescer.dispatchCount == 1)
        #expect(dispatched.count == 1)
    }

    @Test func coalescingIsPerTrackAndPreservesFirstBaseline() async throws {
        let coalescer = LikeCoalescer(debounce: .milliseconds(30))
        var dispatched: [LikeCoalescer.Dispatch] = []
        var results: [LikeCoalescer.Result] = []
        var completions: [Bool] = []

        let mutation: LikeCoalescer.Mutation = { trackID, desired in
            dispatched.append(LikeCoalescer.Dispatch(trackID: trackID, desired: desired))
            return true
        }

        // Track A was saved (baseline true), toggled off then back on.
        coalescer.request(
            trackID: "a",
            desired: false,
            baseline: true,
            mutation: mutation,
            onResult: { results.append($0) }
        )
        coalescer.request(
            trackID: "a",
            desired: true,
            baseline: false, // ignored: pending gesture keeps the original baseline
            completion: { completions.append($0) },
            mutation: mutation,
            onResult: { results.append($0) }
        )
        // Track B is independent and was unsaved.
        coalescer.request(
            trackID: "b",
            desired: true,
            baseline: false,
            mutation: mutation,
            onResult: { results.append($0) }
        )

        #expect(coalescer.baseline(for: "a") == true)
        #expect(coalescer.baseline(for: "b") == false)

        try await waitUntil { coalescer.dispatchCount == 2 }

        #expect(dispatched.count == 2)
        #expect(Set(dispatched.map(\.trackID)) == ["a", "b"])
        let dispatchA = try #require(dispatched.first { $0.trackID == "a" })
        let dispatchB = try #require(dispatched.first { $0.trackID == "b" })
        #expect(dispatchA.desired == true)
        #expect(dispatchB.desired == true)

        let resultA = try #require(results.first { $0.trackID == "a" })
        let resultB = try #require(results.first { $0.trackID == "b" })
        #expect(resultA.baseline == true)
        #expect(resultA.succeeded == true)
        #expect(resultB.baseline == false)
        #expect(resultB.succeeded == true)
        #expect(completions == [true])
        #expect(coalescer.baseline(for: "a") == nil)
        #expect(coalescer.baseline(for: "b") == nil)
    }

    @Test func failedCoalescedMutationReportsFailureWithOriginalBaselineForRollback() async throws {
        let coalescer = LikeCoalescer(debounce: .milliseconds(20))
        var mutationCalls = 0
        var completions: [Bool] = []
        var results: [LikeCoalescer.Result] = []

        // Start saved (baseline true), tap unlike then like again quickly; the
        // single mutation fails, so rollback must restore the original baseline.
        for (desired, baseline) in [(false, true), (true, false)] {
            coalescer.request(
                trackID: "track-1",
                desired: desired,
                baseline: baseline,
                completion: { completions.append($0) },
                mutation: { _, _ in
                    mutationCalls += 1
                    return false
                },
                onResult: { results.append($0) }
            )
        }

        try await waitUntil { !results.isEmpty }

        #expect(mutationCalls == 1)
        #expect(completions == [false, false])
        let result = try #require(results.first)
        #expect(result.trackID == "track-1")
        #expect(result.desired == true)
        #expect(result.baseline == true)
        #expect(result.succeeded == false)
        #expect(coalescer.isLatest(trackID: "track-1", generation: result.generation))
    }

    @Test func newerRequestInvalidatesOlderGeneration() async throws {
        let coalescer = LikeCoalescer(debounce: .milliseconds(20))
        var firstResult: LikeCoalescer.Result?

        coalescer.request(
            trackID: "track-1",
            desired: true,
            baseline: false,
            mutation: { _, _ in true },
            onResult: { firstResult = $0 }
        )
        try await waitUntil { firstResult != nil }
        let first = try #require(firstResult)
        #expect(coalescer.isLatest(trackID: "track-1", generation: first.generation))

        // A newer request on the same track advances the generation token.
        coalescer.request(
            trackID: "track-1",
            desired: false,
            baseline: true,
            mutation: { _, _ in true }
        )
        #expect(!coalescer.isLatest(trackID: "track-1", generation: first.generation))
        #expect(coalescer.baseline(for: "track-1") == true)
        coalescer.cancelAll()
    }

    @Test func cancelAllDropsPendingMutations() async throws {
        let coalescer = LikeCoalescer(debounce: .milliseconds(20))
        var mutationCalls = 0

        coalescer.request(
            trackID: "track-1",
            desired: true,
            baseline: false,
            mutation: { _, _ in
                mutationCalls += 1
                return true
            }
        )
        coalescer.cancelAll()
        try await Task.sleep(for: .milliseconds(50))

        #expect(mutationCalls == 0)
        #expect(coalescer.dispatchCount == 0)
    }

    // MARK: - Hotkey conflict notice (UX-28)

    @Test func hotkeyConflictNoticeNamesShortcutAndMenuBarFallback() {
        let message = HotkeyConflictNotice.message(shortcut: "⌘⇧Space")
        #expect(message.contains("⌘⇧Space"))
        #expect(message.contains("another app or Siri"))
        #expect(message.contains("menu bar icon"))
    }

    // MARK: - Shuffle persistence across playback starts

    @Test func shufflePersistenceSuppressesTransientFalseUntilRestoreConfirms() {
        let coordinator = ShufflePersistenceCoordinator(settleWindow: .milliseconds(500))

        coordinator.userDidSetShuffle(true)
        #expect(coordinator.isShuffleEnabled)

        let token = coordinator.beginPlayback()
        #expect(token.shouldRestoreShuffle)
        #expect(coordinator.shouldRestoreShuffle(for: token))
        #expect(coordinator.hasPendingRestore)

        // Spotify Connect often emits shuffle=false when starting a new play request.
        #expect(coordinator.reconcileEngineShuffle(false) == nil)
        #expect(coordinator.isShuffleEnabled)

        coordinator.finishPlaybackRestore(for: token, succeeded: true)
        // Still suppresses transient false until Soloist confirms shuffle=true (or settle expires).
        #expect(coordinator.reconcileEngineShuffle(false) == nil)

        // Confirming shuffle=true clears the guard.
        #expect(coordinator.reconcileEngineShuffle(true) == true)
        #expect(!coordinator.hasPendingRestore)

        // Subsequent external turn-off (e.g. from another Spotify device) is honored.
        #expect(coordinator.reconcileEngineShuffle(false) == false)
        #expect(!coordinator.isShuffleEnabled)
    }

    @Test func explicitUserShuffleOffCancelsInFlightPlaybackRestore() {
        let coordinator = ShufflePersistenceCoordinator(settleWindow: .milliseconds(500))
        coordinator.userDidSetShuffle(true)

        let token = coordinator.beginPlayback()
        #expect(coordinator.shouldRestoreShuffle(for: token))

        // User explicitly turns shuffle off while play is still in-flight.
        coordinator.userDidSetShuffle(false)
        #expect(!coordinator.isShuffleEnabled)
        #expect(!coordinator.hasPendingRestore)
        #expect(!coordinator.shouldRestoreShuffle(for: token))
    }

    @Test func overlappingPlaybacksKeepLatestShuffleGuardActive() {
        let coordinator = ShufflePersistenceCoordinator(settleWindow: .milliseconds(500))
        coordinator.userDidSetShuffle(true)

        let first = coordinator.beginPlayback()
        let second = coordinator.beginPlayback()

        // First playback finishing must not clear the second playback's guard.
        coordinator.finishPlaybackRestore(for: first, succeeded: false)
        #expect(coordinator.hasPendingRestore)
        #expect(coordinator.reconcileEngineShuffle(false) == nil)

        coordinator.finishPlaybackRestore(for: second, succeeded: false)
        #expect(!coordinator.hasPendingRestore)
        #expect(coordinator.reconcileEngineShuffle(false) == false)
    }

    @Test func shufflePersistenceSettleWindowExpiresAutomatically() async throws {
        let coordinator = ShufflePersistenceCoordinator(settleWindow: .milliseconds(30))
        coordinator.userDidSetShuffle(true)

        let token = coordinator.beginPlayback()
        coordinator.finishPlaybackRestore(for: token, succeeded: true)
        #expect(coordinator.hasPendingRestore)

        try await waitUntil { !coordinator.hasPendingRestore }
        #expect(coordinator.reconcileEngineShuffle(false) == false)
    }

    // MARK: - Liked Songs full collection playback & fallback

    @Test func playbackStarterResolvesLikedSongsCollectionURI() async throws {
        var calls: [String] = []
        let played = try await PlaybackStarter.playTrackViaWebAPI(
            trackURI: "spotify:track:abc",
            contextURI: SpotifyWebAPIClient.likedSongsContextSentinel,
            fallbackURIs: ["spotify:track:abc", "spotify:track:def"],
            offsetPosition: 7,
            resolveCollectionURI: { "spotify:user:alice:collection" },
            playContextWithURI: { context, offsetURI in
                calls.append("uri:\(context)#\(offsetURI)")
            },
            playContextWithPosition: { context, position in
                calls.append("pos:\(context)#\(position)")
            },
            playURIs: { uris in
                calls.append("uris:\(uris.count)")
            }
        )
        #expect(played)
        #expect(calls == ["uri:spotify:user:alice:collection#spotify:track:abc"])
    }

    @Test func playbackStarterFallsBackFromURIOffsetToPositionToURIs() async throws {
        enum FakeError: Error { case rejected }

        // 1. URI offset fails -> position offset succeeds.
        var calls: [String] = []
        let playedByPos = try await PlaybackStarter.playTrackViaWebAPI(
            trackURI: "spotify:track:abc",
            contextURI: SpotifyWebAPIClient.likedSongsContextSentinel,
            fallbackURIs: ["spotify:track:abc", "spotify:track:def"],
            offsetPosition: 12,
            resolveCollectionURI: { "spotify:user:alice:collection" },
            playContextWithURI: { _, _ in
                calls.append("uri")
                throw FakeError.rejected
            },
            playContextWithPosition: { context, position in
                calls.append("pos:\(context)#\(position)")
            },
            playURIs: { _ in
                calls.append("uris")
            }
        )
        #expect(playedByPos)
        #expect(calls == ["uri", "pos:spotify:user:alice:collection#12"])

        // 2. Both collection attempts fail -> falls back to uris array.
        calls.removeAll()
        let playedByURIs = try await PlaybackStarter.playTrackViaWebAPI(
            trackURI: "spotify:track:abc",
            contextURI: SpotifyWebAPIClient.likedSongsContextSentinel,
            fallbackURIs: ["spotify:track:abc", "spotify:track:def"],
            offsetPosition: 12,
            resolveCollectionURI: { "spotify:user:alice:collection" },
            playContextWithURI: { _, _ in
                calls.append("uri")
                throw FakeError.rejected
            },
            playContextWithPosition: { _, _ in
                calls.append("pos")
                throw FakeError.rejected
            },
            playURIs: { uris in
                calls.append("uris:\(uris.joined(separator: ","))")
            }
        )
        #expect(playedByURIs)
        #expect(calls == ["uri", "pos", "uris:spotify:track:abc,spotify:track:def"])
    }
}
