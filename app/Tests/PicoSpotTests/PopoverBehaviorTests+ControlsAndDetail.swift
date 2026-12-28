import AppKit
import Foundation
import Testing
@testable import PicoSpot

extension PopoverBehaviorTests {
    // MARK: Pass 2 — visible Shuffle/Repeat

    @Test func nowPlayingShowsAndTogglesShuffleAndRepeatControls() {
        let view = NowPlayingView(frame: NSRect(x: 0, y: 0, width: 340, height: NowPlayingView.height))
        var shuffleToggles = 0
        var repeatCycles = 0
        view.onToggleShuffle = { shuffleToggles += 1 }
        view.onCycleRepeat = { repeatCycles += 1 }

        #expect(view.debugShuffleFrame == NSRect(x: 8, y: 92, width: 30, height: 30))
        #expect(view.debugRepeatFrame == NSRect(x: 40, y: 92, width: 30, height: 30))

        // Disabled with no track.
        view.debugClickShuffle()
        view.debugClickRepeat()
        #expect(shuffleToggles == 0)
        #expect(repeatCycles == 0)

        view.setTrack(EngineTrack(
            uri: "spotify:track:t",
            title: "Nights",
            artist: "Frank Ocean",
            album: "Blonde",
            artworkURL: "",
            durationMs: 307_000
        ))
        view.setShuffleRepeat(shuffle: false, repeatMode: .off)
        #expect(!view.debugShuffleOn)
        #expect(view.debugRepeatMode == .off)
        #expect(view.debugShuffleTooltip == "Shuffle: Off")
        #expect(view.debugShuffleAccessibility == "Shuffle: Off")
        #expect(view.debugRepeatTooltip == "Repeat: Off")
        #expect(view.debugRepeatAccessibility == "Repeat: Off")
        #expect(view.debugRepeatSymbolName == "repeat")
        #expect(!view.debugShuffleShowsActiveTint)
        #expect(!view.debugRepeatShowsActiveTint)

        view.debugClickShuffle()
        view.debugClickRepeat()
        #expect(shuffleToggles == 1)
        #expect(repeatCycles == 1)

        view.setShuffleRepeat(shuffle: true, repeatMode: .context)
        #expect(view.debugShuffleOn)
        #expect(view.debugRepeatMode == .context)
        #expect(view.debugShuffleTooltip == "Shuffle: On")
        #expect(view.debugShuffleAccessibility == "Shuffle: On")
        #expect(view.debugRepeatTooltip == "Repeat: Context")
        #expect(view.debugRepeatAccessibility == "Repeat: Context")
        #expect(view.debugRepeatSymbolName == "repeat")
        #expect(view.debugShuffleShowsActiveTint)
        #expect(view.debugRepeatShowsActiveTint)

        view.setShuffleRepeat(shuffle: true, repeatMode: .track)
        #expect(view.debugRepeatMode == .track)
        #expect(view.debugRepeatTooltip == "Repeat: Track")
        #expect(view.debugRepeatAccessibility == "Repeat: Track")
        #expect(view.debugRepeatSymbolName == "repeat.1")
        #expect(view.debugRepeatShowsActiveTint)
    }

    @Test func popoverWiresNowPlayingShuffleRepeatControlsAndSyncsState() {
        var shuffleCalls = 0
        var repeatCalls = 0
        let (vc, session) = makeController(configure: { actions in
            actions.onToggleShuffle = { shuffleCalls += 1 }
            actions.onCycleRepeat = { repeatCalls += 1 }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }

        vc.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:t",
            title: "Nights",
            artist: "Frank Ocean",
            album: "Blonde",
            artworkURL: "",
            durationMs: 307_000
        ))
        vc.setShuffleRepeat(shuffle: true, repeatMode: .track)
        #expect(vc.debugNowPlayingShuffleOn)
        #expect(vc.debugNowPlayingRepeatMode == .track)
        #expect(vc.debugNowPlayingShuffleTooltip == "Shuffle: On")
        #expect(vc.debugNowPlayingRepeatTooltip == "Repeat: Track")
        #expect(vc.debugNowPlayingRepeatSymbol == "repeat.1")

