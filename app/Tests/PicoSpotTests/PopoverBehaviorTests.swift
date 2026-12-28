import AppKit
import Foundation
import Testing
@testable import PicoSpot

final class PopoverMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var recordedRequests: [URLRequest] = []
    nonisolated(unsafe) private static var heldPath: String?
    nonisolated(unsafe) private static var holdGate: DispatchSemaphore?

    static func reset(handler: Handler? = nil) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        self.recordedRequests = []
        self.heldPath = nil
        self.holdGate = nil
    }

    static func hold(path: String, until gate: DispatchSemaphore) {
        lock.lock()
        defer { lock.unlock() }
        self.heldPath = path
        self.holdGate = gate
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private static func extractBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let body = Self.extractBody(from: request) {
            recorded.httpBody = body
        }
        Self.lock.lock()
        Self.recordedRequests.append(recorded)
        let current = Self.handler
        let gate = recorded.url?.path == Self.heldPath ? Self.holdGate : nil
        Self.lock.unlock()
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if let gate {
            let captured = recorded
            DispatchQueue.global().async { [weak self] in
                gate.wait()
                self?.deliver(captured, using: current)
            }
        } else {
            deliver(recorded, using: current)
        }
    }

    private func deliver(_ recorded: URLRequest, using current: @escaping Handler) {
        guard let client else { return }
        do {
            let (resp, data) = try current(recorded)
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: data)
            client.urlProtocolDidFinishLoading(self)
        } catch {
            client.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PopoverTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@Suite(.serialized) @MainActor struct PopoverBehaviorTests {
    func makeController(
        configure: (inout PopoverActions) -> Void = { _ in },
        recentPlaylistsStore: RecentPlaylistsStore = RecentPlaylistsStore(fileURL: nil),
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
            onPlayTrack: { _, _, _, _, _ in },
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
        let vc = PopoverViewController(
            api: api,
            artworkCache: cache,
            actions: actions,
            recentSearchesStore: RecentSearchesStore(fileURL: nil),
            recentPlaylistsStore: recentPlaylistsStore,
            searchDebounceInterval: .zero,
            progressTimerInterval: 0.02
        )
        vc.loadViewIfNeeded()
        vc.showMain()
        return (vc, session)
    }

    func makeWindow(for vc: PopoverViewController) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = vc
        window.setContentSize(NSSize(width: 340, height: 480))
        vc.view.layoutSubtreeIfNeeded()
        return window
    }

    func makeKeyEvent(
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

    @Test func progressCatchesUpWhenPopoverReopensAndTimerResumes() async throws {
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        vc.handlePopoverWillShow()
        vc.setPlaybackState(.playing, positionMs: 10_000, durationMs: 200_000)
        try await waitUntil { vc.debugCurrentPositionMs > 10_000 }
        #expect(vc.debugCurrentPositionMs > 10_000)

        vc.handlePopoverClosed()
        vc.debugAdvanceClock(by: 30)
        vc.handlePopoverWillShow()
        // Hidden for 30s while playing: reopen catches up instead of staying stale.
        #expect(vc.debugCurrentPositionMs >= 40_000)
        let reopenedAt = vc.debugCurrentPositionMs
        try await waitUntil { vc.debugCurrentPositionMs > reopenedAt }
        #expect(vc.debugCurrentPositionMs > reopenedAt)
    }

    @Test func hiddenProgressCatchesUpAndClampsToDuration() {
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        vc.handlePopoverWillShow()
        vc.setPlaybackState(.playing, positionMs: 190_000, durationMs: 200_000)
        vc.handlePopoverClosed()
        vc.debugAdvanceClock(by: 30)
        vc.handlePopoverWillShow()
        #expect(vc.debugCurrentPositionMs == 200_000)
    }

    @Test func pausedWhileHiddenDoesNotAdvanceOnReopen() {
        let (vc, session) = makeController()
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
        }
        vc.handlePopoverWillShow()
        vc.setPlaybackState(.playing, positionMs: 10_000, durationMs: 200_000)
        vc.handlePopoverClosed()
        vc.debugAdvanceClock(by: 5)
        vc.setPlaybackState(.paused, positionMs: nil, durationMs: 200_000)
        vc.debugAdvanceClock(by: 30)
        vc.handlePopoverWillShow()
        #expect(vc.debugCurrentPositionMs >= 15_000 && vc.debugCurrentPositionMs < 16_000)
    }

    @Test func playbackChangedWithNilPositionPreservesCurrentPosition() {
        let (vc, session) = makeController()
        defer { session.invalidateAndCancel() }

        vc.setPlaybackState(.playing, positionMs: 42_500, durationMs: 200_000)
        #expect(vc.debugCurrentPositionMs == 42_500)

        // Simulate Soloist `playback_changed` (no `position` field -> `nil`).
        vc.setPlaybackState(.paused, positionMs: nil, durationMs: 200_000)
        #expect((42_500..<43_000).contains(vc.debugCurrentPositionMs))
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

        #expect(vc.debugLibraryDestination == .home)
        vc.debugSetSearchText("daft")
        #expect(vc.debugIsSearching)
        #expect(vc.debugStatusText == "Searching…")
        #expect(!vc.debugIsStatusHidden)

        // Clearing search exits search mode and restores the previous library destination.
        vc.debugSetSearchText("")
        #expect(!vc.debugIsSearching)
        #expect(vc.debugLibraryDestination == .home)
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
        try await waitUntil { vc.debugStatusText != "Loading tracks…" }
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


    @Test func coverAccentFollowsTheCurrentTrackWithoutReloadingRows() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        let window = makeWindow(for: vc)
        defer {
            vc.handlePopoverClosed()
            window.close()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        let track = EngineTrack(uri: "spotify:track:t", title: "Intro", artist: "The xx",
                                album: "", artworkURL: "", durationMs: 5_000)
        let blue = try PicoSpotThemeTests.cover(0x1283D7)
        let fallback = PicoSpotTheme.fallbackAccent
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let scrubber = try #require(dock.descendant(TickScrubberView.self))
        vc.setNowPlayingTrack(track)
        vc.setNowPlayingArtwork(blue)
        #expect(dock.accent === fallback)
        vc.setPlaybackState(.playing, positionMs: 2_000, durationMs: 5_000)
        vc.setLiked(true)
        vc.setShuffleRepeat(shuffle: true, repeatMode: .track)
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 1 }
        vc.view.layoutSubtreeIfNeeded()
        let table = try #require(vc.view.descendant(NSTableView.self))
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TrackRowView)
        let title = try #require(row.descendant(NSTextField.self) { $0.stringValue == "Intro" })
        let bars = try #require(row.descendant(PlaybackBarsView.self))
        let controls = dock.subviews.compactMap { $0 as? QuietSymbolButton }
            .filter { ["Remove from Liked Songs", "Shuffle: On", "Repeat: Track"].contains($0.toolTip ?? "") }
        #expect(controls.count == 3)
        func checkAccent(_ accent: NSColor) {
            #expect(title.textColor == accent)
            #expect(bars.barColor === accent)
            #expect(scrubber.elapsedColor === accent)
            for button in controls { #expect(button.contentTintColor == accent) }
        }
        #expect(dock.accent !== fallback)
        checkAccent(dock.accent)
        vc.setNowPlayingArtwork(nil)
        checkAccent(fallback)
        vc.setNowPlayingArtwork(blue)
        let active = dock.accent
        #expect(active !== fallback)
        checkAccent(active)
        #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === row)
        vc.setPlaybackState(.paused, positionMs: nil, durationMs: 5_000)
        #expect(dock.accent === active)
        vc.setPlaybackState(.stopped, positionMs: nil, durationMs: 0)
        #expect(scrubber.elapsedColor === fallback)
        vc.setNowPlayingArtwork(blue)
        #expect(dock.accent === fallback)
        vc.setPlaybackState(.playing, positionMs: 0, durationMs: 5_000)
        #expect(dock.accent !== fallback)
        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:new", title: "New", artist: "",
                                         album: "", artworkURL: "", durationMs: 5_000))
        #expect(dock.accent === fallback)
        vc.setNowPlayingTrack(nil)
        vc.setNowPlayingArtwork(blue)
        #expect(dock.accent === fallback)
    }

    @Test func libraryAndPlayerKeepIndependentTargetsAndReleaseRowArt() async throws {
        let png = try ArtworkCacheTests.makePNGData(width: 240, height: 240)
        let items = (0..<20).map { index in
            #"{"track":{"uri":"spotify:track:\#(index)","name":"Title \#(index)","duration_ms":127000,"artists":[{"name":"Band"}],"album":{"name":"LP","images":[{"url":"https://images.example/\#(index)","width":240}]}}}"#
        }.joined(separator: ",")
        PopoverMockURLProtocol.reset { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.host == "images.example" { return (response, png) }
            let body = url.path == "/v1/me/tracks" ? #"{"items":[\#(items)]}"# : #"{"items":[]}"#
            return (response, Data(body.utf8))
        }
        var played: String?
        let (vc, session) = makeController { actions in
            actions.onPlayTrack = { track, _, _, _, _ in played = track.uri }
        }
        let window = makeWindow(for: vc)
        defer {
            vc.handlePopoverClosed()
            window.close()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:1", title: "Title 1", artist: "Band",
                                         album: "LP", artworkURL: "", durationMs: 127_000))
        vc.setPlaybackState(.playing, positionMs: 25_000, durationMs: 127_000)
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 20 }
        vc.view.layoutSubtreeIfNeeded()
        let table = try #require(vc.view.descendant(NSTableView.self))
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let scroll = try #require(table.enclosingScrollView)
        #expect(scroll.frame.height == 6 * TrackRowView.rowHeight)
        #expect(scroll.frame.minY > dock.frame.maxY)
        #expect(dock.frame.minY == 0)
        let first = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TrackRowView)
        let current = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TrackRowView)
        try await waitUntil { first.debugThumbnail != nil && current.debugThumbnail != nil }
        #expect(first.debugThumbnail?.size.width == 80)
        #expect(first.debugDuration == "2:07")
        #expect(!first.debugShowsPlayingBars)
        #expect(current.debugShowsPlayingBars)
        #expect(current.debugDuration.isEmpty)
        #expect(vc.debugSelectedRow == 0)
        #expect(PopoverMockURLProtocol.requests.filter { $0.url?.host == "images.example" }.count < 20)
        let primary = try #require(dock.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Play" })
        primary.performClick(nil)
        #expect(played == "spotify:track:0")
        #expect(dock.debugTitle == "Title 1")

        vc.handlePopoverClosed()
        #expect(first.debugThumbnail == nil)
        #expect(current.debugThumbnail == nil)
        #expect(primary.isHidden)
    }

    @Test func footerCommandsFollowSearchSelectionAndRestoreFocus() async throws {
        mockLibrary()
        let (vc, session) = makeController()
        let window = makeWindow(for: vc)
        defer {
            vc.handlePopoverClosed()
            window.close()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.debugSetSearchText("Album")
        try await waitUntil { vc.debugRowCount == 2 }
        vc.view.layoutSubtreeIfNeeded()
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let buttons = dock.subviews.compactMap { $0 as? NSButton }
        let commands = try #require(buttons.first { $0.title == "Actions" })
        let primary = try #require(buttons.first { $0.title == "Open" })
        let search = try #require(vc.view.descendant(NSTextField.self) { $0.isEditable && $0.stringValue == "Album" })
        #expect(search.frame.width > 240)
        #expect(search.convert(search.bounds, to: vc.view).minY > 428)
        commands.performClick(nil)
        #expect(vc.debugIsActionsOpen)
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 53))
        #expect(!vc.debugIsActionsOpen)
        #expect(vc.debugSearchHasFocus)
        #expect(vc.debugSelectedRow == 1)
        primary.performClick(nil)
        try await waitUntil { vc.debugIsInAlbumDetail && vc.debugRowCount == 2 }
        #expect(primary.title == "Play")
    }

    @Test func compactSeekPreviewsUntilReleaseAndResetsProgressAnchor() throws {
        mockLibrary()
        var seeks: [UInt32] = []
        let (vc, session) = makeController { actions in
            actions.onSeek = { seeks.append($0) }
        }
        let window = makeWindow(for: vc)
        defer {
            vc.handlePopoverClosed()
            window.close()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }
        vc.handlePopoverWillShow()
        vc.setNowPlayingTrack(EngineTrack(uri: "spotify:track:a", title: "Track", artist: "Artist",
                                         album: "", artworkURL: "", durationMs: 120_000))
        vc.setPlaybackState(.playing, positionMs: 0, durationMs: 120_000)
        let dock = try #require(vc.view.descendant(NowPlayingView.self))
        let slider = try #require(dock.descendant(TickScrubberView.self))
        func mouse(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            let point = slider.convert(NSPoint(x: x, y: slider.bounds.midY), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                   clickCount: 1, pressure: 1))
        }
        slider.mouseDown(with: try mouse(.leftMouseDown, x: slider.bounds.maxX))
        #expect(dock.debugCurrentTimeText == "2:00")
        slider.mouseDragged(with: try mouse(.leftMouseDragged, x: slider.bounds.midX))
        vc.setPosition(positionMs: 8_000, durationMs: 120_000)
        #expect(dock.debugCurrentTimeText == "1:00")
        #expect(seeks.isEmpty)
        vc.debugAdvanceClock(by: 10)
        slider.mouseUp(with: try mouse(.leftMouseUp, x: slider.bounds.midX))
        #expect(seeks == [60_000])
        vc.setPlaybackState(.paused, positionMs: nil, durationMs: 120_000)
        #expect((60_000..<61_000).contains(vc.debugCurrentPositionMs))
    }

    func mockLibrary() {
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
            case "/v1/me/albums":
                body = #"{"items":[{"album":{"id":"a","name":"Album","uri":"spotify:album:a","artists":[{"name":"Artist"}]}}]}"#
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

    func waitUntil(_ ready: () -> Bool) async throws {
        if ready() { return }
        let deadline = Date().addingTimeInterval(5)
        while !ready(), Date() < deadline {
            await Task.yield()
            if ready() { break }
            try await Task.sleep(for: .milliseconds(5))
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
        let shortcuts: [(keyCode: UInt16, destination: PopoverViewController.LibraryDestination)] = [
            (18, .home),
            (19, .playlists),
            (20, .liked),
            (21, .albums),
            (23, .queue),
            (22, .recentlyPlayed),
        ]
        for (index, entry) in shortcuts.enumerated() {
            let destination = entry.destination
            vc.handlePopoverWillShow()
            let event = try makeKeyEvent(keyCode: entry.keyCode, modifiers: .command, characters: String(index + 1))
            #expect(vc.debugHandleKeyDown(event) == nil)
            #expect(vc.debugLibraryDestination == destination)
            if destination == .liked || destination == .albums {
                try await waitUntil { vc.debugRowCount == 1 }
            }
            if destination == .albums {
                #expect(vc.debugMenu(for: 0).items.map(\.title) == ["View Tracks", "Play Album", "Remove from Liked Albums", "Copy Spotify Link"])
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
        vc.handlePopoverWillShow()
        vc.switchLibrary(to: .queue)
        try await waitUntil { vc.debugSnapshotCount == 1 }
        vc.debugSetSearchText("album")
        try await waitUntil { vc.debugRowCount == 2 }
        vc.handlePopoverClosed()
        #expect(vc.debugSnapshotCount == 0)
        #expect(vc.debugRowCount == 0)
        vc.handlePopoverWillShow()
        #expect(!vc.debugIsSearching)
        #expect(vc.debugSearchFieldText.isEmpty)
        #expect(vc.debugLibraryDestination == .queue)
        try await waitUntil { vc.debugSnapshotCount == 1 }
        #expect(vc.debugRowCount == 1)
    }

    @Test func trackMenuUsesCurrentHeartAndTargetsClickedTrack() async throws {
        mockLibrary()
        var actions: [String] = []
        let (vc, session) = makeController(configure: { callbacks in
            callbacks.onLikeTrack = { track, _ in actions.append("like " + track.uri) }
            callbacks.onUnlikeTrack = { track, _ in actions.append("unlike " + track.uri) }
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
            actions.onPlayTrack = { track, contextURI, _, _, _ in played = [track.uri, contextURI ?? ""] }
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
            #expect(vc.debugMenu(for: 1).items.map(\.title) == ["View Tracks", "Play Album", "Save Album", "Copy Spotify Link"])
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

        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 55 }

        // Move from row 0 to row 1 and activate it.
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 125))
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))

        let result = try #require(played)
        #expect(result.0.uri == "spotify:track:t1")
        #expect(result.1 == SpotifyWebAPIClient.likedSongsContextSentinel)
        #expect(result.3 == 1)
        let uris = try #require(result.2)
        #expect(uris.count == 50)
        #expect(Set(uris).count == 50)
        #expect(uris.first == "spotify:track:t1")
        #expect(uris[1] == "spotify:track:t3")
        #expect(uris.last == "spotify:track:t51")
        let expected = Array(1...51).filter { $0 != 2 }.prefix(50).map { "spotify:track:t\($0)" }
        #expect(uris == expected)
    }

    @Test func likedSongActivationWithShuffleOnWrapsFallbackURIsAcrossLoadedTracks() async throws {
        var items: [String] = []
        for index in 0..<50 {
            let track = #"{"id":"t\#(index)","uri":"spotify:track:t\#(index)","name":"Track \#(index)","duration_ms":1000}"#
            items.append(#"{"track":\#(track)}"#)
        }
        let likedBody = #"{"items":[\#(items.joined(separator: ","))],"next":"https://api.spotify.com/v1/me/tracks?offset=50&limit=50"}"#
        PopoverMockURLProtocol.reset { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path == "/v1/me/tracks" {
                return (response, Data(likedBody.utf8))
            }
            return (response, Data(#"{"items":[],"next":null}"#.utf8))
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

        vc.setShuffleRepeat(shuffle: true, repeatMode: .off)
        vc.switchLibrary(to: .liked)
        try await waitUntil { vc.debugRowCount == 50 }

        // Press Up from row 0 to wrap to row 49 (last track on page 1) and activate it.
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 126))
        #expect(vc.debugSelectedRow == 49)
        vc.debugHandleKeyDown(try makeKeyEvent(keyCode: 36))

        let result = try #require(played)
        #expect(result.0.uri == "spotify:track:t49")
        #expect(result.1 == SpotifyWebAPIClient.likedSongsContextSentinel)
        #expect(result.3 == 49)
        let uris = try #require(result.2)
        // Even in the fallback URI list, activating row 49 with shuffle ON wraps
        // around to include tracks 0..48 instead of collapsing to a 1-track list.
        #expect(uris.count == 50)
        #expect(uris.first == "spotify:track:t49")
        #expect(uris[1] == "spotify:track:t0")
        #expect(uris.last == "spotify:track:t48")
    }

    @Test func playlistTrackActivationKeepsContextURIAndNilContinuation() async throws {
        mockLibrary()
        var played: (SpotifyTrack, String?, [String]?)?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { track, contextURI, uris, _, _ in played = (track, contextURI, uris) }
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
}
