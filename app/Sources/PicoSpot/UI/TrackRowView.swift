import AppKit

/// Custom NSTableRowView that draws the neutral 322×35 rounded-5 selection pill
/// (and faint hover fill) specified in DESIGN.md instead of the default blue selection.
@MainActor
final class MinimalTableRowView: NSTableRowView {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    var isSelectableRow = true

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected, isSelectableRow else { return }
        let pill = NSRect(x: 9, y: 1, width: max(0, bounds.width - 18), height: max(0, bounds.height - 2))
        PicoSpotTheme.selectionFill.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered, !isSelected, isSelectableRow else { return }
        let pill = NSRect(x: 9, y: 1, width: max(0, bounds.width - 18), height: max(0, bounds.height - 2))
        PicoSpotTheme.hoverFill.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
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
        if isHovered {
            isHovered = false
            needsDisplay = true
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isSelectableRow = true
    }
}

/// Text-only 37 pt row view matching DESIGN.md:
/// - Numbered track row: 01..99 (grows for 100+) or orange 4-bar mark when active, title, trailing artist (<=131 pt).
/// - Playlist / search row: title at x 19 (or orange bars if playing), right-aligned trailing metadata/count.
/// - Back row: chevron.left + playlist name.
@MainActor
final class TrackRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TrackRowView")

    enum Style {
        case numberedTrack(index: Int, isCurrentTrack: Bool, isPlaying: Bool)
        case unnumberedTrack(isCurrentTrack: Bool, isPlaying: Bool)
        case playlist(trackCount: Int?)
        case searchItem(trailing: String)
        case back(playlistName: String)
    }

    private let indexLabel = NSTextField(labelWithString: "")
    private let playingBars = PlaybackBarsView()
    private let backChevron = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let trailingLabel = NSTextField(labelWithString: "")

    private var titleLeadingConstraint: NSLayoutConstraint!
    private var trailingWidthMaxConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        indexLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        indexLabel.textColor = PicoSpotTheme.tertiaryText
        indexLabel.alignment = .left
        indexLabel.translatesAutoresizingMaskIntoConstraints = false

        playingBars.barColor = PicoSpotTheme.playheadAccent
        playingBars.isHidden = true
        playingBars.translatesAutoresizingMaskIntoConstraints = false

        backChevron.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        backChevron.contentTintColor = PicoSpotTheme.secondaryText
        backChevron.isHidden = true
        backChevron.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13.2, weight: .regular)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        trailingLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        trailingLabel.textColor = PicoSpotTheme.secondaryText
        trailingLabel.alignment = .right
        trailingLabel.lineBreakMode = .byTruncatingTail
        trailingLabel.maximumNumberOfLines = 1
        trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
        trailingLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        trailingLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(indexLabel)
        addSubview(playingBars)
        addSubview(backChevron)
        addSubview(titleLabel)
        addSubview(trailingLabel)

        titleLeadingConstraint = titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 47)
        trailingWidthMaxConstraint = trailingLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 131)

        NSLayoutConstraint.activate([
            indexLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 19),
            indexLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            playingBars.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 19),
            playingBars.centerYAnchor.constraint(equalTo: centerYAnchor),
            playingBars.widthAnchor.constraint(equalToConstant: 14),
            playingBars.heightAnchor.constraint(equalToConstant: 14),

            backChevron.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 19),
            backChevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            backChevron.widthAnchor.constraint(equalToConstant: 12),
            backChevron.heightAnchor.constraint(equalToConstant: 14),

            titleLeadingConstraint,
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingLabel.leadingAnchor, constant: -10),

            trailingLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            trailingLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailingWidthMaxConstraint,
        ])
    }

    func configure(title: String, trailing: String, style: Style) {
        indexLabel.isHidden = true
        playingBars.isHidden = true
        backChevron.isHidden = true
        titleLabel.font = .systemFont(ofSize: 13.2, weight: .regular)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        trailingLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        trailingLabel.textColor = PicoSpotTheme.secondaryText

        switch style {
        case .numberedTrack(let index, let isCurrentTrack, let isPlaying):
            if isCurrentTrack {
                playingBars.isHidden = false
                playingBars.isExpanded = isPlaying
                titleLeadingConstraint.constant = 47
            } else {
                indexLabel.isHidden = false
                let formatted = index < 100 ? String(format: "%02d", index) : "\(index)"
                indexLabel.stringValue = formatted
                // Allow index column to grow cleanly for 3-digit (100+) playlists.
                titleLeadingConstraint.constant = index >= 100 ? 54 : 47
            }
            titleLabel.stringValue = title
            trailingLabel.stringValue = trailing

        case .unnumberedTrack(let isCurrentTrack, let isPlaying):
            if isCurrentTrack {
                playingBars.isHidden = false
                playingBars.isExpanded = isPlaying
                titleLeadingConstraint.constant = 41
            } else {
                titleLeadingConstraint.constant = 19
            }
            titleLabel.stringValue = title
            trailingLabel.stringValue = trailing

        case .playlist(let trackCount):
            titleLeadingConstraint.constant = 19
            titleLabel.stringValue = title
            trailingLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            trailingLabel.textColor = PicoSpotTheme.tertiaryText
            if let trackCount {
                trailingLabel.stringValue = "\(trackCount)"
            } else {
                trailingLabel.stringValue = ""
            }

        case .searchItem(let trailingText):
            titleLeadingConstraint.constant = 19
            titleLabel.stringValue = title
            trailingLabel.stringValue = trailingText

        case .back(let playlistName):
            backChevron.isHidden = false
            titleLeadingConstraint.constant = 36
            titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            titleLabel.textColor = PicoSpotTheme.secondaryText
            titleLabel.stringValue = playlistName
            trailingLabel.stringValue = ""
        }

        titleLabel.toolTip = title.isEmpty ? nil : title
        trailingLabel.toolTip = trailingLabel.stringValue.isEmpty ? nil : trailingLabel.stringValue
        setAccessibilityLabel(trailingLabel.stringValue.isEmpty ? title : "\(title), \(trailingLabel.stringValue)")
    }

    var debugTitleText: String { titleLabel.stringValue }
    var debugTrailingText: String { trailingLabel.stringValue }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetContent()
    }

    func resetContent() {
        indexLabel.stringValue = ""
        indexLabel.isHidden = true
        playingBars.isHidden = true
        backChevron.isHidden = true
        titleLabel.stringValue = ""
        trailingLabel.stringValue = ""
    }
}
