import AppKit
import Testing
@testable import PicoSpot

@MainActor
@Suite struct OnboardingTests {
    private func makeDefaults() -> (defaults: UserDefaults, suite: String) {
        let suite = "PicoSpotTests.Onboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func clientIDField(in view: NSView) throws -> NSTextField {
        try #require(view.descendant(NSTextField.self) {
            !($0 is NSSecureTextField) && $0.isEditable
        })
    }

    private func statusLabel(in view: NSView) throws -> NSTextField {
        try #require(view.descendant(NSTextField.self) { $0.maximumNumberOfLines == 3 })
    }

    @Test func clientIDDraftPersistsAndRestoresWhileSoloistKeyIsNeverSaved() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults, copyFeedbackResetDelay: .milliseconds(15))
        setup.loadViewIfNeeded()
        let view = setup.view
        let clientField = try clientIDField(in: view)
        let secureField = try #require(view.descendant(NSSecureTextField.self))
        #expect(clientField.delegate === setup)
        #expect(secureField.delegate === setup)

        clientField.stringValue = "my-client-id-123"
        secureField.stringValue = "super-secret-soloist-key"

        setup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: clientField))
        #expect(defaults.string(forKey: OnboardingViewController.clientIDDraftKey) == "my-client-id-123")

        // A text change on the secure field must never persist the Soloist key.
        setup.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: secureField))
        #expect(defaults.string(forKey: OnboardingViewController.clientIDDraftKey) == "my-client-id-123")
        let dump = String(describing: defaults.dictionaryRepresentation())
        #expect(!dump.contains("super-secret-soloist-key"))
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.lowercased().contains("soloist") })

        // A fresh controller restores the non-secret draft.
        let restored = OnboardingViewController(defaults: defaults)
        restored.loadViewIfNeeded()
        let restoredView = restored.view
        let restoredClientField = try clientIDField(in: restoredView)
        let restoredSecureField = try #require(restoredView.descendant(NSSecureTextField.self))
        #expect(restoredClientField.stringValue == "my-client-id-123")
        #expect(restoredSecureField.stringValue.isEmpty)

        // clearFields() clears the draft and both fields.
        restored.clearFields()
        #expect(defaults.string(forKey: OnboardingViewController.clientIDDraftKey) == nil)
        #expect(restoredClientField.stringValue.isEmpty)
        #expect(restoredSecureField.stringValue.isEmpty)

        // clearSavedDraft() only removes the draft, keeping what the user typed.
        restoredClientField.stringValue = "typed-again"
        restored.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: restoredClientField))
        #expect(defaults.string(forKey: OnboardingViewController.clientIDDraftKey) == "typed-again")
        restored.clearSavedDraft()
        #expect(defaults.string(forKey: OnboardingViewController.clientIDDraftKey) == nil)
        #expect(restoredClientField.stringValue == "typed-again")
    }

    @Test func copyButtonShowsCopiedCheckmarkAndRestoresTitle() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults, copyFeedbackResetDelay: .milliseconds(15))
        setup.loadViewIfNeeded()
        let view = setup.view
        let copyButton = try #require(view.descendant(NSButton.self) { $0.title == "Copy" })
        let initialFrame = copyButton.frame
        let redirectBox = try #require(copyButton.superview)

        NSPasteboard.general.clearContents()
        copyButton.performClick(nil)

        #expect(copyButton.title == "Copied ✓")
        #expect(copyButton.frame == initialFrame)
        #expect(copyButton.frame.maxX <= redirectBox.bounds.width)
        #expect(NSPasteboard.general.string(forType: .string) == OAuthPKCEClient.redirectURI)
        let copySize = try #require(copyButton.cell).cellSize(
            forBounds: NSRect(x: 0, y: 0, width: 200, height: 20)
        )
        #expect(copySize.width <= copyButton.bounds.width)

        let deadline = Date().addingTimeInterval(5)
        while copyButton.title != "Copy", Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(copyButton.title == "Copy")
    }

    @Test func busyStateShowsNeutralPromptAndCancelableHandoff() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults, copyFeedbackResetDelay: .milliseconds(15))
        setup.loadViewIfNeeded()
        let view = setup.view
        let cancelButton = try #require(view.descendant(NSButton.self) { $0.title == "Cancel" })
        let status = try statusLabel(in: view)
        #expect(cancelButton.isHidden)
        #expect(status.isHidden)

        var cancellations = 0
        setup.onCancelSignIn = { cancellations += 1 }

        setup.setBusy(true)
        #expect(!cancelButton.isHidden)
        #expect(!status.isHidden)
        #expect(status.stringValue == "Finish signing in in your browser…")
        #expect(status.textColor?.isEqual(NSColor.systemRed) != true)
        let actualColor = try #require(status.textColor?.usingColorSpace(.sRGB))
        let expectedColor = try #require(PicoSpotTheme.secondaryText.usingColorSpace(.sRGB))
        #expect(abs(actualColor.redComponent - expectedColor.redComponent) < 0.001)
        #expect(abs(actualColor.greenComponent - expectedColor.greenComponent) < 0.001)
        #expect(abs(actualColor.blueComponent - expectedColor.blueComponent) < 0.001)

        cancelButton.performClick(nil)
        #expect(cancellations == 1)

        setup.setBusy(true)
        #expect(!cancelButton.isHidden)
        setup.setBusy(false)
        #expect(cancelButton.isHidden)
        #expect(status.isHidden)
    }

    @Test func submitValidationTrimsAndPreservesTextOnError() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults, copyFeedbackResetDelay: .milliseconds(15))
        setup.loadViewIfNeeded()
        let view = setup.view
        let clientField = try clientIDField(in: view)
        let submit = try #require(view.descendant(NSButton.self) { $0.keyEquivalent == "\r" })
        let status = try statusLabel(in: view)

        var submissions: [(String, String)] = []
        setup.onSignIn = { submissions.append(($0, $1)) }

        let dashboardURL = "https://developer.spotify.com/dashboard/app/123"
        clientField.stringValue = dashboardURL
        submit.performClick(nil)
        #expect(submissions.isEmpty)
        #expect(clientField.stringValue == dashboardURL)
        #expect(!status.isHidden)
        #expect(status.stringValue.contains("doesn’t look like a Client ID"))

        clientField.stringValue = "abc def"
        submit.performClick(nil)
        #expect(submissions.isEmpty)
        #expect(clientField.stringValue == "abc def")
        #expect(!status.isHidden)

        clientField.stringValue = "   "
        submit.performClick(nil)
        #expect(submissions.isEmpty)
        #expect(clientField.stringValue == "   ")
        #expect(status.stringValue.contains("Client ID"))

        clientField.stringValue = "  valid-client-id  "
        submit.performClick(nil)
        #expect(submissions.count == 1)
        #expect(submissions.first?.0 == "valid-client-id")
    }

    @Test func keyViewChainAndFocusRingAreWired() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults, copyFeedbackResetDelay: .milliseconds(15))
        setup.loadViewIfNeeded()
        let view = setup.view
        let dashboard = try #require(view.descendant(NSButton.self) { $0.title.hasPrefix("Open Spotify Dashboard") })
        let copy = try #require(view.descendant(NSButton.self) { $0.title == "Copy" })
        let clientField = try clientIDField(in: view)
        let secureField = try #require(view.descendant(NSSecureTextField.self))
        let submit = try #require(view.descendant(NSButton.self) { $0.keyEquivalent == "\r" })

        #expect(dashboard.nextKeyView === copy)
        #expect(copy.nextKeyView === clientField)
        #expect(clientField.nextKeyView === secureField)
        #expect(secureField.nextKeyView === submit)
        #expect(clientField.focusRingType != .none)
        #expect(secureField.focusRingType != .none)
    }

    @Test func soloistInstallButtonInvokesCallback() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let setup = OnboardingViewController(defaults: defaults)
        setup.loadViewIfNeeded()
        let view = setup.view
        let installButton = try #require(view.descendant(NSButton.self) { $0.title == "Install Binary…" })
        let downloadButton = try #require(view.descendant(NSButton.self) { $0.title == "Get Soloist ↗" })
        #expect(!installButton.isHidden)
        #expect(!downloadButton.isHidden)

        var installs = 0
        setup.onInstallSoloist = { installs += 1 }
        installButton.performClick(nil)
        #expect(installs == 1)
    }
}
