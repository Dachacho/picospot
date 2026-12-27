import AppKit

/// Command panel anchored above the footer.
@MainActor
final class ActionsPanelView: NSView {
    enum Command: Int, CaseIterable {
        case like = 0
        case shuffle = 1
        case repeatMode = 2
        case volume = 3
        case devices = 4
        case appMenu = 5
    }

    var onDismiss: (() -> Void)?
    var onToggleLike: (() -> Void)?
    var onToggleShuffle: (() -> Void)?
    var onCycleRepeat: (() -> Void)?
    var onSetVolume: ((UInt16) -> Void)?
    var onOpenDevices: (() -> Void)?
    var onOpenAppMenu: (() -> Void)?

    private let panelWidth: CGFloat = 252
    private let panelOrigin = NSPoint(x: 77, y: 161)
    private let panelHeight: CGFloat = 274 // header (40) + 6 × 37 rows + bottom pad (12)

    private let panelView = CommandSurface()
    private let headerTitleLabel = NSTextField(labelWithString: "Not Playing")
    private let cmdKeycap = KeycapView(text: "⌘")
    private let kKeycap = KeycapView(text: "K")

    private var rowViews: [ActionRowView] = []
    private let volumeSlider = MinimalVolumeSlider()
    private let muteButton = QuietSymbolButton()

    private(set) var selectedIndex: Int = 0
    private var isLiked = false
    private var hasTrack = false
    private var shuffleOn = false
    private var repeatMode: RepeatMode = .off
    private var volume: UInt16 = 52428
    private var lastNonZeroVolume: UInt16 = 52428

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    private func setupViews() {
        wantsLayer = true

        panelView.wantsLayer = true
        panelView.layer?.cornerRadius = 12
        panelView.layer?.cornerCurve = .continuous
        panelView.layer?.borderWidth = 0.5
        panelView.shadow = {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -7)
            s.shadowBlurRadius = 20
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            return s
        }()
        panelView.frame = NSRect(x: panelOrigin.x, y: panelOrigin.y, width: panelWidth, height: panelHeight)
        addSubview(panelView)

        headerTitleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        headerTitleLabel.textColor = PicoSpotTheme.secondaryText
        headerTitleLabel.lineBreakMode = .byTruncatingTail
        headerTitleLabel.maximumNumberOfLines = 1
        headerTitleLabel.frame = NSRect(x: 16, y: 12, width: 173, height: 16)
        panelView.addSubview(headerTitleLabel)

        cmdKeycap.frame = NSRect(x: 198, y: 11.5, width: 17, height: 17)
        kKeycap.frame = NSRect(x: 218, y: 11.5, width: 17, height: 17)
        panelView.addSubview(cmdKeycap)
        panelView.addSubview(kKeycap)

        for command in Command.allCases {
            let row = ActionRowView(frame: NSRect(
                x: 7,
                y: 38 + CGFloat(command.rawValue) * 37,
                width: panelWidth - 14,
                height: 35
            ))
            row.onClick = { [weak self] in
                guard let self else { return }
                self.selectedIndex = command.rawValue
                self.updateSelectionVisuals()
                self.activate(command)
            }
            row.onHover = { [weak self] hovered in
                guard let self, hovered else { return }
                if self.selectedIndex != command.rawValue {
                    self.selectedIndex = command.rawValue
                    self.updateSelectionVisuals()
                }
            }
            panelView.addSubview(row)
            rowViews.append(row)
        }

        // Volume row embeds a mute toggle on the speaker icon and a continuous slider.
        let volumeRow = rowViews[Command.volume.rawValue]
        muteButton.frame = NSRect(x: 8, y: 3.5, width: 28, height: 28)
        muteButton.cornerRadius = 5
        muteButton.target = self
        muteButton.action = #selector(toggleMute)
        muteButton.toolTip = "Mute / Unmute"
        volumeRow.addSubview(muteButton)

        volumeSlider.frame = NSRect(x: 122, y: 5.5, width: 107, height: 24)
        volumeSlider.onChange = { [weak self] fraction in
            guard let self else { return }
            let next = UInt16(max(0, min(Double(UInt16.max), fraction * Double(UInt16.max))))
            self.volume = next
            if next > 0 {
                self.lastNonZeroVolume = next
            }
            self.updateVolumeVisuals()
            self.onSetVolume?(next)
        }
        volumeRow.addSubview(volumeSlider)

