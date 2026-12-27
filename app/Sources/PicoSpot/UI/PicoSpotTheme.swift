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

    static var isReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var isHighContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    static var isReduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static var shouldDifferentiateWithoutColor: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
    }

    static func motionDuration(_ seconds: TimeInterval, reduceMotion: Bool = isReduceMotion) -> TimeInterval {
        reduceMotion ? 0 : seconds
    }

    static var microMotionDuration: TimeInterval {
        motionDuration(0.10)
    }

    static var surfaceInDuration: TimeInterval {
        motionDuration(0.18)
    }

    static var surfaceOutDuration: TimeInterval {
        motionDuration(0.12)
    }

    /// Smoked-glass popover surface tint (falls back to solid with Reduce Transparency).
    static var surfaceTint: NSColor {
        dynamic(
            dark: { srgb(0x121212, alpha: isReduceTransparency ? 1.0 : 0.94) },
            light: { srgb(0xF8F8FA, alpha: isReduceTransparency ? 1.0 : 0.95) }
        )
    }

    static var solidSurface: NSColor {
        dynamic(dark: { srgb(0x121212) }, light: { srgb(0xF8F8FA) })
    }

    static var surfaceHighlight: NSColor {
        dynamic(dark: { srgb(0xFFFFFF, alpha: 0.03) }, light: { srgb(0xFFFFFF, alpha: 0.56) })
    }

    /// Crisp 1-pixel inner highlight rim around the popover.
    static var innerRim: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.22 : 0.09) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.18 : 0.08) }
        )
    }

    /// Neutral ≥3:1 selection outline under Increase Contrast; subtle inner rim otherwise.
    static var selectionBorder: NSColor {
        dynamic(
            dark: {
                NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.55 : 0.09)
            },
            light: {
                NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.50 : 0.08)
            }
        )
    }

    /// Visible keyboard focus ring; switches to a neutral stroke under Increase Contrast.
    static var focusRingColor: NSColor {
        isHighContrast
            ? dynamic(
                dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95) },
                light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.95) }
            )
            : NSColor.controlAccentColor
    }

    static var primaryInk: NSColor {
        dynamic(dark: { srgb(0xF1F1F4) }, light: { srgb(0x1B1B20) })
    }

    static var secondaryControlInk: NSColor {
        dynamic(dark: { srgb(0xD8D8DA) }, light: { srgb(0x303032) })
    }

    static var secondaryText: NSColor {
        dynamic(
            dark: { isHighContrast ? srgb(0xCECED0) : srgb(0xA5A5AF) },
            light: { isHighContrast ? srgb(0x3C3C3E) : srgb(0x61616B) }
        )
    }

    static var tertiaryText: NSColor {
        dynamic(
            dark: { isHighContrast ? srgb(0xB4B4B6) : srgb(0x94949F) },
            light: { isHighContrast ? srgb(0x4E4E50) : srgb(0x696974) }
        )
    }

    static var remainingTick: NSColor {
        dynamic(
            dark: { isHighContrast ? srgb(0x666668) : srgb(0x494950) },
            light: { isHighContrast ? srgb(0x9C9C9E) : srgb(0xC8C8C9) }
        )
    }

    /// Spoken playback timestamp, e.g. "1:23".
    static func formatSpokenTime(_ milliseconds: UInt32) -> String {
        let totalSeconds = Int(milliseconds / 1000)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Braun Amber for setup, stopped playback and covers without a usable hue.
    static let fallbackAccent = dynamic(dark: { srgb(0xFF945E) }, light: { srgb(0xC2410C) })

    /// Sample only the player's decoded thumbnail. The dynamic color retains no image data.
    @MainActor static func extractAccent(from image: NSImage?) -> NSColor {
        guard let source = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return fallbackAccent }

        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16 * 16 * 4) { pixels in
            guard let context = CGContext(
                data: pixels.baseAddress, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return fallbackAccent }
            context.setBlendMode(.copy)
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: 16, height: 16))

            var counts = [Int](repeating: 0, count: 12)
            var saturationSums = [Double](repeating: 0, count: 12)
            var midtoneSums = [Double](repeating: 0, count: 12)
            var rgbSums = [SIMD3<Double>](repeating: .zero, count: 12)

            for offset in stride(from: 0, to: 16 * 16 * 4, by: 4) {
                let alpha = Double(pixels[offset + 3])
                guard alpha >= 128 else { continue }
                let rgb = SIMD3(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2])) / alpha
                let peak = rgb.max()
                let minimum = rgb.min()
                guard peak > 0.14, minimum < 0.93 else { continue }
                let saturation = (peak - minimum) / peak
                guard saturation >= 0.14 else { continue }

                let chroma = peak - minimum
                let hue: Double
                if peak == rgb.x {
                    hue = ((rgb.y - rgb.z) / chroma).truncatingRemainder(dividingBy: 6)
                } else if peak == rgb.y {
                    hue = (rgb.z - rgb.x) / chroma + 2
                } else {
                    hue = (rgb.x - rgb.y) / chroma + 4
                }
                var degrees = hue * 60
                if degrees < 0 { degrees += 360 }
                let bucket = min(11, max(0, Int(degrees / 30)))

                // Favor vivid midtones over highlights and noisy, almost-black shadows.
                let luma = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
                let midtoneWeight = 1.0 - abs(luma - 0.5)
                counts[bucket] += 1
                saturationSums[bucket] += saturation
                midtoneSums[bucket] += midtoneWeight
                rgbSums[bucket] += rgb
            }

            var bestScore = 0.0
            var bestIndex = -1
            for bucket in 0..<12 where counts[bucket] > 0 {
                let count = Double(counts[bucket])
                let meanSaturation = saturationSums[bucket] / count
                let meanMidtoneWeight = midtoneSums[bucket] / count
                let score = count * meanSaturation * meanMidtoneWeight
                if score > bestScore {
                    bestScore = score
                    bestIndex = bucket
                }
            }
            guard bestIndex >= 0, counts[bestIndex] > 0 else { return fallbackAccent }
            let averageRGB = rgbSums[bestIndex] / Double(counts[bestIndex])
            return playbackColor(for: averageRGB)
        }
    }

    private static func playbackColor(for rgb: SIMD3<Double>) -> NSColor {
        // Normalize the winning hue once. Mixing it with white controls HSB saturation,
        // then scaling all three channels together controls brightness.
        let peak = rgb.max()
        let chroma = peak - rgb.min()
        let hue = (rgb - rgb.min()) / chroma
        let saturation = chroma / peak
        func color(saturation: Double, brightness: Double) -> SIMD3<Double> {
            (1 - (1 - hue) * saturation) * brightness
        }
        func luminance(_ c: SIMD3<Double>) -> Double {
            func linear(_ v: Double) -> Double {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(c.x) + 0.7152 * linear(c.y) + 0.0722 * linear(c.z)
        }

        // Blue needs more white on charcoal. Yellow and green need more depth on paper.
        var darkSaturation = min(0.64, max(0.36, saturation))
        var dark = color(saturation: darkSaturation, brightness: 0.99)
        while luminance(dark) < 0.38, darkSaturation > 0 {
            darkSaturation = max(0, darkSaturation - 0.025)
            dark = color(saturation: darkSaturation, brightness: 0.99)
        }
        let lightSaturation = min(0.94, max(0.78, saturation))
        var lightBrightness = 0.74
        var light = color(saturation: lightSaturation, brightness: lightBrightness)
        while luminance(light) > 0.11, lightBrightness > 0 {
            lightBrightness = max(0, lightBrightness - 0.025)
            light = color(saturation: lightSaturation, brightness: lightBrightness)
        }
        let darkInk = NSColor(srgbRed: dark.x, green: dark.y, blue: dark.z, alpha: 1)
        let lightInk = NSColor(srgbRed: light.x, green: light.y, blue: light.z, alpha: 1)
        return dynamic(dark: { darkInk }, light: { lightInk })
    }

    static var selectionFill: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.15 : 0.075) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.13 : 0.07) }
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
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.28 : 0.1) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.24 : 0.115) }
        )
    }

    static var subtleBorder: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.22 : 0.12) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.20 : 0.12) }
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
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.22 : 0.11) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.20 : 0.11) }
        )
    }

    static var playerFill: NSColor {
        dynamic(dark: { srgb(0xFFFFFF, alpha: 0.025) }, light: { srgb(0xFFFFFF, alpha: 0.46) })
    }

    static var actionsSurface: NSColor {
        dynamic(dark: { srgb(0x232323) }, light: { srgb(0xFFFFFF) })
    }

    static var actionsBorder: NSColor {
        dynamic(
            dark: { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isHighContrast ? 0.34 : 0.16) },
            light: { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: isHighContrast ? 0.24 : 0.115) }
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
        let rect = bounds.insetBy(dx: 0.25, dy: 0.25)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5)
        PicoSpotTheme.keycapFill.setFill()
        path.fill()
        PicoSpotTheme.keycapBorder.setStroke()
        path.lineWidth = 0.5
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

