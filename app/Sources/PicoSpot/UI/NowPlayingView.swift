import AppKit

/// Top playback region (340 × 197 pt) matching DESIGN.md:
/// header wordmark + Actions ⌘K, 52×52 cover, single-line metadata + neutral heart,
/// 71-tick precision scrubber with orange playhead, mono timestamps, and quiet transport.
@MainActor
final class NowPlayingView: NSView {
    var onPlayPause: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onSeek: ((UInt32) -> Void)?
    var onToggleLike: (() -> Void)?
    var onToggleShuffle: (() -> Void)?
    var onCycleRepeat: (() -> Void)?
    var onClickArtist: (() -> Void)?
    var onOpenActions: (() -> Void)?

    // Header
    private let headerBars = PlaybackBarsView()
    private let wordmarkLabel = NSTextField(labelWithString: "picospot")
    private let actionsTrigger = ActionsHeaderButton()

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

    // Divider
    private let divider = HairlineView()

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

    private func setupViews() {
        wantsLayer = true

        // Header (center y = 23)
        headerBars.barColor = PicoSpotTheme.primaryInk
        headerBars.isExpanded = false
        headerBars.frame = NSRect(x: 19, y: 16, width: 14, height: 14)
        addSubview(headerBars)

        wordmarkLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        wordmarkLabel.textColor = PicoSpotTheme.primaryInk
        wordmarkLabel.setAccessibilityLabel("PicoSpot")
        wordmarkLabel.frame = NSRect(x: 40, y: 15, width: 120, height: 17)
        addSubview(wordmarkLabel)

        actionsTrigger.frame = NSRect(x: 219, y: 7, width: 112, height: 32)
        actionsTrigger.onClick = { [weak self] in self?.onOpenActions?() }
        actionsTrigger.toolTip = "Actions (⌘K)"
        addSubview(actionsTrigger)

        // Cover (x 19, y 56, 52×52, radius 4, fine inner edge)
        coverContainer.wantsLayer = true
        coverContainer.layer?.cornerRadius = 4
        coverContainer.layer?.masksToBounds = true
        coverContainer.layer?.borderWidth = 0.7
        coverContainer.frame = NSRect(x: 19, y: 56, width: 52, height: 52)
        addSubview(coverContainer)

        artworkView.imageScaling = .scaleProportionallyUpOrDown
        artworkView.imageFrameStyle = .none
        artworkView.frame = coverContainer.bounds
        artworkView.autoresizingMask = [.width, .height]
        coverContainer.addSubview(artworkView)

        // Metadata (x 86, title y 72, artist y 94, 192 pt width)
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.frame = NSRect(x: 86, y: 60, width: 192, height: 24)
        addSubview(titleLabel)

        artistLabel.font = .systemFont(ofSize: 13, weight: .regular)
        artistLabel.textColor = PicoSpotTheme.secondaryText
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.maximumNumberOfLines = 1
        artistLabel.frame = NSRect(x: 86, y: 86, width: 192, height: 17)
        artistLabel.onClick = { [weak self] in self?.onClickArtist?() }
        addSubview(artistLabel)

        // Heart centered at (310, 81) in 36×36 target
        heartButton.frame = NSRect(x: 292, y: 63, width: 36, height: 36)
        heartButton.cornerRadius = 8
        heartButton.target = self
        heartButton.action = #selector(heartPressed)
        heartButton.toolTip = "Like song"
        addSubview(heartButton)

        // Timeline (x 19..321, center y 131)
        scrubber.frame = NSRect(x: 19, y: 122, width: 302, height: 18)
        scrubber.onPreviewFraction = { [weak self] fraction in
            guard let self, self.durationMs > 0 else { return }
            let previewMs = UInt32(round(Double(self.durationMs) * fraction))
            self.currentTimeLabel.stringValue = Self.formatTime(previewMs)
        }
        scrubber.onCommitFraction = { [weak self] fraction in
            guard let self, self.durationMs > 0 else { return }
            let targetMs = UInt32(max(0, min(Double(self.durationMs), round(Double(self.durationMs) * fraction))))
            self.positionMs = targetMs
            self.currentTimeLabel.stringValue = Self.formatTime(targetMs)
            self.onSeek?(targetMs)
        }
        addSubview(scrubber)

        // Elapsed & total times at y 152 (center)
        currentTimeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        currentTimeLabel.textColor = PicoSpotTheme.secondaryText
        currentTimeLabel.alignment = .left
        currentTimeLabel.frame = NSRect(x: 19, y: 145, width: 52, height: 15)
        addSubview(currentTimeLabel)

        durationTimeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        durationTimeLabel.textColor = PicoSpotTheme.secondaryText
        durationTimeLabel.alignment = .right
        durationTimeLabel.frame = NSRect(x: 269, y: 145, width: 52, height: 15)
        addSubview(durationTimeLabel)

        // Transport centers at x 123, 170, 217, y 165 (30×32 targets)
        // Quiet Shuffle/Repeat flank the transport at x 62 and x 248.
        shuffleButton.frame = NSRect(x: 62, y: 149, width: 30, height: 32)
        shuffleButton.setSymbol("shuffle", pointSize: 12, weight: .medium, accessibility: "Shuffle: Off")
        shuffleButton.normalTint = PicoSpotTheme.tertiaryText
        shuffleButton.target = self
        shuffleButton.action = #selector(shufflePressed)
        shuffleButton.toolTip = "Shuffle: Off"
        addSubview(shuffleButton)

        previousButton.frame = NSRect(x: 108, y: 149, width: 30, height: 32)
        previousButton.setSymbol("backward.fill", pointSize: 13, weight: .medium, accessibility: "Previous track")
        previousButton.normalTint = PicoSpotTheme.secondaryControlInk
        previousButton.target = self
        previousButton.action = #selector(previousPressed)
        previousButton.toolTip = "Previous"
        addSubview(previousButton)

        playPauseButton.frame = NSRect(x: 155, y: 149, width: 30, height: 32)
        playPauseButton.setSymbol("play.fill", pointSize: 16, weight: .semibold, accessibility: "Play")
        playPauseButton.normalTint = PicoSpotTheme.primaryInk
        playPauseButton.target = self
        playPauseButton.action = #selector(playPausePressed)
        playPauseButton.toolTip = "Play / Pause"
        addSubview(playPauseButton)

        nextButton.frame = NSRect(x: 202, y: 149, width: 30, height: 32)
        nextButton.setSymbol("forward.fill", pointSize: 13, weight: .medium, accessibility: "Next track")
        nextButton.normalTint = PicoSpotTheme.secondaryControlInk
        nextButton.target = self
        nextButton.action = #selector(nextPressed)
        nextButton.toolTip = "Next"
        addSubview(nextButton)

        repeatButton.frame = NSRect(x: 248, y: 149, width: 30, height: 32)
        repeatButton.setSymbol("repeat", pointSize: 12, weight: .medium, accessibility: "Repeat: Off")
        repeatButton.normalTint = PicoSpotTheme.tertiaryText
        repeatButton.target = self
        repeatButton.action = #selector(repeatPressed)
        repeatButton.toolTip = "Repeat: Off"
        addSubview(repeatButton)

        // Full-width hairline at y 196 (bottom edge of 197 pt header)
        divider.frame = NSRect(x: 0, y: 196, width: 340, height: 1)
        divider.autoresizingMask = [.width]
        addSubview(divider)

        setArtwork(nil)
        setLiked(false)
        setShuffleRepeat(shuffle: false, repeatMode: .off)
        setTrack(nil)
        updateLayerColors()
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

    // MARK: State updates

    func setTrack(_ track: EngineTrack?) {
        if let track, !track.title.isEmpty {
            hasTrack = true
            titleLabel.stringValue = track.title
            titleLabel.toolTip = track.title
            titleLabel.setAccessibilityValue(track.title)
            artistLabel.stringValue = track.artist
            artistLabel.toolTip = track.artist
            artistLabel.setAccessibilityValue(track.artist)
            artistLabel.isClickable = !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if durationMs == 0 && track.durationMs > 0 {
                setDuration(track.durationMs)
            } else if track.durationMs == 0 {
                setDuration(0)
            }
        } else {
            hasTrack = false
            titleLabel.stringValue = "Not Playing"
            titleLabel.toolTip = nil
            titleLabel.setAccessibilityValue("Not Playing")
            artistLabel.stringValue = ""
            artistLabel.toolTip = nil
            artistLabel.setAccessibilityValue("")
            artistLabel.isClickable = false
            durationMs = 0
            positionMs = 0
            currentTimeLabel.stringValue = "0:00"
            durationTimeLabel.stringValue = "—"
            scrubber.update(fraction: 0, hasKnownDuration: false)
            setArtwork(nil)
        }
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
        headerBars.isExpanded = isPlaying
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playPauseButton.setSymbol(symbol, pointSize: 16, weight: .semibold, accessibility: isPlaying ? "Pause" : "Play")
        playPauseButton.normalTint = PicoSpotTheme.primaryInk
        playPauseButton.alphaValue = (state == .loading ? 0.55 : 1.0)
        playPauseButton.toolTip = (state == .loading ? "Buffering…" : "Play / Pause")
        updateControlsEnabled()
    }

    func setDuration(_ ms: UInt32) {
        durationMs = ms
        if ms > 0 {
            durationTimeLabel.stringValue = Self.formatTime(ms)
            let fraction = Double(min(positionMs, ms)) / Double(ms)
            scrubber.update(fraction: fraction, hasKnownDuration: true)
        } else {
            durationTimeLabel.stringValue = "—"
            scrubber.update(fraction: 0, hasKnownDuration: false)
        }
    }

    func setPosition(_ ms: UInt32) {
        positionMs = durationMs > 0 ? min(ms, durationMs) : ms
        let formatted = Self.formatTime(positionMs)
        if currentTimeLabel.stringValue != formatted {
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
        heartButton.normalTint = liked ? PicoSpotTheme.primaryInk : PicoSpotTheme.secondaryText
        heartButton.toolTip = liked ? "Remove from Liked Songs" : "Like song"
    }

    func setShuffleRepeat(shuffle: Bool, repeatMode: RepeatMode) {
        shuffleOn = shuffle
        self.repeatMode = repeatMode

        shuffleSymbolName = "shuffle"
        let shuffleLabel = shuffle ? "Shuffle: On" : "Shuffle: Off"
        shuffleAccessibilityLabel = shuffleLabel
        shuffleButton.setSymbol(shuffleSymbolName, pointSize: 12, weight: .medium, accessibility: shuffleLabel)
        shuffleButton.normalTint = shuffle ? PicoSpotTheme.primaryInk : PicoSpotTheme.tertiaryText
        shuffleButton.toolTip = shuffleLabel

        switch repeatMode {
        case .off:
            repeatSymbolName = "repeat"
            repeatButton.normalTint = PicoSpotTheme.tertiaryText
        case .context:
            repeatSymbolName = "repeat"
            repeatButton.normalTint = PicoSpotTheme.primaryInk
        case .track:
            repeatSymbolName = "repeat.1"
            repeatButton.normalTint = PicoSpotTheme.primaryInk
        }
        let repeatLabel: String
        switch repeatMode {
        case .off: repeatLabel = "Repeat: Off"
        case .context: repeatLabel = "Repeat: Context"
        case .track: repeatLabel = "Repeat: Track"
        }
        repeatAccessibilityLabel = repeatLabel
        repeatButton.setSymbol(repeatSymbolName, pointSize: 12, weight: .medium, accessibility: repeatLabel)
        repeatButton.toolTip = repeatLabel
    }

    private func updateControlsEnabled() {
        heartButton.isEnabled = hasTrack
        shuffleButton.isEnabled = hasTrack
        previousButton.isEnabled = hasTrack
        playPauseButton.isEnabled = hasTrack
        nextButton.isEnabled = hasTrack
        repeatButton.isEnabled = hasTrack
    }

    var deviceMenuAnchorView: NSView { actionsTrigger }

    static func formatTime(_ milliseconds: UInt32) -> String {
        let totalSeconds = Int(milliseconds / 1000)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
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

    func debugClickShuffle() { shuffleButton.performClick(nil) }
    func debugClickRepeat() { repeatButton.performClick(nil) }
    func debugClickArtist() { artistLabel.debugClick() }

    // MARK: Actions

    @objc private func playPausePressed() { onPlayPause?() }
    @objc private func previousPressed() { onPrevious?() }
    @objc private func nextPressed() { onNext?() }
    @objc private func heartPressed() { onToggleLike?() }
    @objc private func shufflePressed() { onToggleShuffle?() }
    @objc private func repeatPressed() { onCycleRepeat?() }
}

/// Artist label that behaves as a subtle link when a track is playing.
@MainActor
private final class ClickableArtistLabel: NSTextField {
    var onClick: (() -> Void)?
    var isClickable = false {
        didSet {
            if oldValue != isClickable {
                if !isClickable { isHovered = false }
                updateAppearance()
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
        focusRingType = .none
        alignment = .left
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        onClick?()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isClickable {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    private func updateAppearance() {
        textColor = (isClickable && isHovered) ? PicoSpotTheme.primaryInk : PicoSpotTheme.secondaryText
    }

    func debugClick() {
        guard isClickable else { return }
        onClick?()
    }
}

/// Clickable "Actions  ⌘ K" header trigger with subtle hover feedback.
@MainActor
private final class ActionsHeaderButton: NSView {
    var onClick: (() -> Void)?

    private let label = NSTextField(labelWithString: "Actions")
    private let cmdCap = KeycapView(text: "⌘")
    private let kCap = KeycapView(text: "K")
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6

        label.font = .systemFont(ofSize: 12, weight: .regular)
        label.textColor = PicoSpotTheme.secondaryText
        label.alignment = .right
        label.frame = NSRect(x: 6, y: 8.5, width: 51, height: 15)
        addSubview(label)

        cmdCap.frame = NSRect(x: 65, y: 7.5, width: 17, height: 17)
        kCap.frame = NSRect(x: 85, y: 7.5, width: 17, height: 17)
        addSubview(cmdCap)
        addSubview(kCap)

        setAccessibilityRole(.button)
        setAccessibilityLabel("Actions")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = PicoSpotTheme.hoverFill.cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = PicoSpotTheme.selectionFill.cgColor
        }
        onClick?()
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}
