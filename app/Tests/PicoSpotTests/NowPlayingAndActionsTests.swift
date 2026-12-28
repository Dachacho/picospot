import AppKit
import Foundation
import Testing
@testable import PicoSpot

@Suite(.serialized) @MainActor
struct NowPlayingAndActionsTests {
    private func makeKeyEvent(keyCode: UInt16, characters: String = "") throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    private func makeNowPlaying() -> NowPlayingView {
        NowPlayingView(frame: NSRect(x: 0, y: 0, width: 340, height: NowPlayingView.height))
    }

    // MARK: NowPlayingView — time formatting & long-duration layout

    @Test func formatTimeUsesMinutesBelowOneHourAndHoursAtOrAboveOneHour() {
        #expect(NowPlayingView.formatTime(0) == "0:00")
        #expect(NowPlayingView.formatTime(59_000) == "0:59")
        #expect(NowPlayingView.formatTime(185_000) == "3:05")
        #expect(NowPlayingView.formatTime(3_599_000) == "59:59")
        #expect(NowPlayingView.formatTime(3_600_000) == "1:00:00")
        #expect(NowPlayingView.formatTime(3_661_000) == "1:01:01")
        #expect(NowPlayingView.formatTime(36_000_000) == "10:00:00")
    }

    @Test func longDurationsWidenTimeLabelsAndShrinkScrubber() {
        let view = makeNowPlaying()
        view.setTrack(EngineTrack(
            uri: "spotify:track:long",
            title: "Long Mix",
            artist: "DJ",
            album: "",
            artworkURL: "",
            durationMs: 3_661_000
        ))
        view.setPosition(3_600_000)

        #expect(view.debugDurationText == "1:01:01")
        #expect(view.debugCurrentTimeText == "1:00:00")
        #expect(view.debugCurrentTimeFrame.width == 50)
        #expect(view.debugDurationTimeFrame.width == 50)
        #expect(view.debugScrubberFrame.width == 206)

        // Returning to a sub-hour duration restores the compact layout.
        view.setDuration(185_000)
        view.setPosition(185_000)
        #expect(view.debugDurationText == "3:05")
        #expect(view.debugCurrentTimeText == "3:05")
        #expect(view.debugCurrentTimeFrame.width == 40)
        #expect(view.debugDurationTimeFrame.width == 40)
        #expect(view.debugScrubberFrame.width == 226)
    }

    @Test func cancelScrubbingRestoresLivePositionAndInvokesCallback() throws {
        let view = makeNowPlaying()
        view.setTrack(EngineTrack(
            uri: "spotify:track:a",
            title: "Track",
            artist: "Artist",
            album: "",
            artworkURL: "",
            durationMs: 200_000
        ))
        view.setPosition(50_000)
        var cancelCalls = 0
        view.onCancelScrub = { cancelCalls += 1 }

        let scrubber = try #require(view.subviews.compactMap { $0 as? TickScrubberView }.first)
        scrubber.onPreviewFraction?(0.75)
        #expect(view.debugCurrentTimeText == "2:30")

        view.cancelScrubbing()
        #expect(view.debugCurrentTimeText == "0:50")
        #expect(cancelCalls == 1)
    }

    // MARK: NowPlayingView — buffering indicator

    @Test func bufferingShowsDelayedSpinnerAndClearsOnStateChange() async throws {
        let view = makeNowPlaying()
        view.bufferingSpinnerDelay = .milliseconds(40)
        view.setTrack(EngineTrack(
            uri: "spotify:track:b",
            title: "Track",
            artist: "Artist",
            album: "",
            artworkURL: "",
            durationMs: 200_000
        ))

        // Starts loading: delay has not elapsed, so the glyph stays visible.
        view.setPlaybackState(.loading)
        #expect(view.debugPlaybackState == .loading)
        #expect(view.debugPlayPauseAlpha == 0.55)
        #expect(view.debugPlayPauseTooltip == "Buffering…")
        #expect(view.debugBufferingSpinner.isHidden)
        #expect(!view.debugIsBuffering)
        #expect(view.debugPlayPauseHasImage)

        // After the buffering delay elapses, hide the glyph and spin.
        let deadline = Date().addingTimeInterval(2)
        while !view.debugIsBuffering, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(view.debugIsBuffering)
        #expect(!view.debugBufferingSpinner.isHidden)
        #expect(view.debugBufferingSpinner.style == .spinning)
        #expect(view.debugBufferingSpinner.controlSize == .small)
        #expect(!view.debugPlayPauseHasImage)

        // Leaving loading cancels and restores the play/pause glyph.
        view.setPlaybackState(.playing)
        #expect(!view.debugIsBuffering)
        #expect(view.debugBufferingSpinner.isHidden)
        #expect(view.debugPlayPauseHasImage)
        #expect(view.debugPlayPauseAlpha == 1.0)
        #expect(view.debugPlayPauseTooltip == "Play / Pause")
        #expect(view.debugPlaybackState == .playing)
    }

