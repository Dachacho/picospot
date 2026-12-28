import AppKit
import Foundation
import Testing
@testable import PicoSpot

extension PopoverBehaviorTests {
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
        try await Task.sleep(for: .milliseconds(35))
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
        #expect(vc.debugMenu(for: 7).items.map(\.title) == ["View Tracks", "Play Album", "Save Album", "Copy Spotify Link"])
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
            actions.onPlayTrack = { track, contextURI, uris, _, _ in played = (track, contextURI, uris) }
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

    @Test func spacebarPlaysWhenSearchIsEmptyEvenWithSearchFocusedAndTypesSpaceWhenQueryExists() throws {
        var plays = 0
        let (vc, session) = makeController(configure: { $0.onPlayPause = { plays += 1 } })
        let window = makeWindow(for: vc)
        defer {
            window.close()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }

        window.makeKeyAndOrderFront(nil)
        vc.focusSearch()
        #expect(vc.debugSearchHasFocus)
        #expect(vc.debugSearchFieldText.isEmpty)

        let space = try makeKeyEvent(keyCode: 49, characters: " ")
        #expect(vc.debugHandleKeyDown(space) == nil)
        #expect(plays == 1)

        vc.debugSetSearchText("daft")
        #expect(vc.debugSearchHasFocus)
        #expect(vc.debugHandleKeyDown(space) === space)
        #expect(plays == 1)
    }