/// Resizable 71-tick seek control. Drawing and hit testing share the same endpoints.
@MainActor
final class TickScrubberView: NSControl, @preconcurrency NSAccessibilitySlider {
    static let tickCount = 71
    static let tickWidth: CGFloat = 1.5
    private var tickStride: CGFloat {
        max(0, bounds.width - Self.tickWidth) / CGFloat(Self.tickCount - 1)
    }

    var onPreviewFraction: ((Double) -> Void)?
    var onCommitFraction: ((Double) -> Void)?
    var onCancelDrag: (() -> Void)?
    var durationMs: UInt32 = 0
    var elapsedColor = PicoSpotTheme.fallbackAccent {
        didSet { needsDisplay = true }
    }

    private(set) var fraction: Double = 0.0
    private(set) var hasKnownDuration: Bool = false
    private(set) var isDragging = false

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
        NSSize(width: 226, height: 20)
    }

    func update(fraction: Double, hasKnownDuration: Bool) {
        if !hasKnownDuration { isDragging = false }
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

    func cancelDragging() {
        guard isDragging else { return }
        isDragging = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let midY = bounds.midY
        let activeIdx = highlightedTickIndex
        let remainingColor = PicoSpotTheme.remainingTick
        let playheadColor = PicoSpotTheme.primaryInk

        for i in 0..<Self.tickCount {
            let isPlayhead = (activeIdx == i)
            let height: CGFloat = isPlayhead ? 12.0 : (i % 5 == 0 ? 7.0 : 4.5)
            let x = CGFloat(i) * tickStride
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
        let usableWidth = max(1, bounds.width - Self.tickWidth)
        return max(0, min(1, Double((point.x - Self.tickWidth / 2) / usableWidth)))
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: -3, dy: -3)
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4).fill()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            guard isDragging else {
                super.keyDown(with: event)
                return
            }
            cancelDragging()
            onCancelDrag?()
            needsDisplay = true
            return
        }
        guard hasKnownDuration, durationMs > 0 else {
            super.keyDown(with: event)
            return
        }
        let duration = Int64(durationMs)
        let current = Int64((max(0, min(1, fraction)) * Double(duration)).rounded())
        var target: Int64?
        switch event.keyCode {
        case 123: target = current - 5_000
        case 124: target = current + 5_000
        case 116: target = current + 15_000
        case 121: target = current - 15_000
        case 115: target = 0
        case 119: target = duration
        default: break
        }
        guard let target else {
            super.keyDown(with: event)
            return
        }
        let clamped = max(0, min(duration, target))
        fraction = Double(clamped) / Double(duration)
        needsDisplay = true
        onPreviewFraction?(fraction)
        onCommitFraction?(fraction)
        NSAccessibility.post(element: self, notification: .valueChanged)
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
        guard hasKnownDuration, durationMs > 0 else { return "0:00" }
        let positionMs = UInt32((max(0, min(1, fraction)) * Double(durationMs)).rounded())
        return "\(PicoSpotTheme.formatSpokenTime(positionMs)) of \(PicoSpotTheme.formatSpokenTime(durationMs))"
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
    var cornerRadius: CGFloat = 6 { didSet { updateLayerBackground() } }
    var restingFillColor: NSColor = .clear { didSet { updateLayerBackground() } }
    var pressedFillColor: NSColor = PicoSpotTheme.selectionFill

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
        setAccessibilityLabel(accessibility)
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        image = NSImage(systemSymbolName: name, accessibilityDescription: accessibility)?
            .withSymbolConfiguration(config)
        updateTint()
    }

    private func updateTint() {
        contentTintColor = isEnabled ? normalTint : PicoSpotTheme.remainingTick
    }

    override var isEnabled: Bool {
        didSet {
            updateTint()
            updateLayerBackground()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerBackground()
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = pressedFillColor.cgColor
        }
        super.mouseDown(with: event)
        updateLayerBackground()
    }

    private func updateLayerBackground() {
        layer?.cornerRadius = cornerRadius
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = isHovered && isEnabled ? hoverFillColor : restingFillColor
            layer?.backgroundColor = fill.cgColor
        }
    }
}
