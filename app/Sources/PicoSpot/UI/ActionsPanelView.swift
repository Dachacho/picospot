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
    private var activeDeviceName: String?
    private var panelVisibilityToken = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                layer?.removeAllAnimations()
                layer?.transform = CATransform3DIdentity
            } else {
                alphaValue = 1
                layer?.transform = CATransform3DIdentity
            }
        }
    }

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

        volumeSlider.frame = NSRect(x: 104, y: 5.5, width: 72, height: 24)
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
        muteButton.normalTint = PicoSpotTheme.primaryInk
        volumeSlider.needsDisplay = true
        rowViews.forEach { $0.refreshAppearance() }
        updateSelectionVisuals()
        needsDisplay = true
    }

    /// Live refresh after Reduce Transparency, Increase Contrast, or appearance changes.
    func refreshAccessibilityDisplayOptions() {
        updateColors()
        needsDisplay = true
    }

    var showAnimationDuration: TimeInterval = 0.16
    var hideAnimationDuration: TimeInterval = 0.11

    /// Restrained fade + lift transition (skipped when Reduce Motion is enabled).
    func setPanelVisible(_ visible: Bool) {
        panelVisibilityToken += 1
        let token = panelVisibilityToken
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            layer?.removeAllAnimations()
            layer?.transform = CATransform3DIdentity
            alphaValue = visible ? 1 : 0
            isHidden = !visible
            return
        }
        if visible {
            let duration = showAnimationDuration
            isHidden = false
            alphaValue = 0
            animateLift(from: 6, to: 0, duration: duration, timing: .easeOut)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1
            }
        } else {
            guard !isHidden else { return }
            let duration = hideAnimationDuration
            animateLift(from: 0, to: -4, duration: duration, timing: .easeIn)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.panelVisibilityToken == token else { return }
                self.isHidden = true
            })
        }
    }

    private func animateLift(from: CGFloat, to: CGFloat, duration: CFTimeInterval, timing: CAMediaTimingFunctionName) {
        guard let layer else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: timing)
        layer.add(animation, forKey: "actionsPanel.lift")
        layer.transform = CATransform3DIdentity
    }

    func configure(trackTitle: String?,
                   liked: Bool,
                   shuffle: Bool,
                   repeatMode: RepeatMode,
                   volume: UInt16,
                   activeDeviceName: String? = nil) {
        self.hasTrack = trackTitle != nil && !(trackTitle?.isEmpty ?? true)
        self.headerTitleLabel.stringValue = hasTrack ? (trackTitle ?? "Not Playing") : "Not Playing"
        self.isLiked = liked
        self.shuffleOn = shuffle
        self.repeatMode = repeatMode
        self.volume = volume
        if volume > 0 {
            self.lastNonZeroVolume = volume
        }
        let trimmed = activeDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeDeviceName = (trimmed?.isEmpty ?? true) ? nil : trimmed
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
            shortcutHint: "⌘L",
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
            trailingText: volumeReadoutText,
            shortcutHint: "← →",
            showsReturnHint: false,
            hidesIcon: true,
            enabled: true
        )
        rowViews[Command.devices.rawValue].configure(
            symbol: "hifispeaker",
            title: "Switch Device…",
            trailingText: activeDeviceName,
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
    var debugRowTrailingTexts: [String] { rowViews.map(\.debugTrailingText) }
    var debugActiveDeviceName: String? { activeDeviceName }
    var debugVolumeReadoutText: String { volumeReadoutText }
    var debugVolumeSlider: MinimalVolumeSlider { volumeSlider }
    var debugRows: [ActionRowView] { rowViews }
    var debugIsVisible: Bool { !isHidden }

    func debugPressRow(at index: Int) -> Bool {
        guard rowViews.indices.contains(index) else { return false }
        return rowViews[index].accessibilityPerformPress()
    }

    private var volumeReadoutText: String {
        if volume == 0 { return "Muted" }
        return "\(Int(round(Double(volume) / Double(UInt16.max) * 100)))%"
    }

    private func updateVolumeVisuals() {
        let iconName = volume > 0 ? "speaker.wave.2" : "speaker.slash"
        muteButton.setSymbol(iconName, pointSize: 13, weight: .regular, accessibility: volume > 0 ? "Mute" : "Unmute")
        muteButton.normalTint = PicoSpotTheme.primaryInk
        volumeSlider.fraction = Double(volume) / Double(UInt16.max)
        rowViews[Command.volume.rawValue].updateTrailingText(volumeReadoutText)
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
final class ActionRowView: NSView {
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
    private var trailingText: String?
    private var shortcutHint: String?

    var debugTitle: String { titleLabel.stringValue }
    var debugSymbolName: String? { symbolName }
    var debugTrailingText: String { trailingLabel.stringValue }
    var debugShortcutHint: String? { shortcutHint }
    var debugEnabled: Bool { isRowEnabled }
    var debugAccessibilityLabel: String? { accessibilityLabel() }
    var debugAccessibilityValue: Any? { accessibilityValue() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        setAccessibilityElement(true)
        setAccessibilityRole(.button)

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
        trailingLabel.lineBreakMode = .byTruncatingTail
        trailingLabel.maximumNumberOfLines = 1
        trailingLabel.frame = NSRect(x: 180, y: 9.5, width: 46, height: 16)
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
                   shortcutHint: String? = nil,
                   showsReturnHint: Bool,
                   hidesIcon: Bool,
                   enabled: Bool) {
        self.showsReturnHint = showsReturnHint
        self.isRowEnabled = enabled
        self.symbolName = hidesIcon ? nil : symbol
        self.trailingText = trailingText
        self.shortcutHint = shortcutHint
        iconView.isHidden = hidesIcon
        if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
            iconView.contentTintColor = enabled ? PicoSpotTheme.secondaryControlInk : PicoSpotTheme.tertiaryText
        }
        titleLabel.stringValue = title
        titleLabel.textColor = enabled ? PicoSpotTheme.primaryInk : PicoSpotTheme.tertiaryText
        let displayedTrailing = trailingText ?? shortcutHint
        trailingLabel.stringValue = displayedTrailing ?? ""
        trailingLabel.isHidden = displayedTrailing == nil
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilityValue(displayedTrailing)
        setAccessibilityEnabled(enabled)
        setAccessibilityHelp(shortcutHint.map { "Shortcut: \($0)" })
        updateHighlight()
    }

    func updateTrailingText(_ text: String) {
        trailingText = text
        trailingLabel.stringValue = text
        trailingLabel.isHidden = text.isEmpty
        setAccessibilityValue(text.isEmpty ? nil : text)
    }

    func refreshAppearance() {
        iconView.contentTintColor = isRowEnabled ? PicoSpotTheme.secondaryControlInk : PicoSpotTheme.tertiaryText
        titleLabel.textColor = isRowEnabled ? PicoSpotTheme.primaryInk : PicoSpotTheme.tertiaryText
        trailingLabel.textColor = PicoSpotTheme.secondaryText
        returnView.contentTintColor = PicoSpotTheme.secondaryText
        updateHighlight()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isRowEnabled else { return false }
        onClick?()
        return true
    }

    private func updateHighlight() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = self.isSelectedRow
                ? PicoSpotTheme.selectionFill.cgColor
                : NSColor.clear.cgColor
        }
        let showReturn = showsReturnHint && isSelectedRow && isRowEnabled
        returnView.isHidden = !showReturn
        let trailingWidth: CGFloat = showReturn ? 28 : 46
        trailingLabel.frame = NSRect(x: 180, y: 9.5, width: trailingWidth, height: 16)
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
final class MinimalVolumeSlider: NSView {
    var onChange: ((Double) -> Void)?
    var fraction: Double = 0.65 {
        didSet {
            needsDisplay = true
            if window != nil {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Volume")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted || acceptsFirstResponder
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        needsDisplay = true
        return resigned
    }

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

        if window?.firstResponder === self {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 4, yRadius: 4)
            PicoSpotTheme.primaryInk.withAlphaComponent(0.78).setStroke()
            ring.lineWidth = 1.25
            ring.stroke()
        }
    }

    private func update(from event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let trackWidth = max(1.0, bounds.width - 8)
        let next = max(0.0, min(1.0, Double((local.x - 4) / trackWidth)))
        fraction = next
        onChange?(next)
    }

    private func adjust(by delta: Double) {
        let next = max(0.0, min(1.0, fraction + delta))
        guard next != fraction else { return }
        fraction = next
        onChange?(next)
    }

    override func accessibilityValue() -> Any? {
        let clamped = max(0.0, min(1.0, fraction))
        return "\(Int(round(clamped * 100)))%"
    }

    override func accessibilityPerformIncrement() -> Bool {
        adjust(by: 0.05)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        adjust(by: -0.05)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // Left arrow
            adjust(by: -0.05)
        case 124: // Right arrow
            adjust(by: 0.05)
        default:
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        update(from: event)
    }

    override func mouseDragged(with event: NSEvent) {
        update(from: event)
    }
}
