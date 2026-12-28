import AppKit
import Foundation
import Testing
@testable import PicoSpot

extension PopoverBehaviorTests {
    // MARK: Regression tests — pagination, cancellation, IME, banners, scrubber

    private func offset(of request: URLRequest) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "offset" })?.value
    }

    @Test func likedSongsPaginationCountsNullEntriesUsingRawItemCount() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/me/tracks" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[null,{"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}}],"next":"https://api.spotify.com/v1/me/tracks?offset=2"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"track":{"id":"l2","uri":"spotify:track:l2","name":"Liked Two","duration_ms":1000}}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:l1", "spotify:track:l2"])
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 1)
        try await Task.sleep(for: .milliseconds(15))
        let offsets = PopoverMockURLProtocol.requests
            .filter { $0.url?.path == "/v1/me/tracks" }
            .compactMap { offset(of: $0) }
        #expect(offsets == ["0", "2"])
    }

    @Test func likedAlbumsPaginationCountsNullEntriesUsingRawItemCount() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/me/albums" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[null,{"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One","artists":[{"name":"Artist One"}]}}],"next":"https://api.spotify.com/v1/me/albums?offset=2"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"album":{"id":"alb2","uri":"spotify:album:alb2","name":"Album Two","artists":[{"name":"Artist Two"}]}}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .albums)
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugRowTitleText(at: 0) == "Album One")
        #expect(vc.debugRowTrailingText(at: 0) == "Artist One")
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugRowAlbumIDs() == ["alb1", "alb2"])
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 1)
        try await Task.sleep(for: .milliseconds(15))
        let offsets = PopoverMockURLProtocol.requests
            .filter { $0.url?.path == "/v1/me/albums" }
            .compactMap { offset(of: $0) }
        #expect(offsets == ["0", "2"])
    }

    @Test func likedAlbumsContextMenuSaveUnsaveRollbackAndDrillDown() async throws {
        mockLibrary()
        var albumActions: [String] = []
        var failNext = false
        let (vc, session) = makeController(configure: { callbacks in
            callbacks.onSaveAlbum = { album, completion in
                albumActions.append("save " + (album.spotifyURI ?? ""))
                completion(!failNext)
            }
            callbacks.onUnsaveAlbum = { album, completion in
                albumActions.append("unsave " + (album.spotifyURI ?? ""))
                completion(!failNext)
            }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .albums)
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugKnownSavedAlbumURIs.contains("spotify:album:a"))

        // Unsave succeeds -> flips to Save Album in menu.
        let removeItem = try #require(vc.debugMenu(for: 0).item(withTitle: "Remove from Liked Albums"))
        _ = removeItem.target?.perform(removeItem.action, with: removeItem)
        #expect(albumActions == ["unsave spotify:album:a"])
        #expect(vc.debugKnownUnsavedAlbumURIs.contains("spotify:album:a"))
        #expect(vc.debugMenu(for: 0).item(withTitle: "Save Album") != nil)

        // Save fails -> rolls back to unsaved.
        failNext = true
        let saveItem = try #require(vc.debugMenu(for: 0).item(withTitle: "Save Album"))
        _ = saveItem.target?.perform(saveItem.action, with: saveItem)
        #expect(albumActions == ["unsave spotify:album:a", "save spotify:album:a"])
        #expect(vc.debugKnownUnsavedAlbumURIs.contains("spotify:album:a"))
        #expect(vc.debugMenu(for: 0).item(withTitle: "Save Album") != nil)

        // Pressing Return drills into AlbumDetail, Esc returns to Liked Albums.
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        try await waitUntil { vc.debugIsInAlbumDetail && vc.debugRowTrackURIs() == ["spotify:track:t"] }
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 53))
        #expect(!vc.debugIsInAlbumDetail)
        #expect(vc.debugLibraryDestination == .albums)
    }

    @Test func playlistsPaginationCountsNullEntriesUsingRawItemCount() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/me/playlists" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[null,{"id":"p2","name":"List Two"}],"next":"https://api.spotify.com/v1/me/playlists?offset=2"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"id":"p3","name":"List Three"}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .playlists)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugRowTitleText(at: 0) == "List Two")
        #expect(vc.debugRowTitleText(at: 1) == "List Three")
        let offsets = PopoverMockURLProtocol.requests
            .filter { $0.url?.path == "/v1/me/playlists" }
            .compactMap { offset(of: $0) }
        #expect(offsets == ["0", "2"])
    }

    @Test func rawEmptyPageStopsPaginationLoop() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/tracks" {
                let body = #"{"items":[],"next":"https://api.spotify.com/v1/me/tracks?offset=0"}"#
                return (response, Data(body.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugStatusText == "No liked songs yet" }
        for _ in 0..<3 {
            vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        }
        try await Task.sleep(for: .milliseconds(20))
        let trackRequests = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/me/tracks" }
        #expect(trackRequests.count == 1)
    }

    @Test func playlistTracksPaginationCountsNullEntriesUsingRawItemCount() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/playlists/p1/items" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[null,{"track":{"id":"p1t1","uri":"spotify:track:p1t1","name":"First","duration_ms":1000}}],"next":"https://api.spotify.com/v1/playlists/p1/items?offset=2"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"track":{"id":"p1t2","uri":"spotify:track:p1t2","name":"Second","duration_ms":1000}}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugEnterPlaylist(SpotifyPlaylist(id: "p1", name: "Mix", uri: "spotify:playlist:p1", images: nil, tracks: nil))
        try await waitUntil { vc.debugRowCount == 2 }
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 1)
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:p1t1", "spotify:track:p1t2"])
        let offsets = PopoverMockURLProtocol.requests
            .filter { $0.url?.path == "/v1/playlists/p1/items" }
            .compactMap { offset(of: $0) }
        #expect(offsets == ["0", "2"])
    }

    @Test func albumTracksPaginationCountsNullEntriesUsingRawItemCount() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/albums/a/tracks" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[null,{"id":"a1","uri":"spotify:track:a1","name":"Track One","duration_ms":1000}],"next":"https://api.spotify.com/v1/albums/a/tracks?offset=2"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"id":"a2","uri":"spotify:track:a2","name":"Track Two","duration_ms":1000}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugEnterAlbum(SpotifyAlbum(id: "a", uri: "spotify:album:a", name: "Album", artists: nil, images: nil))
        try await waitUntil { vc.debugRowCount == 2 }
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 1)
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:a1", "spotify:track:a2"])
        let offsets = PopoverMockURLProtocol.requests
            .filter { $0.url?.path == "/v1/albums/a/tracks" }
            .compactMap { offset(of: $0) }
        #expect(offsets == ["0", "2"])
    }

    @Test func artistAlbumsPaginationCountsNullEntriesUsingRawItemCount() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[]}"#.utf8))
            case "/v1/artists/ar1/albums":
                let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
                if offset == "0" {
                    let body = #"{"items":[null,{"id":"al1","name":"Album One"}],"next":"https://api.spotify.com/v1/artists/ar1/albums?offset=2"}"#
                    return (response, Data(body.utf8))
                }
                let body = #"{"items":[{"id":"al2","name":"Album Two"}],"next":null}"#
                return (response, Data(body.utf8))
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

        vc.debugEnterArtist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        // back, Albums header, album row.
        try await waitUntil { vc.debugRowCount == 3 }
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 2)
        try await waitUntil { vc.debugRowCount == 4 }
        #expect(vc.debugRowTitleText(at: 2) == "Album One")
        #expect(vc.debugRowTitleText(at: 3) == "Album Two")
        let offsets = PopoverMockURLProtocol.requests
            .filter { $0.url?.path == "/v1/artists/ar1/albums" }
            .compactMap { offset(of: $0) }
        #expect(offsets == ["0", "2"])
    }

    @Test func enteringPlaylistCancelsInFlightSnapshot() async throws {
        let gate = DispatchSemaphore(value: 0)
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/queue" {
                return (response, Data(#"{"queue":[{"id":"q1","uri":"spotify:track:q1","name":"Queued","duration_ms":1000}]}"#.utf8))
            }
            if url.path == "/v1/playlists/p1/items" {
                return (response, Data(#"{"items":[{"track":{"id":"p1","uri":"spotify:track:p1","name":"Playlist Track","duration_ms":1000}}],"next":null}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        PopoverMockURLProtocol.hold(path: "/v1/me/player/queue", until: gate)
        let (vc, session) = makeController()
        defer {
            gate.signal()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .queue)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/me/player/queue" }
        }
        vc.debugEnterPlaylist(SpotifyPlaylist(id: "p1", name: "Mix", uri: "spotify:playlist:p1", images: nil, tracks: nil))
        try await waitUntil { vc.debugRowTrackURIs() == ["spotify:track:p1"] }
        #expect(!vc.debugSnapshotTaskActive)

        gate.signal()
        try await Task.sleep(for: .milliseconds(25))
        #expect(vc.debugIsInPlaylistDetail)
        #expect(vc.debugRowTrackURIs() == ["spotify:track:p1"])
        #expect(vc.debugSnapshotCount == 0)
    }

    @Test func switchingLibraryCancelsStaleNowPlayingArtistLookup() async throws {
        let gate = DispatchSemaphore(value: 0)
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/search":
                let body = #"{"artists":{"items":[{"id":"ar1","name":"Artist One"}]}}"#
                return (response, Data(body.utf8))
            case "/v1/me/tracks":
                let body = #"{"items":[{"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}}],"next":null}"#
                return (response, Data(body.utf8))
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[]}"#.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        PopoverMockURLProtocol.hold(path: "/v1/search", until: gate)
        let (vc, session) = makeController()
        defer {
            gate.signal()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:t",
            title: "Song",
            artist: "Artist One, Featured",
            album: "Album",
            artworkURL: "",
            durationMs: 1000
        ))
        vc.debugClickNowPlayingArtist()
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/search" }
        }
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowTrackURIs() == ["spotify:track:l1"] }

        gate.signal()
        try await Task.sleep(for: .milliseconds(25))
        #expect(!vc.debugIsInArtistDetail)
        #expect(vc.debugRowTrackURIs() == ["spotify:track:l1"])
    }

    @Test func markedTextKeepsKeysInTheInputMethod() throws {
        let (vc, session) = makeController()
        let window = makeWindow(for: vc)
        defer {
            window.close()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        window.makeKeyAndOrderFront(nil)
        vc.focusSearch()
        #expect(vc.debugSearchHasFocus)
        let editor = try #require(vc.view.window?.firstResponder as? NSTextView)
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())

        let space = try makeKeyEvent(keyCode: 49, characters: " ")
        let down = try makeKeyEvent(keyCode: 125)
        let esc = try makeKeyEvent(keyCode: 53)
        #expect(vc.debugHandleKeyDown(space) === space)
        #expect(vc.debugHandleKeyDown(down) === down)
        #expect(vc.debugHandleKeyDown(esc) === esc)

        editor.unmarkText()
        #expect(!editor.hasMarkedText())
        #expect(vc.debugHandleKeyDown(esc) == nil)
    }

    @Test func successfulSnapshotRefreshClearsStaleErrorBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":{"status":500,"message":"Queue failed"}}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .queue)
        try await waitUntil { !vc.debugBannerText.isEmpty }

        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/queue" {
                return (response, Data(#"{"queue":[{"id":"q1","uri":"spotify:track:q1","name":"Queued","duration_ms":1000}]}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        vc.refreshQueueIfVisible()
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func successfulLikedReloadClearsStaleErrorBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":{"status":500,"message":"Liked failed"}}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .liked)
        try await waitUntil { !vc.debugBannerText.isEmpty }

        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/tracks" {
                return (response, Data(#"{"items":[{"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}}],"next":null}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        vc.invalidateLikedSongsCache()
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func successfulPlaylistsAndLikedPaginationClearStaleErrorBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/me/playlists" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[{"id":"p1","name":"List One"}],"next":"https://api.spotify.com/v1/me/playlists?offset=1"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"id":"p2","name":"List Two"}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.switchLibrary(to: .playlists)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.showError("Failed")
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func successfulLikedPaginationClearsStaleErrorBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            guard url.path == "/v1/me/tracks" else {
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            if offset == "0" {
                let body = #"{"items":[{"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}}],"next":"https://api.spotify.com/v1/me/tracks?offset=1"}"#
                return (response, Data(body.utf8))
            }
            let body = #"{"items":[{"track":{"id":"l2","uri":"spotify:track:l2","name":"Liked Two","duration_ms":1000}}],"next":null}"#
            return (response, Data(body.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.showError("Failed")
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func successfulPlaylistAlbumAndArtistPaginationClearStaleErrorBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
            switch url.path {
            case "/v1/playlists/p1/items":
                if offset == "0" {
                    return (response, Data(#"{"items":[{"track":{"id":"p1t1","uri":"spotify:track:p1t1","name":"First","duration_ms":1000}}],"next":"https://next"}"#.utf8))
                }
                return (response, Data(#"{"items":[{"track":{"id":"p1t2","uri":"spotify:track:p1t2","name":"Second","duration_ms":1000}}],"next":null}"#.utf8))
            case "/v1/albums/a/tracks":
                if offset == "0" {
                    return (response, Data(#"{"items":[{"id":"a1","uri":"spotify:track:a1","name":"Track One","duration_ms":1000}],"next":"https://next"}"#.utf8))
                }
                return (response, Data(#"{"items":[{"id":"a2","uri":"spotify:track:a2","name":"Track Two","duration_ms":1000}],"next":null}"#.utf8))
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[]}"#.utf8))
            case "/v1/artists/ar1/albums":
                if offset == "0" {
                    return (response, Data(#"{"items":[{"id":"al1","name":"Album One"}],"next":"https://next"}"#.utf8))
                }
                return (response, Data(#"{"items":[{"id":"al2","name":"Album Two"}],"next":null}"#.utf8))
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

        vc.debugEnterPlaylist(SpotifyPlaylist(id: "p1", name: "Mix", uri: "spotify:playlist:p1", images: nil, tracks: nil))
        try await waitUntil { vc.debugRowCount == 2 }
        vc.showError("Failed")
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 1)
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugBannerText.isEmpty)

        vc.clearLibraryCache()
        vc.debugEnterAlbum(SpotifyAlbum(id: "a", uri: "spotify:album:a", name: "Album", artists: nil, images: nil))
        try await waitUntil { vc.debugRowCount == 2 }
        vc.showError("Failed")
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 1)
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugBannerText.isEmpty)

        vc.clearLibraryCache()
        vc.debugEnterArtist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        try await waitUntil { vc.debugRowCount == 3 }
        vc.showError("Failed")
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 2)
        try await waitUntil { vc.debugRowCount == 4 }
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func successfulPartialArtistLoadClearsStaleErrorBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/artists/ar1/top-tracks" {
                let failure = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (failure, Data("failed".utf8))
            }
            if url.path == "/v1/artists/ar1/albums" {
                return (response, Data(#"{"items":[{"id":"al1","name":"Album One"}],"next":null}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugEnterArtist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        vc.showError("Failed")
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func loadMoreArtistAlbumsDoesNotDuplicateInitialPageWhileArtistIsLoading() async throws {
        let gate = DispatchSemaphore(value: 0)
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[]}"#.utf8))
            case "/v1/artists/ar1/albums":
                return (response, Data(#"{"items":[{"id":"al1","name":"Album One"}],"next":null}"#.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        PopoverMockURLProtocol.hold(path: "/v1/artists/ar1/albums", until: gate)
        let (vc, session) = makeController()
        defer {
            gate.signal()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugEnterArtist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/artists/ar1/albums" }
        }
        // Triggering row layout / pagination while initial artist load is in flight
        // must not fire a duplicate offset=0 albums fetch.
        vc.debugLoadMoreForCurrentViewIfNeeded(row: 0)
        gate.signal()

        try await waitUntil { vc.debugRowCount == 3 }
        let albumRequests = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/artists/ar1/albums" }
        #expect(albumRequests.count == 1)
        #expect(vc.debugRowAlbumIDs() == ["al1"])
    }

    @Test func albumSubtitleUsesArtistNameForSearchResultsInsideArtistDetail() async throws {
        let artistAlbum = #"{"items":[{"id":"al1","name":"Discovery","release_date":"2001-03-12","album_type":"album","artists":[{"name":"Daft Punk"}]}],"next":null}"#
        let searchBody = #"{"albums":{"items":[{"id":"s1","name":"Search Album","release_date":"2020-05-01","album_type":"album","artists":[{"name":"Another Artist"}]}]}}"#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[]}"#.utf8))
            case "/v1/artists/ar1/albums":
                return (response, Data(artistAlbum.utf8))
            case "/v1/search":
                return (response, Data(searchBody.utf8))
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

        vc.debugEnterArtist(SpotifyArtist(id: "ar1", uri: "spotify:artist:ar1", name: "Daft Punk", images: nil))
        try await waitUntil { vc.debugRowCount == 3 }
        #expect(vc.debugRowTrailingText(at: 2) == "2001 · Album")

        vc.debugSetSearchText("search")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }
        #expect(vc.debugRowTrailingText(at: 1) == "Another Artist")
    }

    @Test func cancelScrubbingResetsStuckDragOnTrackChangeAndClose() throws {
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
        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:a", title: "Track", artist: "Artist",
                                          album: "", artworkURL: "", durationMs: 120_000))
        vc.setPlaybackState(.playing, positionMs: 0, durationMs: 120_000)
        vc.view.layoutSubtreeIfNeeded()
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let slider = try #require(dock.descendant(TickScrubberView.self))
        func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            let point = slider.convert(NSPoint(x: x, y: slider.bounds.midY), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                   clickCount: 1, pressure: 1))
        }

        slider.mouseDown(with: try mouse(.leftMouseDown, x: slider.bounds.maxX))
        #expect(slider.isDragging)
        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:b", title: "Next", artist: "Artist",
                                          album: "", artworkURL: "", durationMs: 90_000))
        #expect(!slider.isDragging)

        vc.setPlaybackState(.playing, positionMs: 0, durationMs: 90_000)
        slider.mouseDown(with: try mouse(.leftMouseDown, x: slider.bounds.midX))
        #expect(slider.isDragging)
        vc.handlePopoverClosed()
        #expect(!slider.isDragging)
    }

    @Test func showMainResumesProgressTimerAfterOnboarding() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:a", title: "Track", artist: "Artist",
                                          album: "", artworkURL: "", durationMs: 200_000))
        vc.setPlaybackState(.playing, positionMs: 10_000, durationMs: 200_000)
        vc.showOnboarding()
        vc.debugAdvanceClock(by: 30)
        #expect((10_000..<11_000).contains(vc.debugCurrentPositionMs))

        vc.showMain()
        #expect(vc.debugCurrentPositionMs >= 40_000)
        let resumedAt = vc.debugCurrentPositionMs
        try await waitUntil { vc.debugCurrentPositionMs > resumedAt }
    }

    @Test func clearOnboardingFieldsEmptiesBothSetupFields() {
        let (vc, session) = makeController()
        defer { session.invalidateAndCancel() }
        vc.prefillClientID("client-id")
        vc.prefillSoloistKey("soloist-key")
        #expect(vc.view.descendant(NSTextField.self) { $0.isEditable && $0.stringValue == "client-id" } != nil)
        #expect(vc.view.descendant(NSSecureTextField.self) { $0.stringValue == "soloist-key" } != nil)

        vc.clearOnboardingFields()
        #expect(vc.view.descendant(NSTextField.self) { $0.isEditable && $0.stringValue == "client-id" } == nil)
        #expect(vc.view.descendant(NSSecureTextField.self) { $0.stringValue == "soloist-key" } == nil)
    }

    @Test func trackRowUsesCachedThumbnailImmediatelyWithoutRefetching() async throws {
        let png = try ArtworkCacheTests.makePNGData(width: 240, height: 240)
        let imageRequests = PopoverTestCounter()
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.host == "images.example" {
                imageRequests.increment()
                return (response, png)
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PopoverMockURLProtocol.self]
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        let cache = ArtworkCache(session: session)
        defer {
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        let artworkURL = try #require(URL(string: "https://images.example/cover"))
        _ = try #require(await cache.image(for: artworkURL, maxPixelSize: 80))
        #expect(cache.cachedImage(for: artworkURL, maxPixelSize: 80) != nil)
        let requestsAfterWarmup = imageRequests.count

        let row = TrackRowView(frame: NSRect(x: 0, y: 0, width: 300, height: TrackRowView.rowHeight))
        row.configure(title: "Song", subtitle: "Artist", style: .album, artworkURL: artworkURL, cache: cache)
        // Cache hit is applied synchronously: no placeholder and no async fetch.
        #expect(row.debugThumbnail != nil)
        #expect(row.debugThumbnail?.size.width == 80)
        #expect(imageRequests.count == requestsAfterWarmup)
    }
}