        refreshRows()
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = PicoSpotTheme.scrim.cgColor
            self.panelView.layer?.backgroundColor = PicoSpotTheme.actionsSurface.cgColor
            self.panelView.layer?.borderColor = PicoSpotTheme.actionsBorder.cgColor
        }
        updateSelectionVisuals()
        needsDisplay = true
    }

    func configure(trackTitle: String?,
                   liked: Bool,
                   shuffle: Bool,
                   repeatMode: RepeatMode,
                   volume: UInt16) {
        self.hasTrack = trackTitle != nil && !(trackTitle?.isEmpty ?? true)
        self.headerTitleLabel.stringValue = hasTrack ? (trackTitle ?? "Not Playing") : "Not Playing"
        self.isLiked = liked
        self.shuffleOn = shuffle
        self.repeatMode = repeatMode
        self.volume = volume
        if volume > 0 {
            self.lastNonZeroVolume = volume
        }
        refreshRows()
    }

    func resetSelection() {
        selectedIndex = 0
        updateSelectionVisuals()
    }

    func moveSelection(by delta: Int) {
        let count = Command.allCases.count
        selectedIndex = (selectedIndex + delta + count) % count
        updateSelectionVisuals()
    }

    func activateSelected() {
        guard let command = Command(rawValue: selectedIndex) else { return }
        activate(command)
    }

    func adjustVolume(byFractionDelta delta: Double) -> Bool {
        guard selectedIndex == Command.volume.rawValue else { return false }
        let raw = Double(volume) + delta * Double(UInt16.max)
        let clamped = max(0, min(Double(UInt16.max), raw))
        let next = UInt16(clamped.rounded())
        volume = next
        if next > 0 {
            lastNonZeroVolume = next
        }
        updateVolumeVisuals()
        onSetVolume?(next)
        return true
    }

    private func activate(_ command: Command) {
        switch command {
        case .like:
            guard hasTrack else { return }
            onToggleLike?()
        case .shuffle:
            onToggleShuffle?()
        case .repeatMode:
            onCycleRepeat?()
        case .volume:
            toggleMute()
        case .devices:
            onDismiss?()
            onOpenDevices?()
        case .appMenu:
            onDismiss?()
            onOpenAppMenu?()
        }
    }

    @objc private func toggleMute() {
        if volume > 0 {
            lastNonZeroVolume = volume
            volume = 0
        } else {
            volume = max(6554, lastNonZeroVolume)
        }
        updateVolumeVisuals()
        onSetVolume?(volume)
    }

    private func refreshRows() {
        let likeTitle = isLiked ? "Remove from Liked Songs" : "Like song"
        rowViews[Command.like.rawValue].configure(
            symbol: isLiked ? "heart.fill" : "heart",
            title: likeTitle,
            trailingText: nil,
            showsReturnHint: true,
            hidesIcon: false,
            enabled: hasTrack
        )
        rowViews[Command.shuffle.rawValue].configure(
            symbol: "shuffle",
            title: "Shuffle",
            trailingText: shuffleOn ? "On" : "Off",
            showsReturnHint: false,
            hidesIcon: false,
            enabled: true
        )
        let repeatText: String
        switch repeatMode {
        case .off: repeatText = "Off"
        case .context: repeatText = "Context"
        case .track: repeatText = "Track"
        }
        rowViews[Command.repeatMode.rawValue].configure(
            symbol: repeatMode == .track ? "repeat.1" : "repeat",
            title: "Repeat",
            trailingText: repeatText,
            showsReturnHint: false,
            hidesIcon: false,
            enabled: true
        )
        rowViews[Command.volume.rawValue].configure(
            symbol: nil,
            title: "Volume",
            trailingText: nil,
            showsReturnHint: false,
            hidesIcon: true,
            enabled: true
        )
        rowViews[Command.devices.rawValue].configure(
            symbol: "hifispeaker",
            title: "Switch Device…",
            trailingText: nil,
            showsReturnHint: false,
            hidesIcon: false,
            enabled: true
        )
        rowViews[Command.appMenu.rawValue].configure(
            symbol: "ellipsis.circle",
            title: "App menu…",
            trailingText: nil,
            showsReturnHint: false,
            hidesIcon: false,
            enabled: true
        )
        updateVolumeVisuals()
        updateSelectionVisuals()
    }

    var debugPanelHeight: CGFloat { panelView.frame.height }
    var debugRowCount: Int { rowViews.count }
    var debugSelectedIndex: Int { selectedIndex }
    var debugRowTitles: [String] { rowViews.map(\.debugTitle) }
    var debugRowSymbols: [String?] { rowViews.map(\.debugSymbolName) }

    private func updateVolumeVisuals() {
        let iconName = volume > 0 ? "speaker.wave.2" : "speaker.slash"
        muteButton.setSymbol(iconName, pointSize: 13, weight: .regular, accessibility: volume > 0 ? "Mute" : "Unmute")
        muteButton.normalTint = PicoSpotTheme.primaryInk
        volumeSlider.fraction = Double(volume) / Double(UInt16.max)
    }

    private func updateSelectionVisuals() {
        for (idx, row) in rowViews.enumerated() {
            row.isSelectedRow = (idx == selectedIndex)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !panelView.frame.contains(local) {
            onDismiss?()
        }
    }
}

