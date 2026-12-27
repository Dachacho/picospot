import AppKit
import Foundation
import Testing
@testable import PicoSpot

private final class PopoverMockURLProtocol: URLProtocol, @unchecked Sendable {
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

private final class PopoverTestCounter: @unchecked Sendable {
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
            searchDebounceInterval: .zero,
            progressTimerInterval: 0.02
        )
        vc.loadViewIfNeeded()
        vc.showMain()
        return (vc, session)
    }

    private func makeWindow(for vc: PopoverViewController) -> NSWindow {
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

    private func waitUntil(_ ready: () -> Bool) async throws {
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

    @Test func homeDefaultViewShowsJumpBackInAlbumsAndDeduplicatedRecentTracksWithSingleAPICall() async throws {
        let historyJSON = """
        {
          "items": [
            {"track":{"id":"t1","uri":"spotify:track:t1","name":"Track One","duration_ms":1000,"artists":[{"name":"A1"}],"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}},
            {"track":{"id":"t2","uri":"spotify:track:t2","name":"Track Two","duration_ms":2000,"artists":[{"name":"A1"}],"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}},
            {"track":{"id":"t1","uri":"spotify:track:t1","name":"Track One","duration_ms":1000,"artists":[{"name":"A1"}],"album":{"id":"alb1","uri":"spotify:album:alb1","name":"Album One"}}},
            {"track":{"id":"t3","uri":"spotify:track:t3","name":"Track Three","duration_ms":3000,"artists":[{"name":"A2"}],"album":{"id":"alb2","uri":"spotify:album:alb2","name":"Album Two"}}},
            {"track":{"id":"t4","uri":"spotify:track:t4","name":"Track Four","duration_ms":4000,"artists":[{"name":"A3"}],"album":{"id":"alb3","uri":"spotify:album:alb3","name":"Album Three"}}},
            {"track":{"id":"t5","uri":"spotify:track:t5","name":"Track Five","duration_ms":5000,"artists":[{"name":"A4"}],"album":{"id":"alb4","uri":"spotify:album:alb4","name":"Album Four"}}},
            {"track":{"id":"t6","uri":"spotify:track:t6","name":"Track Six","duration_ms":6000,"artists":[{"name":"A5"}],"album":{"id":"alb5","uri":"spotify:album:alb5","name":"Album Five"}}}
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

        var playedURIs: [String]?
        let (vc, session) = makeController(configure: { actions in
            actions.onPlayTrack = { _, _, uris, _, _ in playedURIs = uris }
        })
        defer {
            vc.handlePopoverClosed()
            session.invalidateAndCancel()
            PopoverMockURLProtocol.reset()
        }

        #expect(vc.debugLibraryDestination == .home)
        vc.handlePopoverWillShow()
        // Header("Jump Back In") + Liked Songs + 4 albums + Header("Recently Played") + 6 deduped tracks = 13 rows.
        try await waitUntil { vc.debugRowCount == 13 }

        // No playlist contexts in history -> zero /v1/me/playlists calls.
        let playlistCalls = PopoverMockURLProtocol.requests.filter { $0.url?.path == "/v1/me/playlists" }
        #expect(playlistCalls.isEmpty)

        // Row 1 is Liked Songs quick-pick; rows 2..5 are top 4 unique albums.
        #expect(vc.debugRowTitleText(at: 1) == "Liked Songs")
        #expect(vc.debugMenu(for: 1).items.map(\.title) == ["Open Liked Songs"])
        #expect(vc.debugRowTitleText(at: 2) == "Album One")
        #expect(vc.debugRowTitleText(at: 3) == "Album Two")
        #expect(vc.debugRowTitleText(at: 4) == "Album Three")
        #expect(vc.debugRowTitleText(at: 5) == "Album Four")

        // Deduplicated recent tracks start at row 7 (after Recently Played header at row 6).
        #expect(vc.debugRowTrackURIs() == [
            "spotify:track:t1", "spotify:track:t2", "spotify:track:t3",
            "spotify:track:t4", "spotify:track:t5", "spotify:track:t6",
        ])

        // Playing the second track passes continuation URIs from Home's recent tracks.
        let down = try makeKeyEvent(keyCode: 125)
        let enter = try makeKeyEvent(keyCode: 36)
        // Selected starts at row 1 (Liked Songs). Move down to row 8 (Track Two):
        // row 1 -> 2 -> 3 -> 4 -> 5 -> 7 -> 8 (6 presses).
        for _ in 0..<6 { _ = vc.debugHandleKeyDown(down) }
        #expect(vc.debugSelectedRow == 8)
        _ = vc.debugHandleKeyDown(enter)
        #expect(playedURIs == [
            "spotify:track:t2", "spotify:track:t3", "spotify:track:t4",
            "spotify:track:t5", "spotify:track:t6",
        ])

        // Activating Liked Songs row switches to .liked.
        vc.switchLibrary(to: .home)
        try await waitUntil { vc.debugRowCount == 13 }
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
        // Header("Jump Back In") + Liked Songs + Roadtrip playlist + Header("Recently Played") + Track One = 5 rows.
        try await waitUntil { vc.debugRowCount == 5 }
        #expect(vc.debugRowTitleText(at: 1) == "Liked Songs")
        #expect(vc.debugRowTitleText(at: 2) == "Roadtrip")
        #expect(vc.debugRowTitleText(at: 4) == "Track One")

        vc.handlePopoverClosed()
        #expect(vc.debugRowCount == 0)
        #expect(vc.debugLibraryDestination == .home)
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
        try await waitUntil { vc.debugRowCount == 5 }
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
}
