import AppKit

// MARK: - Supporting views

@MainActor
final class SurfaceTintView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        PicoSpotTheme.surfaceTint.setFill()
        bounds.fill()
        let highlight = PicoSpotTheme.surfaceHighlight
        NSGradient(starting: highlight.withAlphaComponent(0), ending: highlight)?
            .draw(in: bounds, angle: 90)

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let px = 1.0 / scale
        let rimRect = bounds.insetBy(dx: px / 2.0, dy: px / 2.0)
        let rimPath = NSBezierPath(roundedRect: rimRect, xRadius: 13, yRadius: 13)
        rimPath.lineWidth = px
        PicoSpotTheme.innerRim.setStroke()
        rimPath.stroke()
    }
}

@MainActor
final class LibrarySelectorButton: NSView {
    var onClick: (() -> Void)?
    var titleText: String = "Home" {
        didSet {
            label.stringValue = titleText
            setAccessibilityValue(titleText)
            invalidateIntrinsicContentSize()
        }
    }

    private let label = NSTextField(labelWithString: "Home")
    private let chevron = NSImageView()
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6

        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = PicoSpotTheme.secondaryText
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false

        chevron.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .medium))
        chevron.contentTintColor = PicoSpotTheme.secondaryText
        chevron.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(chevron)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 5),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
            chevron.widthAnchor.constraint(equalToConstant: 10),
            chevron.heightAnchor.constraint(equalToConstant: 10),
        ])

        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("Library")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
        PicoSpotTheme.keycapFill.setFill()
        path.fill()
        PicoSpotTheme.innerRim.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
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
        onClick?()
    }
}

@MainActor
final class HeaderCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var onAction: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = PicoSpotTheme.tertiaryText
        label.translatesAutoresizingMaskIntoConstraints = false

        actionButton.isBordered = false
        actionButton.bezelStyle = .inline
        actionButton.font = .systemFont(ofSize: 11, weight: .medium)
        actionButton.contentTintColor = PicoSpotTheme.secondaryText
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        actionButton.isHidden = true
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(actionButton)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, actionTitle: String? = nil, onAction: (() -> Void)? = nil) {
        label.stringValue = title
        self.onAction = onAction
        if let actionTitle, onAction != nil {
            actionButton.title = actionTitle
            actionButton.isHidden = false
        } else {
            actionButton.title = ""
            actionButton.isHidden = true
        }
    }

    @objc private func actionPressed() {
        onAction?()
    }
}
