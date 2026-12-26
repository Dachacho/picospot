import AppKit

/// First-run BYO Spotify Client ID + Spotify Soloist API Key onboarding view
/// aligned to the 340 × 480 pt, 19 pt inset geometry in DESIGN.md.
@MainActor
final class OnboardingViewController: NSViewController {
    var onSignIn: ((String, String) -> Void)?

    private let headerBars = PlaybackBarsView()
    private let wordmarkLabel = NSTextField(labelWithString: "picospot")

    private let titleLabel = NSTextField(labelWithString: "Connect PicoSpot")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "Requires Spotify Premium and a Spotify Developer app.")
    private let dashboardButton = NSButton(title: "Open Spotify Dashboard", target: nil, action: nil)

    private let redirectHeading = NSTextField(labelWithString: "Redirect URI")
    private let redirectBox = NSView()
    private let redirectLabel = NSTextField(labelWithString: OAuthPKCEClient.redirectURI)
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)

    private let clientIDHeading = NSTextField(labelWithString: "Client ID")
    private let clientIDField = NSTextField()

    private let soloistKeyHeading = NSTextField(labelWithString: "Soloist API Key")
    private let soloistKeyField = NSSecureTextField()
    private let soloistHintLabel = NSTextField(labelWithString: "From Spotify Developer Dashboard — enables native playback.")

    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let signInButton = NSButton(title: "Sign in with Spotify", target: nil, action: nil)

    private var isBusy = false

    override func loadView() {
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        root.wantsLayer = true
        self.view = root

        // Top wordmark header (center y 23)
        headerBars.barColor = PicoSpotTheme.primaryInk
        headerBars.isExpanded = false
        headerBars.frame = NSRect(x: 19, y: 16, width: 14, height: 14)
        root.addSubview(headerBars)

        wordmarkLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        wordmarkLabel.textColor = PicoSpotTheme.primaryInk
        wordmarkLabel.setAccessibilityLabel("PicoSpot")
        wordmarkLabel.frame = NSRect(x: 40, y: 15, width: 120, height: 17)
        root.addSubview(wordmarkLabel)

        // y 56..124: Connect PicoSpot + explanation + Open Spotify Dashboard
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.frame = NSRect(x: 19, y: 56, width: 302, height: 24)
        root.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        subtitleLabel.frame = NSRect(x: 19, y: 82, width: 302, height: 18)
        root.addSubview(subtitleLabel)

        dashboardButton.bezelStyle = .rounded
        dashboardButton.controlSize = .small
        dashboardButton.target = self
        dashboardButton.action = #selector(openDashboard)
        dashboardButton.frame = NSRect(x: 19, y: 103, width: 158, height: 22)
        root.addSubview(dashboardButton)

        // y 136..192: Redirect URI + copy
        redirectHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        redirectHeading.textColor = PicoSpotTheme.secondaryText
        redirectHeading.frame = NSRect(x: 19, y: 136, width: 302, height: 15)
        root.addSubview(redirectHeading)

        redirectBox.wantsLayer = true
        redirectBox.layer?.cornerRadius = 6
        redirectBox.layer?.borderWidth = 0.7
        redirectBox.frame = NSRect(x: 19, y: 155, width: 302, height: 32)
        root.addSubview(redirectBox)

        redirectLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        redirectLabel.textColor = PicoSpotTheme.primaryInk
        redirectLabel.isSelectable = true
        redirectLabel.frame = NSRect(x: 10, y: 8, width: 222, height: 16)
        redirectBox.addSubview(redirectLabel)

        copyButton.bezelStyle = .rounded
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

        configureField(clientIDField, placeholder: "Paste Spotify Developer Client ID", y: 223)
        root.addSubview(clientIDField)

        soloistKeyHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        soloistKeyHeading.textColor = PicoSpotTheme.secondaryText
        soloistKeyHeading.frame = NSRect(x: 19, y: 267, width: 302, height: 15)
        root.addSubview(soloistKeyHeading)

        configureField(soloistKeyField, placeholder: "Optional — add now or later", y: 286)
        root.addSubview(soloistKeyField)

        soloistHintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        soloistHintLabel.textColor = PicoSpotTheme.tertiaryText
        soloistHintLabel.frame = NSRect(x: 19, y: 321, width: 302, height: 15)
        root.addSubview(soloistHintLabel)

        // y 344..398: Reserved 2 lines for validation or connection status
        statusLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        statusLabel.textColor = .systemRed
        statusLabel.alignment = .left
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true
        statusLabel.frame = NSRect(x: 19, y: 348, width: 302, height: 42)
        root.addSubview(statusLabel)

        // y 412..450: Primary Sign in with Spotify button
        signInButton.bezelStyle = .rounded
        signInButton.controlSize = .large
        signInButton.keyEquivalent = "\r"
        signInButton.target = self
        signInButton.action = #selector(submit)
        signInButton.frame = NSRect(x: 19, y: 414, width: 302, height: 34)
        root.addSubview(signInButton)

        updateAppearanceColors()
    }

    private func configureField(_ field: NSTextField, placeholder: String, y: CGFloat) {
        field.placeholderString = placeholder
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.controlSize = .regular
        field.bezelStyle = .roundedBezel
        field.target = self
        field.action = #selector(submit)
        field.frame = NSRect(x: 19, y: y, width: 302, height: 30)
    }

    private func updateAppearanceColors() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            self.redirectBox.layer?.backgroundColor = PicoSpotTheme.fieldFill.cgColor
            self.redirectBox.layer?.borderColor = PicoSpotTheme.subtleBorder.cgColor
        }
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

    @objc private func openDashboard() {
        if let url = URL(string: "https://developer.spotify.com/dashboard") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyRedirectURI() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(OAuthPKCEClient.redirectURI, forType: .string)
        copyButton.title = "Copied"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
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
