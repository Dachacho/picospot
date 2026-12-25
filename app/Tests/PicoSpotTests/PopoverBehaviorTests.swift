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
        let actions = PopoverActions(
            onSignIn: { _, _ in },
            onPlayTrack: { _, _ in },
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
}
