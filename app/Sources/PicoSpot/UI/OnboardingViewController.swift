import AppKit

/// First-run BYO Spotify Client ID + OAuth PKCE setup view.
@MainActor
final class OnboardingViewController: NSViewController {
    var onSignIn: ((String) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "Connect PicoSpot")
    private let instructionsLabel = NSTextField(wrappingLabelWithString: "")
    private let dashboardButton = NSButton(title: "Open Spotify Dashboard", target: nil, action: nil)
    private let redirectLabel = NSTextField(labelWithString: OAuthPKCEClient.redirectURI)
    private let copyButton = NSButton(title: "Copy Redirect URI", target: nil, action: nil)
    private let clientIDField = NSTextField()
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
        1. Create an app in the Spotify Developer Dashboard (Premium required).
        2. Add the Redirect URI below to your app's settings.
        3. Paste your Client ID and sign in.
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

        clientIDField.placeholderString = "Paste your Spotify Client ID"
        clientIDField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        clientIDField.translatesAutoresizingMaskIntoConstraints = false
        clientIDField.target = self
        clientIDField.action = #selector(submit)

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
            signInButton,
            errorLabel,
        ] {
            root.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            instructionsLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            instructionsLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            instructionsLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            dashboardButton.topAnchor.constraint(equalTo: instructionsLabel.bottomAnchor, constant: 12),
            dashboardButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),

            redirectLabel.topAnchor.constraint(equalTo: dashboardButton.bottomAnchor, constant: 14),
            redirectLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            redirectLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            copyButton.topAnchor.constraint(equalTo: redirectLabel.bottomAnchor, constant: 6),
            copyButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),

            clientIDField.topAnchor.constraint(equalTo: copyButton.bottomAnchor, constant: 18),
            clientIDField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            clientIDField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            signInButton.topAnchor.constraint(equalTo: clientIDField.bottomAnchor, constant: 14),
            signInButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            signInButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),

            errorLabel.topAnchor.constraint(equalTo: signInButton.bottomAnchor, constant: 14),
            errorLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
        ])
    }

    func setBusy(_ busy: Bool, message: String? = nil) {
        // Keep the button enabled while waiting so the user can retry immediately
        // if they closed the browser tab or fixed a Spotify Dashboard setting.
        signInButton.isEnabled = true
        clientIDField.isEnabled = !busy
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
        let entered = clientIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty else {
            showError("Please paste your Spotify Developer Client ID first.")
            focusClientID()
            return
        }
        guard entered != OAuthPKCEClient.defaultClientID else {
            showError("The shared librespot Client ID is rate-limited by Spotify. Please use your own Client ID from the Spotify Developer Dashboard.")
            return
        }
        showError("")
        onSignIn?(entered)
    }
}