        vc.debugClickNowPlayingShuffle()
        vc.debugClickNowPlayingRepeat()
        #expect(shuffleCalls == 1)
        #expect(repeatCalls == 1)
    }

    // MARK: Pass 2 — Device switcher

    @Test func actionsPanelIncludesSwitchDeviceRowAndRequestsDismiss() {
        let panel = ActionsPanelView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        #expect(panel.debugPanelHeight == 274)
        #expect(panel.debugRowCount == 6)
        #expect(panel.debugRowTitles == [
            "Like song", "Shuffle", "Repeat", "Volume", "Switch Device…", "App menu…",
        ])
        #expect(panel.debugRowSymbols[4] == "hifispeaker")

        var dismissed = 0
        var devicesOpened = 0
        var appMenuOpened = 0
        panel.onDismiss = { dismissed += 1 }
        panel.onOpenDevices = { devicesOpened += 1 }
        panel.onOpenAppMenu = { appMenuOpened += 1 }

        for _ in 0..<4 {
            panel.moveSelection(by: 1)
        }
        #expect(panel.debugSelectedIndex == 4)
        panel.activateSelected()
        #expect(dismissed == 1)
        #expect(devicesOpened == 1)
        #expect(appMenuOpened == 0)
    }

    @Test func deviceMenuListsDevicesAndTransfersPlaybackWithInfoBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch (request.httpMethod, url.path) {
            case ("GET", "/v1/me/player/devices"):
                let body = """
                {"devices":[
                  {"id":"d1","is_active":true,"is_restricted":false,"name":"Desk","type":"Computer"},
                  {"id":"d2","is_active":false,"name":"Phone","type":"Smartphone"},
                  {"id":"d3","is_active":false,"is_restricted":true,"name":"Locked","type":"Speaker"}
                ]}
                """
                return (response, Data(body.utf8))
            case ("PUT", "/v1/me/player"):
                let created = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!
                return (created, Data())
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

        let menu = try #require(await vc.debugFetchDeviceMenu())
        #expect(menu.items.map(\.title) == [
            "Desk (Computer)", "Phone (Smartphone)", "Locked (Speaker)",
        ])
        #expect(menu.item(at: 0)?.state == .on)
        #expect(menu.item(at: 1)?.state == .off)
        #expect(menu.item(at: 0)?.isEnabled == true)
        #expect(menu.item(at: 2)?.isEnabled == false)

        vc.handlePopoverWillShow()
        menu.performActionForItem(at: 0)
        try await waitUntil { vc.debugBannerText == "Connecting to Desk…" }
        #expect(!vc.debugBannerIsError)

        let transferRequest = try #require(PopoverMockURLProtocol.requests.last(where: {
            $0.httpMethod == "PUT" && $0.url?.path == "/v1/me/player"
        }))
        let body = try #require(transferRequest.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["device_ids"] as? [String] == ["d1"])
        #expect(json["play"] as? Bool == true)
    }

    @Test func deviceTransferWhilePopoverClosedDoesNotShowBanner() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch (request.httpMethod, url.path) {
            case ("GET", "/v1/me/player/devices"):
                let body = #"{"devices":[{"id":"d1","is_active":false,"name":"Desk","type":"Computer"}]}"#
                return (response, Data(body.utf8))
            case ("PUT", "/v1/me/player"):
                let created = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!
                return (created, Data())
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

        let successMenu = try #require(await vc.debugFetchDeviceMenu())
        successMenu.performActionForItem(at: 0)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.httpMethod == "PUT" && $0.url?.path == "/v1/me/player" }
        }
        try await Task.sleep(for: .milliseconds(15))
        #expect(vc.debugBannerText.isEmpty)

        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("GET", "/v1/me/player/devices"):
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = #"{"devices":[{"id":"d1","is_active":false,"name":"Desk","type":"Computer"}]}"#
                return (response, Data(body.utf8))
            case ("PUT", "/v1/me/player"):
                let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"error":{"status":500,"message":"Transfer failed"}}"#.utf8))
            default:
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        let failureMenu = try #require(await vc.debugFetchDeviceMenu())
        failureMenu.performActionForItem(at: 0)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.httpMethod == "PUT" && $0.url?.path == "/v1/me/player" }
        }
        try await Task.sleep(for: .milliseconds(15))
        #expect(vc.debugBannerText.isEmpty)
    }

    @Test func deviceMenuShowsEmptyItemAndSurfacesFetchFailure() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            if url.path == "/v1/me/player/devices" {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"devices":[]}"#.utf8))
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        let emptyMenu = try #require(await vc.debugFetchDeviceMenu())
        #expect(emptyMenu.items.count == 1)
        #expect(emptyMenu.item(at: 0)?.title == "No Connect devices found")
        #expect(emptyMenu.item(at: 0)?.isEnabled == false)

        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":{"status":500,"message":"Devices unavailable"}}"#.utf8))
        }
        let failedMenu = await vc.debugFetchDeviceMenu()
        #expect(failedMenu == nil)
        #expect(vc.debugBannerIsError)
        #expect(vc.debugBannerText == "Spotify couldn't complete that request. Please try again.")
    }

    // MARK: Pass 2 — Track context menu & Now Playing artist link

    @Test func trackContextMenuAddsGoToArtistAndGoToAlbum() async throws {
        let track = """
        {"id":"t","uri":"spotify:track:t","name":"One More Time","duration_ms":1000,
         "artists":[{"id":"ar1","uri":"spotify:artist:ar1","name":"Daft Punk"}],
         "album":{"id":"al1","uri":"spotify:album:al1","name":"Discovery",
                  "release_date":"2001-03-12","album_type":"album"}}
        """
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/player/queue":
                return (response, Data(#"{"queue":[\#(track)]}"#.utf8))
            case "/v1/artists/ar1/top-tracks":
                return (response, Data(#"{"tracks":[]}"#.utf8))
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

        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugRowCount == 1 }
        let menu = vc.debugMenu(for: 0)
        #expect(menu.items.map(\.title) == [
            "Play", "Add to Queue", "Like Song", "Go to Artist", "Go to Album", "Copy Spotify Link",
        ])

        menu.performActionForItem(at: 3)
        #expect(vc.debugIsInArtistDetail)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/artists/ar1/top-tracks" }
        }

        vc.clearLibraryCache()
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugRowCount == 1 }
        let albumMenu = vc.debugMenu(for: 0)
        albumMenu.performActionForItem(at: 4)
        #expect(vc.debugIsInAlbumDetail)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/albums/al1/tracks" }
        }
        try await Task.sleep(for: .milliseconds(10))
    }

    @Test func nowPlayingArtistLabelIsClickableOnlyWithArtistTrack() {
        let view = NowPlayingView(frame: NSRect(x: 0, y: 0, width: 340, height: NowPlayingView.height))
        var clicks = 0
        view.onClickArtist = { clicks += 1 }

        #expect(!view.debugArtistClickable)
        view.debugClickArtist()
        #expect(clicks == 0)

        view.setTrack(EngineTrack(
            uri: "spotify:track:t",
            title: "Nights",
            artist: "Frank Ocean, Feature",
            album: "Blonde",
            artworkURL: "",
            durationMs: 307_000
        ))
        #expect(view.debugArtistClickable)
        view.debugClickArtist()
        #expect(clicks == 1)

        view.setTrack(EngineTrack(
            uri: "spotify:track:t2",
            title: "Instrumental",
            artist: "   ",
            album: "",
            artworkURL: "",
            durationMs: 1000
        ))
        #expect(!view.debugArtistClickable)
        view.debugClickArtist()
        #expect(clicks == 1)
    }

    @Test func nowPlayingArtistClickSearchesPrimaryArtistAndOpensExactMatch() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                let body = """
                {"artists":{"items":[
                  {"id":"ar-tribute","name":"Artist One Tribute"},
                  {"id":"ar-exact","name":"Artist One"}
                ]}}
                """
                return (response, Data(body.utf8))
            }
            if url.path.hasSuffix("/top-tracks") {
                return (response, Data(#"{"tracks":[]}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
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
        #expect(vc.debugNowPlayingArtistClickable)
        vc.debugClickNowPlayingArtist()
        try await waitUntil { vc.debugIsInArtistDetail }
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/artists/ar-exact/top-tracks" }
        }
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/artists/ar-exact/albums" }
        }
        try await Task.sleep(for: .milliseconds(10))

        let searchRequests = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/search" }
        let lastSearch = try #require(searchRequests.last)
        let components = try #require(lastSearch.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        #expect(components.queryItems?.first(where: { $0.name == "q" })?.value == "Artist One")
        #expect(components.queryItems?.first(where: { $0.name == "type" })?.value == "track,album,artist,playlist")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "10")
    }

    @Test func nowPlayingArtistClickFallsBackToPopulatedSearchWithoutArtistID() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                return (response, Data(#"{"artists":{"items":[{"name":"Artist One"}]}}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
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
            vc.debugIsSearching && vc.debugRowCount == 2
                && vc.debugSearchFieldText == "Artist One"
                && vc.debugRowTitleText(at: 1) == "Artist One"
        }
        #expect(!vc.debugIsInArtistDetail)
        #expect(vc.debugSelectedRow == 1)

        let searchRequests = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/search" }
        #expect(searchRequests.count == 2)
        for request in searchRequests {
            let components = try #require(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            #expect(components.queryItems?.first(where: { $0.name == "q" })?.value == "Artist One")
        }
    }

    // MARK: Pass 2 — Search playlists, album metadata, artist album pagination

    @Test func searchShowsUpToFourPlaylists() async throws {
        let playlists = (1...5).map {
            #"{"id":"p\#($0)","uri":"spotify:playlist:p\#($0)","name":"Playlist \#($0)","tracks":{"total":\#($0)}}"#
        }.joined(separator: ",")
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                return (response, Data(#"{"playlists":{"items":[\#(playlists)]}}"#.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.debugSetSearchText("playlist")
        try await waitUntil { vc.debugRowCount == 5 }
        #expect(vc.debugRowTitleText(at: 1) == "Playlist 1")
        #expect(vc.debugRowTrailingText(at: 1) == "1 track")
        #expect(vc.debugRowTitleText(at: 4) == "Playlist 4")
        #expect(vc.debugMenu(for: 1).items.map(\.title) == [
            "Open Playlist", "Play Playlist", "Copy Spotify Link",
        ])
    }

    @Test func playlistOpenedFromSearchRestoresSearchOnEscapeOrLeftArrow() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/search" {
                let body = #"{"playlists":{"items":[{"id":"p1","uri":"spotify:playlist:p1","name":"Mix One"}]}}"#
                return (response, Data(body.utf8))
            }
            if url.path == "/v1/playlists/p1/items" {
                let body = #"{"items":[{"track":{"id":"t","uri":"spotify:track:t","name":"Track","duration_ms":1000}}],"next":null}"#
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

        vc.debugSetSearchText("mix")
        try await waitUntil { vc.debugRowCount == 2 }
        let enter = try makeKeyEvent(keyCode: 36)
        for key: UInt16 in [53, 123] {
            vc.debugHandleKeyDown(enter)
            #expect(vc.debugIsInPlaylistDetail)
            try await waitUntil {
                vc.debugIsInPlaylistDetail && vc.debugRowCount == 2 && !vc.debugIsSearching
            }
            vc.debugHandleKeyDown(try makeKeyEvent(keyCode: key))
            #expect(!vc.debugIsInPlaylistDetail)
            #expect(vc.debugIsSearching)
            #expect(vc.debugSearchFieldText == "mix")
            #expect(vc.debugRowCount == 2)
            #expect(vc.debugSelectedRow == 1)
        }
    }

    @Test func artistAlbumsPaginateAndShowReleaseMetadataWhileInArtistDetail() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/artists/ar1/top-tracks":
                let body = #"{"tracks":[{"id":"t1","uri":"spotify:track:t1","name":"Popular","duration_ms":1000}]}"#
                return (response, Data(body.utf8))
            case "/v1/artists/ar1/albums":
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let offset = components?.queryItems?.first(where: { $0.name == "offset" })?.value ?? "0"
                if offset == "0" {
                    let body = """
                    {"items":[
                      {"id":"al1","name":"Album One","release_date":"2024-03-01","album_type":"album","artists":[{"name":"Daft Punk"}]},
                      {"id":"al2","name":"Single Two","release_date":"2022-01-01","album_type":"single"}
                    ],"next":"https://api.spotify.com/v1/artists/ar1/albums?offset=2"}
                    """
                    return (response, Data(body.utf8))
                }
                let body = """
                {"items":[
                  {"id":"al3","name":"Album Three","release_date":"2020-05-01","album_type":"album"},
                  {"id":"al4","name":"Album Four","release_date":"2019-05-01","album_type":"album"}
                ],"next":null}
                """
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
        try await waitUntil { vc.debugRowCount == 6 }
        // back, Popular header, track, Albums header, 2 albums.
        #expect(vc.debugRowTrailingText(at: 4) == "2024 · Album")
        #expect(vc.debugRowTrailingText(at: 5) == "2022 · Single")

        vc.debugLoadMoreForCurrentViewIfNeeded(row: 5)
        try await waitUntil { vc.debugRowCount == 8 }
        #expect(vc.debugRowTrailingText(at: 6) == "2020 · Album")
        #expect(vc.debugRowTrailingText(at: 7) == "2019 · Album")

        vc.debugLoadMoreForCurrentViewIfNeeded(row: 7)
        try await Task.sleep(for: .milliseconds(15))
        let albumRequests = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/artists/ar1/albums" }
        let offsets = albumRequests.map { request in
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value ?? ""
        }
        let limits = albumRequests.map { request in
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "limit" })?.value ?? ""
        }
        #expect(offsets == ["0", "2"])
        #expect(limits == ["10", "10"])
    }

    // MARK: Pass 2 — Optimistic playback feedback

    @Test func activatingTrackShowsImmediateLoadingState() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/tracks" {
                let body = #"{"items":[{"track":{"id":"t","uri":"spotify:track:t","name":"Track","duration_ms":1000}}],"next":null}"#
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
        try await waitUntil { vc.debugRowCount == 1 }
        #expect(vc.debugNowPlayingPlaybackState == .stopped)

        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        #expect(vc.debugNowPlayingPlaybackState == .loading)
    }

    @Test func failedTrackActivationRestoresPreviousPlaybackState() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path == "/v1/me/tracks" {
                let body = #"{"items":[{"track":{"id":"t","uri":"spotify:track:t","name":"Track","duration_ms":1000}}],"next":null}"#
                return (response, Data(body.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
        }
        var failPlayback: (() -> Void)?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { _, _, _, _, onFailure in failPlayback = onFailure }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.setPlaybackState(.paused, positionMs: 0, durationMs: 1000)
        #expect(vc.debugNowPlayingPlaybackState == .paused)

        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        #expect(vc.debugNowPlayingPlaybackState == .loading)

        let failure = try #require(failPlayback)
        failure()
        #expect(vc.debugNowPlayingPlaybackState == .paused)
    }

    @Test func slowLikedSongsDoesNotOverwritePlaylistOpenedFromSearch() async throws {
        let gate = DispatchSemaphore(value: 0)
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/tracks":
                let body = #"{"items":[{"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}}],"next":null}"#
                return (response, Data(body.utf8))
            case "/v1/search":
                let body = #"{"playlists":{"items":[{"id":"pl9","name":"Search Mix","items":{"total":1}}]}}"#
                return (response, Data(body.utf8))
            case "/v1/playlists/pl9/items":
                let body = #"{"items":[{"item":{"id":"p1","uri":"spotify:track:p1","name":"Playlist Track","duration_ms":1000}}],"next":null}"#
                return (response, Data(body.utf8))
            default:
                return (response, Data(#"{"items":[],"next":null}"#.utf8))
            }
        }
        PopoverMockURLProtocol.hold(path: "/v1/me/tracks", until: gate)
        let (vc, session) = makeController()
        defer {
            gate.signal()
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.switchLibrary(to: .liked)
        try await waitUntil {
            PopoverMockURLProtocol.requests.contains { $0.url?.path == "/v1/me/tracks" }
        }
        vc.debugSetSearchText("mix")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        try await waitUntil {
            vc.debugIsInPlaylistDetail && vc.debugRowTrackURIs() == ["spotify:track:p1"]
        }

        gate.signal()
        try await waitUntil { vc.debugKnownSavedTrackURIs.contains("spotify:track:l1") }
        #expect(vc.debugIsInPlaylistDetail)
        #expect(vc.debugRowTrackURIs() == ["spotify:track:p1"])
    }

    @Test func playlistOpenedFromSearchWorksWhenUnderlyingLibraryIsLikedSongs() async throws {
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch url.path {
            case "/v1/me/tracks":
                let body = #"{"items":[{"track":{"id":"l1","uri":"spotify:track:l1","name":"Liked One","duration_ms":1000}}],"next":null}"#
                return (response, Data(body.utf8))
            case "/v1/search":
                let body = #"{"playlists":{"items":[{"id":"pl9","name":"Search Mix","items":{"total":1}}]}}"#
                return (response, Data(body.utf8))
            case "/v1/playlists/pl9/items":
                let body = #"{"items":[{"item":{"id":"p1","uri":"spotify:track:p1","name":"Playlist Track","duration_ms":1000}}],"next":null}"#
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

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.debugSetSearchText("mix")
        try await waitUntil { vc.debugIsSearching && vc.debugRowCount == 2 }

        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))
        try await waitUntil {
            vc.debugIsInPlaylistDetail && vc.debugRowTrackURIs() == ["spotify:track:p1"]
        }
        #expect(vc.debugLibraryDestination == .liked)
    }
}
