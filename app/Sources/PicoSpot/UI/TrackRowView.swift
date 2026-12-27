import AppKit

/// Keyboard focus stays neutral, even when the selected track is playing.
@MainActor
final class LibraryTableRowView: NSTableRowView {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    var isSelectableRow = true

    private var highlight: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 8, yRadius: 8)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected, isSelectableRow else { return }
        let path = highlight
        PicoSpotTheme.selectionFill.setFill()
        path.fill()
        PicoSpotTheme.selectionBorder.setStroke()
        path.lineWidth = PicoSpotTheme.isHighContrast ? 1.5 : 0.5
        path.stroke()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isSelected, isSelectableRow else { return }
        PicoSpotTheme.hoverFill.setFill()
        highlight.fill()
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
        guard isSelectableRow else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func clearHover() {
        guard isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clearHover()
        isSelectableRow = true
    }
}

/// A reused cell owns only its current thumbnail. No images are attached to the list model.
@MainActor
final class TrackRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TrackRowView")
    static let rowHeight: CGFloat = 48

    enum Style {
        case track(durationMs: Int, accent: NSColor?, isPlaying: Bool)
        case playlist(trackCount: Int?)
        case likedSongs
        case album
        case artist
        case back
    }

    private let cover = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")
    private let playingBars = PlaybackBarsView()
    private let chevron = NSImageView()
    private var artworkTask: Task<Void, Never>?
    private var isBack = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cover.wantsLayer = true
        cover.layer?.masksToBounds = true
        cover.layer?.cornerCurve = .continuous
        cover.layer?.borderWidth = 0.5
        cover.setAccessibilityElement(false)

        for label in [titleLabel, subtitleLabel, durationLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        durationLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        durationLabel.textColor = PicoSpotTheme.tertiaryText
        durationLabel.alignment = .right
        chevron.contentTintColor = PicoSpotTheme.tertiaryText
        for subview in [cover, titleLabel, subtitleLabel, durationLabel, playingBars, chevron] {
            addSubview(subview)
        }
        updateCoverColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAccessibilityAppearance()
    }

    private func updateCoverColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.layer?.backgroundColor = PicoSpotTheme.coverPlaceholderFill.cgColor
            cover.layer?.borderColor = PicoSpotTheme.coverInnerEdge.cgColor
        }
    }

    /// Re-resolves layer and dynamic text colors after display options change live.
    func refreshAccessibilityAppearance() {
        updateCoverColors()
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        durationLabel.textColor = PicoSpotTheme.tertiaryText
        chevron.contentTintColor = PicoSpotTheme.tertiaryText
        if !isBack, cover.imageScaling == .scaleNone {
            cover.contentTintColor = PicoSpotTheme.tertiaryText
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let mid = bounds.midY
        let leading: CGFloat = isBack ? 34 : 58
        let trailing: CGFloat = isBack ? 17 : (durationLabel.isHidden ? 40 : 65)
        let width = max(0, bounds.width - leading - trailing)
        cover.frame = NSRect(x: 16, y: mid - 16, width: 32, height: 32)
        titleLabel.frame = NSRect(x: leading, y: mid - (subtitleLabel.isHidden ? 8 : 16), width: width, height: 17)
        subtitleLabel.frame = NSRect(x: leading, y: mid + 1, width: width, height: 16)
        durationLabel.frame = NSRect(x: bounds.width - 60, y: mid - 7, width: 44, height: 16)
        playingBars.frame = NSRect(x: bounds.width - 33, y: mid - 7, width: 14, height: 14)
        chevron.frame = NSRect(x: isBack ? 16 : bounds.width - 29, y: mid - 7, width: 12, height: 14)
    }

    func configure(title: String, subtitle: String, style: Style, artworkURL: URL?, cache: ArtworkCache) {
        resetContent()
        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13.25, weight: .regular)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        subtitleLabel.stringValue = subtitle
        var symbol = "music.note"
        var state = ""
        var kind = "Song"
        cover.layer?.cornerRadius = 5
        switch style {
        case let .track(durationMs, accent, isPlaying):
            kind = "Song"
            if let accent {
                titleLabel.font = .systemFont(ofSize: 13.25, weight: .medium)
                playingBars.isHidden = false
                updatePlaybackAccent(accent)
                playingBars.isExpanded = isPlaying
                state = isPlaying ? "Playing" : "Paused"
            } else if durationMs > 0 {
                durationLabel.stringValue = NowPlayingView.formatTime(UInt32(clamping: durationMs))
                durationLabel.isHidden = false
            }
        case .playlist(let count):
            kind = "Playlist"
            symbol = "music.note.list"
            subtitleLabel.stringValue = count.map { $0 == 1 ? "1 track" : "\($0) tracks" } ?? "Playlist"
            chevron.isHidden = false
        case .likedSongs:
            kind = "Liked Songs"
            symbol = "heart.fill"
            chevron.isHidden = false
        case .artist:
            kind = "Artist"
            symbol = "person.fill"
            cover.layer?.cornerRadius = 16
            chevron.isHidden = false
        case .album:
            kind = "Album"
            symbol = "opticaldisc"
            chevron.isHidden = false
        case .back:
            kind = "Back"
            isBack = true
            cover.isHidden = true
            chevron.isHidden = false
            titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            titleLabel.textColor = PicoSpotTheme.secondaryText
        }
        if !chevron.isHidden {
            chevron.image = NSImage(systemSymbolName: isBack ? "chevron.left" : "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        }
        subtitleLabel.isHidden = subtitleLabel.stringValue.isEmpty
        let tooltip = [title, subtitleLabel.stringValue]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        toolTip = tooltip
        let description = [title, subtitleLabel.stringValue, durationLabel.stringValue, state]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        setAccessibilityLabel(description.isEmpty ? kind : "\(kind), \(description)")
        needsLayout = true

        guard !isBack else { return }
        if let artworkURL, let cached = cache.cachedImage(for: artworkURL, maxPixelSize: 80) {
            cover.contentTintColor = nil
            cover.imageScaling = .scaleProportionallyUpOrDown
            cover.image = cached
            return
        }
        cover.imageScaling = .scaleNone
        cover.contentTintColor = PicoSpotTheme.tertiaryText
        cover.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        guard let artworkURL else { return }
        artworkTask = Task { [weak self] in
            guard !Task.isCancelled,
                  let image = await cache.image(for: artworkURL, maxPixelSize: 80),
                  !Task.isCancelled, let self else { return }
            cover.contentTintColor = nil
            cover.imageScaling = .scaleProportionallyUpOrDown
            cover.image = image
        }
    }

    func updatePlaybackAccent(_ color: NSColor) {
        guard !playingBars.isHidden else { return }
        titleLabel.textColor = color
        playingBars.barColor = color
    }

    var debugTitleText: String { titleLabel.stringValue }
    var debugTrailingText: String { subtitleLabel.stringValue }
    var debugDuration: String { durationLabel.stringValue }
    var debugShowsPlayingBars: Bool { !playingBars.isHidden }
    var debugThumbnail: NSImage? { cover.imageScaling == .scaleNone ? nil : cover.image }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetContent()
    }

    func resetContent() {
        artworkTask?.cancel()
        artworkTask = nil
        cover.image = nil
        cover.isHidden = false
        if !playingBars.isHidden {
            titleLabel.textColor = PicoSpotTheme.primaryInk
            playingBars.barColor = PicoSpotTheme.fallbackAccent
        }
        playingBars.isHidden = true
        chevron.isHidden = true
        isBack = false
        durationLabel.isHidden = true
        durationLabel.stringValue = ""
        titleLabel.stringValue = ""
        subtitleLabel.stringValue = ""
        toolTip = nil
        setAccessibilityLabel(nil)
    }
}
