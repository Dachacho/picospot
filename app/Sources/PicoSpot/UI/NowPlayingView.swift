import AppKit

/// Fixed player and command footer below the scrolling results.
@MainActor
final class NowPlayingView: NSView {
    static let height: CGFloat = 126

    var onPlayPause: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onSeek: ((UInt32) -> Void)?
    var onToggleLike: (() -> Void)?
    var onToggleShuffle: (() -> Void)?
    var onCycleRepeat: (() -> Void)?
    var onClickArtist: (() -> Void)?
    var onOpenActions: (() -> Void)?
    var onOpenDevices: (() -> Void)?
    var onActivateSelection: (() -> Void)?
    var onCancelScrub: (() -> Void)?

    private let actionsTrigger = ShortcutButton(title: "Actions", keys: ["⌘", "K"])
    private let primaryTrigger = ShortcutButton(title: "", keys: ["↵"])
    private let devicesButton = QuietSymbolButton()
    var accent = PicoSpotTheme.fallbackAccent {
        didSet {
            scrubber.elapsedColor = accent
            updateActiveTints()
        }
    }

    // Cover & Metadata
    private let coverContainer = NSView()
    private let artworkView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Not Playing")
    private let artistLabel = ClickableArtistLabel(frame: .zero)
    private let heartButton = QuietSymbolButton()

    // Timeline
    private let scrubber = TickScrubberView()
    private let currentTimeLabel = NSTextField(labelWithString: "0:00")
    private let durationTimeLabel = NSTextField(labelWithString: "—")

    // Transport
    private let shuffleButton = QuietSymbolButton()
    private let previousButton = QuietSymbolButton()
    private let playPauseButton = QuietSymbolButton()
    private let nextButton = QuietSymbolButton()
    private let repeatButton = QuietSymbolButton()
    private let bufferingSpinner = NSProgressIndicator()
    private var bufferingTask: Task<Void, Never>?
    var bufferingSpinnerDelay: Duration = .milliseconds(250)
    private var isBufferingSpinnerVisible = false
    private var isMuted = false
    private var activeDeviceName: String?

    private var hasTrack = false
    private var durationMs: UInt32 = 0
    private var positionMs: UInt32 = 0
    private var isPlaying = false
    private var isLiked = false
    private var shuffleOn = false
    private var repeatMode: RepeatMode = .off
    private var playbackState: PlaybackState = .stopped
    private var shuffleSymbolName = "shuffle"
    private var repeatSymbolName = "repeat"
    private var shuffleAccessibilityLabel = "Shuffle: Off"
    private var repeatAccessibilityLabel = "Repeat: Off"

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    deinit {
        bufferingTask?.cancel()
    }

