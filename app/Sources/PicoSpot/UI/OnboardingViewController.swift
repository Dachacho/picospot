import AppKit

/// First-run BYO Spotify Client ID + Spotify Soloist API Key onboarding view
/// aligned to the 340 × 480 pt, 19 pt inset geometry in DESIGN.md.
@MainActor
final class OnboardingViewController: NSViewController, NSTextFieldDelegate {
    var onSignIn: ((String, String) -> Void)?
    var onCancelSignIn: (() -> Void)?
    var onInstallSoloist: (() -> Void)?

    static let clientIDDraftKey = "onboardingClientIDDraft"

    private let defaults: UserDefaults
    private let copyFeedbackResetDelay: Duration

    private let headerBars = PlaybackBarsView()
    private let wordmarkLabel = NSTextField(labelWithString: "picospot")

    private let titleLabel = NSTextField(labelWithString: "Connect PicoSpot")
    private let subtitleLabel = NSTextField(wrappingLabelWithString:
        "Spotify Premium + a Developer app. PKCE — no Client Secret. Redirect uses 127.0.0.1."
    )
    private let dashboardButton = NSButton(title: "Open Spotify Dashboard", target: nil, action: nil)

    private let redirectHeading = NSTextField(labelWithString: "Redirect URI")
    private let redirectBox = SetupFieldBackground()
    private let redirectLabel = NSTextField(labelWithString: OAuthPKCEClient.redirectURI)
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)

    private let clientIDHeading = NSTextField(labelWithString: "Client ID")
    private let clientIDField = NSTextField()

    private let soloistKeyHeading = NSTextField(labelWithString: "Soloist API Key")
    private let downloadSoloistButton = NSButton(title: "Get Soloist ↗", target: nil, action: nil)
    private let installSoloistButton = NSButton(title: "Install Binary…", target: nil, action: nil)
    private let soloistKeyField = NSSecureTextField()
    private let soloistHintLabel = NSTextField(labelWithString: "Add a key to play music directly on this Mac.")

    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let signInButton = SignInButton(title: "Sign in with Spotify", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    private var isBusy = false
    private var copyFeedbackTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, copyFeedbackResetDelay: Duration = .seconds(1.5)) {
        self.defaults = defaults
        self.copyFeedbackResetDelay = copyFeedbackResetDelay
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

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

        // Connect PicoSpot + PKCE/loopback explanation + Open Spotify Dashboard
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = PicoSpotTheme.primaryInk
        titleLabel.frame = NSRect(x: 19, y: 56, width: 302, height: 24)
        root.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = PicoSpotTheme.secondaryText
        subtitleLabel.frame = NSRect(x: 19, y: 82, width: 302, height: 32)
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
        dashboardButton.frame = NSRect(x: 20, y: 116, width: 199, height: 22)
        root.addSubview(dashboardButton)

        // Redirect URI + copy
        redirectHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        redirectHeading.textColor = PicoSpotTheme.secondaryText
        redirectHeading.frame = NSRect(x: 19, y: 148, width: 302, height: 15)
        root.addSubview(redirectHeading)

        redirectBox.frame = NSRect(x: 19, y: 166, width: 302, height: 32)
        root.addSubview(redirectBox)

        redirectLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        redirectLabel.textColor = PicoSpotTheme.primaryInk
        redirectLabel.isSelectable = true
        redirectLabel.frame = NSRect(x: 10, y: 8, width: 212, height: 16)
        redirectBox.addSubview(redirectLabel)

        copyButton.isBordered = false
        copyButton.contentTintColor = PicoSpotTheme.fallbackAccent
        copyButton.controlSize = .small
        copyButton.font = .systemFont(ofSize: 11, weight: .medium)
        copyButton.target = self
        copyButton.action = #selector(copyRedirectURI)
        copyButton.setAccessibilityLabel("Copy redirect URI")
        copyButton.frame = NSRect(x: 226, y: 6, width: 68, height: 20)
        redirectBox.addSubview(copyButton)

        // Client ID & Soloist API Key
        clientIDHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        clientIDHeading.textColor = PicoSpotTheme.secondaryText
        clientIDHeading.frame = NSRect(x: 19, y: 208, width: 302, height: 15)
        root.addSubview(clientIDHeading)

        addField(clientIDField, label: clientIDHeading, placeholder: "Paste your client ID", y: 226)

        soloistKeyHeading.font = .systemFont(ofSize: 11.5, weight: .medium)
        soloistKeyHeading.textColor = PicoSpotTheme.secondaryText
        soloistKeyHeading.frame = NSRect(x: 19, y: 268, width: 104, height: 15)
        root.addSubview(soloistKeyHeading)

        downloadSoloistButton.isBordered = false
        downloadSoloistButton.alignment = .right
        downloadSoloistButton.attributedTitle = NSAttributedString(
            string: "Get Soloist ↗",
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                         .foregroundColor: PicoSpotTheme.secondaryText]
        )
        downloadSoloistButton.target = self
        downloadSoloistButton.action = #selector(openSoloistDownloads)
        downloadSoloistButton.toolTip = "Download official Spotify Soloist binary"
        downloadSoloistButton.frame = NSRect(x: 132, y: 267, width: 82, height: 17)
        root.addSubview(downloadSoloistButton)

        installSoloistButton.isBordered = false
        installSoloistButton.alignment = .right
        installSoloistButton.attributedTitle = NSAttributedString(
            string: "Install Binary…",
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                         .foregroundColor: PicoSpotTheme.fallbackAccent]
        )
        installSoloistButton.target = self
        installSoloistButton.action = #selector(installSoloistClicked)
        installSoloistButton.toolTip = "Select downloaded soloist binary or archive to install automatically"
        installSoloistButton.frame = NSRect(x: 220, y: 267, width: 101, height: 17)
        root.addSubview(installSoloistButton)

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
        statusLabel.frame = NSRect(x: 19, y: 344, width: 302, height: 46)
        root.addSubview(statusLabel)

        // Primary Sign in with Spotify button
        signInButton.isBordered = false
        signInButton.keyEquivalent = "\r"
        signInButton.target = self
        signInButton.action = #selector(submit)
        signInButton.frame = NSRect(x: 19, y: 398, width: 302, height: 38)
        root.addSubview(signInButton)

        cancelButton.isBordered = false
        cancelButton.controlSize = .small
        cancelButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        cancelButton.contentTintColor = PicoSpotTheme.secondaryText
        cancelButton.target = self
        cancelButton.action = #selector(cancelSignIn)
        cancelButton.setAccessibilityLabel("Cancel sign-in")
        cancelButton.isHidden = true
        cancelButton.frame = NSRect(x: 130, y: 442, width: 80, height: 22)
        root.addSubview(cancelButton)

        // Restore a non-secret Client ID draft if the popover was dismissed to copy it.
        if let draft = defaults.string(forKey: Self.clientIDDraftKey), !draft.isEmpty {
            clientIDField.stringValue = draft
        }

        dashboardButton.nextKeyView = copyButton
        copyButton.nextKeyView = clientIDField
        clientIDField.nextKeyView = soloistKeyField
        soloistKeyField.nextKeyView = signInButton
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
        field.delegate = self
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
        cancelButton.isHidden = !busy
        if busy {
            statusLabel.textColor = PicoSpotTheme.secondaryText
            statusLabel.stringValue = "Finish signing in in your browser…"
            statusLabel.isHidden = false
        } else if statusLabel.stringValue == "Finish signing in in your browser…" {
            statusLabel.stringValue = ""
            statusLabel.isHidden = true
        }
        if let message {
            showError(message)
        }
    }

    func showError(_ message: String) {
        statusLabel.isHidden = message.isEmpty
        statusLabel.stringValue = message
        statusLabel.textColor = message.isEmpty ? PicoSpotTheme.secondaryText : .systemRed
    }

    func setSoloistBinaryMissing(_ missing: Bool) {
        if missing {
            showError("Soloist binary missing. Click Get Soloist ↗ then Install Binary… to set up audio.")
        } else {
            showError("")
        }
    }

    func focusClientID() {
        view.window?.makeFirstResponder(clientIDField)
        updateFocusBorders()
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
        clearSavedDraft()
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        copyButton.title = "Copy"
    }

    func clearSavedDraft() {
        defaults.removeObject(forKey: Self.clientIDDraftKey)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === clientIDField else { return }
        let text = clientIDField.stringValue
        if text.isEmpty {
            defaults.removeObject(forKey: Self.clientIDDraftKey)
        } else {
            defaults.set(text, forKey: Self.clientIDDraftKey)
        }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        updateFocusBorders()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        updateFocusBorders()
    }

    private func updateFocusBorders() {
        for case let box as SetupFieldBackground in view.subviews {
            box.needsDisplay = true
        }
    }

    @objc private func openDashboard() {
        if let url = URL(string: "https://developer.spotify.com/dashboard") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openSoloistDownloads() {
        NSWorkspace.shared.open(SoloistInstaller.downloadsPageURL)
    }

    @objc private func installSoloistClicked() {
        onInstallSoloist?()
    }

    @objc private func copyRedirectURI() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(OAuthPKCEClient.redirectURI, forType: .string)
        copyButton.title = "Copied ✓"
        NSAccessibility.post(
            element: copyButton,
            notification: .announcementRequested,
            userInfo: [
                .announcement: "Redirect URI copied",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        copyFeedbackTask?.cancel()
        let resetDelay = copyFeedbackResetDelay
        copyFeedbackTask = Task { [weak self] in
            do {
                try await Task.sleep(for: resetDelay)
            } catch {
                return
            }
            self?.copyButton.title = "Copy"
        }
    }

    @objc private func cancelSignIn() {
        onCancelSignIn?()
        setBusy(false)
    }

    @objc private func submit() {
        guard !isBusy else { return }
        let enteredClientID = clientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enteredClientID.isEmpty else {
            showError("Enter your Spotify Developer Client ID to continue.")
            focusClientID()
            return
        }
        let looksLikeURL = enteredClientID.contains("://")
            || enteredClientID.lowercased().hasPrefix("http")
            || enteredClientID.lowercased().contains("spotify.com")
            || enteredClientID.contains("/")
        let containsWhitespace = enteredClientID.contains { $0.isWhitespace }
        if looksLikeURL || containsWhitespace {
            showError("That doesn’t look like a Client ID. Paste the Client ID from your Spotify app, not a URL or extra words.")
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
    private var isFieldFocused: Bool {
        guard let window, let responder = window.firstResponder else { return false }
        for case let field as NSTextField in subviews {
            if responder === field { return true }
            if let editor = responder as? NSTextView, (editor.delegate as AnyObject?) === field {
                return true
            }
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 7, yRadius: 7)
        PicoSpotTheme.fieldFill.setFill()
        path.fill()
        PicoSpotTheme.subtleBorder.setStroke()
        path.lineWidth = 0.5
        path.stroke()

        if isFieldFocused {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            PicoSpotTheme.fallbackAccent.setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let field = subviews.first(where: { ($0 as? NSTextField)?.isEditable == true }) {
            window?.makeFirstResponder(field)
            superview?.subviews.compactMap { $0 as? SetupFieldBackground }.forEach { $0.needsDisplay = true }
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
