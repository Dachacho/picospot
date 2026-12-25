import AppKit

/// First-run BYO Spotify Client ID + OAuth PKCE setup view.
@MainActor
final class OnboardingViewController: NSViewController {
    var onSignIn: ((String) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "Connect PicoSpot")
    private let instructionsLabel = NSTextField(wrappingLabelWithString: "")
    private let clientIDField = NSTextField()
    private let copyButton = NSButton(title: "Copy Redirect URI", target: nil, action: nil)
    private let signInButton = NSButton(title: "Sign in with Spotify", target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let redirectLabel = NSTextField(labelWithString: OAuthPKCEClient.redirectURI)

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        root.wantsLayer = true
        self.view = root

        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        instructionsLabel.stringValue = "Sign in with your Spotify Premium account to stream natively via embedded librespot."
        instructionsLabel.font = .systemFont(ofSize: 12)
        instructionsLabel.textColor = .secondaryLabelColor
        instructionsLabel.alignment = .center
        instructionsLabel.translatesAutoresizingMaskIntoConstraints = false

        redirectLabel.isHidden = true
        copyButton.isHidden = true

        clientIDField.placeholderString = "Client ID (optional — uses librespot default)"
        clientIDField.stringValue = OAuthPKCEClient.defaultClientID
        clientIDField.isHidden = true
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

        for subview in [titleLabel, instructionsLabel, redirectLabel, copyButton, clientIDField, signInButton, errorLabel] {
            root.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 42),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),

            instructionsLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            instructionsLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            instructionsLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),

            signInButton.topAnchor.constraint(equalTo: instructionsLabel.bottomAnchor, constant: 28),
            signInButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            signInButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),

            errorLabel.topAnchor.constraint(equalTo: signInButton.bottomAnchor, constant: 16),
            errorLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
        ])
    }

    func setBusy(_ busy: Bool, message: String? = nil) {
        signInButton.isEnabled = !busy
        clientIDField.isEnabled = !busy
        signInButton.title = busy ? "Waiting for browser…" : "Sign in with Spotify"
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
        if clientIDField.stringValue.isEmpty {
            clientIDField.stringValue = clientID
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
        let clientID = entered.isEmpty ? OAuthPKCEClient.defaultClientID : entered
        showError("")
        onSignIn?(clientID)
    }
}