    @Test func stateChangeAndCancelScrubbingCancelPendingBufferingDelay() async throws {
        let view = makeNowPlaying()
        view.bufferingSpinnerDelay = .milliseconds(40)
        view.setTrack(EngineTrack(
            uri: "spotify:track:c",
            title: "Track",
            artist: "Artist",
            album: "",
            artworkURL: "",
            durationMs: 200_000
        ))

        view.setPlaybackState(.loading)
        try await Task.sleep(for: .milliseconds(15))
        view.setPlaybackState(.paused)
        try await Task.sleep(for: .milliseconds(60))
        #expect(!view.debugIsBuffering)
        #expect(view.debugBufferingSpinner.isHidden)
        #expect(view.debugPlayPauseHasImage)

        view.setPlaybackState(.loading)
        try await Task.sleep(for: .milliseconds(15))
        view.cancelScrubbing()
        try await Task.sleep(for: .milliseconds(60))
        #expect(!view.debugIsBuffering)
        #expect(view.debugBufferingSpinner.isHidden)
        #expect(view.debugPlayPauseHasImage)
    }

    // MARK: NowPlayingView — muted & active device indicators

    @Test func mutedTooltipAndActiveDeviceIndicatorsUpdate() {
        let view = makeNowPlaying()

        #expect(!view.debugIsMuted)
        #expect(view.debugActionsTooltip == "Actions (⌘K)")

        view.setVolume(0)
        #expect(view.debugIsMuted)
        #expect(view.debugActionsTooltip == "Actions (⌘K) · Muted")

        view.setVolume(40_000)
        #expect(!view.debugIsMuted)
        #expect(view.debugActionsTooltip == "Actions (⌘K)")

        #expect(view.debugDevicesTooltip == "Switch Spotify Connect device")
        #expect(view.debugDevicesAccessibility == "Switch Spotify Connect device")
        #expect(!view.debugShowsActiveDeviceIndicator)

        view.setActiveDeviceName("Desk")
        #expect(view.debugActiveDeviceName == "Desk")
        #expect(view.debugDevicesTooltip == "Spotify Connect: Desk")
        #expect(view.debugDevicesAccessibility == "Spotify Connect: Desk")
        #expect(view.debugShowsActiveDeviceIndicator)

        view.setActiveDeviceName("   ")
        #expect(view.debugActiveDeviceName == nil)
        #expect(view.debugDevicesTooltip == "Switch Spotify Connect device")
        #expect(!view.debugShowsActiveDeviceIndicator)

        view.setActiveDeviceName("Desk")
        view.setActiveDeviceName(nil)
        #expect(view.debugActiveDeviceName == nil)
        #expect(view.debugDevicesTooltip == "Switch Spotify Connect device")
    }

    // MARK: NowPlayingView & CoverArtworkView — full-bleed cover rendering

    private func makeSolidCoverImage(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> NSImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(ctx.makeImage())
        return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
    }

    @Test func nowPlayingArtworkFillsFullCoverBoundsAcrossPlaceholderTransitions() throws {
        let view = makeNowPlaying()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: NowPlayingView.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        window.layoutIfNeeded()

        let cover = view.debugCoverView
        #expect(cover.frame.size == NSSize(width: 40, height: 40))
        #expect(cover.debugIsShowingPlaceholder)
        #expect(!cover.debugHasArtworkContents)

        let squareArt = try makeSolidCoverImage(width: 128, height: 128, red: 0.95, green: 0.15, blue: 0.15)
        view.setArtwork(squareArt)
        window.layoutIfNeeded()
        #expect(!cover.debugIsShowingPlaceholder)
        #expect(cover.debugHasArtworkContents)
        #expect(cover.debugArtworkFrame == NSRect(x: 0, y: 0, width: 40, height: 40))
        #expect(cover.debugArtworkContentsGravity == .resizeAspectFill)

        // Verify the actual rendered bitmap fills all four edges (not shrunk to top-center).
        let rep = try #require(cover.bitmapImageRepForCachingDisplay(in: cover.bounds))
        cover.cacheDisplay(in: cover.bounds, to: rep)
        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        for (px, py) in [(w / 2, h / 2), (w / 2, h - 6), (6, h / 2), (w - 6, h / 2)] {
            let color = try #require(rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB))
            #expect(color.redComponent > 0.7, "Expected red cover fill at (\(px), \(py)), got \(color)")
        }

        // Clearing artwork releases layer contents and restores the placeholder.
        view.setArtwork(nil)
        #expect(cover.debugIsShowingPlaceholder)
        #expect(!cover.debugHasArtworkContents)

        // Transitioning back with a non-square cover still fills full 40×40 bounds.
        let wideArt = try makeSolidCoverImage(width: 128, height: 40, red: 0.1, green: 0.85, blue: 0.2)
        view.setArtwork(wideArt)
        window.layoutIfNeeded()
        #expect(!cover.debugIsShowingPlaceholder)
        #expect(cover.debugHasArtworkContents)
        #expect(cover.debugArtworkFrame == NSRect(x: 0, y: 0, width: 40, height: 40))

        let wideRep = try #require(cover.bitmapImageRepForCachingDisplay(in: cover.bounds))
        cover.cacheDisplay(in: cover.bounds, to: wideRep)
        let bottomColor = try #require(wideRep.colorAt(x: wideRep.pixelsWide / 2, y: wideRep.pixelsHigh - 6)?.usingColorSpace(.sRGB))
        #expect(bottomColor.greenComponent > 0.65)
    }