    private func setupViews() {
        wantsLayer = true
        coverContainer.wantsLayer = true
        coverContainer.layer?.cornerRadius = 7
        coverContainer.layer?.cornerCurve = .continuous
        coverContainer.layer?.masksToBounds = true
        coverContainer.layer?.borderWidth = 0.5
        coverContainer.frame = NSRect(x: 16, y: 13, width: 40, height: 40)
        addSubview(coverContainer)

        artworkView.imageFrameStyle = .none
        artworkView.frame = coverContainer.bounds
        artworkView.autoresizingMask = [.width, .height]
        coverContainer.addSubview(artworkView)

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.frame = NSRect(x: 65, y: 15, width: 121, height: 19)
        artistLabel.font = .systemFont(ofSize: 12)
        artistLabel.textColor = PicoSpotTheme.secondaryText
        artistLabel.frame = NSRect(x: 65, y: 34, width: 121, height: 17)
        artistLabel.onClick = { [weak self] in self?.onClickArtist?() }
        for label in [titleLabel, artistLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            addSubview(label)
        }

        func button(_ control: QuietSymbolButton, x: CGFloat, y: CGFloat = 33, size: CGFloat = 30,
                    action: Selector, hint: String) {
            control.frame = NSRect(x: x - size / 2, y: y - size / 2, width: size, height: size)
            control.target = self
            control.action = action
            control.toolTip = hint
            addSubview(control)
        }

        button(heartButton, x: 203, action: #selector(heartPressed), hint: "Like song")
        button(previousButton, x: 237, action: #selector(previousPressed), hint: "Previous (⌘[)")
        previousButton.setSymbol("backward.fill", pointSize: 13, accessibility: "Previous track")
        previousButton.normalTint = PicoSpotTheme.secondaryControlInk

        button(playPauseButton, x: 273, size: 32, action: #selector(playPausePressed), hint: "Play / Pause")
        playPauseButton.cornerRadius = 16
        playPauseButton.normalTint = PicoSpotTheme.solidSurface
        playPauseButton.hoverFillColor = PicoSpotTheme.secondaryControlInk
        playPauseButton.pressedFillColor = PicoSpotTheme.secondaryText
        bufferingSpinner.style = .spinning
        bufferingSpinner.controlSize = .small
        bufferingSpinner.isIndeterminate = true
        bufferingSpinner.isDisplayedWhenStopped = false
        bufferingSpinner.frame = NSRect(x: 8, y: 8, width: 16, height: 16)
        bufferingSpinner.isHidden = true
        playPauseButton.addSubview(bufferingSpinner)

        button(nextButton, x: 309, action: #selector(nextPressed), hint: "Next (⌘])")
        nextButton.setSymbol("forward.fill", pointSize: 13, accessibility: "Next track")
        nextButton.normalTint = PicoSpotTheme.secondaryControlInk

        scrubber.frame = NSRect(x: 57, y: 59, width: 226, height: 20)
        scrubber.onPreviewFraction = { [weak self] fraction in
            guard let self, self.durationMs > 0 else { return }
            self.currentTimeLabel.stringValue = Self.formatTime(UInt32(round(Double(self.durationMs) * fraction)))
        }
        scrubber.onCommitFraction = { [weak self] fraction in
            guard let self, self.durationMs > 0 else { return }
            let targetMs = UInt32(round(Double(self.durationMs) * fraction))
            self.setPosition(targetMs)
            self.onSeek?(targetMs)
        }
        addSubview(scrubber)
        currentTimeLabel.frame = NSRect(x: 14, y: 62.5, width: 40, height: 15)
        durationTimeLabel.frame = NSRect(x: 286, y: 62.5, width: 40, height: 15)
        durationTimeLabel.alignment = .right
        for label in [currentTimeLabel, durationTimeLabel] {
            label.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            label.textColor = PicoSpotTheme.secondaryText
            addSubview(label)
        }

        button(shuffleButton, x: 23, y: 107, action: #selector(shufflePressed), hint: "Shuffle")
        button(repeatButton, x: 55, y: 107, action: #selector(repeatPressed), hint: "Repeat")
        button(devicesButton, x: 87, y: 107, action: #selector(devicesPressed), hint: "Switch Spotify Connect device")
        devicesButton.setSymbol("hifispeaker", pointSize: 13, accessibility: "Switch Spotify Connect device")
        devicesButton.normalTint = PicoSpotTheme.secondaryText

        primaryTrigger.frame = NSRect(x: 149, y: 92, width: 78, height: 30)
        primaryTrigger.target = self
        primaryTrigger.action = #selector(primaryPressed)
        setPrimaryAction(nil)
        addSubview(primaryTrigger)
        actionsTrigger.frame = NSRect(x: 235, y: 92, width: 96, height: 30)
        actionsTrigger.target = self
        actionsTrigger.action = #selector(actionsPressed)
        actionsTrigger.toolTip = "Actions (⌘K)"
        addSubview(actionsTrigger)

        setLiked(false)
        setShuffleRepeat(shuffle: false, repeatMode: .off)
        setTrack(nil)
        setPlaybackState(.stopped)
        updateLayerColors()
    }

    override func draw(_ dirtyRect: NSRect) {
        let px = 1 / (window?.backingScaleFactor ?? 2)
        let player = NSRect(x: 0, y: 0, width: bounds.width, height: 88)
        PicoSpotTheme.playerFill.setFill()
        player.fill()
        if accent !== PicoSpotTheme.fallbackAccent {
            let center = NSPoint(x: coverContainer.frame.midX, y: coverContainer.frame.midY)
            let wash = NSGradient(starting: accent.withAlphaComponent(0.115), ending: accent.withAlphaComponent(0))
            NSGraphicsContext.saveGraphicsState()
            player.clip()
            wash?.draw(fromCenter: center, radius: 0, toCenter: center, radius: 166, options: [])
            NSGraphicsContext.restoreGraphicsState()
        }
        PicoSpotTheme.divider.setFill()
        for y in [player.minY, player.maxY] {
            NSRect(x: 0, y: y, width: bounds.width, height: px).fill()
        }
        for (button, enabled) in [(shuffleButton, shuffleOn), (repeatButton, repeatMode != .off)] where enabled && hasTrack {
            accent.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: button.frame.midX - 4, y: 116.5, width: 8, height: 2),
                xRadius: 1,
                yRadius: 1
            ).fill()
        }
        if activeDeviceName != nil {
            accent.setFill()
            NSBezierPath(
                ovalIn: NSRect(x: devicesButton.frame.maxX - 7, y: devicesButton.frame.minY + 4, width: 4.5, height: 4.5)
            ).fill()
        }
        if !primaryTrigger.isHidden {
            PicoSpotTheme.divider.setFill()
            NSRect(x: 231, y: 100, width: px, height: 14).fill()
        }
    }

    func setPrimaryAction(_ title: String?) {
        primaryTrigger.isHidden = title == nil
        primaryTrigger.title = title ?? ""
        primaryTrigger.setAccessibilityLabel(title.map { "\($0) selection" })
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.coverContainer.layer?.backgroundColor = PicoSpotTheme.coverPlaceholderFill.cgColor
            self.coverContainer.layer?.borderColor = PicoSpotTheme.coverInnerEdge.cgColor
        }
        needsDisplay = true
    }

    /// Refreshes colors after Reduce Transparency, Increase Contrast, or appearance changes.
    func refreshAccessibilityDisplayOptions() {
        titleLabel.textColor = PicoSpotTheme.primaryInk
        artistLabel.refreshAppearance()
        for label in [currentTimeLabel, durationTimeLabel] {
            label.textColor = PicoSpotTheme.secondaryText
        }
        previousButton.normalTint = PicoSpotTheme.secondaryControlInk
        nextButton.normalTint = PicoSpotTheme.secondaryControlInk
        devicesButton.normalTint = PicoSpotTheme.secondaryText
        actionsTrigger.needsDisplay = true
        updateLayerColors()
        updateActiveTints()
        needsDisplay = true
    }

    // MARK: State updates

    func cancelScrubbing() {
        scrubber.cancelDragging()
        currentTimeLabel.stringValue = Self.formatTime(positionMs)
        cancelBufferingIndicator()
        onCancelScrub?()
    }

    // MARK: Buffering indicator (UX-12)

    private func cancelBufferingIndicator() {
        bufferingTask?.cancel()
        bufferingTask = nil
        stopBufferingSpinner()
    }

    private func stopBufferingSpinner() {
        bufferingSpinner.stopAnimation(nil)
        bufferingSpinner.isHidden = true
        guard isBufferingSpinnerVisible else { return }
        isBufferingSpinnerVisible = false
        restorePlayPauseGlyph()
    }

    private func restorePlayPauseGlyph() {
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playPauseButton.setSymbol(symbol, pointSize: 13, weight: .semibold, accessibility: isPlaying ? "Pause" : "Play")
    }

    private func showBufferingSpinner() {
        guard playbackState == .loading else { return }
        isBufferingSpinnerVisible = true
        playPauseButton.image = nil
        bufferingSpinner.isHidden = false
        bufferingSpinner.startAnimation(nil)
        playPauseButton.setAccessibilityLabel("Buffering…")
    }

    // MARK: Non-color status indicators (UX-13, UX-24)

    func setVolume(_ volume: UInt16) {
        isMuted = (volume == 0)
        actionsTrigger.toolTip = isMuted ? "Actions (⌘K) · Muted" : "Actions (⌘K)"
        actionsTrigger.setAccessibilityLabel(isMuted ? "Actions (⌘K), Muted" : "Actions (⌘K)")
        actionsTrigger.needsDisplay = true
    }

    func setActiveDeviceName(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (trimmed?.isEmpty ?? true) ? nil : trimmed
        activeDeviceName = resolved
        if let resolved {
            devicesButton.toolTip = "Spotify Connect: \(resolved)"
            devicesButton.setAccessibilityLabel("Spotify Connect: \(resolved)")
            devicesButton.setAccessibilityValue(resolved)
        } else {
            devicesButton.toolTip = "Switch Spotify Connect device"
            devicesButton.setAccessibilityLabel("Switch Spotify Connect device")
            devicesButton.setAccessibilityValue(nil)
        }
        needsDisplay = true
    }

    func setTrack(_ track: EngineTrack?) {
        if let track, !track.title.isEmpty {
            hasTrack = true
            titleLabel.frame.origin.y = track.artist.isEmpty ? 24 : 15
            titleLabel.stringValue = track.title
            titleLabel.toolTip = track.title
            titleLabel.setAccessibilityValue(track.title)
            artistLabel.stringValue = track.artist
            artistLabel.toolTip = track.artist
            artistLabel.setAccessibilityValue(track.artist)
            artistLabel.isClickable = !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            artistLabel.refreshAccessibility()
            if durationMs == 0 && track.durationMs > 0 {
                setDuration(track.durationMs)
            } else if track.durationMs == 0 {
                setDuration(0)
            }
        } else {
            hasTrack = false
            titleLabel.frame.origin.y = 24
            titleLabel.stringValue = "Not Playing"
            titleLabel.toolTip = nil
            titleLabel.setAccessibilityValue("Not Playing")
            artistLabel.stringValue = ""
            artistLabel.toolTip = nil
            artistLabel.setAccessibilityValue("")
            artistLabel.isClickable = false
            artistLabel.refreshAccessibility()
            durationMs = 0
            positionMs = 0
            currentTimeLabel.stringValue = "0:00"
            durationTimeLabel.stringValue = "—"
            scrubber.update(fraction: 0, hasKnownDuration: false)
            setArtwork(nil)
        }
        updateTimeLabelLayout()
        updateControlsEnabled()
    }

    func setArtwork(_ image: NSImage?) {
        if let image {
            artworkView.imageScaling = .scaleProportionallyUpOrDown
            artworkView.image = image
            artworkView.contentTintColor = nil
        } else {
            artworkView.imageScaling = .scaleNone
            let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            artworkView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "No artwork")?
                .withSymbolConfiguration(config)
            artworkView.contentTintColor = PicoSpotTheme.tertiaryText
        }
    }

    func setPlaybackState(_ state: PlaybackState) {
        playbackState = state
        isPlaying = (state == .playing)
        cancelBufferingIndicator()
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playPauseButton.setSymbol(symbol, pointSize: 13, weight: .semibold, accessibility: isPlaying ? "Pause" : "Play")
        playPauseButton.alphaValue = (state == .loading ? 0.55 : 1.0)
        playPauseButton.toolTip = (state == .loading ? "Buffering…" : "Play / Pause")
        if state == .loading {
            // One-shot delay: only show the spinner if buffering lasts longer than bufferingSpinnerDelay.
            let delay = bufferingSpinnerDelay
            bufferingTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.showBufferingSpinner()
            }
        }
        updateControlsEnabled()
    }

    func setDuration(_ ms: UInt32) {
        durationMs = ms
        updateTimeLabelLayout()
        if ms > 0 {
            durationTimeLabel.stringValue = Self.formatTime(ms)
            let fraction = Double(min(positionMs, ms)) / Double(ms)
            scrubber.update(fraction: fraction, hasKnownDuration: true)
        } else {
            durationTimeLabel.stringValue = "—"
            scrubber.update(fraction: 0, hasKnownDuration: false)
        }
    }

    private func updateTimeLabelLayout() {
        if durationMs >= 3_600_000 {
            // Reserve space for h:mm:ss so 1:23:45 never truncates.
            currentTimeLabel.frame = NSRect(x: 10, y: 62.5, width: 50, height: 15)
            scrubber.frame = NSRect(x: 67, y: 59, width: 206, height: 20)
            durationTimeLabel.frame = NSRect(x: 280, y: 62.5, width: 50, height: 15)
        } else {
            currentTimeLabel.frame = NSRect(x: 14, y: 62.5, width: 40, height: 15)
            scrubber.frame = NSRect(x: 57, y: 59, width: 226, height: 20)
            durationTimeLabel.frame = NSRect(x: 286, y: 62.5, width: 40, height: 15)
        }
    }

    func setPosition(_ ms: UInt32) {
        positionMs = durationMs > 0 ? min(ms, durationMs) : ms
        let formatted = Self.formatTime(positionMs)
        if !scrubber.isDragging, currentTimeLabel.stringValue != formatted {
            currentTimeLabel.stringValue = formatted
        }
        if durationMs > 0 {
            scrubber.update(fraction: Double(positionMs) / Double(durationMs), hasKnownDuration: true)
        } else {
            scrubber.update(fraction: 0, hasKnownDuration: false)
        }
    }

    func setLiked(_ liked: Bool) {
        isLiked = liked
        let symbol = liked ? "heart.fill" : "heart"
        heartButton.setSymbol(symbol, pointSize: 14, weight: .medium, accessibility: liked ? "Remove from Liked Songs" : "Like song")
        heartButton.toolTip = liked ? "Remove from Liked Songs" : "Like song"
        updateActiveTints()
    }

    func setShuffleRepeat(shuffle: Bool, repeatMode: RepeatMode) {
        shuffleOn = shuffle
        self.repeatMode = repeatMode

        shuffleSymbolName = "shuffle"
        let shuffleLabel = shuffle ? "Shuffle: On" : "Shuffle: Off"
        shuffleAccessibilityLabel = shuffleLabel
        shuffleButton.setSymbol(shuffleSymbolName, pointSize: 12, weight: .medium, accessibility: shuffleLabel)
        shuffleButton.toolTip = shuffleLabel

        repeatSymbolName = repeatMode == .track ? "repeat.1" : "repeat"
        let repeatLabel: String
        switch repeatMode {
        case .off: repeatLabel = "Repeat: Off"
        case .context: repeatLabel = "Repeat: Context"
        case .track: repeatLabel = "Repeat: Track"
        }
        repeatAccessibilityLabel = repeatLabel
        repeatButton.setSymbol(repeatSymbolName, pointSize: 12, weight: .medium, accessibility: repeatLabel)
        repeatButton.toolTip = repeatLabel
        updateActiveTints()
    }

    private func updateActiveTints() {
        let inactive = PicoSpotTheme.secondaryText
        heartButton.normalTint = isLiked ? accent : inactive
        shuffleButton.normalTint = shuffleOn ? accent : inactive
        repeatButton.normalTint = repeatMode == .off ? inactive : accent
        needsDisplay = true
    }

    private func updateControlsEnabled() {
        needsDisplay = true
        heartButton.isEnabled = hasTrack
        shuffleButton.isEnabled = hasTrack
        previousButton.isEnabled = hasTrack
        playPauseButton.restingFillColor = hasTrack ? PicoSpotTheme.primaryInk : PicoSpotTheme.fieldFill
        playPauseButton.isEnabled = hasTrack
        nextButton.isEnabled = hasTrack
        repeatButton.isEnabled = hasTrack
    }

    var deviceMenuAnchorView: NSView { devicesButton }

    static func formatTime(_ milliseconds: UInt32) -> String {
        let totalSeconds = Int(milliseconds / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    // MARK: Testing accessors

    var debugTitle: String { titleLabel.stringValue }
    var debugArtist: String { artistLabel.stringValue }
    var debugDurationText: String { durationTimeLabel.stringValue }
    var debugCurrentTimeText: String { currentTimeLabel.stringValue }
    var debugHighlightedTickIndex: Int? { scrubber.highlightedTickIndex }
    var debugScrubberEnabled: Bool { scrubber.hasKnownDuration }
    var debugShuffleOn: Bool { shuffleOn }
    var debugRepeatMode: RepeatMode { repeatMode }
    var debugShuffleTooltip: String { shuffleButton.toolTip ?? "" }
    var debugRepeatTooltip: String { repeatButton.toolTip ?? "" }
    var debugShuffleAccessibility: String { shuffleAccessibilityLabel }
    var debugRepeatAccessibility: String { repeatAccessibilityLabel }
    var debugShuffleSymbolName: String { shuffleSymbolName }
    var debugRepeatSymbolName: String { repeatSymbolName }
    var debugShuffleShowsActiveTint: Bool { shuffleOn }
    var debugRepeatShowsActiveTint: Bool { repeatMode != .off }
    var debugArtistClickable: Bool { artistLabel.isClickable }
    var debugPlaybackState: PlaybackState { playbackState }
    var debugShuffleFrame: NSRect { shuffleButton.frame }
    var debugRepeatFrame: NSRect { repeatButton.frame }
    var debugCurrentTimeFrame: NSRect { currentTimeLabel.frame }
    var debugDurationTimeFrame: NSRect { durationTimeLabel.frame }
    var debugScrubberFrame: NSRect { scrubber.frame }
    var debugIsBuffering: Bool { isBufferingSpinnerVisible }
    var debugBufferingSpinner: NSProgressIndicator { bufferingSpinner }
    var debugPlayPauseAlpha: CGFloat { playPauseButton.alphaValue }
    var debugPlayPauseHasImage: Bool { playPauseButton.image != nil }
    var debugPlayPauseTooltip: String { playPauseButton.toolTip ?? "" }
    var debugActionsTooltip: String { actionsTrigger.toolTip ?? "" }
    var debugDevicesTooltip: String { devicesButton.toolTip ?? "" }
    var debugDevicesAccessibility: String { devicesButton.accessibilityLabel() ?? "" }
    var debugActiveDeviceName: String? { activeDeviceName }
    var debugShowsActiveDeviceIndicator: Bool { activeDeviceName != nil }
    var debugIsMuted: Bool { isMuted }
    var debugArtistLabel: ClickableArtistLabel { artistLabel }

    func debugClickShuffle() { shuffleButton.performClick(nil) }
    func debugClickRepeat() { repeatButton.performClick(nil) }
    func debugClickArtist() { artistLabel.debugClick() }

    // MARK: Actions

    @objc private func primaryPressed() { onActivateSelection?() }
    @objc private func actionsPressed() { onOpenActions?() }
    @objc private func devicesPressed() { onOpenDevices?() }
    @objc private func playPausePressed() { onPlayPause?() }
    @objc private func previousPressed() { onPrevious?() }
    @objc private func nextPressed() { onNext?() }
    @objc private func heartPressed() { onToggleLike?() }
    @objc private func shufflePressed() { onToggleShuffle?() }
    @objc private func repeatPressed() { onCycleRepeat?() }
}

/// Artist label that behaves as a subtle link when a track is playing.
@MainActor
final class ClickableArtistLabel: NSTextField {
    var onClick: (() -> Void)?
    var isClickable = false {
        didSet {
            if oldValue != isClickable {
                if !isClickable {
                    isHovered = false
                    if window?.firstResponder === self {
                        window?.makeFirstResponder(nil)
                    }
                }
                updateAppearance()
                refreshAccessibility()
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isEditable = false
        isSelectable = false
        isBordered = false
        isBezeled = false
        drawsBackground = false
        alignment = .left
        refreshAccessibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var stringValue: String {
        didSet {
            if oldValue != stringValue {
                refreshAccessibility()
            }
        }
    }

    override var acceptsFirstResponder: Bool { isClickable }

    override func becomeFirstResponder() -> Bool {
        guard isClickable else { return false }
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted || isClickable
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        needsDisplay = true
        return resigned
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isClickable else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isClickable else {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        onClick?()
    }

    override func keyDown(with event: NSEvent) {
        guard isClickable else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 49, 36, 76: // Space, Return, Enter
            onClick?()
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isClickable else { return false }
        onClick?()
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isClickable {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isClickable, window?.firstResponder === self else { return }
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 3.5, yRadius: 3.5)
        PicoSpotTheme.primaryInk.withAlphaComponent(0.78).setStroke()
        ring.lineWidth = 1.5
        ring.stroke()
    }

    func refreshAccessibility() {
        setAccessibilityRole(isClickable ? .button : .staticText)
        if isClickable {
            let text = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            setAccessibilityLabel(text.isEmpty ? "Artist" : text)
            setAccessibilityHelp("Search for artist")
        } else {
            setAccessibilityLabel(nil)
            setAccessibilityHelp(nil)
        }
        needsDisplay = true
    }

    func refreshAppearance() {
        updateAppearance()
        needsDisplay = true
    }

    private func updateAppearance() {
        textColor = (isClickable && isHovered) ? PicoSpotTheme.primaryInk : PicoSpotTheme.secondaryText
    }

    func debugClick() {
        guard isClickable else { return }
        onClick?()
    }
}

/// A native button keeps the entire label and shortcut clickable.
@MainActor
private final class ShortcutButton: NSButton {
    private var capWidth: CGFloat = 0
    private var isHovered = false { didSet { needsDisplay = true } }

    init(title: String, keys: [String]) {
        super.init(frame: .zero)
        isBordered = false
        self.title = title
        setAccessibilityLabel(title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        for key in keys.reversed() {
            let cap = KeycapView(text: key)
            addSubview(cap)
            capWidth += 20
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        for (index, cap) in subviews.compactMap({ $0 as? KeycapView }).enumerated() {
            cap.frame.origin = NSPoint(x: bounds.width - 24 - CGFloat(index) * 20, y: bounds.midY - 8.5)
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || isHovered {
            (isHighlighted ? PicoSpotTheme.selectionFill : PicoSpotTheme.hoverFill).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: PicoSpotTheme.secondaryText,
        ]
        let size = title.size(withAttributes: attributes)
        let origin = NSPoint(x: bounds.width - capWidth - 10 - size.width, y: bounds.midY - size.height / 2)
        (title as NSString).draw(at: origin, withAttributes: attributes)
    }
}
