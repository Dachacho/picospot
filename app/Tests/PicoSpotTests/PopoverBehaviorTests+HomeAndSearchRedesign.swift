import AppKit
import Foundation
import Testing
@testable import PicoSpot

extension PopoverBehaviorTests {
    // MARK: Wave 2 — resilient notices, search UX, Connect, accessibility

    @Test func persistentNoticeSurvivesTransientErrorAndEmptyErrorClears() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.showPersistentNotice("Engine disconnected", style: .error, actionTitle: "Retry", action: {})
        #expect(vc.debugBannerText == "Engine disconnected")
        #expect(vc.debugBannerIsError)

        // A search (and its success-path showError("")) must not wipe the persistent notice.
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }
        #expect(vc.debugBannerText == "Engine disconnected")
        #expect(vc.debugBannerIsError)

        // A transient error temporarily overrides; clearing it reveals the persistent notice again.
        vc.showError("Transient failure")
        #expect(vc.debugBannerText == "Transient failure")
        vc.showError("")
        #expect(vc.debugBannerText == "Engine disconnected")

        // Successful library loads also only clear transient errors.
        vc.debugSetSearchText("")
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugBannerText == "Engine disconnected")

        vc.clearPersistentNotice()
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func toastPillOverlaysWithoutReflowingListAndClearsOnClose() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        let window = makeWindow(for: vc)
        defer {
            window.close()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.view.layoutSubtreeIfNeeded()
        #expect(!vc.debugIsToastVisible)
        #expect(vc.debugToastText.isEmpty)

        let errorFrameBefore = vc.debugErrorContainerFrame
        let scrollFrameBefore = vc.debugScrollViewFrame
        let rowCountBefore = vc.debugRowCount
        var undoCount = 0
        vc.showToast("Removed", actionTitle: "Undo", action: { undoCount += 1 }, autoDismissSeconds: 10)
        vc.view.layoutSubtreeIfNeeded()
        #expect(vc.debugIsToastVisible)
        #expect(vc.debugToastText == "Removed")
        #expect(vc.debugBannerText.isEmpty)
        #expect(vc.debugErrorContainerFrame == errorFrameBefore)
        #expect(vc.debugScrollViewFrame == scrollFrameBefore)
        #expect(vc.debugRowCount == rowCountBefore)

        let undoButton = try #require(vc.view.descendant(NSButton.self) { $0.title == "Undo" })
        undoButton.performClick(nil)
        #expect(undoCount == 1)
        #expect(!vc.debugIsToastVisible)
        #expect(vc.debugErrorContainerFrame == errorFrameBefore)
        #expect(vc.debugScrollViewFrame == scrollFrameBefore)

        vc.showToast("Brief", autoDismissSeconds: 0.02)
        #expect(vc.debugIsToastVisible)
        try await waitUntil { !vc.debugIsToastVisible }

        vc.showToast("Copied", autoDismissSeconds: 10)
        #expect(vc.debugIsToastVisible)
        vc.handlePopoverClosed()
        #expect(!vc.debugIsToastVisible)
        #expect(vc.debugToastText.isEmpty)
    }

    @Test func searchPreservesRowsWhileLoadingAndCachesUntilClose() async throws {
        let gate = DispatchSemaphore(value: 0)
        let searchCalls = PopoverTestCounter()
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                searchCalls.increment()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
                if query == "beta" {
                    _ = gate.wait(timeout: .now() + 5)
                    return (response, Data(#"{"tracks":{"items":[{"id":"b1","uri":"spotify:track:b1","name":"Beta One","duration_ms":1000},{"id":"b2","uri":"spotify:track:b2","name":"Beta Two","duration_ms":1000}]}}"#.utf8))
                }
                return (response, Data(#"{"tracks":{"items":[{"id":"a1","uri":"spotify:track:a1","name":"Alpha One","duration_ms":1000},{"id":"a2","uri":"spotify:track:a2","name":"Alpha Two","duration_ms":1000}]}}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            gate.signal()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("alpha")
        try await waitUntil {
            vc.debugIsSearching && vc.debugRowTrackURIs() == ["spotify:track:a1", "spotify:track:a2"]
        }
        #expect(vc.debugRowCount == 4)
        #expect(vc.debugScrollViewAlpha == 1.0)
        #expect(searchCalls.count == 1)

        // Starting the next query keeps prior rows visible, dimmed, until the response arrives.
        vc.debugSetSearchText("beta")
        #expect(vc.debugRowCount == 4)
        #expect(vc.debugRowTrackURIs() == ["spotify:track:a1", "spotify:track:a2"])
        #expect(vc.debugScrollViewAlpha == 0.55)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { request in
                guard request.url?.path == "/v1/search" else { return false }
                return URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value == "beta"
            }
        }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:a1", "spotify:track:a2"])
        #expect(vc.debugScrollViewAlpha == 0.55)

        gate.signal()
        try await waitUntil {
            vc.debugRowTrackURIs() == ["spotify:track:b1", "spotify:track:b2"]
        }
        #expect(vc.debugRowCount == 4)
        #expect(vc.debugScrollViewAlpha == 1.0)
        let requestsAfterBeta = searchCalls.count

        // Repeat query within the session is served from cache without a network call.
        vc.debugSetSearchText("  Alpha  ")
        #expect(vc.debugRowTrackURIs() == ["spotify:track:a1", "spotify:track:a2"])
        #expect(vc.debugScrollViewAlpha == 1.0)
        try await Task.sleep(for: .milliseconds(20))
        #expect(searchCalls.count == requestsAfterBeta)
        #expect(vc.debugSearchCacheCount == 2)

        // Closing clears the cache so no query data lingers; reopening refetches.
        vc.handlePopoverClosed()
        #expect(vc.debugSearchCacheCount == 0)
        vc.handlePopoverWillShow()
        vc.debugSetSearchText("alpha")
        try await waitUntil {
            vc.debugRowTrackURIs() == ["spotify:track:a1", "spotify:track:a2"]
        }
        try await waitUntil { searchCalls.count == requestsAfterBeta + 1 }
    }

    @Test func searchPrefersAuthoritativeBestMatchAndDeduplicates() async throws {
        let trackSearch = #"""
        {
          "best_match":{"type":"track","item":{"id":"t2","uri":"spotify:track:t2","name":"Best Track","duration_ms":1000,"artists":[{"name":"Artist"}]}},
          "tracks":{"items":[
            {"id":"t1","uri":"spotify:track:t1","name":"Other Track","duration_ms":1000},
            {"id":"t2","uri":"spotify:track:t2","name":"Best Track","duration_ms":1000}
          ]},
          "artists":{"items":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Some Artist"}]}
        }
        """#
        let playlistSearch = #"""
        {
          "best_match":{"type":"playlist","item":{"id":"p1","name":"Best Mix","items":{"total":2}}},
          "playlists":{"items":[
            {"id":"p1","name":"Best Mix","items":{"total":2}},
            {"id":"p2","name":"Other Mix","items":{"total":1}}
          ]}
        }
        """#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
                return (response, Data((query == "mix" ? playlistSearch : trackSearch).utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("best")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 6 }
        // Top Result is Spotify's best_match track and its exact duplicate is removed from Songs.
        #expect(vc.debugRowTrackURIs() == ["spotify:track:t2", "spotify:track:t1"])
        #expect(vc.debugRowTitleText(at: 1) == "Best Track")
        #expect(vc.debugRowTitleText(at: 3) == "Other Track")
        #expect(vc.debugRowTitleText(at: 5) == "Some Artist")
        #expect(vc.debugBannerText.isEmpty)

        vc.debugSetSearchText("mix")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 4 }
        #expect(vc.debugRowTitleText(at: 1) == "Best Mix")
        #expect(vc.debugRowTitleText(at: 3) == "Other Mix")
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func staleSearchRowsBlockActivationUntilActiveQueryResolves() async throws {
        let gate = DispatchSemaphore(value: 0)
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
                if query == "beta" {
                    _ = gate.wait(timeout: .now() + 5)
                    return (response, Data(#"{"best_match":{"items":[{"type":"track","id":"b1","uri":"spotify:track:b1","name":"Beta One","duration_ms":1000}]},"tracks":{"items":[{"id":"b1","uri":"spotify:track:b1","name":"Beta One","duration_ms":1000}]}}"#.utf8))
                }
                return (response, Data(#"{"tracks":{"items":[{"id":"a1","uri":"spotify:track:a1","name":"Alpha One","duration_ms":1000}]}}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        var playedURIs: [String] = []
        let (vc, session) = makeController { actions in
            actions.onPlayTrack = { track, _, _, _, _ in
                playedURIs.append(track.uri)
            }
        }
        defer {
            gate.signal()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("alpha")
        try await waitUntil {
            vc.debugIsSearching && vc.debugRowTrackURIs() == ["spotify:track:a1"]
        }

        // Typing "beta" keeps Alpha dimmed visually, but blocks Return, footer Play, TopResult play, and row menu.
        vc.debugSetSearchText("beta")
        #expect(vc.debugRowTrackURIs() == ["spotify:track:a1"])
        #expect(vc.debugScrollViewAlpha == 0.55)
        #expect(vc.hasStaleSearchRows)
        #expect(vc.debugMenu(for: 1).items.isEmpty)

        let returnEvent = try makeKeyEvent(keyCode: 36, characters: "\r")
        _ = vc.debugHandleKeyDown(returnEvent)
        vc.debugTopResultView(at: 1)?.debugClickPlay()
        #expect(playedURIs.isEmpty)

        // Once "beta" resolves, Return activates Beta One (and documented best_match.items[0] wins).
        gate.signal()
        try await waitUntil {
            vc.debugRowTrackURIs() == ["spotify:track:b1"]
        }
        #expect(!vc.hasStaleSearchRows)
        _ = vc.debugHandleKeyDown(returnEvent)
        #expect(playedURIs == ["spotify:track:b1"])
    }

    @Test func rightClickSelectsRowWithoutActivatingPlayback() async throws {
        let trackOne = #"{"id":"t1","uri":"spotify:track:t1","name":"One","duration_ms":1000}"#
        let trackTwo = #"{"id":"t2","uri":"spotify:track:t2","name":"Two","duration_ms":1000}"#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/queue" {
                return (response, Data(#"{"queue":[\#(trackOne),\#(trackTwo)]}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        var played: [String] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { track, _, _, _, _ in played.append(track.uri) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugSelectedRow == 0)

        let menu = vc.debugMenu(for: 1)
        #expect(vc.debugSelectedRow == 1)
        #expect(played.isEmpty)
        #expect(menu.items.map(\.title).contains("Play"))
    }

    @Test func outgoingArtworkAccentHoldsUntilNewCoverArrives() throws {
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let blue = try PicoSpotThemeTests.cover(0x1283D7)
        let green = try PicoSpotThemeTests.cover(0x18A558)
        let fallback = PicoSpotTheme.fallbackAccent

        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:a", title: "A", artist: "", album: "",
            artworkURL: "https://images.example/a", durationMs: 5_000
        ))
        vc.setNowPlayingArtwork(blue)
        vc.setPlaybackState(.playing, positionMs: 0, durationMs: 5_000)
        let blueAccent = dock.accent
        #expect(blueAccent !== fallback)

        // Track change with a pending cover holds the outgoing accent until new art arrives.
        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:b", title: "B", artist: "", album: "",
            artworkURL: "https://images.example/b", durationMs: 5_000
        ))
        #expect(dock.accent === blueAccent)
        vc.setNowPlayingArtwork(nil)
        #expect(dock.accent === blueAccent)
        vc.setNowPlayingArtwork(green)
        let greenAccent = dock.accent
        #expect(greenAccent !== blueAccent)
        #expect(greenAccent !== fallback)

        // A track with no artwork URL (explicitly missing art) resets to fallback.
        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:c", title: "C", artist: "", album: "",
            artworkURL: "", durationMs: 5_000
        ))
        #expect(dock.accent === fallback)

        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:d", title: "D", artist: "", album: "",
            artworkURL: "https://images.example/d", durationMs: 5_000
        ))
        vc.setNowPlayingArtwork(green)
        #expect(dock.accent !== fallback)
        vc.setNowPlayingTrack(nil)
        #expect(dock.accent === fallback)
    }

    @Test func displayOptionChangesRefreshLiveAndSearchFocusShowsCue() throws {
        var plays = 0
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayPause = { plays += 1 }
        })
        let window = makeWindow(for: vc)
        defer {
            window.close()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        window.makeKeyAndOrderFront(nil)
        vc.focusSearch()
        #expect(vc.debugSearchHasFocus)
        #expect(vc.debugSearchFocusCueVisible)

        let refreshesBefore = vc.debugDisplayOptionsRefreshCount
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        #expect(vc.debugDisplayOptionsRefreshCount == refreshesBefore + 1)

        // A focused scrubber keeps its own Space / arrow keys.
        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:a", title: "A", artist: "", album: "", artworkURL: "", durationMs: 5_000
        ))
        vc.setPlaybackState(.playing, positionMs: 0, durationMs: 5_000)
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let scrubber = try #require(dock.descendant(TickScrubberView.self))
        #expect(window.makeFirstResponder(scrubber))
        let space = try makeKeyEvent(keyCode: 49, characters: " ")
        let right = try makeKeyEvent(keyCode: 124)
        #expect(vc.debugHandleKeyDown(space) === space)
        #expect(vc.debugHandleKeyDown(right) === right)
        #expect(plays == 0)
    }

    @Test func searchNoResultsShowsActionableStatusAndKeepsQuery() async throws {
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("zzzz")
        let expected = "No results for ‘zzzz’\nTry a shorter title or artist name."
        try await waitUntil { vc.debugStatusText == expected }
        #expect(vc.debugRowCount == 0)
        #expect(vc.debugSearchFieldText == "zzzz")
        #expect(vc.debugScrollViewAlpha == 1.0)
    }

    @Test func activeDeviceNameAndVolumeForwardToNowPlayingAndActionsPanel() throws {
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        vc.setActiveDeviceName("  Desk  ")
        #expect(vc.debugActiveDeviceName == "Desk")
        let panel = try #require(vc.view.descendant(ActionsPanelView.self))
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        #expect(panel.debugActiveDeviceName == "Desk")
        #expect(dock.debugActiveDeviceName == "Desk")

        vc.setVolume(0)
        #expect(dock.debugIsMuted)
        #expect(panel.debugVolumeReadoutText == "Muted")
    }

    @Test func homeDefaultViewShowsJumpBackInAndRecentAlbumsWithoutSongsWithSingleAPICall() async throws {
        let historyJSON = """
        {
          "items": [
            {"track":{"id":"t1","uri":"spotify:track:t1","name":"Track One","duration_ms":1000,"artists":[{"name":"A1"}],"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}},
            {"track":{"id":"t2","uri":"spotify:track:t2","name":"Track Two","duration_ms":2000,"artists":[{"name":"A1"}],"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}},
            {"track":{"id":"t1","uri":"spotify:track:t1","name":"Track One","duration_ms":1000,"artists":[{"name":"A1"}],"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}},
            {"track":{"id":"t3","uri":"spotify:track:t3","name":"Track Three","duration_ms":3000,"artists":[{"name":"A2"}],"album":{"id":"alb2","uri":"spotify:album:alb2","name":"Album Two"}}},
            {"track":{"id":"t4","uri":"spotify:track:t4","name":"Track Four","duration_ms":4000,"artists":[{"name":"A3"}],"album":{"id":"alb3","uri":"spotify:album:alb3","name":"Album Three"}}},
            {"track":{"id":"t5","uri":"spotify:track:t5","name":"Track Five","duration_ms":5000,"artists":[{"name":"A4"}],"album":{"id":"alb4","uri":"spotify:album:alb4","name":"Album Four"}}},
            {"track":{"id":"t6","uri":"spotify:track:t6","name":"Track Six","duration_ms":6000,"artists":[{"name":"A5"}],"album":{"id":"alb5","uri":"spotify:album:alb5","name":"Album Five"}}},
            {"track":{"id":"t7","uri":"spotify:track:t7","name":"Track Seven","duration_ms":7000,"artists":[{"name":"A6"}],"album":{"id":"alb6","uri":"spotify:album:alb6","name":"Album Six"}}},
            {"track":{"id":"t8","uri":"spotify:track:t8","name":"Track Eight","duration_ms":8000,"artists":[{"name":"A7"}],"album":{"id":"alb7","uri":"spotify:album:alb7","name":"Album Seven"}}}
          ]
        }
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/recently-played" {
                return (response, Data(historyJSON.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }

        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        #expect(vc.debugLibraryDestination == .home)
        vc.handlePopoverWillShow()
        // Header("Jump Back In") + Liked Songs + Header("Recent Albums") + 6 capped unique albums = 9 rows.
        try await waitUntil { vc.debugRowCount == 9 }

        // No playlist contexts in history -> zero /v1/me/playlists calls.
        let playlistCalls = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/me/playlists" }
        #expect(playlistCalls.isEmpty)

        // Home contains zero individual song rows (those live under Recently Played).
        #expect(vc.debugRowTrackURIs().isEmpty)

        // Row 1 is Liked Songs quick-pick; rows 3..8 are top 6 unique albums.
        #expect(vc.debugRowTitleText(at: 1) == "Liked Songs")
        #expect(vc.debugMenu(for: 1).items.map(\.title) == ["Open Liked Songs"])
        #expect(vc.debugRowAlbumIDs() == ["alb1", "alb2", "alb3", "alb4", "alb5", "alb6"])
        #expect(vc.debugRowTitleText(at: 3) == "Album One")
        #expect(vc.debugRowTitleText(at: 8) == "Album Six")

        // Activating Liked Songs row switches to .liked.
        let enter = try makeKeyEvent(keyCode: 36)
        #expect(vc.debugSelectedRow == 1)
        _ = vc.debugHandleKeyDown(enter)
        #expect(vc.debugLibraryDestination == .liked)
    }

    @Test func homeIncludesRecentPlaylistContextAndClearsOnClose() async throws {
        let historyJSON = """
        {
          "items": [
            {
              "track":{"id":"t1","uri":"spotify:track:t1","name":"Track One","duration_ms":1000,"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}},
              "context":{"type":"playlist","uri":"spotify:playlist:p1"}
            }
          ]
        }
        """
        let playlistsJSON = """
        {"items":[{"id":"p1","uri":"spotify:playlist:p1","name":"Roadtrip","tracks":{"total":12}}],"next":null}
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/player/recently-played":
                return (response, Data(historyJSON.utf8))
            case "/v1/me/playlists":
                return (response, Data(playlistsJSON.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        // Header("Jump Back In") + Liked Songs + Roadtrip playlist = 3 rows (playlist track does not leak into Recent Albums or songs).
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugRowTitleText(at: 1) == "Liked Songs")
        #expect(vc.debugRowTitleText(at: 2) == "Roadtrip")
        #expect(vc.debugRowPlaylistIDs() == ["p1"])
        #expect(vc.debugRowAlbumIDs().isEmpty)
        #expect(vc.debugRowTrackURIs().isEmpty)

        vc.handlePopoverClosed()
        #expect(vc.debugRowCount == 0)
        #expect(vc.debugLibraryDestination == .home)
    }

    @Test func recentPlaylistsStoreDeduplicatesCapsAndPersists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("picospot-recent-playlists-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("recent_playlists.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecentPlaylistsStore(fileURL: file, maxItems: 3)
        let p1 = SpotifyPlaylist(id: "p1", name: "Focus", uri: "spotify:playlist:p1", images: nil, tracks: .init(total: 10))
        let p2 = SpotifyPlaylist(id: "p2", name: "Workout", uri: "spotify:playlist:p2", images: nil, tracks: .init(total: 20))
        let p3 = SpotifyPlaylist(id: "p3", name: "Chill", uri: "spotify:playlist:p3", images: nil, tracks: .init(total: 30))
        let p4 = SpotifyPlaylist(id: "p4", name: "Jazz", uri: "spotify:playlist:p4", images: nil, tracks: .init(total: 40))

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        store.record(p1, at: t0)
        store.record(p2, at: t0.addingTimeInterval(10))
        store.record(p3, at: t0.addingTimeInterval(20))
        store.record(p1, at: t0.addingTimeInterval(30)) // promoted to top, not duplicated
        #expect(store.playlists.map(\.id) == ["p1", "p3", "p2"])

        store.record(p4, at: t0.addingTimeInterval(40)) // evicts oldest (p2)
        #expect(store.playlists.map(\.id) == ["p4", "p1", "p3"])

        let reloaded = RecentPlaylistsStore(fileURL: file, maxItems: 3)
        #expect(reloaded.playlists.map(\.id) == ["p4", "p1", "p3"])

        reloaded.removeAll()
        #expect(reloaded.entries.isEmpty)
        let reloadedEmpty = RecentPlaylistsStore(fileURL: file, maxItems: 3)
        #expect(reloadedEmpty.entries.isEmpty)
    }

    @Test func homePersistsSearchedUnfollowedPlaylistAcrossRestartEvenBeforeHistoryUpdates() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("picospot-restart-playlists-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("recent_playlists.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let searchJSON = """
        {
          "playlists": {
            "items": [
              {"id":"p_unfollowed","uri":"spotify:playlist:p_unfollowed","name":"Deep Focus","items":{"total":25}}
            ]
          }
        }
        """
        let playlistTracksJSON = """
        {
          "items": [
            {"item":{"id":"ft1","uri":"spotify:track:ft1","name":"Ambient One","duration_ms":180000}}
          ],
          "next": null
        }
        """
        let historyJSON = """
        {
          "items": [
            {"track":{"id":"a1","uri":"spotify:track:a1","name":"Album Track","duration_ms":120000,"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}}
          ]
        }
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/search":
                return (response, Data(searchJSON.utf8))
            case "/v1/playlists/p_unfollowed/items":
                return (response, Data(playlistTracksJSON.utf8))
            case "/v1/me/player/recently-played":
                return (response, Data(historyJSON.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }

        var playedContext: String?
        let (vc1, session1) = makeController(
            configure: { actions in
                actions.onPlayTrack = { _, contextURI, _, _, _ in playedContext = contextURI }
            },
            recentPlaylistsStore: RecentPlaylistsStore(fileURL: file)
        )

        // Session 1: Search for an unfollowed playlist, open it, and play a track.
        vc1.handlePopoverWillShow()
        vc1.debugSetSearchText("focus")
        try await waitUntil { vc1.debugIsSearching && vc1.debugRowCount == 2 }
        let enter = try makeKeyEvent(keyCode: 36)
        _ = vc1.debugHandleKeyDown(enter) // opens Deep Focus
        try await waitUntil { vc1.debugIsInPlaylistDetail && vc1.debugRowCount == 2 }
        #expect(vc1.debugRecentPlaylistCount == 0) // merely opening does not pollute recent playlists

        _ = vc1.debugHandleKeyDown(enter) // plays Ambient One inside Deep Focus
        #expect(playedContext == "spotify:playlist:p_unfollowed")
        #expect(vc1.debugRecentPlaylistCount == 1)

        // Simulate full app quit & restart with a fresh controller reading from the same disk file.
        vc1.handlePopoverClosed()
        session1.invalidateAndCancel()
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/player/recently-played":
                return (response, Data(historyJSON.utf8))
            case "/v1/playlists/p_unfollowed/items":
                return (response, Data(playlistTracksJSON.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }

        let (vc2, session2) = makeController(recentPlaylistsStore: RecentPlaylistsStore(fileURL: file))
        defer {
            vc2.handlePopoverClosed()
            session2.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc2.handlePopoverWillShow()
        // Header("Jump Back In") + Liked Songs + Deep Focus + Header("Recent Albums") + Album One = 5 rows.
        try await waitUntil { vc2.debugRowCount == 5 }
        #expect(vc2.debugRowTitleText(at: 1) == "Liked Songs")
        #expect(vc2.debugRowTitleText(at: 2) == "Deep Focus")
        #expect(vc2.debugRowPlaylistIDs() == ["p_unfollowed"])
        #expect(vc2.debugRowAlbumIDs() == ["alb1"])
        #expect(vc2.debugRowTrackURIs().isEmpty)

        // Pressing Down + Return on Home re-enters Deep Focus directly.
        let down = try makeKeyEvent(keyCode: 125)
        _ = vc2.debugHandleKeyDown(down)
        #expect(vc2.debugSelectedRow == 2)
        _ = vc2.debugHandleKeyDown(enter)
        try await waitUntil { vc2.debugIsInPlaylistDetail && vc2.debugRowCount == 2 }
    }

    @Test func homeMergesLocalAndHistoryPlaylistsByRecencyAndDirectPlayRecordsAndSignOutClears() async throws {
        let store = RecentPlaylistsStore(fileURL: nil)
        let localOld = SpotifyPlaylist(id: "p_local_old", name: "Old Local", uri: "spotify:playlist:p_local_old", images: nil, tracks: .init(total: 5))
        let localNew = SpotifyPlaylist(id: "p_local_new", name: "New Local", uri: "spotify:playlist:p_local_new", images: nil, tracks: .init(total: 8))
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        store.record(localOld, at: baseDate)
        store.record(localNew, at: baseDate.addingTimeInterval(3600)) // +1h

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let middleTime = iso.string(from: baseDate.addingTimeInterval(1800)) // +30m (between localOld and localNew)
        let newestTime = iso.string(from: baseDate.addingTimeInterval(7200)) // +2h (newer than localNew)

        let historyJSON = """
        {
          "items": [
            {
              "played_at":"\(newestTime)",
              "track":{"id":"t1","uri":"spotify:track:t1","name":"Phone Track","duration_ms":1000,"album":{"id":"alb_skip","uri":"spotify:album:alb_skip","name":"Skip Me"}},
              "context":{"type":"playlist","uri":"spotify:playlist:p_phone"}
            },
            {
              "played_at":"\(middleTime)",
              "track":{"id":"t2","uri":"spotify:track:t2","name":"Mid Track","duration_ms":1000,"album":{"id":"alb_skip2","uri":"spotify:album:alb_skip2","name":"Skip Me Too"}},
              "context":{"type":"playlist","uri":"spotify:playlist:p_mid"}
            },
            {
              "played_at":"\(middleTime)",
              "track":{"id":"t3","uri":"spotify:track:t3","name":"Dup Local","duration_ms":1000},
              "context":{"type":"playlist","uri":"spotify:playlist:p_local_new"}
            }
          ]
        }
        """
        let playlistsJSON = """
        {
          "items": [
            {"id":"p_phone","uri":"spotify:playlist:p_phone","name":"Phone Mix","items":{"total":15}},
            {"id":"p_mid","uri":"spotify:playlist:p_mid","name":"Mid Mix","items":{"total":9}},
            {"id":"p_local_new","uri":"spotify:playlist:p_local_new","name":"New Local Renamed","items":{"total":11}},
            {"id":"p_extra","uri":"spotify:playlist:p_extra","name":"Extra Mix","items":{"total":4}}
          ],
          "next": null
        }
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/player/recently-played":
                return (response, Data(historyJSON.utf8))
            case "/v1/me/playlists":
                return (response, Data(playlistsJSON.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }

        var playedContexts: [String] = []
        let (vc, session) = makeController(
            configure: { actions in
                actions.onPlayContext = { uri in playedContexts.append(uri) }
            },
            recentPlaylistsStore: store
        )
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        // Header("Jump Back In") + Liked Songs + 4 merged playlists (sorted newest -> oldest).
        try await waitUntil { vc.debugRowCount == 6 }
        #expect(vc.debugRowPlaylistIDs() == ["p_phone", "p_local_new", "p_mid", "p_local_old"])
        // Metadata for p_local_new is refreshed from /v1/me/playlists while keeping deduplication.
        #expect(vc.debugRowTitleText(at: 3) == "New Local Renamed")
        #expect(vc.debugRowAlbumIDs().isEmpty)

        // Direct quick-play from Playlists library records p_extra into RecentPlaylistsStore.
        vc.switchLibrary(to: .playlists)
        try await waitUntil { vc.debugRowCount == 4 }
        let extraRow = try #require(vc.debugTrackRowView(at: 3))
        extraRow.debugClickQuickPlay()
        #expect(playedContexts == ["spotify:playlist:p_extra"])
        #expect(store.playlists.first?.id == "p_extra")

        // Context menu "Play Playlist" also records into RecentPlaylistsStore.
        let menu = vc.debugMenu(for: 1) // p_mid
        let playItem = try #require(menu.items.first(where: { $0.title == "Play Playlist" }))
        _ = playItem.target?.perform(playItem.action, with: playItem)
        #expect(playedContexts == ["spotify:playlist:p_extra", "spotify:playlist:p_mid"])
        #expect(store.playlists.first?.id == "p_mid")

        // Sign-out clears locally persisted recent playlists.
        vc.clearLibraryCache()
        #expect(vc.debugRecentPlaylistCount == 0)
    }

    @Test func homeStillShowsLocalRecentPlaylistsWhenHistoryFails() async throws {
        let store = RecentPlaylistsStore(fileURL: nil)
        store.record(SpotifyPlaylist(id: "p_offline", name: "Offline Saved", uri: "spotify:playlist:p_offline", images: nil, tracks: .init(total: 7)))

        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let status = url.path == "/v1/me/player/recently-played" ? 500 : 200
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":{"status":500,"message":"Server error"}}"#.utf8))
        }

        let (vc, session) = makeController(recentPlaylistsStore: store)
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        try await waitUntil { vc.debugRowCount == 3 && !vc.debugBannerText.isEmpty }
        #expect(vc.debugRowTitleText(at: 1) == "Liked Songs")
        #expect(vc.debugRowTitleText(at: 2) == "Offline Saved")
        #expect(vc.debugBannerIsError)
    }

    @Test func homeShowsScopeHintOn403() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let status = url.path == "/v1/me/player/recently-played" ? 403 : 200
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        try await waitUntil { vc.debugBannerText == "Sign in again to allow access to Home." }
        #expect(!vc.debugBannerIsError)
    }

    // MARK: Spotify-style search redesign

    @Test func categorySearchURLBuilderEnforcesLimitTenAndEncodesPlus() throws {
        let url = try #require(SpotifyWebAPIClient.searchURL(query: "C++ Mix", type: .track, offset: 10))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["type"] == "track")
        #expect(items["limit"] == "10")
        #expect(items["offset"] == "10")
        #expect(components.percentEncodedQuery?.contains("C%2B%2B") == true)
    }

    @Test func recentSearchesStoreDeduplicatesCapsAndPersists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("picospot-recent-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("recent_searches.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecentSearchesStore(fileURL: file, maxItems: 3)
        let a1 = RecentSearchItem.artist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        let a2 = RecentSearchItem.artist(SpotifyArtist(id: "ar2", uri: "spotify:artist:ar2", name: "Justice", images: nil))
        let a3 = RecentSearchItem.artist(SpotifyArtist(id: "ar3", uri: "spotify:artist:ar3", name: "Kavinsky", images: nil))
        let a4 = RecentSearchItem.artist(SpotifyArtist(id: "ar4", uri: "spotify:artist:ar4", name: "Air", images: nil))

        store.record(a1)
        store.record(a2)
        store.record(a3)
        store.record(a1) // promoted to top, not duplicated
        #expect(store.items == [a1, a3, a2])

        store.record(a4) // evicts oldest (a2)
        #expect(store.items == [a4, a1, a3])

        // Reload from disk.
        let reloaded = RecentSearchesStore(fileURL: file, maxItems: 3)
        #expect(reloaded.items == [a4, a1, a3])

        reloaded.remove(a1)
        #expect(reloaded.items == [a4, a3])

        reloaded.removeAll()
        #expect(reloaded.items.isEmpty)
    }

    @Test func searchFilterPillsUnlockAllTenResultsPaginateAndRestoreOnBack() async throws {
        let searchCalls = PopoverTestCounter()
        let firstTenTracks = (1...10).map {
            #"{"id":"t\#($0)","uri":"spotify:track:t\#($0)","name":"Track \#($0)","duration_ms":1000,"artists":[{"name":"Daft Punk"}]}"#
        }.joined(separator: ",")
        let nextTwoTracks = (11...12).map {
            #"{"id":"t\#($0)","uri":"spotify:track:t\#($0)","name":"Track \#($0)","duration_ms":1000,"artists":[{"name":"Daft Punk"}]}"#
        }.joined(separator: ",")

        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                searchCalls.increment()
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let offset = items.first(where: { $0.name == "offset" })?.value
                let type = items.first(where: { $0.name == "type" })?.value
                if type == "track", offset == "10" {
                    return (response, Data(#"{"tracks":{"items":[\#(nextTwoTracks)],"next":null}}"#.utf8))
                }
                let body = #"""
                {
                  "tracks":{"items":[\#(firstTenTracks)],"next":"https://api.spotify.com/v1/search?offset=10"},
                  "artists":{"items":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"}],"next":null},
                  "albums":{"items":[{"id":"al1","uri":"spotify:album:al1","name":"Discovery","artists":[{"name":"Daft Punk"}]}],"next":null},
                  "playlists":{"items":[],"next":null}
                }
                """#
                return (response, Data(body.utf8))
            }
            if url.path == "/v1/albums/al1/tracks" {
                return (response, Data(#"{"items":[{"id":"a1","uri":"spotify:track:a1","name":"One More Time","duration_ms":1000}],"next":null}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }

        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        #expect(!vc.debugIsFilterBarVisible)
        vc.debugSetSearchText("daft punk")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount > 0 }
        #expect(vc.debugIsFilterBarVisible)
        #expect(vc.debugActiveSearchFilter == .all)
        #expect(searchCalls.count == 1)

        // Switching to Songs pill shows all 10 tracks instantly with zero network calls.
        vc.debugSelectSearchFilter(.songs)
        #expect(vc.debugActiveSearchFilter == .songs)
        #expect(vc.debugRowTrackURIs().count == 10)
        #expect(searchCalls.count == 1)

        // Scrolling near bottom paginates via offset=10 and appends tracks 11..12.
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 8)
        try await waitUntil { vc.debugRowTrackURIs().count == 12 }
        #expect(searchCalls.count == 2)

        // Option+Right cycles Songs -> Artists -> Albums -> Playlists.
        let optRight = try makeKeyEvent(keyCode: 124, modifiers: [.option])
        _ = vc.debugHandleKeyDown(optRight)
        #expect(vc.debugActiveSearchFilter == .artists)
        #expect(vc.debugRowCount == 1)

        _ = vc.debugHandleKeyDown(optRight)
        #expect(vc.debugActiveSearchFilter == .albums)
        #expect(vc.debugRowCount == 1)

        // Drilling into an album from Albums tab and pressing Esc restores both query AND Albums tab.
        let enter = try makeKeyEvent(keyCode: 36)
        _ = vc.debugHandleKeyDown(enter)
        #expect(vc.debugIsInAlbumDetail)
        #expect(!vc.debugIsFilterBarVisible)
        try await waitUntil { vc.debugIsInAlbumDetail && vc.debugRowCount == 2 }
        let esc = try makeKeyEvent(keyCode: 53)
        _ = vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsInAlbumDetail)
        #expect(vc.debugIsSearching)
        #expect(vc.debugActiveSearchFilter == .albums)
        #expect(vc.debugIsFilterBarVisible)

        // Empty category tab shows category-specific empty message.
        vc.debugSelectSearchFilter(.playlists)
        #expect(vc.debugRowCount == 0)
        #expect(vc.debugStatusText == "No playlists for ‘daft punk’")
    }

    @Test func topResultCardDirectPlayAndArtistSongRankingAndHoverActions() async throws {
        let searchBody = #"""
        {
          "tracks":{"items":[
            {"id":"t1","uri":"spotify:track:t1","name":"Get Lucky","duration_ms":248000,"artists":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"}]},
            {"id":"t2","uri":"spotify:track:t2","name":"Instant Crush","duration_ms":337000,"artists":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"}]}
          ]},
          "artists":{"items":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"}]},
          "albums":{"items":[{"id":"al1","uri":"spotify:album:al1","name":"Random Access Memories","artists":[{"name":"Daft Punk"}]}]}
        }
        """#
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == "/v1/search" {
                return (response, Data(searchBody.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }

        var playedTrackURIs: [String] = []
        var playedContexts: [String] = []
        var queuedURIs: [String] = []
        var likedURIs: [String] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { track, _, _, _, _ in playedTrackURIs.append(track.uri) }
            actions.onPlayContext = { uri in playedContexts.append(uri) }
            actions.onAddToQueue = { track in queuedURIs.append(track.uri) }
            actions.onLikeTrack = { track, completion in
                likedURIs.append(track.uri)
                completion(true)
            }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        // Combined "artist + song" query promotes "Get Lucky" as Top Result hero card.
        vc.debugSetSearchText("daft punk get lucky")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 8 }
        let topCard = try #require(vc.debugTopResultView(at: 1))
        #expect(topCard.debugTitleText == "Get Lucky")
        #expect(topCard.debugBadgeText == "Song")

        // Clicking Play on the Top Result card plays immediately and records Recent Search.
        topCard.debugClickPlay()
        #expect(playedTrackURIs == ["spotify:track:t1"])
        #expect(vc.debugRecentSearchCount == 1)

        // Hover actions on a Song row (row 3: Instant Crush): Like + Add to Queue.
        let songRow = try #require(vc.debugTrackRowView(at: 3))
        songRow.debugClickLike()
        songRow.debugClickQueue()
        #expect(likedURIs == ["spotify:track:t2"])
        #expect(queuedURIs == ["spotify:track:t2"])

        // Hover Quick Play on Artist row (row 5: Daft Punk) plays context directly.
        let artistRow = try #require(vc.debugTrackRowView(at: 5))
        artistRow.debugClickQuickPlay()
        #expect(playedContexts == ["spotify:artist:ar1"])

        // Clear search and toggle Recent Searches view; Esc exits back to Library.
        vc.debugSetSearchText("")
        #expect(!vc.debugIsSearching)
        vc.debugToggleRecentSearches()
        #expect(vc.debugIsShowingRecentSearches)
        #expect(vc.debugRowCount == 2) // Header + 1 recent item
        #expect(vc.debugRowTitleText(at: 1) == "Get Lucky")

        let esc = try makeKeyEvent(keyCode: 53)
        _ = vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsShowingRecentSearches)
    }

    @Test func homeReusesFetchedPlaylistsAndSignOutClearsRecentSearchesAndSyncSavedUpdatesState() async throws {
        let playlistCalls = PopoverTestCounter()
        let historyJSON = """
        {
          "items": [
            {
              "track":{"id":"t1","uri":"spotify:track:t1","name":"Track One","duration_ms":1000,"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}},
              "context":{"type":"playlist","uri":"spotify:playlist:p1"}
            }
          ]
        }
        """
        let playlistsJSON = """
        {"items":[{"id":"p1","uri":"spotify:playlist:p1","name":"Roadtrip","tracks":{"total":12}}],"next":null}
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/player/recently-played":
                return (response, Data(historyJSON.utf8))
            case "/v1/me/playlists":
                playlistCalls.increment()
                return (response, Data(playlistsJSON.utf8))
            case "/v1/search":
                return (response, Data(#"{"albums":{"items":[{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}]}}"#.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }

        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(playlistCalls.count == 1)

        // Switching to Playlists reuses the page already fetched by Home (0 extra network calls).
        vc.switchLibrary(to: .playlists)
        #expect(vc.debugRowCount == 1)
        #expect(vc.debugRowTitleText(at: 0) == "Roadtrip")
        #expect(playlistCalls.count == 1)

        // Sync saved state updates known saved/unsaved sets (used by Undo toast).
        vc.syncSavedAlbumState(uri: "spotify:album:alb1", saved: false)
        #expect(vc.isKnownSavedAlbum(uri: "spotify:album:alb1") == false)
        vc.syncSavedAlbumState(uri: "spotify:album:alb1", saved: true)
        #expect(vc.isKnownSavedAlbum(uri: "spotify:album:alb1") == true)
        vc.syncSavedTrackState(uri: "spotify:track:t1", saved: false)
        #expect(vc.isKnownSavedTrack(uri: "spotify:track:t1") == false)
        vc.syncSavedTrackState(uri: "spotify:track:t1", saved: true)
        #expect(vc.isKnownSavedTrack(uri: "spotify:track:t1") == true)

        // Recording a recent search and then signing out (clearLibraryCache) wipes recent searches.
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }
        let enter = try makeKeyEvent(keyCode: 36)
        _ = vc.debugHandleKeyDown(enter)
        #expect(vc.debugRecentSearchCount == 1)

        vc.clearLibraryCache()
        #expect(vc.debugRecentSearchCount == 0)
    }

    @Test func enteringLikedSongsFromHomeAndActivatingTrackPreservesLikedSongsContextSentinel() async throws {
        let historyJSON = """
        {
          "items": [
            {
              "track":{"id":"r1","uri":"spotify:track:r1","name":"Recent Track","duration_ms":1000,"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}
            }
          ]
        }
        """
        let likedJSON = """
        {
          "items": [
            {"track":{"id":"l0","uri":"spotify:track:l0","name":"Liked Zero","duration_ms":1000}},
            {"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}},
            {"track":{"id":"l2","uri":"spotify:track:l2","name":"Liked Two","duration_ms":1000}}
          ],
          "next": null
        }
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/player/recently-played":
                return (response, Data(historyJSON.utf8))
            case "/v1/me/tracks":
                return (response, Data(likedJSON.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }

        var played: (SpotifyTrack, String?, [String]?, Int?)?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { track, contextURI, uris, offsetPosition, _ in
                played = (track, contextURI, uris, offsetPosition)
            }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        // Home rows: [Header("Jump Back In"), Liked Songs, Header("Recent Albums"), Album One]
        try await waitUntil { vc.debugRowCount == 4 }
        #expect(vc.debugLibraryDestination == .home)
        #expect(vc.debugSelectedRow == 1) // Liked Songs is first selectable row

        // Enter Liked Songs from Home via Return key.
        _ = vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        try await waitUntil { vc.debugLibraryDestination == .liked && vc.debugRowCount == 3 }

        // Move down to index 1 ("Liked One") with shuffle OFF and activate it.
        _ = vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 125))
        #expect(vc.debugSelectedRow == 1)
        _ = vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))

        let result = try #require(played)
        #expect(result.0.uri == "spotify:track:l1")
        #expect(result.1 == SpotifyWebAPIClient.likedSongsContextSentinel)
        #expect(result.2 == ["spotify:track:l1", "spotify:track:l2"])
        #expect(result.3 == 1)
    }
}