    @Test func coverArtworkViewSyncsArtworkFrameWhenResizedFromZero() throws {
        let cover = CoverArtworkView(cornerRadius: 5, placeholderSymbol: "music.note", placeholderPointSize: 13)
        let art = try makeSolidCoverImage(width: 80, height: 80, red: 0.2, green: 0.4, blue: 0.9)
        cover.setImage(art)
        cover.frame = NSRect(x: 16, y: 8, width: 32, height: 32)
        cover.layoutSubtreeIfNeeded()

        #expect(cover.debugArtworkFrame == NSRect(x: 0, y: 0, width: 32, height: 32))
        #expect(cover.debugArtworkContentsGravity == .resizeAspectFill)
        #expect(cover.debugHasArtworkContents)
        #expect(!cover.debugIsShowingPlaceholder)
    }

    // MARK: ClickableArtistLabel accessibility

    @Test func clickableArtistLabelSwitchesRoleAndRespondsToKeyboardAndAccessibilityPress() throws {
        let label = ClickableArtistLabel(frame: NSRect(x: 0, y: 0, width: 140, height: 18))
        label.stringValue = "Frank Ocean"
        var clicks = 0
        label.onClick = { clicks += 1 }

        #expect(label.accessibilityRole() == .staticText)
        #expect(!label.acceptsFirstResponder)
        #expect(!label.accessibilityPerformPress())
        #expect(clicks == 0)

        label.isClickable = true
        #expect(label.accessibilityRole() == .button)
        #expect(label.accessibilityLabel() == "Frank Ocean")
        #expect(label.acceptsFirstResponder)
        #expect(label.accessibilityPerformPress())
        #expect(clicks == 1)

        label.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        label.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(clicks == 3)

        label.isClickable = false
        #expect(label.accessibilityRole() == .staticText)
        #expect(!label.accessibilityPerformPress())
        #expect(clicks == 3)
    }

    // MARK: ActionsPanelView — row accessibility, hints, live volume readout

    @Test func actionsPanelRowsExposeAccessibilityAndShortcutHints() {
        let panel = ActionsPanelView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        var dismissals = 0
        var likes = 0
        var shuffles = 0
        var repeats = 0
        var devices = 0
        var appMenus = 0
        var volumes: [UInt16] = []
        panel.onDismiss = { dismissals += 1 }
        panel.onToggleLike = { likes += 1 }
        panel.onToggleShuffle = { shuffles += 1 }
        panel.onCycleRepeat = { repeats += 1 }
        panel.onOpenDevices = { devices += 1 }
        panel.onOpenAppMenu = { appMenus += 1 }
        panel.onSetVolume = { volumes.append($0) }

        panel.configure(
            trackTitle: "Nights",
            liked: false,
            shuffle: true,
            repeatMode: .context,
            volume: 49_151,
            activeDeviceName: "Desk"
        )

        #expect(panel.debugRowCount == 6)
        #expect(panel.debugRowTrailingTexts == ["⌘L", "On", "Context", "75%", "Desk", ""])
        #expect(panel.debugActiveDeviceName == "Desk")

        let rows = panel.debugRows
        #expect(rows.allSatisfy { $0.accessibilityRole() == .button })
        #expect(rows.allSatisfy { $0.isAccessibilityElement() })
        #expect(rows.allSatisfy { $0.isAccessibilityEnabled() })

        #expect(rows[0].debugAccessibilityLabel == "Like song")
        #expect(rows[0].debugAccessibilityValue as? String == "⌘L")
        #expect(rows[1].debugAccessibilityLabel == "Shuffle")
        #expect(rows[1].debugAccessibilityValue as? String == "On")
        #expect(rows[2].debugAccessibilityLabel == "Repeat")
        #expect(rows[2].debugAccessibilityValue as? String == "Context")
        #expect(rows[3].debugAccessibilityLabel == "Volume")
        #expect(rows[3].debugAccessibilityValue as? String == "75%")
        #expect(rows[4].debugAccessibilityLabel == "Switch Device…")
        #expect(rows[4].debugAccessibilityValue as? String == "Desk")
        #expect(rows[5].debugAccessibilityLabel == "App menu…")

        #expect(panel.debugPressRow(at: 0))
        #expect(panel.debugPressRow(at: 1))
        #expect(panel.debugPressRow(at: 2))
        #expect(likes == 1)
        #expect(shuffles == 1)
        #expect(repeats == 1)

        // Pressing Volume toggles mute and updates the live readout + a11y value.
        #expect(panel.debugPressRow(at: 3))
        #expect(volumes.last == 0)
        #expect(panel.debugVolumeReadoutText == "Muted")
        #expect(panel.debugRowTrailingTexts[3] == "Muted")
        #expect(rows[3].debugAccessibilityValue as? String == "Muted")

        #expect(panel.debugPressRow(at: 3))
        #expect(volumes.last == 49_151)
        #expect(panel.debugVolumeReadoutText == "75%")
        #expect(rows[3].debugAccessibilityValue as? String == "75%")

        #expect(panel.debugPressRow(at: 4))
        #expect(devices == 1)
        #expect(dismissals == 1)
        #expect(panel.debugPressRow(at: 5))
        #expect(appMenus == 1)
        #expect(dismissals == 2)

        // Disabled Like row reports disabled and refuses accessibility press.
        panel.configure(trackTitle: nil, liked: false, shuffle: false, repeatMode: .off, volume: 49_151)
        #expect(!rows[0].isAccessibilityEnabled())
        #expect(!panel.debugPressRow(at: 0))
        #expect(likes == 1)
        #expect(panel.debugRowTrailingTexts[4].isEmpty)
    }

