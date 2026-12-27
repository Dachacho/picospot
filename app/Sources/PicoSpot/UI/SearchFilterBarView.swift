import AppKit

enum SearchFilter: Int, CaseIterable, Sendable {
    case all = 0
    case songs
    case artists
    case albums
    case playlists

    var title: String {
        switch self {
        case .all: return "All"
        case .songs: return "Songs"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .playlists: return "Playlists"
        }
    }

    var searchType: SpotifyWebAPIClient.SearchType? {
        switch self {
        case .all: return nil
        case .songs: return .track
        case .artists: return .artist
        case .albums: return .album
        case .playlists: return .playlist
        }
    }
}

/// Horizontal Spotify-style category pill strip (`All · Songs · Artists · Albums · Playlists`).
@MainActor
final class SearchFilterBarView: NSView {
    static let height: CGFloat = 34

    var onSelectFilter: ((SearchFilter) -> Void)?

    private(set) var selectedFilter: SearchFilter = .all
    private let stack = NSStackView()
    private var buttons: [SearchFilter: FilterPillButton] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 16, bottom: 5, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        for filter in SearchFilter.allCases {
            let pill = FilterPillButton(title: filter.title)
            pill.tag = filter.rawValue
            pill.target = self
            pill.action = #selector(pillPressed(_:))
            pill.setAccessibilityLabel("Filter by \(filter.title)")
            pill.heightAnchor.constraint(equalToConstant: 24).isActive = true
            buttons[filter] = pill
            stack.addArrangedSubview(pill)
        }
        updateSelection()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelectedFilter(_ filter: SearchFilter) {
        guard selectedFilter != filter else { return }
        selectedFilter = filter
        updateSelection()
    }

    func cycleFilter(by delta: Int) -> SearchFilter {
        let all = SearchFilter.allCases
        let currentIndex = all.firstIndex(of: selectedFilter) ?? 0
        let nextIndex = (currentIndex + delta % all.count + all.count) % all.count
        let next = all[nextIndex]
        setSelectedFilter(next)
        return next
    }

    func refreshAccessibilityAppearance() {
        for pill in buttons.values {
            pill.refreshAppearance()
        }
    }

    @objc private func pillPressed(_ sender: NSButton) {
        guard let filter = SearchFilter(rawValue: sender.tag) else { return }
        if filter != selectedFilter {
            selectedFilter = filter
            updateSelection()
        }
        onSelectFilter?(filter)
    }

    private func updateSelection() {
        for (filter, pill) in buttons {
            pill.isActivePill = (filter == selectedFilter)
        }
    }

    var debugPillTitles: [String] {
        SearchFilter.allCases.compactMap { buttons[$0]?.title }
    }
}

@MainActor
private final class FilterPillButton: NSButton {
    var isActivePill = false {
        didSet {
            setAccessibilityValue(isActivePill ? "selected" : nil)
            refreshAppearance()
        }
    }

    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .inline
        font = .systemFont(ofSize: 11.5, weight: .medium)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 18, height: 24)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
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
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    func refreshAppearance() {
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            if isActivePill {
                layer?.backgroundColor = PicoSpotTheme.primaryInk.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            } else {
                layer?.backgroundColor = (isHovered ? PicoSpotTheme.selectionFill : PicoSpotTheme.keycapFill).cgColor
                layer?.borderWidth = PicoSpotTheme.isHighContrast ? 1.0 : 0.5
                layer?.borderColor = PicoSpotTheme.innerRim.cgColor
            }
        }
        let textColor = isActivePill ? PicoSpotTheme.solidSurface : PicoSpotTheme.secondaryText
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: isActivePill ? .semibold : .medium),
                .foregroundColor: textColor,
            ]
        )
    }
}
