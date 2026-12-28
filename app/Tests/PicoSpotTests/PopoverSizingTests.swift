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
            onPlayTrack: { _, _, _, _, _ in },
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
        let controller = PopoverViewController(
            api: api,
            artworkCache: ArtworkCache(),
            actions: actions,
            recentSearchesStore: RecentSearchesStore(fileURL: nil),
            recentPlaylistsStore: RecentPlaylistsStore(fileURL: nil)
        )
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

@MainActor
extension NSView {
    func descendant<V: NSView>(_ type: V.Type, matching predicate: (V) -> Bool = { _ in true }) -> V? {
        for child in subviews {
            if let view = child as? V, predicate(view) { return view }
            if let match = child.descendant(type, matching: predicate) { return match }
        }
        return nil
    }
}

extension PopoverSizingTests {
    @Test func setupCopyFitsAndSignInKeepsTheKeySecure() throws {
        let setup = OnboardingViewController()
        let view = setup.view
        let fields = view.subviews.compactMap { $0 as? NSTextField }
        let hints = fields.filter { $0.stringValue.contains("Premium") || $0.stringValue.contains("play music") }
        #expect(hints.count == 2)
        for label in hints {
            let size = try #require(label.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 500))
            #expect(size.height <= label.bounds.height)
            #expect(size.width <= label.bounds.width)
        }
        let secure = try #require(view.descendant(NSSecureTextField.self))
        let submit = try #require(view.descendant(NSButton.self) { $0.keyEquivalent == "\r" })
        var submissions = 0
        setup.onSignIn = { _, _ in submissions += 1 }
        submit.performClick(nil)
        #expect(submissions == 0)
        setup.prefillClientID("sample")
        submit.performClick(nil)
        #expect(submissions == 1)
        setup.setBusy(true)
        #expect(!secure.isEnabled)
        #expect(!submit.isEnabled)
    }

    @Test func onboardingGuidanceAndControlsFitWithinGeometryWithoutOverlap() throws {
        let suite = "PicoSpotTests.PopoverSizing.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults)
        let view = setup.view
        #expect(view.frame.size == NSSize(width: 340, height: 480))

        // PKCE/loopback guidance must fit on-screen and point at 127.0.0.1, never localhost.
        let subtitle = try #require(view.subviews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue.contains("127.0.0.1")
        })
        #expect(subtitle.stringValue.contains("PKCE"))
        #expect(subtitle.stringValue.contains("Client Secret"))
        #expect(!subtitle.stringValue.lowercased().contains("localhost"))
        let subtitleSize = try #require(subtitle.cell).cellSize(
            forBounds: NSRect(x: 0, y: 0, width: subtitle.bounds.width, height: 500)
        )
        #expect(subtitleSize.width <= subtitle.bounds.width)
        #expect(subtitleSize.height <= subtitle.bounds.height)

        // Every visible top-level control stays inside 340 × 480 with no frame overlap.
        let visible = view.subviews.filter { !$0.isHidden }
        for subview in visible {
            #expect(subview.frame.minX >= 0)
            #expect(subview.frame.minY >= 0)
            #expect(subview.frame.maxX <= 340)
            #expect(subview.frame.maxY <= 480)
        }
        for i in visible.indices {
            for j in visible.indices where j > i {
                #expect(!visible[i].frame.intersects(visible[j].frame),
                        "\(visible[i]) overlaps \(visible[j])")
            }
        }

        // "Copied ✓" must fit the fixed-width copy button inside the redirect box.
        let copyButton = try #require(view.descendant(NSButton.self) { $0.title == "Copy" })
        let redirectBox = try #require(copyButton.superview)
        #expect(copyButton.frame.maxX <= redirectBox.bounds.width)
        #expect(copyButton.frame.maxY <= redirectBox.bounds.height)
        copyButton.title = "Copied ✓"
        let copySize = try #require(copyButton.cell).cellSize(
            forBounds: NSRect(x: 0, y: 0, width: 200, height: 20)
        )
        #expect(copySize.width <= copyButton.bounds.width)
        let redirectLabel = try #require(redirectBox.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(redirectLabel.frame.maxX <= copyButton.frame.minX)
    }
}
