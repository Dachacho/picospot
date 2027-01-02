import AppKit
import Carbon
import Testing
@testable import PicoSpot

@Suite(.serialized) @MainActor
struct StatusBarAndHotkeyTests {
    private let menuBarFont = NSFont.menuBarFont(ofSize: 0)

    private func renderedWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: menuBarFont]).width
    }

    // MARK: - Pixel-width title truncation

    @Test func truncateToWidthKeepsShortTextUnchanged() {
        let text = "Short Title"
        let result = StatusBarController.truncateToWidth(text, maxWidth: 180, font: menuBarFont)
        #expect(result == text)
        #expect(renderedWidth(result) <= 180)
    }

    @Test func truncateToWidthCapsAsciiAndAppendsEllipsis() {
        let text = "The Quick Brown Fox Jumps Over The Lazy Dog"
        let result = StatusBarController.truncateToWidth(text, maxWidth: 100, font: menuBarFont)
        #expect(result.hasSuffix("…"))
        #expect(renderedWidth(result) <= 100)
        #expect(text.hasPrefix(String(result.dropLast())))
        #expect(result.count < text.count)
    }

    @Test func truncateToWidthFitsFewerWideCJKCharactersThanAscii() {
        let cjkText = "夜に駆ける素晴らしい長いタイトルとアーティスト名"
        let cjkResult = StatusBarController.truncateToWidth(cjkText, maxWidth: 100, font: menuBarFont)
        #expect(cjkResult.hasSuffix("…"))
        #expect(renderedWidth(cjkResult) <= 100)
        #expect(cjkText.hasPrefix(String(cjkResult.dropLast())))

        let asciiText = String(repeating: "a", count: 100)
        let asciiResult = StatusBarController.truncateToWidth(asciiText, maxWidth: 100, font: menuBarFont)
        #expect(asciiResult.hasSuffix("…"))
        #expect(renderedWidth(asciiResult) <= 100)
        #expect(cjkResult.count < asciiResult.count)
    }

    @Test func truncateToWidthPreservesEmojiGraphemeClusters() {
        let text = "🎵🎶🔥🚀✨🌙🎧👨‍👩‍👧‍👦🎸"
        let result = StatusBarController.truncateToWidth(text, maxWidth: 90, font: menuBarFont)
        #expect(result.hasSuffix("…"))
        #expect(renderedWidth(result) <= 90)
        let prefix = String(result.dropLast())
        #expect(text.hasPrefix(prefix))
        #expect(!prefix.contains("\u{FFFD}"))
        // Ensure the ZWJ family cluster is never split into a partial sequence.
        #expect(!prefix.hasSuffix("\u{200D}"))
        #expect(!prefix.isEmpty)
    }

    @Test func truncateToWidthRespectsConfiguredCap() {
        #expect(StatusBarController.maxTitleWidth == 180)
        let text = String(repeating: "W", count: 200)
        let result = StatusBarController.truncateToWidth(
            text,
            maxWidth: StatusBarController.maxTitleWidth,
            font: menuBarFont
        )
        #expect(result.hasSuffix("…"))
        #expect(renderedWidth(result) <= StatusBarController.maxTitleWidth)
        #expect(StatusBarController.truncateToWidth("", maxWidth: 180, font: menuBarFont).isEmpty)
    }

    // MARK: - Status bar state truthfulness

    @Test func statusItemDefaultsToIdleMusicNote() {
        let controller = StatusBarController()
        #expect(controller.button?.toolTip == "PicoSpot")
        #expect(controller.currentSymbolName == "music.note")
        #expect(controller.button?.image?.isTemplate == true)
        #expect(controller.button?.font?.pointSize == menuBarFont.pointSize)
        #expect(controller.isStatusItemVisible == true)
    }

    @Test func playbackStateUpdatesSymbolAndTooltip() {
        let controller = StatusBarController()
        controller.setSignedIn(true)
        controller.updateNowPlaying(title: "Midnight City", artist: "M83")

        controller.setPlaybackState(.playing)
        #expect(controller.button?.toolTip == "PicoSpot — Playing M83 – Midnight City")
        #expect(controller.currentSymbolName == "waveform")
        #expect(controller.button?.image?.isTemplate == true)

        controller.setPlaybackState(.paused)
        #expect(controller.button?.toolTip == "PicoSpot — Paused M83 – Midnight City")
        if NSImage(systemSymbolName: "waveform.slash", accessibilityDescription: nil) != nil {
            #expect(controller.currentSymbolName == "waveform.slash")
        } else {
            #expect(controller.currentSymbolName == "music.note")
        }
        #expect(controller.button?.image?.isTemplate == true)

        controller.setPlaybackState(.stopped)
        #expect(controller.currentSymbolName == "music.note")
        #expect(controller.button?.toolTip == "PicoSpot")
    }

    @Test func legacySetPlayingStillDrivesPlayingAndPausedPresentation() {
        let controller = StatusBarController()
        controller.setSignedIn(true)
        controller.updateNowPlaying(title: "Song", artist: "Artist")

        controller.setPlaying(true)
        #expect(controller.button?.toolTip == "PicoSpot — Playing Artist – Song")
        #expect(controller.currentSymbolName == "waveform")

        controller.setPlaying(false)
        #expect(controller.button?.toolTip == "PicoSpot — Paused Artist – Song")
        #expect(controller.currentSymbolName != "waveform")
    }

    @Test func errorStateSurvivesDisconnectedUntilReconnect() {
        let controller = StatusBarController()

        controller.setEngineState(.error("WebSocket closed"))
        #expect(controller.button?.toolTip == "PicoSpot — Audio engine error: WebSocket closed")
        #expect(controller.currentSymbolName == "exclamationmark.triangle.fill")
        #expect(controller.button?.image?.isTemplate == true)

        // Legacy string updates from disconnect must not clear the active error.
        controller.setEngineStatus("Disconnected")
        #expect(controller.button?.toolTip == "PicoSpot — Audio engine error: WebSocket closed")
        #expect(controller.currentSymbolName == "exclamationmark.triangle.fill")

        controller.setEngineState(.idle)
        #expect(controller.button?.toolTip == "PicoSpot — Audio engine error: WebSocket closed")
        #expect(controller.currentSymbolName == "exclamationmark.triangle.fill")

        // Connecting explicitly clears the error and returns to the idle symbol.
        controller.setEngineStatus("Connecting…")
        #expect(controller.button?.toolTip == "PicoSpot — Connecting…")
        #expect(controller.currentSymbolName == "music.note")

        controller.setEngineStatus("Connected")
        #expect(controller.button?.toolTip == "PicoSpot")
        #expect(controller.currentSymbolName == "music.note")
    }

    @Test func connectingClearsErrorAndConnectedClearsErrorDirectly() {
        let controller = StatusBarController()

        controller.setEngineState(.error("Boom"))
        controller.setEngineState(.connecting)
        #expect(controller.button?.toolTip == "PicoSpot — Connecting…")

        controller.setEngineState(.error("Boom again"))
        controller.setEngineState(.connected)
        #expect(controller.button?.toolTip == "PicoSpot")
        #expect(controller.currentSymbolName == "music.note")
    }

    @Test func engineStateVariantsMapToExpectedTooltipAndSymbol() {
        let controller = StatusBarController()

        controller.setEngineState(.connecting)
        #expect(controller.button?.toolTip == "PicoSpot — Connecting…")
        #expect(controller.currentSymbolName == "music.note")

        controller.setEngineState(.pairing)
        #expect(controller.button?.toolTip == "PicoSpot — Pairing with Spotify…")
        #expect(controller.currentSymbolName == "music.note")

        controller.setEngineState(.missing)
        #expect(controller.button?.toolTip == "PicoSpot — Soloist missing")
        #expect(controller.currentSymbolName == "music.note")

        controller.setEngineState(.connected)
        #expect(controller.button?.toolTip == "PicoSpot")

        controller.setEngineState(.error(""))
        #expect(controller.button?.toolTip == "PicoSpot — Audio engine error")
        #expect(controller.currentSymbolName == "exclamationmark.triangle.fill")
    }

    @Test func sessionExpiredOverridesPlaybackAndShowsSignInAgainAtTop() {
        let controller = StatusBarController()
        var signInAgainCount = 0
        controller.onSignInAgain = { signInAgainCount += 1 }
        controller.setSignedIn(true)
        controller.updateNowPlaying(title: "Track", artist: "Artist")
        controller.setPlaybackState(.playing)
        #expect(!controller.menuItemTitles.contains("Sign In Again…"))

        controller.setSessionExpired(true)
        #expect(controller.button?.toolTip == "PicoSpot — Spotify session expired")
        #expect(controller.currentSymbolName == "exclamationmark.triangle.fill")
        #expect(controller.button?.image?.isTemplate == true)
        #expect(controller.menuItemTitles.first == "Sign In Again…")

        controller.signInAgainAction()
        #expect(signInAgainCount == 1)

        controller.setSessionExpired(false)
        #expect(controller.button?.toolTip == "PicoSpot — Playing Artist – Track")
        #expect(controller.currentSymbolName == "waveform")
        #expect(!controller.menuItemTitles.contains("Sign In Again…"))
    }

    @Test func menuLabelsReflectPlaybackAndIncludeAboutItem() {
        let controller = StatusBarController()
        controller.setSignedIn(true)
        controller.updateNowPlaying(title: "Song", artist: "Artist")

        #expect(controller.menuItemTitles.contains("Play in PicoSpot"))
        #expect(controller.menuItemTitles.contains("Install / Update Soloist…"))
        #expect(controller.menuItemTitles.contains("About PicoSpot"))
        #expect(!controller.menuItemTitles.contains("Sign In Again…"))

        controller.setPlaybackState(.playing)
        #expect(controller.menuItemTitles.contains("Pause in PicoSpot"))
        #expect(!controller.menuItemTitles.contains("Play in PicoSpot"))
    }

    @Test func signOutRequiresConfirmationUnlessDisabled() {
        let controller = StatusBarController()
        var signOutCount = 0
        controller.onSignOut = { signOutCount += 1 }

        var pendingConfirmation: (() -> Void)?
        controller.confirmSignOutOverride = { confirmed in
            pendingConfirmation = confirmed
        }

        controller.signOutAction()
        #expect(signOutCount == 0)
        #expect(pendingConfirmation != nil)

        pendingConfirmation?()
        #expect(signOutCount == 1)

        controller.confirmSignOut = false
        controller.signOutAction()
        #expect(signOutCount == 2)
    }

    // MARK: - Global hotkey shortcut formatting

    @Test func hotkeyFormattingMatchesExpectedSymbols() {
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_Space),
                modifiers: UInt32(cmdKey | shiftKey)
            ) == "⌘⇧Space"
        )
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_ANSI_P),
                modifiers: UInt32(cmdKey | optionKey)
            ) == "⌘⌥P"
        )
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_ANSI_K),
                modifiers: UInt32(cmdKey)
            ) == "⌘K"
        )
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_ANSI_A),
                modifiers: UInt32(cmdKey | controlKey | optionKey)
            ) == "⌘⌃⌥A"
        )
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_LeftArrow),
                modifiers: UInt32(optionKey | shiftKey)
            ) == "⌥⇧←"
        )
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_F5),
                modifiers: 0
            ) == "F5"
        )
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: UInt32(kVK_Return),
                modifiers: UInt32(cmdKey)
            ) == "⌘↩"
        )
    }

    @Test func hotkeyDefaultsMatchDocumentedShortcut() {
        #expect(GlobalHotkeyManager.defaultKeyCode == UInt32(kVK_Space))
        #expect(GlobalHotkeyManager.defaultModifiers == UInt32(cmdKey | shiftKey))
        #expect(
            GlobalHotkeyManager.formatShortcut(
                keyCode: GlobalHotkeyManager.defaultKeyCode,
                modifiers: GlobalHotkeyManager.defaultModifiers
            ) == "⌘⇧Space"
        )
    }
}
