import AppKit

/// Spotify-style Top Result hero card for the `All` search tab.
/// Uses the shared 80 px thumbnail cache and zero animations or timers.
@MainActor
final class TopResultRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TopResultRowView")
    static let rowHeight: CGFloat = 78

    enum Kind {
        case track(accent: NSColor?, isPlaying: Bool)
        case artist
        case album
        case playlist

        var badgeTitle: String {
            switch self {
            case .track: return "Song"
            case .artist: return "Artist"
            case .album: return "Album"
            case .playlist: return "Playlist"
            }
        }

        var placeholderSymbol: String {
            switch self {
            case .track: return "music.note"
            case .artist: return "person.fill"
            case .album: return "opticaldisc"
            case .playlist: return "music.note.list"
            }
        }
    }

    var onPlay: (() -> Void)?

    private let cardView = NSView()
    private let cover = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeView = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let playButton = NSButton()
    private var artworkTask: Task<Void, Never>?
    private var isPlayingTrack = false
    private var activeAccent: NSColor?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 10
        cardView.layer?.cornerCurve = .continuous
        cardView.layer?.borderWidth = 0.5
        addSubview(cardView)

        cover.wantsLayer = true
        cover.layer?.masksToBounds = true
        cover.layer?.cornerCurve = .continuous
        cover.layer?.borderWidth = 0.5
        cover.setAccessibilityElement(false)
        cardView.addSubview(cover)

        titleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        cardView.addSubview(titleLabel)

        badgeView.wantsLayer = true
        badgeView.layer?.cornerRadius = 7.5
        badgeView.layer?.cornerCurve = .continuous
        cardView.addSubview(badgeView)

        badgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        badgeLabel.textColor = PicoSpotTheme.secondaryText
        badgeLabel.alignment = .center
        badgeLabel.lineBreakMode = .byClipping
        badgeLabel.maximumNumberOfLines = 1
        badgeView.addSubview(badgeLabel)

        subtitleLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        cardView.addSubview(subtitleLabel)

        playButton.isBordered = false
        playButton.bezelStyle = .inline
        playButton.imagePosition = .imageOnly
        playButton.imageScaling = .scaleNone
        playButton.wantsLayer = true
        playButton.layer?.cornerRadius = 16
        playButton.target = self
        playButton.action = #selector(playPressed)
        cardView.addSubview(playButton)

        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAccessibilityAppearance()
    }

    func refreshAccessibilityAppearance() {
        updateColors()
        if let activeAccent {
            titleLabel.textColor = activeAccent
        } else {
            titleLabel.textColor = PicoSpotTheme.primaryInk
        }
        badgeLabel.textColor = PicoSpotTheme.secondaryText
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        if cover.imageScaling == .scaleNone {
            cover.contentTintColor = PicoSpotTheme.tertiaryText
        }
        needsDisplay = true
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cardView.layer?.backgroundColor = PicoSpotTheme.fieldFill.cgColor
            cardView.layer?.borderColor = PicoSpotTheme.innerRim.cgColor
            cardView.layer?.borderWidth = PicoSpotTheme.isHighContrast ? 1.0 : 0.5
            cover.layer?.backgroundColor = PicoSpotTheme.coverPlaceholderFill.cgColor
            cover.layer?.borderColor = PicoSpotTheme.coverInnerEdge.cgColor
            badgeView.layer?.backgroundColor = PicoSpotTheme.keycapFill.cgColor
            playButton.layer?.backgroundColor = (activeAccent ?? PicoSpotTheme.primaryInk).cgColor
        }
        playButton.contentTintColor = PicoSpotTheme.solidSurface
    }

    override func layout() {
        super.layout()
        cardView.frame = NSRect(x: 12, y: 3, width: max(0, bounds.width - 24), height: max(0, bounds.height - 6))
        let cw = cardView.bounds.width
        let ch = cardView.bounds.height

        let coverSize: CGFloat = 52
        cover.frame = NSRect(x: 10, y: floor((ch - coverSize) / 2), width: coverSize, height: coverSize)

        let playSize: CGFloat = 32
        playButton.frame = NSRect(x: cw - 12 - playSize, y: floor((ch - playSize) / 2), width: playSize, height: playSize)

        let textX: CGFloat = 72
        let textMaxW = max(0, playButton.frame.minX - textX - 10)
        titleLabel.frame = NSRect(x: textX, y: 15, width: textMaxW, height: 20)

        let badgeTextW = ceil((badgeLabel.stringValue as NSString).size(withAttributes: [.font: badgeLabel.font ?? .systemFont(ofSize: 10, weight: .semibold)]).width)
        let badgeW = min(textMaxW, badgeTextW + 12)
        badgeView.frame = NSRect(x: textX, y: 39, width: badgeW, height: 16)
        badgeLabel.frame = NSRect(x: 0, y: 1, width: badgeW, height: 14)

        let subX = badgeView.frame.maxX + 6
        let subW = max(0, playButton.frame.minX - subX - 10)
        subtitleLabel.frame = NSRect(x: subX, y: 39, width: subW, height: 16)
    }

    func configure(
        title: String,
        subtitle: String,
        kind: Kind,
        artworkURL: URL?,
        cache: ArtworkCache,
        onPlay: (() -> Void)?
    ) {
        resetContent()
        self.onPlay = onPlay
        titleLabel.stringValue = title
        badgeLabel.stringValue = kind.badgeTitle
        subtitleLabel.stringValue = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty

        switch kind {
        case let .track(accent, isPlaying):
            activeAccent = accent
            isPlayingTrack = accent != nil && isPlaying
            titleLabel.textColor = accent ?? PicoSpotTheme.primaryInk
            cover.layer?.cornerRadius = 6
        case .artist:
            cover.layer?.cornerRadius = 26
        case .album, .playlist:
            cover.layer?.cornerRadius = 6
        }

        let symbolName = isPlayingTrack ? "pause.fill" : "play.fill"
        let actionLabel = isPlayingTrack ? "Pause \(title)" : "Play \(title)"
        playButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: actionLabel)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        playButton.setAccessibilityLabel(actionLabel)
        playButton.toolTip = actionLabel
        playButton.isHidden = onPlay == nil

        let fullTip = [title, kind.badgeTitle, subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        toolTip = fullTip
        setAccessibilityLabel("Top Result, \(fullTip)")
        updateColors()
        needsLayout = true

        if let artworkURL, let cached = cache.cachedImage(for: artworkURL, maxPixelSize: 80) {
            cover.contentTintColor = nil
            cover.imageScaling = .scaleProportionallyUpOrDown
            cover.image = cached
            return
        }
        cover.imageScaling = .scaleNone
        cover.contentTintColor = PicoSpotTheme.tertiaryText
        cover.image = NSImage(systemSymbolName: kind.placeholderSymbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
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
        guard activeAccent != nil else { return }
        activeAccent = color
        titleLabel.textColor = color
        updateColors()
    }

    @objc private func playPressed() {
        onPlay?()
    }

    var debugTitleText: String { titleLabel.stringValue }
    var debugTrailingText: String { subtitleLabel.stringValue }
    var debugBadgeText: String { badgeLabel.stringValue }
    func debugClickPlay() { playPressed() }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetContent()
    }

    func resetContent() {
        artworkTask?.cancel()
        artworkTask = nil
        onPlay = nil
        activeAccent = nil
        isPlayingTrack = false
        cover.image = nil
        titleLabel.stringValue = ""
        titleLabel.textColor = PicoSpotTheme.primaryInk
        badgeLabel.stringValue = ""
        subtitleLabel.stringValue = ""
        subtitleLabel.isHidden = false
        playButton.isHidden = false
        toolTip = nil
        setAccessibilityLabel(nil)
    }
}
