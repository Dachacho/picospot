import AppKit
import Testing
@testable import PicoSpot

@MainActor
@Suite struct PopoverSizingTests {
    private func makeViewController() -> PopoverViewController {
        let tokens = SpotifyTokenProvider(
            validToken: { "token" },
            forceRefresh: { _ in "token" }
        )
        let api = SpotifyWebAPIClient(tokens: tokens)
        let actions = PopoverActions(
            onSignIn: { _, _ in },
            onPlayTrack: { _, _, _, _ in },
            onPlayContext: { _ in },
            onPlayPause: {},
            onPrevious: {},
            onNext: {},
            onSeek: { _ in },
            onSetVolume: { _ in },
            onToggleShuffle: {},
            onCycleRepeat: {},
            onToggleLike: {},
            onSettings: {},
            onRequestClose: {}
        )
        let controller = PopoverViewController(api: api, artworkCache: ArtworkCache(), actions: actions)
        controller.loadViewIfNeeded()
        return controller
    }

    @Test func longTrackTitleDoesNotGrowPopoverWidth() {
        let controller = makeViewController()
        controller.view.layoutSubtreeIfNeeded()
        let initialSize = controller.view.fittingSize

        controller.setNowPlayingTrack(EngineTrack(
            uri: "spotify:track:long",
            title: String(repeating: "An Extremely Long Track Title ", count: 12),
            artist: String(repeating: "A Very Long Artist Name ", count: 8),
            album: "Album",
            artworkURL: "",
            durationMs: 180_000
        ))
        controller.view.layoutSubtreeIfNeeded()

        let fittingSize = controller.view.fittingSize
        #expect(initialSize.width == 340)
        #expect(fittingSize.width == 340)
        #expect(fittingSize.height == 480)
    }
}