@MainActor
private final class CommandSurface: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class ActionRowView: NSView {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    var isSelectedRow: Bool = false {
        didSet { updateHighlight() }
    }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let trailingLabel = NSTextField(labelWithString: "")
    private let returnView = NSImageView()
    private var trackingAreaRef: NSTrackingArea?
    private var showsReturnHint = false
    private var isRowEnabled = true
    private var symbolName: String?

    var debugTitle: String { titleLabel.stringValue }
    var debugSymbolName: String? { symbolName }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7

        iconView.frame = NSRect(x: 12, y: 9.5, width: 16, height: 16)
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.frame = NSRect(x: 40, y: 9, width: 171, height: 17)
        addSubview(titleLabel)

        trailingLabel.font = .systemFont(ofSize: 12, weight: .regular)
        trailingLabel.textColor = PicoSpotTheme.secondaryText
        trailingLabel.alignment = .right
        trailingLabel.frame = NSRect(x: 174, y: 9.5, width: 52, height: 16)
        addSubview(trailingLabel)

        returnView.frame = NSRect(x: 212, y: 11.5, width: 12, height: 12)
        returnView.image = NSImage(systemSymbolName: "return", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .medium))
        returnView.contentTintColor = PicoSpotTheme.secondaryText
        returnView.isHidden = true
        addSubview(returnView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func configure(symbol: String?,
                   title: String,
                   trailingText: String?,
                   showsReturnHint: Bool,
                   hidesIcon: Bool,
                   enabled: Bool) {
        self.showsReturnHint = showsReturnHint
        self.isRowEnabled = enabled
        self.symbolName = hidesIcon ? nil : symbol
        iconView.isHidden = hidesIcon
        if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
            iconView.contentTintColor = enabled ? PicoSpotTheme.secondaryControlInk : PicoSpotTheme.tertiaryText
        }
        titleLabel.stringValue = title
        titleLabel.textColor = enabled ? PicoSpotTheme.primaryInk : PicoSpotTheme.tertiaryText
        trailingLabel.stringValue = trailingText ?? ""
        trailingLabel.isHidden = trailingText == nil
        updateHighlight()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight()
    }

    private func updateHighlight() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = self.isSelectedRow
                ? PicoSpotTheme.selectionFill.cgColor
                : NSColor.clear.cgColor
        }
        returnView.isHidden = !(showsReturnHint && isSelectedRow && isRowEnabled)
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
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

/// Minimal continuous horizontal volume slider matching the Actions panel study.
@MainActor
private final class MinimalVolumeSlider: NSView {
    var onChange: ((Double) -> Void)?
    var fraction: Double = 0.65 {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let trackY = bounds.midY - 1.5
        let trackWidth = bounds.width - 8
        let trackX: CGFloat = 4
        let clamped = max(0.0, min(1.0, fraction))

        PicoSpotTheme.remainingTick.setFill()
        NSBezierPath(roundedRect: NSRect(x: trackX, y: trackY, width: trackWidth, height: 3), xRadius: 1.5, yRadius: 1.5).fill()

        PicoSpotTheme.primaryInk.setFill()
        NSBezierPath(roundedRect: NSRect(x: trackX, y: trackY, width: trackWidth * clamped, height: 3), xRadius: 1.5, yRadius: 1.5).fill()

        let knobX = trackX + trackWidth * clamped - 4
        NSBezierPath(ovalIn: NSRect(x: knobX, y: bounds.midY - 4, width: 8, height: 8)).fill()
    }

    private func update(from event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let trackWidth = max(1.0, bounds.width - 8)
        let next = max(0.0, min(1.0, Double((local.x - 4) / trackWidth)))
        fraction = next
        onChange?(next)
    }

    override func mouseDown(with event: NSEvent) {
        update(from: event)
    }

    override func mouseDragged(with event: NSEvent) {
        update(from: event)
    }
}