    // MARK: ActionsPanelView — MinimalVolumeSlider accessibility

    @Test func volumeSliderExposesSliderRolePercentageValueAndStepActions() throws {
        let panel = ActionsPanelView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        var volumes: [UInt16] = []
        panel.onSetVolume = { volumes.append($0) }
        panel.configure(trackTitle: "Nights", liked: false, shuffle: false, repeatMode: .off, volume: 49_151)

        let slider = panel.debugVolumeSlider
        #expect(slider.accessibilityRole() == .slider)
        #expect(slider.accessibilityLabel() == "Volume")
        #expect(slider.accessibilityValue() as? String == "75%")
        #expect(slider.acceptsFirstResponder)

        #expect(slider.accessibilityPerformIncrement())
        #expect(abs(slider.fraction - 0.80) < 0.001)
        #expect(slider.accessibilityValue() as? String == "80%")
        #expect(panel.debugVolumeReadoutText == "80%")
        #expect(panel.debugRowTrailingTexts[3] == "80%")
        #expect(volumes.last == 52_427)

        #expect(slider.accessibilityPerformDecrement())
        #expect(slider.accessibilityValue() as? String == "75%")
        #expect(panel.debugVolumeReadoutText == "75%")

        slider.keyDown(with: try makeKeyEvent(keyCode: 124))
        #expect(slider.accessibilityValue() as? String == "80%")
        slider.keyDown(with: try makeKeyEvent(keyCode: 123))
        #expect(slider.accessibilityValue() as? String == "75%")

        // Clamps at the upper and lower bounds.
        slider.fraction = 1.0
        #expect(slider.accessibilityValue() as? String == "100%")
        #expect(slider.accessibilityPerformIncrement())
        #expect(slider.accessibilityValue() as? String == "100%")
        slider.fraction = 0.0
        #expect(slider.accessibilityValue() as? String == "0%")
        #expect(slider.accessibilityPerformDecrement())
        #expect(slider.accessibilityValue() as? String == "0%")
    }

    // MARK: ActionsPanelView — restrained visibility transition

    @Test func panelVisibilityTransitionKeepsDirectIsHiddenAssignmentWorking() async throws {
        let panel = ActionsPanelView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        panel.showAnimationDuration = 0.02
        panel.hideAnimationDuration = 0.02
        panel.setPanelVisible(true)
        #expect(!panel.isHidden)
        #expect(panel.debugIsVisible)

        panel.setPanelVisible(false)
        let hideDeadline = Date().addingTimeInterval(2)
        while !panel.isHidden, Date() < hideDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(panel.isHidden)
        #expect(!panel.debugIsVisible)

        // A direct isHidden assignment must restore a fully opaque, visible panel.
        panel.setPanelVisible(true)
        panel.isHidden = true
        #expect(panel.isHidden)
        panel.isHidden = false
        #expect(!panel.isHidden)
        #expect(panel.alphaValue == 1)

        panel.setPanelVisible(true)
        try await Task.sleep(for: .milliseconds(45))
        #expect(!panel.isHidden)
        #expect(panel.alphaValue == 1)
        panel.refreshAccessibilityDisplayOptions()
    }
}
