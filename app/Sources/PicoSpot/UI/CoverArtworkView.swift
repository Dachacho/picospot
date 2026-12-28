import AppKit
import QuartzCore

/// Rounded album/artist cover view that renders raster artwork directly onto a
/// dedicated `CALayer` (`contentsGravity = .resizeAspectFill`) and keeps the SF
/// Symbol placeholder in a separate static `NSImageView`.
///
/// Separating raster artwork from the SF Symbol placeholder avoids AppKit's
/// `NSImageView` / `_NSImageViewSimpleImageView` layout and scaling glitches
/// when toggling between symbol images (`.scaleNone` + `alignmentRectInsets`)
/// and raster covers (`.scaleProportionallyUpOrDown`).
@MainActor
final class CoverArtworkView: NSView {
    private let artworkLayerView = ArtworkLayerView()
    private let placeholderView = NSImageView()
    private var placeholderSymbol: String
    private var placeholderPointSize: CGFloat
    private var placeholderAccessibility: String?

    private(set) var image: NSImage?

    var cornerRadius: CGFloat {
        didSet {
            guard cornerRadius != oldValue else { return }
            layer?.cornerRadius = cornerRadius
        }
    }

    init(
        frame frameRect: NSRect = .zero,
        cornerRadius: CGFloat = 7,
        placeholderSymbol: String = "music.note",
        placeholderPointSize: CGFloat = 18,
        placeholderAccessibility: String? = nil
    ) {
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = placeholderSymbol
        self.placeholderPointSize = placeholderPointSize
        self.placeholderAccessibility = placeholderAccessibility
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        self.cornerRadius = 7
        self.placeholderSymbol = "music.note"
        self.placeholderPointSize = 18
        self.placeholderAccessibility = nil
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5

        artworkLayerView.frame = bounds
        artworkLayerView.autoresizingMask = [.width, .height]
        artworkLayerView.isHidden = true
        artworkLayerView.setAccessibilityElement(false)
        addSubview(artworkLayerView)

        placeholderView.imageFrameStyle = .none
        placeholderView.imageScaling = .scaleNone
        placeholderView.imageAlignment = .alignCenter
        placeholderView.frame = bounds
        placeholderView.autoresizingMask = [.width, .height]
        placeholderView.setAccessibilityElement(false)
        addSubview(placeholderView)

        applyPlaceholderSymbol()
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        artworkLayerView.frame = bounds
        placeholderView.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = PicoSpotTheme.coverPlaceholderFill.cgColor
            self.layer?.borderColor = PicoSpotTheme.coverInnerEdge.cgColor
        }
        placeholderView.contentTintColor = PicoSpotTheme.tertiaryText
    }

    func setPlaceholder(symbol: String, pointSize: CGFloat, accessibility: String? = nil) {
        placeholderSymbol = symbol
        placeholderPointSize = pointSize
        placeholderAccessibility = accessibility
        applyPlaceholderSymbol()
    }

    func setImage(_ image: NSImage?) {
        if let image,
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            self.image = image
            artworkLayerView.frame = bounds
            artworkLayerView.cgImage = cgImage
            artworkLayerView.isHidden = false
            placeholderView.isHidden = true
        } else {
            self.image = nil
            artworkLayerView.cgImage = nil
            artworkLayerView.isHidden = true
            placeholderView.isHidden = false
        }
    }

    private func applyPlaceholderSymbol() {
        let config = NSImage.SymbolConfiguration(pointSize: placeholderPointSize, weight: .regular)
        placeholderView.image = NSImage(
            systemSymbolName: placeholderSymbol,
            accessibilityDescription: placeholderAccessibility
        )?.withSymbolConfiguration(config)
        placeholderView.contentTintColor = PicoSpotTheme.tertiaryText
    }

    // MARK: Testing accessors

    var debugArtworkFrame: NSRect { artworkLayerView.frame }
    var debugArtworkLayerFrame: NSRect { artworkLayerView.layer?.frame ?? .zero }
    var debugArtworkContentsGravity: CALayerContentsGravity? { artworkLayerView.layer?.contentsGravity }
    var debugHasArtworkContents: Bool { artworkLayerView.layer?.contents != nil }
    var debugIsShowingPlaceholder: Bool { !placeholderView.isHidden && artworkLayerView.isHidden }
}

@MainActor
private final class ArtworkLayerView: NSView {
    var cgImage: CGImage? {
        didSet {
            needsDisplay = true
            applyContents()
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        applyContents()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        applyContents()
    }

    override func updateLayer() {
        applyContents()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyContents()
    }

    private func applyContents() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = cgImage
        layer.contentsGravity = .resizeAspectFill
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer.masksToBounds = true
        CATransaction.commit()
    }
}
