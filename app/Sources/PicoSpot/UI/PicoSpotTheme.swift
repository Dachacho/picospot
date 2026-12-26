import AppKit

/// Design tokens and lightweight pure-AppKit primitives matching DESIGN.md.
enum PicoSpotTheme {
    static func srgb(_ hex: Int, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private static func dynamic(dark: @escaping @Sendable () -> NSColor,
                                light: @escaping @Sendable () -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
            let isDark = (match == .darkAqua || match == .vibrantDark)
            return isDark ? dark() : light()
        }
    }

    private static func isHighContrast() -> Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private static func isReduceTransparency() -> Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// Smoked-glass popover surface tint (falls back to solid with Reduce Transparency).
    static var surfaceTint: NSColor {
        dynamic(
            dark: { srgb(0x141414, alpha: isReduceTransparency() ? 1.0 : 0.88) },
            light: { srgb(0xFAFAF9, alpha: isReduceTransparency() ? 1.0 : 0.90) }
        )
    }

    static var solidSurface: NSColor {
        dynamic(dark: { srgb(0x141414) }, light: { srgb(0xFAFAF9) })
    }

    /// Crisp 1-pixel inner highlight rim around the popover.
    static var innerRim: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast() ? 0.22 : 0.09) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast() ? 0.18 : 0.08) }
        )
    }

    static var primaryInk: NSColor {
        dynamic(dark: { srgb(0xF5F5F4) }, light: { srgb(0x191918) })
    }

    static var secondaryControlInk: NSColor {
        dynamic(dark: { srgb(0xD8D8DA) }, light: { srgb(0x303032) })
    }

    static var secondaryText: NSColor {
        dynamic(
            dark: { isHighContrast() ? srgb(0xCECED0) : srgb(0xA9A9AB) },
            light: { isHighContrast() ? srgb(0x3C3C3E) : srgb(0x58585A) }
        )
    }

    static var tertiaryText: NSColor {
        dynamic(
            dark: { isHighContrast() ? srgb(0xB4B4B6) : srgb(0x969698) },
            light: { isHighContrast() ? srgb(0x4E4E50) : srgb(0x68686A) }
        )
    }

    static var remainingTick: NSColor {
        dynamic(
            dark: { isHighContrast() ? srgb(0x666668) : srgb(0x484849) },
            light: { isHighContrast() ? srgb(0x9C9C9E) : srgb(0xC8C8C9) }
        )
    }

    /// Exclusively reserved for playback position and the active playing row.
    static var playheadAccent: NSColor {
        dynamic(dark: { srgb(0xFF9665) }, light: { srgb(0xAE4315) })
    }

    static var selectionFill: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast() ? 0.15 : 0.083) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast() ? 0.13 : 0.07) }
        )
    }

    static var hoverFill: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.045) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.04) }
        )
    }

    static var divider: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast() ? 0.28 : 0.16) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast() ? 0.24 : 0.14) }
        )
    }

    static var subtleBorder: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast() ? 0.22 : 0.12) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast() ? 0.20 : 0.12) }
        )
    }

    static var keycapFill: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.05) }
        )
    }

    static var keycapBorder: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast() ? 0.22 : 0.11) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast() ? 0.20 : 0.11) }
        )
    }

    static var actionsSurface: NSColor {
        dynamic(dark: { srgb(0x262627) }, light: { srgb(0xFFFFFF) })
    }

    static var actionsBorder: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast() ? 0.34 : 0.23) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast() ? 0.24 : 0.14) }
        )
    }

    static var scrim: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.40) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18) }
        )
    }

    static var fieldFill: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.045) }
        )
    }

    static var coverPlaceholderFill: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.06) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.05) }
        )
    }

    static var coverInnerEdge: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.13) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10) }
        )
    }
}

/// Four-bar audio mark: 2 pt wide, heights [6, 14, 10, 5] when active, 3 pt when collapsed.
@MainActor
final class PlaybackBarsView: NSView {
    var barColor: NSColor = PicoSpotTheme.primaryInk {
        didSet { needsDisplay = true }
    }

    var isExpanded: Bool = true {
        didSet {
            if oldValue != isExpanded {
                needsDisplay = true
            }
        }
    }

    private let activeHeights: [CGFloat] = [6, 14, 10, 5]

    override var intrinsicContentSize: NSSize {
        NSSize(width: 14, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        barColor.setFill()
        let midY = bounds.midY
        for (idx, activeHeight) in activeHeights.enumerated() {
            let h: CGFloat = isExpanded ? activeHeight : 3.0
            let rect = NSRect(x: CGFloat(idx) * 3.6, y: midY - h / 2.0, width: 2.0, height: h)
            NSBezierPath(roundedRect: rect, xRadius: 0.7, yRadius: 0.7).fill()
        }
    }
}

/// 17 × 17 pt keyboard shortcut keycap (`⌘`, `K`).
@MainActor
final class KeycapView: NSView {
    private let text: String

    init(text: String) {
        self.text = text
        super.init(frame: NSRect(x: 0, y: 0, width: 17, height: 17))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 17, height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.35, dy: 0.35)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5)
        PicoSpotTheme.keycapFill.setFill()
        path.fill()
        PicoSpotTheme.keycapBorder.setStroke()
        path.lineWidth = 0.7
        path.stroke()