    @Test func selectedFirstRowResetsScrollToTopAcrossListViewChanges() async throws {
        let playlists = (1...30).map { #"{"id":"p\#($0)","name":"Playlist \#($0)"}"# }.joined(separator: ",")
        let liked = (1...30).map {
            #"{"track":{"id":"l\#($0)","uri":"spotify:track:l\#($0)","name":"Liked \#($0)","duration_ms":1000}}"#
        }.joined(separator: ",")
        let albumTracks = (1...30).map {
            #"{"id":"a\#($0)","uri":"spotify:track:a\#($0)","name":"Album \#($0)","duration_ms":1000}"#
        }.joined(separator: ",")
        let searchTracks = (1...10).map {
            #"{"id":"s\#($0)","uri":"spotify:track:s\#($0)","name":"Search \#($0)","duration_ms":1000}"#
        }.joined(separator: ",")
        let searchBody = #"{"tracks":{"items":[\#(searchTracks)]}}"#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/playlists":
                return (response, Data(#"{"items":[\#(playlists)],"next":null}"#.utf8))
            case "/v1/me/tracks":
                return (response, Data(#"{"items":[\#(liked)],"next":null}"#.utf8))
            case "/v1/albums/a/tracks":
                return (response, Data(#"{"items":[\#(albumTracks)],"next":null}"#.utf8))
            case "/v1/search":
                return (response, Data(searchBody.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        let (vc, session) = makeController()
        let window = makeWindow(for: vc)
        defer {
            window.close()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .playlists)
        try await waitUntil { vc.debugRowCount == 30 }
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 30 }
        vc.switchLibrary(to: .playlists)
        vc.view.layoutSubtreeIfNeeded()
        #expect(vc.debugRowCount == 30)

        vc.debugScrollTo(y: 260)
        #expect(vc.debugScrollOriginY > 0)
        vc.switchLibrary(to: .liked)
        #expect(vc.debugScrollOriginY == 0)

        vc.debugScrollTo(y: 260)
        #expect(vc.debugScrollOriginY > 0)
        vc.debugSetSearchText("search")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 8 && vc.debugStatusText.isEmpty }
        #expect(vc.debugScrollOriginY == 0)

        vc.debugScrollTo(y: 260)
        #expect(vc.debugScrollOriginY > 0)
        vc.debugEnterAlbum(SpotifyAlbum(id: "a", uri: "spotify:album:a", name: "Album", artists: nil, images: nil))
        try await waitUntil { vc.debugRowCount == 31 }
        #expect(vc.debugScrollOriginY == 0)
    }

    @Test func closingPopoverDuringSearchPurgesSearchButKeepsLikedLibraryDestination() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }

        vc.handlePopoverClosed()
        #expect(!vc.debugIsSearching)
        #expect(vc.debugSearchFieldText.isEmpty)
        #expect(vc.debugRowCount == 0)
        #expect(vc.debugLibraryDestination == .liked)

        vc.handlePopoverWillShow()
        #expect(!vc.debugIsSearching)
        #expect(vc.debugSearchFieldText.isEmpty)
        #expect(vc.debugLibraryDestination == .liked)
        #expect(vc.debugRowCount == 1)
        vc.clearLibraryCache()
        #expect(vc.debugLibraryDestination == .home)
    }

    @Test func closingPopoverDuringSearchPreservesPlaylistDetail() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.debugEnterPlaylist(SpotifyPlaylist(id: "p", name: "Mix", uri: "spotify:playlist:p", images: nil, tracks: nil))
        try await waitUntil { vc.debugRowCount == 2 }
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }

        vc.handlePopoverClosed()
        #expect(!vc.debugIsSearching)
        #expect(vc.debugSearchFieldText.isEmpty)
        #expect(vc.debugRowCount == 0)
        #expect(vc.debugIsInPlaylistDetail)

        vc.handlePopoverWillShow()
        #expect(vc.debugIsInPlaylistDetail)
        #expect(vc.debugLibraryDestination == .home)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(!vc.debugIsSearching)
        #expect(vc.debugSearchFieldText.isEmpty)
    }

    @Test func queueRefreshesOnTrackChangeWithoutClearingRowsUntilNewDataArrives() async throws {
        let queueCalls = PopoverTestCounter()
        let gate = DispatchSemaphore(value: 0)
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/queue" {
                let call = queueCalls.increment()
                if call == 1 {
                    return (response, Data(#"{"queue":[{"id":"q1","uri":"spotify:track:q1","name":"First","duration_ms":1000}]}"#.utf8))
                }
                _ = gate.wait(timeout: .now() + 5)
                return (response, Data(#"{"queue":[{"id":"q2","uri":"spotify:track:q2","name":"Second","duration_ms":1000},{"id":"q1","uri":"spotify:track:q1","name":"First","duration_ms":1000}]}"#.utf8))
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
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugSnapshotCount == 1 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:q1"])

        let first = EngineTrack(uri: "spotify:track:n1", title: "Now", artist: "", album: "",
                                artworkURL: "", durationMs: 1000)
        vc.setNowPlayingTrack(first)
        #expect(vc.debugRowTrackURIs() == ["spotify:track:q1"])
        try await waitUntil { queueCalls.count == 2 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:q1"])

        gate.signal()
        try await waitUntil { vc.debugRowTrackURIs().count == 2 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:q2", "spotify:track:q1"])

        vc.setNowPlayingTrack(first)
        try await Task.sleep(for: .milliseconds(15))
        #expect(queueCalls.count == 2)
    }

    @Test func refreshQueueIfVisibleOnlyReloadsVisibleQueueDestination() async throws {
        let queueCalls = PopoverTestCounter()
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/queue" {
                _ = queueCalls.increment()
                return (response, Data(#"{"queue":[{"id":"q1","uri":"spotify:track:q1","name":"First","duration_ms":1000}]}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugSnapshotCount == 1 }
        #expect(queueCalls.count == 1)

        vc.refreshQueueIfVisible()
        try await Task.sleep(for: .milliseconds(15))
        #expect(queueCalls.count == 1)

        vc.handlePopoverWillShow()
        vc.refreshQueueIfVisible()
        try await waitUntil { queueCalls.count == 2 }
        try await waitUntil { !vc.debugSnapshotTaskActive }
        #expect(queueCalls.count == 2)

        vc.debugSetSearchText("album")
        #expect(vc.debugIsSearching)
        vc.refreshQueueIfVisible()
        try await Task.sleep(for: .milliseconds(15))
        #expect(queueCalls.count == 2)

        vc.debugSetSearchText("")
        vc.switchLibrary(to: .liked)
        vc.refreshQueueIfVisible()
        try await Task.sleep(for: .milliseconds(15))
        #expect(queueCalls.count == 2)
    }

    @Test func libraryMenuAdvertisesCommandNumberShortcuts() {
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
        let menu = vc.debugLibraryMenu()
        #expect(menu.items.map(\.title) == ["Home", "Playlists", "Liked Songs", "Liked Albums", "Up Next", "Recently Played"])
        for (index, item) in menu.items.enumerated() {
            #expect(item.keyEquivalent == String(index + 1))
            #expect(item.keyEquivalentModifierMask.contains(.command))
            #expect(item.tag == index)
        }
    }

    @Test func contextMenuLikedStateUpdatesImmediatelyAndClearsOnSignOut() async throws {
        let trackOne = #"{"id":"t1","uri":"spotify:track:t1","name":"One","duration_ms":1000}"#
        let trackTwo = #"{"id":"t2","uri":"spotify:track:t2","name":"Two","duration_ms":1000}"#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/tracks":
                return (response, Data(#"{"items":[{"track":\#(trackOne)}],"next":null}"#.utf8))
            case "/v1/me/player/queue":
                return (response, Data(#"{"queue":[\#(trackOne),\#(trackTwo)]}"#.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        var callbackLog: [String] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onLikeTrack = { track, _ in callbackLog.append("like:" + track.uri) }
            actions.onUnlikeTrack = { track, _ in callbackLog.append("unlike:" + track.uri) }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugKnownSavedTrackURIs == ["spotify:track:t1"])
        #expect(vc.debugKnownUnsavedTrackURIs.isEmpty)

        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugRowCount == 2 }
        #expect(vc.debugRowTrackURIs() == ["spotify:track:t1", "spotify:track:t2"])
        #expect(vc.debugMenu(for: 0).item(at: 2)?.title == "Remove from Liked Songs")
        #expect(vc.debugMenu(for: 1).item(at: 2)?.title == "Like Song")

        vc.debugMenu(for: 0).performActionForItem(at: 2)
        #expect(callbackLog == ["unlike:spotify:track:t1"])
        #expect(vc.debugKnownUnsavedTrackURIs.contains("spotify:track:t1"))
        #expect(!vc.debugKnownSavedTrackURIs.contains("spotify:track:t1"))
        #expect(vc.debugMenu(for: 0).item(at: 2)?.title == "Like Song")

        vc.debugMenu(for: 1).performActionForItem(at: 2)
        #expect(callbackLog == ["unlike:spotify:track:t1", "like:spotify:track:t2"])
        #expect(vc.debugKnownSavedTrackURIs.contains("spotify:track:t2"))
        #expect(vc.debugMenu(for: 1).item(at: 2)?.title == "Remove from Liked Songs")

        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:t1", title: "One", artist: "", album: "",
                                          artworkURL: "", durationMs: 1000))
        vc.setLiked(false)
        #expect(vc.debugKnownUnsavedTrackURIs.contains("spotify:track:t1"))
        #expect(vc.debugMenu(for: 0).item(at: 2)?.title == "Like Song")
        vc.setLiked(true)
        #expect(vc.debugKnownSavedTrackURIs.contains("spotify:track:t1"))
        #expect(vc.debugMenu(for: 0).item(at: 2)?.title == "Remove from Liked Songs")

        vc.clearLibraryCache()
        #expect(vc.debugKnownSavedTrackURIs.isEmpty)
        #expect(vc.debugKnownUnsavedTrackURIs.isEmpty)
        #expect(vc.debugLibraryDestination == .home)
    }

    @Test func failedLikeActionOnNonCurrentTrackRollsBackOptimisticState() async throws {
        let trackTwo = #"{"id":"t2","uri":"spotify:track:t2","name":"Two","duration_ms":1000}"#
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/player/queue" {
                return (response, Data(#"{"queue":[\#(trackTwo)]}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        var likeCalls: [String] = []
        let (vc, session) = makeController(configure: { actions in
            actions.onLikeTrack = { track, completion in
                likeCalls.append(track.uri)
                completion(false)
            }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugMenu(for: 0).item(at: 2)?.title == "Like Song")

        vc.debugMenu(for: 0).performActionForItem(at: 2)
        #expect(likeCalls == ["spotify:track:t2"])
        #expect(!vc.debugKnownSavedTrackURIs.contains("spotify:track:t2"))
        #expect(vc.debugKnownUnsavedTrackURIs.contains("spotify:track:t2"))
        #expect(vc.debugMenu(for: 0).item(at: 2)?.title == "Like Song")
    }
}
