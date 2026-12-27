import AppKit

/// First-run BYO Spotify Client ID + Spotify Soloist API Key onboarding view
/// aligned to the 340 × 480 pt, 19 pt inset geometry in DESIGN.md.
@MainActor
final class OnboardingViewController: NSViewController {
    var onSignIn: ((String, String) -> Void)?

    private let headerBars = PlaybackBarsView()
    private let wordmarkLabel = NSTextField(labelWithString: "picospot")

    private let titleLabel = NSTextField(labelWithString: "Connect PicoSpot")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "You need Spotify Premium and a developer app.")
    private let dashboardButton = NSButton(title: "Open Spotify Dashboard", target: nil, action: nil)

    private let redirectHeading = NSTextField(labelWithString: "Redirect URI")
    private let redirectBox = SetupFieldBackground()
    private let redirectLabel = NSTextField(labelWithString: OAuthPKCEClient.redirectURI)
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)

    private let clientIDHeading = NSTextField(labelWithString: "Client ID")
    private let clientIDField = NSTextField()

    private let soloistKeyHeading = NSTextField(labelWithString: "Soloist API Key")
    private let soloistKeyField = NSSecureTextField()
    private let soloistHintLabel = NSTextField(labelWithString: "Add a key to play music directly on this Mac.")

    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let signInButton = SignInButton(title: "Sign in with Spotify", target: nil, action: nil)

    private var isBusy = false
    private var copyFeedbackTask: Task<Void, Never>?

    override func loadView() {
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        root.wantsLayer = true
        self.view = root

        // Top wordmark header (center y 23)
        headerBars.barColor = PicoSpotTheme.fallbackAccent
        headerBars.isExpanded = true
        headerBars.frame = NSRect(x: 19, y: 16, width: 14, height: 14)
        root.addSubview(headerBars)

        wordmarkLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        wordmarkLabel.textColor = PicoSpotTheme.primaryInk
        wordmarkLabel.setAccessibilityLabel("PicoSpot")
        wordmarkLabel.frame = NSRect(x: 40, y: 15, width: 120, height: 17)
        root.addSubview(wordmarkLabel)

        // y 56..124: Connect PicoSpot + explanation + Open Spotify Dashboard
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.frame = NSRect(x: 19, y: 56, width: 302, height: 24)
        root.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        subtitleLabel.frame = NSRect(x: 19, y: 82, width: 302, height: 18)
        root.addSubview(subtitleLabel)

        dashboardButton.isBordered = false
        dashboardButton.alignment = .left
        dashboardButton.attributedTitle = NSAttributedString(
            string: "Open Spotify Dashboard ↗",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                         .foregroundColor: PicoSpotTheme.fallbackAccent]
        )
        dashboardButton.target = self
        dashboardButton.action = #selector(openDashboard)
        dashboardButton.frame = NSRect(x: 20, y: 100, width: 199, height: 22)
        root.addSubview(dashboardButton)

        // y 136..192: Redirect URI + copy
        redirectHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        redirectHeading.textColor = PicoSpotTheme.secondaryText
        redirectHeading.frame = NSRect(x: 19, y: 136, width: 302, height: 15)
        root.addSubview(redirectHeading)

        redirectBox.frame = NSRect(x: 19, y: 155, width: 302, height: 32)
        root.addSubview(redirectBox)

        redirectLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        redirectLabel.textColor = PicoSpotTheme.primaryInk
        redirectLabel.isSelectable = true
        redirectLabel.frame = NSRect(x: 10, y: 8, width: 222, height: 16)
        redirectBox.addSubview(redirectLabel)

        copyButton.isBordered = false
        copyButton.contentTintColor = PicoSpotTheme.fallbackAccent
        copyButton.controlSize = .small
        copyButton.target = self
        copyButton.action = #selector(copyRedirectURI)
        copyButton.frame = NSRect(x: 236, y: 6, width: 58, height: 20)
        redirectBox.addSubview(copyButton)

        // y 204..332: Client ID & Soloist API Key
        clientIDHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        clientIDHeading.textColor = PicoSpotTheme.secondaryText
        clientIDHeading.frame = NSRect(x: 19, y: 204, width: 302, height: 15)
        root.addSubview(clientIDHeading)

        addField(clientIDField, label: clientIDHeading, placeholder: "Paste your client ID", y: 223)

        soloistKeyHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        soloistKeyHeading.textColor = PicoSpotTheme.secondaryText
        soloistKeyHeading.frame = NSRect(x: 19, y: 267, width: 302, height: 15)
        root.addSubview(soloistKeyHeading)

        addField(soloistKeyField, label: soloistKeyHeading, placeholder: "Optional for sign-in", y: 286)

        soloistHintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        soloistHintLabel.textColor = PicoSpotTheme.tertiaryText
        soloistHintLabel.frame = NSRect(x: 19, y: 321, width: 302, height: 15)
        root.addSubview(soloistHintLabel)

        // Reserve three lines so a missing-engine message fits.
        statusLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        statusLabel.textColor = .systemRed
        statusLabel.alignment = .left
        statusLabel.maximumNumberOfLines = 3
        statusLabel.isHidden = true
        statusLabel.frame = NSRect(x: 19, y: 348, width: 302, height: 48)
        root.addSubview(statusLabel)

        // y 412..450: Primary Sign in with Spotify button
        signInButton.isBordered = false
        signInButton.keyEquivalent = "\r"
        signInButton.target = self
        signInButton.action = #selector(submit)
        signInButton.frame = NSRect(x: 19, y: 412, width: 302, height: 38)
        root.addSubview(signInButton)
    }

    private func addField(_ field: NSTextField, label: NSTextField, placeholder: String, y: CGFloat) {
        let box = SetupFieldBackground(frame: NSRect(x: 19, y: y, width: 302, height: 32))
        view.addSubview(box)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 12.5)
        field.textColor = PicoSpotTheme.primaryInk
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder, attributes: [.foregroundColor: PicoSpotTheme.tertiaryText]
        )
        field.setAccessibilityLabel(label.stringValue)
        field.target = self
        field.action = #selector(submit)
        field.frame = NSRect(x: 10, y: 7, width: 282, height: 18)
        box.addSubview(field)
    }

    func setBusy(_ busy: Bool, message: String? = nil) {
        isBusy = busy
        signInButton.isEnabled = !busy
        clientIDField.isEnabled = !busy
        soloistKeyField.isEnabled = !busy
        signInButton.title = busy ? "Authorizing…" : "Sign in with Spotify"
        if let message {
            showError(message)
        }
    }

    func showError(_ message: String) {
        statusLabel.isHidden = message.isEmpty
        statusLabel.stringValue = message
    }

    func setSoloistBinaryMissing(_ missing: Bool) {
        if missing {
            showError("Soloist binary missing. Place it at ~/Library/Application Support/PicoSpot/bin/soloist or install via Homebrew.")
        } else {
            showError("")
        }
    }

    func focusClientID() {
        view.window?.makeFirstResponder(clientIDField)
    }

    func prefillClientID(_ clientID: String) {
        if clientIDField.stringValue.isEmpty {
            clientIDField.stringValue = clientID
        }
    }

    func prefillSoloistKey(_ key: String) {
        if soloistKeyField.stringValue.isEmpty {
            soloistKeyField.stringValue = key
        }
    }

    func clearFields() {
        clientIDField.stringValue = ""
        soloistKeyField.stringValue = ""
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        copyButton.title = "Copy"
    }

    @objc private func openDashboard() {
        if let url = URL(string: "https://developer.spotify.com/dashboard") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyRedirectURI() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(OAuthPKCEClient.redirectURI, forType: .string)
        copyButton.title = "Copied"
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            self?.copyButton.title = "Copy"
        }
    }

    @objc private func submit() {
        guard !isBusy else { return }
        let enteredClientID = clientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enteredClientID.isEmpty else {
            showError("Enter your Spotify Developer Client ID to continue.")
            focusClientID()
            return
        }
        let enteredKey = soloistKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        showError("")
        onSignIn?(enteredClientID, enteredKey)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class SetupFieldBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 7, yRadius: 7)
        PicoSpotTheme.fieldFill.setFill()
        path.fill()
        PicoSpotTheme.subtleBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        if let field = subviews.first(where: { ($0 as? NSTextField)?.isEditable == true }) {
            window?.makeFirstResponder(field)
        } else {
            super.mouseDown(with: event)
        }
    }
}

private final class SignInButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let fill = isHighlighted ? PicoSpotTheme.secondaryControlInk : PicoSpotTheme.primaryInk
        (isEnabled ? fill : PicoSpotTheme.secondaryText).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: PicoSpotTheme.solidSurface
        ]
        let size = title.size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                 withAttributes: attributes)
    }
}
