import AppKit

/// First-run BYO Spotify Client ID + Spotify Soloist API Key onboarding view.
@MainActor
final class OnboardingViewController: NSViewController {
    var onSignIn: ((String, String) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "Connect PicoSpot")
    private let instructionsLabel = NSTextField(wrappingLabelWithString: "")
    private let dashboardButton = NSButton(title: "Open Spotify Dashboard", target: nil, action: nil)
    private let redirectLabel = NSTextField(labelWithString: OAuthPKCEClient.redirectURI)
    private let copyButton = NSButton(title: "Copy Redirect URI", target: nil, action: nil)
    private let clientIDField = NSTextField()
    private let soloistKeyField = NSSecureTextField()
    private let signInButton = NSButton(title: "Sign in with Spotify", target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        root.wantsLayer = true
        self.view = root

        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        instructionsLabel.stringValue = """
        1. In Spotify Developer Dashboard, add the Redirect URI below and copy your Client ID.
        2. Generate a Spotify Soloist API Key for native lossless audio playback.
        """
        instructionsLabel.font = .systemFont(ofSize: 12)
        instructionsLabel.textColor = .secondaryLabelColor
        instructionsLabel.alignment = .left
        instructionsLabel.translatesAutoresizingMaskIntoConstraints = false

        dashboardButton.bezelStyle = .rounded
        dashboardButton.controlSize = .small
        dashboardButton.target = self
        dashboardButton.action = #selector(openDashboard)
        dashboardButton.translatesAutoresizingMaskIntoConstraints = false

        redirectLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        redirectLabel.textColor = .labelColor
        redirectLabel.isSelectable = true
        redirectLabel.alignment = .center
        redirectLabel.translatesAutoresizingMaskIntoConstraints = false

        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.target = self
        copyButton.action = #selector(copyRedirectURI)
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        clientIDField.placeholderString = "Spotify Client ID (for playlists & search)"
        clientIDField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        clientIDField.translatesAutoresizingMaskIntoConstraints = false
        clientIDField.target = self
        clientIDField.action = #selector(submit)

        soloistKeyField.placeholderString = "Soloist API Key (for audio playback)"
        soloistKeyField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        soloistKeyField.translatesAutoresizingMaskIntoConstraints = false
        soloistKeyField.target = self
        soloistKeyField.action = #selector(submit)

        signInButton.bezelStyle = .rounded
        signInButton.keyEquivalent = "\r"
        signInButton.target = self
        signInButton.action = #selector(submit)
        signInButton.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.alignment = .center
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        for subview in [
            titleLabel,
            instructionsLabel,
            dashboardButton,
            redirectLabel,
            copyButton,
            clientIDField,
            soloistKeyField,
            signInButton,
            errorLabel,
        ] {
            root.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            instructionsLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            instructionsLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            instructionsLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            dashboardButton.topAnchor.constraint(equalTo: instructionsLabel.bottomAnchor, constant: 10),
            dashboardButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),

            redirectLabel.topAnchor.constraint(equalTo: dashboardButton.bottomAnchor, constant: 12),
            redirectLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            redirectLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            copyButton.topAnchor.constraint(equalTo: redirectLabel.bottomAnchor, constant: 6),
            copyButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),

            clientIDField.topAnchor.constraint(equalTo: copyButton.bottomAnchor, constant: 14),
            clientIDField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            clientIDField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            soloistKeyField.topAnchor.constraint(equalTo: clientIDField.bottomAnchor, constant: 8),
            soloistKeyField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            soloistKeyField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            signInButton.topAnchor.constraint(equalTo: soloistKeyField.bottomAnchor, constant: 14),
            signInButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            signInButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),

            errorLabel.topAnchor.constraint(equalTo: signInButton.bottomAnchor, constant: 12),
            errorLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
        ])
    }

    func setBusy(_ busy: Bool, message: String? = nil) {
        signInButton.isEnabled = true
        clientIDField.isEnabled = !busy
        soloistKeyField.isEnabled = !busy
        signInButton.title = busy ? "Waiting… (Click to Retry)" : "Sign in with Spotify"
        if let message {
            showError(message)
        }
    }

    func showError(_ message: String) {
        errorLabel.isHidden = message.isEmpty
        errorLabel.stringValue = message
    }

    func focusClientID() {
        view.window?.makeFirstResponder(clientIDField)
    }

    func prefillClientID(_ clientID: String) {
        guard clientID != OAuthPKCEClient.defaultClientID else { return }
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
        copyButton.title = "Copied!"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.copyButton.title = "Copy Redirect URI"
        }
    }

    @objc private func submit() {
        let enteredClientID = clientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !enteredClientID.isEmpty else {
            showError("Please paste your Spotify Developer Client ID first.")
            focusClientID()
            return
        }
        guard enteredClientID != OAuthPKCEClient.defaultClientID else {
            showError("The shared librespot Client ID is rate-limited by Spotify. Please use your own Client ID from the Spotify Developer Dashboard.")
            return
        }
        let enteredKey = soloistKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        showError("")
        onSignIn?(enteredClientID, enteredKey)
    }
}