        let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: PicoSpotTheme.secondaryText,
            .paragraphStyle: style,
        ]
        let textHeight = ceil(font.ascender - font.descender)
        let textRect = NSRect(x: 0, y: (bounds.height - textHeight) / 2.0 + 0.5, width: bounds.width, height: textHeight)
        (text as NSString).draw(in: textRect, withAttributes: attrs)
    }
}

/// 71-tick precision timeline scrubber with an orange playhead at `floor(fraction * 70)`.
@MainActor
final class TickScrubberView: NSControl, @preconcurrency NSAccessibilitySlider {
    static let tickCount = 71
    static let tickWidth: CGFloat = 1.5
    static let tickSpacing: CGFloat = 4.3

    var onPreviewFraction: ((Double) -> Void)?
    var onCommitFraction: ((Double) -> Void)?

    private(set) var fraction: Double = 0.0
    private(set) var hasKnownDuration: Bool = false
    private var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback position")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { hasKnownDuration }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 302, height: 18)
    }

    func update(fraction: Double, hasKnownDuration: Bool) {
        guard !isDragging else { return }
        let clamped = max(0.0, min(1.0, fraction))
        let previousTick = highlightedTickIndex
        let previousKnown = self.hasKnownDuration
        self.fraction = clamped
        self.hasKnownDuration = hasKnownDuration
        isEnabled = hasKnownDuration
        if previousTick != highlightedTickIndex || previousKnown != hasKnownDuration {
            needsDisplay = true
        }
    }

    var highlightedTickIndex: Int? {
        guard hasKnownDuration else { return nil }
        let clamped = max(0.0, min(1.0, fraction))
        return Int(floor(clamped * Double(Self.tickCount - 1)))
    }

    override func draw(_ dirtyRect: NSRect) {
        let midY = bounds.midY
        let activeIdx = highlightedTickIndex
        let elapsedColor = PicoSpotTheme.primaryInk
        let remainingColor = PicoSpotTheme.remainingTick
        let playheadColor = PicoSpotTheme.playheadAccent

        for i in 0..<Self.tickCount {
            let isPlayhead = (activeIdx == i)
            let height: CGFloat = isPlayhead ? 15.0 : (i % 5 == 0 ? 9.0 : 6.0)
            let x = CGFloat(i) * Self.tickSpacing
            let rect = NSRect(x: x, y: midY - height / 2.0, width: Self.tickWidth, height: height)

            let fill: NSColor
            if let activeIdx {
                if isPlayhead {
                    fill = playheadColor
                } else if i < activeIdx {
                    fill = elapsedColor
                } else {
                    fill = remainingColor
                }
            } else {
                fill = remainingColor
            }
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 0.5, yRadius: 0.5).fill()
        }
    }

    private func fractionForPoint(_ point: NSPoint) -> Double {
        let usableWidth = max(1.0, CGFloat(Self.tickCount - 1) * Self.tickSpacing + Self.tickWidth)
        return max(0.0, min(1.0, Double(point.x / usableWidth)))
    }

    override func mouseDown(with event: NSEvent) {
        guard hasKnownDuration else { return }
        isDragging = true
        let local = convert(event.locationInWindow, from: nil)
        fraction = fractionForPoint(local)
        needsDisplay = true
        onPreviewFraction?(fraction)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, hasKnownDuration else { return }
        let local = convert(event.locationInWindow, from: nil)
        fraction = fractionForPoint(local)
        needsDisplay = true
        onPreviewFraction?(fraction)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        guard hasKnownDuration else { return }
        let local = convert(event.locationInWindow, from: nil)
        fraction = fractionForPoint(local)
        needsDisplay = true
        onCommitFraction?(fraction)
    }

    // MARK: NSAccessibilitySlider

    override func accessibilityValue() -> Any? {
        hasKnownDuration ? Int(round(fraction * 100)) : 0
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard hasKnownDuration else { return false }
        fraction = min(1.0, fraction + 0.05)
        needsDisplay = true
        onCommitFraction?(fraction)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard hasKnownDuration else { return false }
        fraction = max(0.0, fraction - 0.05)
        needsDisplay = true
        onCommitFraction?(fraction)
        return true
    }
}

/// Hairline 1-physical-pixel divider view.
@MainActor
final class HairlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let thickness = 1.0 / scale
        PicoSpotTheme.divider.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: thickness).fill()
    }
}

/// Quiet bare-SF-Symbol button with generous hit area and subtle hover/press feedback.
@MainActor
final class QuietSymbolButton: NSButton {
    var normalTint: NSColor = PicoSpotTheme.primaryInk {
        didSet { updateTint() }
    }
    var hoverFillColor: NSColor = PicoSpotTheme.hoverFill
    var cornerRadius: CGFloat = 6

    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        updateTint()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium, accessibility: String? = nil) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        image = NSImage(systemSymbolName: name, accessibilityDescription: accessibility)?
            .withSymbolConfiguration(config)
        updateTint()
    }

    private func updateTint() {
        contentTintColor = isEnabled ? normalTint : PicoSpotTheme.remainingTick
    }

    override var isEnabled: Bool {
        didSet { updateTint() }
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
        guard isEnabled else { return }
        isHovered = true
        updateLayerBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateLayerBackground()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        layer?.backgroundColor = PicoSpotTheme.selectionFill.cgColor
        super.mouseDown(with: event)
        updateLayerBackground()
    }

    private func updateLayerBackground() {
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = (isHovered && isEnabled) ? hoverFillColor.cgColor : NSColor.clear.cgColor
    }
}
