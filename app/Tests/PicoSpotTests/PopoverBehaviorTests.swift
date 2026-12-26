import AppKit
import Foundation
import Testing
@testable import PicoSpot

private final class PopoverMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?

    static func reset(handler: Handler? = nil) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let current = Self.handler
        Self.lock.unlock()
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try current(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized) @MainActor struct PopoverBehaviorTests {
    private func makeController(
        configure: (inout PopoverActions) -> Void = { _ in },
        onToggleLike: @escaping () -> Void = {},
        onRequestClose: @escaping () -> Void = {}
    ) -> (PopoverViewController, URLSession) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PopoverMockURLProtocol.self]
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)

        let api = SpotifyWebAPIClient(
            tokens: SpotifyTokenProvider(validToken: { "tok" }, forceRefresh: { _ in "tok" }),
            session: session
        )
        let cache = ArtworkCache(session: session)
        var actions = PopoverActions(
            onSignIn: { _, _ in },
            onPlayTrack: { _, _, _ in },
            onPlayContext: { _ in },
            onPlayPause: {},
            onPrevious: {},
            onNext: {},
            onSeek: { _ in },
            onSetVolume: { _ in },
            onToggleShuffle: {},
            onCycleRepeat: {},
            onToggleLike: onToggleLike,
            onSettings: {},
            onRequestClose: onRequestClose
        )
        configure(&actions)
        let vc = PopoverViewController(api: api, artworkCache: cache, actions: actions)
        vc.loadViewIfNeeded()
        vc.showMain()
        return (vc, session)
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        characters: String = ""
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    @Test func playbackChangedWithNilPositionPreservesCurrentPosition() {
        let (vc, session) = makeController()
        defer { session.invalidateAndCancel() }

        vc.setPlaybackState(.playing, positionMs: 42_500, durationMs: 200_000)
        #expect(vc.debugCurrentPositionMs == 42_500)

        // Simulate Soloist `playback_changed` (no `position` field -> `nil`).
        vc.setPlaybackState(.paused, positionMs: nil, durationMs: 200_000)
        #expect(vc.debugCurrentPositionMs == 42_500)
    }

    @Test func unknownDurationShowsEmDashAndKnownDurationMapsTo71Ticks() {
        let (vc, session) = makeController()
        defer { session.invalidateAndCancel() }

        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:unknown",
            title: "Live Stream",
            artist: "Radio",
            album: "",
            artworkURL: "",
            durationMs: 0
        ))
        #expect(vc.debugNowPlayingDurationText == "—")
        #expect(!vc.debugScrubberEnabled)
        #expect(vc.debugHighlightedTickIndex == nil)

        vc.setPlaybackState(.playing, positionMs: 102_000, durationMs: 307_000)
        #expect(vc.debugNowPlayingDurationText == "5:07")
        #expect(vc.debugScrubberEnabled)
        // floor((102000 / 307000) * 70) == 23
        #expect(vc.debugHighlightedTickIndex == 23)
    }

    @Test func clearingSearchRestoresPreviousLibraryLocation() {
        let (vc, session) = makeController()
        defer {
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        PopoverMockURLProtocol.reset { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"items\":[],\"next\":null}".utf8))
        }

        #expect(vc.debugLibraryDestination == .playlists)
        vc.debugSetSearchText("daft")
        #expect(vc.debugIsSearching)
        #expect(vc.debugStatusText == "Searching…")
        #expect(!vc.debugIsStatusHidden)

        // Clearing search exits search mode and restores the previous library destination.
        vc.debugSetSearchText("")
        #expect(!vc.debugIsSearching)
        #expect(vc.debugLibraryDestination == .playlists)
    }

    @Test func commandKActionsAndProgressiveEscapeUnwinding() throws {
        var closeRequested = false
        var likeToggled = false
        let (vc, session) = makeController(
            onToggleLike: { likeToggled = true },
            onRequestClose: { closeRequested = true }
        )
        defer {
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        PopoverMockURLProtocol.reset { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"items\":[],\"next\":null}".utf8))
        }

        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:nights",
            title: "Nights",
            artist: "Frank Ocean",
            album: "Blonde",
            artworkURL: "",
            durationMs: 307_000
        ))

        let playlist = SpotifyPlaylist(
            id: "pl-1",
            name: "Night Drive",
            uri: "spotify:playlist:pl-1",
            images: nil,
            tracks: SpotifyPlaylistTracksRef(total: 0)
        )
        vc.debugEnterPlaylist(playlist)
        vc.debugSetSearchText("frank")

        // ⌘K opens Actions overlay.
        let cmdK = try makeKeyEvent(keyCode: 40, modifiers: [.command], characters: "k")
        _ = vc.debugHandleKeyDown(cmdK)
        #expect(vc.debugIsActionsOpen)

        // Return inside Actions activates first command (Like song on playing track).
        let returnKey = try makeKeyEvent(keyCode: 36)
        _ = vc.debugHandleKeyDown(returnKey)
        #expect(likeToggled)

        // 1st Esc: dismisses Actions only.
        let esc = try makeKeyEvent(keyCode: 53)
        _ = vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsActionsOpen)
        #expect(vc.debugIsSearching)
        #expect(vc.debugIsInPlaylistDetail)
        #expect(!closeRequested)

        // 2nd Esc: clears search only.
        _ = vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsSearching)
        #expect(vc.debugIsInPlaylistDetail)
        #expect(!closeRequested)

        // 3rd Esc: exits playlist detail only.
        _ = vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsInPlaylistDetail)
        #expect(!closeRequested)

        // 4th Esc: requests popover close.
        _ = vc.debugHandleKeyDown(esc)
        #expect(closeRequested)
    }

    @Test func playlistDrillDownShowsLoadingAndEmptyStatusAndExitsOnEscapeOrLeftArrow() async throws {
        var closeRequested = false
        let (vc, session) = makeController(onRequestClose: { closeRequested = true })
        defer {
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        PopoverMockURLProtocol.reset { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path.hasSuffix("/items") == true {
                return (resp, Data("{\"items\":[],\"next\":null}".utf8))
            }
            return (resp, Data("{\"items\":[],\"next\":null}".utf8))
        }

        let playlist = SpotifyPlaylist(
            id: "pl-empty",
            name: "Empty Mix",
            uri: "spotify:playlist:pl-empty",
            images: nil,
            tracks: SpotifyPlaylistTracksRef(total: 0)
        )

        vc.debugEnterPlaylist(playlist)
        #expect(vc.debugIsInPlaylistDetail)
        #expect(vc.debugRowCount == 1) // `.back` row
        #expect(vc.debugStatusText == "Loading tracks…")
        #expect(!vc.debugIsStatusHidden)

        // Wait for async empty `/items` response to finish.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && vc.debugStatusText == "Loading tracks…" {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(vc.debugStatusText == "No tracks in this playlist")
        #expect(!vc.debugIsStatusHidden)

        // Escape exits playlist detail instead of closing the popover.
        let escEvent = try makeKeyEvent(keyCode: 53)
        _ = vc.debugHandleKeyDown(escEvent)
        #expect(!vc.debugIsInPlaylistDetail)
        #expect(!closeRequested)

        // Left arrow also exits playlist detail when search is empty.
        vc.debugEnterPlaylist(playlist)
        #expect(vc.debugIsInPlaylistDetail)
        let leftEvent = try makeKeyEvent(keyCode: 123)
        _ = vc.debugHandleKeyDown(leftEvent)
        #expect(!vc.debugIsInPlaylistDetail)
        #expect(!closeRequested)
    }

    private func mockLibrary() {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let track = #"{"id":"t","uri":"spotify:track:t","name":"Intro","duration_ms":5000}"#
            let body: String
            switch url.path {
            case "/v1/me/player/queue":
                body = #"{"queue":[\#(track)]}"#
            case "/v1/me/player/recently-played", "/v1/playlists/p/items", "/v1/me/tracks":
                body = #"{"items":[{"track":\#(track)}]}"#
            case "/v1/search":
                body = #"{"albums":{"items":[{"id":"a","name":"Album","uri":"spotify:album:a"}]}}"#
            case "/v1/albums/a/tracks":
                body = #"{"items":[\#(track)]}"#
            default:
                body = #"{"items":[]}"#
            }
            return (response, Data(body.utf8))
        }
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !ready(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }

    @Test func destinationShortcutsAndSnapshotLifetime() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        for (index, destination) in [PopoverViewController.LibraryDestination.playlists, .liked, .queue, .recentlyPlayed].enumerated() {
            vc.handlePopoverWillShow()
            let event = try makeKeyEvent(keyCode: UInt16(18 + index), modifiers: .command, characters: String(index + 1))
            #expect(vc.debugHandleKeyDown(event) == nil)
            #expect(vc.debugLibraryDestination == destination)
            if destination == .liked {
                try await waitUntil { vc.debugRowCount == 1 }
            }
            if destination == .queue || destination == .recentlyPlayed {
                try await waitUntil { vc.debugSnapshotCount == 1 }
                #expect(vc.debugRowCount == 1)
                #expect(vc.debugMenu(for: 0).items.map(\.title) == ["Play", "Add to Queue", "Remove from Liked Songs", "Copy Spotify Link"])
            }
            vc.handlePopoverClosed()
            #expect(vc.debugSnapshotCount == 0)
            #expect(vc.debugRowCount == 0)
            #expect(vc.debugLibraryDestination == destination)
        }
    }

    @Test func closingDuringSearchDropsTheQueryAndUnderlyingSnapshot() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugSnapshotCount == 1 }
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugRowCount == 2 }
        vc.handlePopoverClosed()
        #expect(vc.debugSnapshotCount == 0)
        #expect(vc.debugRowCount == 0)
        vc.handlePopoverWillShow()
        #expect(!vc.debugIsSearching)
        #expect(vc.debugLibraryDestination == .playlists)
        try await waitUntil { vc.debugStatusText == "No playlists found" }
    }

    @Test func trackMenuUsesCurrentHeartAndTargetsClickedTrack() async throws {
        mockLibrary()
        var actions: [String] = []
        let (vc, session) = makeController(configure: { callbacks in
            callbacks.onLikeTrack = { actions.append("like " + $0.uri) }
            callbacks.onUnlikeTrack = { actions.append("unlike " + $0.uri) }
            callbacks.onAddToQueue = { actions.append("queue " + $0.uri) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugSnapshotCount == 1 }
        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:t", title: "Intro", artist: "", album: "",
                                          artworkURL: "", durationMs: 5000))
        let menu = vc.debugMenu(for: 0)
        #expect(menu.items.map(\.title) == ["Play", "Add to Queue", "Like Song", "Copy Spotify Link"])
        menu.performActionForItem(at: 1)
        menu.performActionForItem(at: 2)
        vc.setLiked(true)
        let updated = vc.debugMenu(for: 0)
        #expect(updated.item(at: 2)?.title == "Remove from Liked Songs")
        updated.performActionForItem(at: 2)
        #expect(actions == ["queue spotify:track:t", "like spotify:track:t", "unlike spotify:track:t"])
    }

    @Test func emptySnapshotsAndHistoryScopeHint() async throws {
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"queue":[],"items":[]}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugStatusText == "Queue is empty" }
        vc.switchLibrary(to: .recentlyPlayed)
        try await waitUntil { vc.debugStatusText == "No recently played tracks" }
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        vc.switchLibrary(to: .recentlyPlayed)
        try await waitUntil { vc.debugBannerText.contains("Sign in again") }
        #expect(!vc.debugBannerIsError)
    }

    @Test func albumReturnsToSearchAndRestoresOnlyDetailAfterClose() async throws {
        mockLibrary()
        var played: [String] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { track, contextURI, _ in played = [track.uri, contextURI ?? ""] }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugRowCount == 2 }
        let enter = try makeKeyEvent(keyCode: 36)
        for key: UInt16 in [53, 123] {
            #expect(vc.debugMenu(for: 1).items.map(\.title) == ["View Tracks", "Play Album", "Copy Spotify Link"])
            vc.debugHandleKeyDown(enter)
            #expect(vc.debugIsInAlbumDetail)
            try await waitUntil { vc.debugRowCount == 2 }
            vc.debugHandleKeyDown(enter)
            #expect(played == ["spotify:track:t", "spotify:album:a"])
            vc.debugHandleKeyDown(try makeKeyEvent(keyCode: key))
            #expect(!vc.debugIsInAlbumDetail)
            #expect(vc.debugIsSearching)
            #expect(vc.debugSelectedRow == 1)
        }
        vc.debugHandleKeyDown(enter)
        vc.handlePopoverClosed()
        vc.handlePopoverWillShow()
        #expect(vc.debugIsInAlbumDetail)
        try await waitUntil { vc.debugRowCount == 2 }
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 53))
        #expect(!vc.debugIsSearching)
        #expect(!vc.debugIsInAlbumDetail)
    }

    @Test func playlistSurvivesReopeningButNotSignOut() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.debugEnterPlaylist(SpotifyPlaylist(id: "p", name: "Mix", uri: nil, images: nil, tracks: nil))
        try await waitUntil { vc.debugRowCount == 2 }
        vc.handlePopoverClosed()
        vc.handlePopoverWillShow()
        #expect(vc.debugIsInPlaylistDetail)
        #expect(vc.debugRowCount == 2)
        vc.clearLibraryCache()
        #expect(!vc.debugIsInPlaylistDetail)
        #expect(vc.debugRowCount == 0)
    }

    @Test func transportShortcutsPreserveEditingAndActionsVolume() throws {
        var commands: [String] = []
        var volumes: [UInt16] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onToggleLike = { commands.append("like") }
            actions.onPlayPause = { commands.append("play") }
            actions.onPrevious = { commands.append("previous") }
            actions.onNext = { commands.append("next") }
            actions.onSetVolume = { volumes.append($0) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        for (key, text) in [(37, "l"), (47, "."), (33, "["), (30, "]")] {
            let event = try makeKeyEvent(keyCode: UInt16(key), modifiers: .command, characters: text)
            #expect(vc.debugHandleKeyDown(event) == nil)
        }
        for (key, text) in [(123, ""), (124, ""), (0, "a"), (8, "c"), (9, "v"), (7, "x"), (6, "z")] {
            let event = try makeKeyEvent(keyCode: UInt16(key), modifiers: .command, characters: text)
            #expect(vc.debugHandleKeyDown(event) === event)
        }
        let space = try makeKeyEvent(keyCode: 49, characters: " ")
        vc.debugHandleKeyDown(space)
        vc.setVolume(30_000)
        vc.setActionsOpen(true)
        vc.debugHandleKeyDown(space)
        for _ in 0..<3 { vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 125)) }
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 123))
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 124))
        #expect(volumes == [26_723, 30_000])
        vc.showOnboarding()
        #expect(vc.debugHandleKeyDown(space) === space)
        #expect(commands == ["like", "play", "previous", "next", "play"])
    }

    @Test func likedSongActivationPassesOrderedDeduplicatedContinuationURIs() async throws {
        var items: [String] = []
        for index in 1...55 {
            // Duplicate track 1 at index 2 so deduplication is exercised.
            let suffix = index == 2 ? 1 : index
            let track = #"{"id":"t\#(suffix)","uri":"spotify:track:t\#(suffix)","name":"Track \#(suffix)","duration_ms":1000}"#
            items.append(#"{"track":\#(track)}"#)
        }
        let likedBody = #"{"items":[\#(items.joined(separator: ","))],"next":null}"#
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == "/v1/me/tracks" {
                return (response, Data(likedBody.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }

        var played: (SpotifyTrack, String?, [String]?)?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { played = ($0, $1, $2) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 55 }

        // Move from row 0 to row 1 and activate it.
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 125))
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))

        let result = try #require(played)
        #expect(result.0.uri == "spotify:track:t1")
        #expect(result.1 == nil)
        let uris = try #require(result.2)
        #expect(uris.count == 50)
        #expect(Set(uris).count == 50)
        #expect(uris.first == "spotify:track:t1")
        #expect(uris[1] == "spotify:track:t3")
        #expect(uris.last == "spotify:track:t51")
        let expected = Array(1...51).filter { $0 != 2 }.prefix(50).map { "spotify:track:t\($0)" }
        #expect(uris == expected)
    }

    @Test func playlistTrackActivationKeepsContextURIAndNilContinuation() async throws {
        mockLibrary()
        var played: (SpotifyTrack, String?, [String]?)?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { played = ($0, $1, $2) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugEnterPlaylist(SpotifyPlaylist(
            id: "p",
            name: "Mix",
            uri: "spotify:playlist:p",
            images: nil,
            tracks: nil
        ))
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugSelectedRow == 1)

        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))

        let result = try #require(played)
        #expect(result.0.uri == "spotify:track:t")
        #expect(result.1 == "spotify:playlist:p")
        #expect(result.2 == nil)
    }

    @Test func infoDismissalCannotEraseANewerError() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.showInfo("Link copied", autoDismissSeconds: 0.02)
        #expect(!vc.debugBannerIsError)
        try await waitUntil { vc.debugBannerText.isEmpty }
        vc.showInfo("Added to queue", autoDismissSeconds: 0.02)
        vc.showError("Failed")
        try await Task.sleep(for: .milliseconds(60))
        #expect(vc.debugBannerIsError)
        #expect(vc.debugBannerText == "Failed")
    }

    @Test func searchRanksMatchingArtistAsTopResultAndDeduplicatesSections() async throws {
        let searchBody = #"""
        {
          "tracks":{"items":[{"id":"t1","uri":"spotify:track:t1","name":"Daft Punk Track","duration_ms":1000,"artists":[{"name":"Daft Punk"}]}]},
          "albums":{"items":[{"id":"al1","uri":"spotify:album:al1","name":"Daft Punk","artists":[{"name":"Daft Punk"}]}]},
          "artists":{"items":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"},{"id":"ar2","uri":"spotify:artist:ar2","name":"Daft Punk Tribute"}]}
        }
        """#
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == "/v1/search" {
                return (response, Data(searchBody.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("  Daft Punk  ")
        try await waitUntil { vc.debugRowCount == 8 }

        // Top Result (artist) -> Songs -> Artists -> Albums; exact artist beats
        // the equal-scoring album and is removed from the Artists group.
        #expect(vc.debugSelectedRow == 1)
        #expect(vc.debugMenu(for: 0).items.isEmpty)
        #expect(vc.debugMenu(for: 1).items.map(\.title) == ["View Artist", "Play Artist", "Copy Spotify Link"])
        #expect(vc.debugMenu(for: 2).items.isEmpty)
        #expect(vc.debugMenu(for: 3).items.map(\.title) == ["Play", "Add to Queue", "Like Song", "Copy Spotify Link"])
        #expect(vc.debugMenu(for: 4).items.isEmpty)
        #expect(vc.debugMenu(for: 5).items.map(\.title) == ["View Artist", "Play Artist", "Copy Spotify Link"])
        #expect(vc.debugMenu(for: 6).items.isEmpty)
        #expect(vc.debugMenu(for: 7).items.map(\.title) == ["View Tracks", "Play Album", "Copy Spotify Link"])
    }

    @Test func artistDrillDownShowsPopularAndAlbumsAndUnwindsThroughAlbumToSearch() async throws {
        let searchBody = #"{"tracks":{"items":[{"id":"t1","uri":"spotify:track:t1","name":"Daft Punk Track","duration_ms":1000}]},"albums":{"items":[{"id":"al1","uri":"spotify:album:al1","name":"Discovery"}]},"artists":{"items":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"}]}}"#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/search":
                return (response, Data(searchBody.utf8))
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[{"id":"p1","uri":"spotify:track:p1","name":"One More Time","duration_ms":1000},{"id":"p2","uri":"spotify:track:p2","name":"Around the World","duration_ms":2000}]}"#.utf8))
            case "/v1/artists/ar1/albums":
                return (response, Data(#"{"items":[{"id":"al1","uri":"spotify:album:al1","name":"Discovery"},{"id":"al2","uri":"spotify:album:al2","name":"Homework"}],"next":null}"#.utf8))
            case "/v1/albums/al1/tracks":
                return (response, Data(#"{"items":[{"id":"a1t1","uri":"spotify:track:a1t1","name":"Album Track","duration_ms":1000}],"next":null}"#.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        var played: (SpotifyTrack, String?, [String]?)?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { played = ($0, $1, $2) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("daft punk")
        try await waitUntil { vc.debugRowCount == 6 }

        let enter = try makeKeyEvent(keyCode: 36)
        vc.debugHandleKeyDown(enter)
        #expect(vc.debugIsInArtistDetail)
        #expect(vc.debugStatusText == "Loading artist…")

        // back, Popular header, 2 tracks, Albums header, 2 albums.
        try await waitUntil { vc.debugRowCount == 7 }
        #expect(vc.debugIsStatusHidden)
        #expect(vc.debugSelectedRow == 2)

        vc.debugHandleKeyDown(enter)
        let trackPlay = try #require(played)
        #expect(trackPlay.0.uri == "spotify:track:p1")
        #expect(trackPlay.1 == nil)
        #expect(trackPlay.2 == ["spotify:track:p1", "spotify:track:p2"])

        let down = try makeKeyEvent(keyCode: 125)
        vc.debugHandleKeyDown(down)
        vc.debugHandleKeyDown(down)
        #expect(vc.debugSelectedRow == 5)
        vc.debugHandleKeyDown(enter)
        #expect(vc.debugIsInAlbumDetail)
        #expect(vc.debugIsInArtistDetail)
        try await waitUntil { vc.debugRowCount == 2 }

        let esc = try makeKeyEvent(keyCode: 53)
        vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsInAlbumDetail)
        #expect(vc.debugIsInArtistDetail)
        #expect(vc.debugRowCount == 7)

        vc.debugHandleKeyDown(esc)
        #expect(!vc.debugIsInArtistDetail)
        #expect(vc.debugIsSearching)
        #expect(vc.debugRowCount == 6)
        #expect(vc.debugSelectedRow == 1)
    }

    @Test func artistWithoutIDFallsBackToPlayingContext() async throws {
        let searchBody = #"{"artists":{"items":[{"uri":"spotify:artist:no-id","name":"Ghost"}]}}"#
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(searchBody.utf8))
        }
        var contexts: [String] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayContext = { contexts.append($0) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("ghost")
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugSelectedRow == 1)
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        #expect(contexts == ["spotify:artist:no-id"])
        #expect(!vc.debugIsInArtistDetail)
    }

    @Test func artistDetailRendersRemainingSectionWhenOneFetchFails() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            switch url.path {
            case "/v1/artists/ar1/top-tracks":
                let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (response, Data("failed".utf8))
            case "/v1/artists/ar1/albums":
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"items":[{"id":"al1","uri":"spotify:album:al1","name":"Discovery"}],"next":null}"#.utf8))
            default:
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugEnterArtist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        #expect(vc.debugIsInArtistDetail)
        #expect(vc.debugStatusText == "Loading artist…")
        // back, Albums header, album row.
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugIsStatusHidden)
        #expect(vc.debugBannerText.isEmpty)
    }
}
