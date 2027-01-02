import AppKit
import ServiceManagement

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    enum EngineIndicatorState: Equatable {
        case idle
        case connecting
        case connected
        case pairing
        case error(String)
        case missing
    }

    var onTogglePopover: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSetSoloistKey: (() -> Void)?
    var onInstallSoloist: (() -> Void)?
    var onReconnectEngine: (() -> Void)?
    var onCopyDiagnostics: (() -> Void)?
    var onSignOut: (() -> Void)?
    var onSignInAgain: (() -> Void)?
    var onQuit: (() -> Void)?
    var onLaunchAtLoginError: ((String) -> Void)?

    /// Whether Sign Out presents a confirmation alert before calling `onSignOut`.
    var confirmSignOut = true
    /// Test hook replacing the modal Sign Out alert. Invoke the closure to confirm.
    var confirmSignOutOverride: ((@escaping () -> Void) -> Void)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let signInAgainItem = NSMenuItem()
    private let signInAgainSeparator = NSMenuItem.separator()
    private let nowPlayingItem = NSMenuItem()
    private let playPauseItem = NSMenuItem()
    private let nextTrackItem = NSMenuItem()
    private let previousTrackItem = NSMenuItem()
    private let titleToggleItem = NSMenuItem()
    private let launchAtLoginItem = NSMenuItem()
    private let engineStatusItem = NSMenuItem()
    private let reconnectEngineItem = NSMenuItem()
    private let soloistKeyItem = NSMenuItem()
    private let installSoloistItem = NSMenuItem()
    private let copyDiagnosticsItem = NSMenuItem()
    private let signOutItem = NSMenuItem()
    private let versionItem = NSMenuItem()
    private let aboutItem = NSMenuItem()
    private var currentNowPlayingText: String?
    private var currentTrackSummary: String?
    private var engineStatus = "Disconnected"
    private(set) var engineIndicatorState: EngineIndicatorState = .idle
    private(set) var currentSymbolName = "music.note"
    private(set) var showsTrackTitle: Bool
    private(set) var isSessionExpired = false
    private(set) var playbackState: PlaybackState = .stopped
    private var isSignedIn = false

    private static let titlePreferenceKey = "showsMenuBarTrackTitle"
    static let maxTitleWidth: CGFloat = 180
    private static let statusItemAutosaveName = "PicoSpotStatusItem"

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = Self.statusItemAutosaveName
        showsTrackTitle = UserDefaults.standard.bool(forKey: Self.titlePreferenceKey)
        super.init()
        configureButton()
        configureMenu()
        updateMenuStates()
        refreshIcon()
        applyTitle()
    }

    var button: NSStatusBarButton? {
        statusItem.button
    }

    var isStatusItemVisible: Bool {
        statusItem.isVisible
    }

    /// Internal snapshot of right-click menu item titles (useful for tests).
    var menuItemTitles: [String] {
        menu.items.map(\.title)
    }

    private var isPlaying: Bool {
        playbackState == .playing
    }

    private var hasActiveTrack: Bool {
        guard let currentTrackSummary else { return false }
        return !currentTrackSummary.isEmpty
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        let font = NSFont.menuBarFont(ofSize: 0)
        button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "PicoSpot")
        button.image?.isTemplate = true
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = "PicoSpot"
        button.target = self
        button.action = #selector(buttonClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.font = font
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        signInAgainItem.title = "Sign In Again…"
        signInAgainItem.target = self
        signInAgainItem.action = #selector(signInAgainAction)

        // Now Playing section
        nowPlayingItem.title = "Not Playing"
        nowPlayingItem.isEnabled = false
        menu.addItem(nowPlayingItem)

        playPauseItem.title = "Play in PicoSpot"
        playPauseItem.target = self
        playPauseItem.action = #selector(playPauseAction)
        menu.addItem(playPauseItem)

        nextTrackItem.title = "Next Track"
        nextTrackItem.target = self
        nextTrackItem.action = #selector(nextTrackAction)
        menu.addItem(nextTrackItem)

        previousTrackItem.title = "Previous Track"
        previousTrackItem.target = self
        previousTrackItem.action = #selector(previousTrackAction)
        menu.addItem(previousTrackItem)

        menu.addItem(.separator())

        // Settings section
        titleToggleItem.title = "Toggle Menu Bar Track Title"
        titleToggleItem.target = self
        titleToggleItem.action = #selector(toggleTitleAction)
        menu.addItem(titleToggleItem)

        launchAtLoginItem.title = "Launch at Login"
        launchAtLoginItem.target = self
        launchAtLoginItem.action = #selector(toggleLaunchAtLoginAction)
        menu.addItem(launchAtLoginItem)

        menu.addItem(.separator())

        // Engine section
        engineStatusItem.title = "Audio Engine: \(engineStatus)"
        engineStatusItem.isEnabled = false
        menu.addItem(engineStatusItem)

        reconnectEngineItem.title = "Reconnect Audio Engine"
        reconnectEngineItem.target = self
        reconnectEngineItem.action = #selector(reconnectEngineAction)
        menu.addItem(reconnectEngineItem)

        menu.addItem(.separator())

        soloistKeyItem.title = "Set Soloist API Key…"
        soloistKeyItem.target = self
        soloistKeyItem.action = #selector(setSoloistKeyAction)
        menu.addItem(soloistKeyItem)

        installSoloistItem.title = "Install / Update Soloist…"
        installSoloistItem.target = self
        installSoloistItem.action = #selector(installSoloistAction)
        menu.addItem(installSoloistItem)

        menu.addItem(.separator())

        copyDiagnosticsItem.title = "Copy Diagnostics"
        copyDiagnosticsItem.target = self
        copyDiagnosticsItem.action = #selector(copyDiagnosticsAction)
        menu.addItem(copyDiagnosticsItem)

        signOutItem.title = "Disconnect / Sign Out"
        signOutItem.target = self
        signOutItem.action = #selector(signOutAction)
        menu.addItem(signOutItem)

        menu.addItem(.separator())

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1"
        versionItem.title = "PicoSpot \(version)"
        versionItem.isEnabled = false
        menu.addItem(versionItem)

        aboutItem.title = "About PicoSpot"
        aboutItem.target = self
        aboutItem.action = #selector(aboutAction)
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit PicoSpot", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func updateMenuStates() {
        let hasActiveTrack = isSignedIn && currentTrackSummary != nil
        nowPlayingItem.title = currentTrackSummary ?? "Not Playing"
        playPauseItem.title = isPlaying ? "Pause in PicoSpot" : "Play in PicoSpot"
        playPauseItem.isEnabled = hasActiveTrack
        nextTrackItem.isEnabled = hasActiveTrack
        previousTrackItem.isEnabled = hasActiveTrack
        titleToggleItem.state = showsTrackTitle ? .on : .off
        updateLaunchAtLoginState()
        engineStatusItem.title = "Audio Engine: \(engineStatus)"
        reconnectEngineItem.isEnabled = true
        soloistKeyItem.isEnabled = true
        installSoloistItem.isEnabled = true
        copyDiagnosticsItem.isEnabled = true
        signOutItem.isEnabled = isSignedIn
        aboutItem.isEnabled = true
        updateSignInAgainItem()
    }

    private func updateLaunchAtLoginState() {
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLoginItem.title = "Launch at Login"
            launchAtLoginItem.state = .on
        case .requiresApproval:
            launchAtLoginItem.title = "Approve Launch at Login in System Settings…"
            launchAtLoginItem.state = .mixed
        case .notRegistered, .notFound:
            launchAtLoginItem.title = "Launch at Login"
            launchAtLoginItem.state = .off
        @unknown default:
            launchAtLoginItem.title = "Launch at Login"
            launchAtLoginItem.state = .off
        }
    }

    private func updateSignInAgainItem() {
        if isSessionExpired {
            if signInAgainItem.menu == nil {
                menu.insertItem(signInAgainItem, at: 0)
                menu.insertItem(signInAgainSeparator, at: 1)
            }
        } else if signInAgainItem.menu != nil {
            menu.removeItem(signInAgainItem)
            menu.removeItem(signInAgainSeparator)
        }
    }

    func showMenu() {
        updateMenuStates()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func setSignedIn(_ signedIn: Bool) {
        isSignedIn = signedIn
        if signedIn {
            isSessionExpired = false
        }
        refreshIcon()
        updateMenuStates()
    }

    func setSessionExpired(_ expired: Bool) {
        isSessionExpired = expired
        refreshIcon()
        updateMenuStates()
    }

    func setPlaybackState(_ state: PlaybackState) {
        playbackState = state
        refreshIcon()
        updateMenuStates()
    }

    func setPlaying(_ playing: Bool) {
        if playing {
            playbackState = .playing
        } else {
            playbackState = hasActiveTrack ? .paused : .stopped
        }
        refreshIcon()
        updateMenuStates()
    }

    func setEngineState(_ state: EngineIndicatorState) {
        // `.idle` (disconnected) must never clobber an active error; only
        // explicit reconnect states clear it.
        if state == .idle, case .error = engineIndicatorState {
            return
        }
        applyEngineState(state)
        refreshIcon()
        updateMenuStates()
    }

    func setEngineStatus(_ status: String) {
        let state = Self.indicatorState(forStatus: status)
        if state == .idle, case .error = engineIndicatorState {
            return
        }
        applyEngineState(state)
        engineStatus = status
        refreshIcon()
        updateMenuStates()
    }

    private func applyEngineState(_ state: EngineIndicatorState) {
        engineIndicatorState = state
        switch state {
        case .idle:
            engineStatus = "Disconnected"
        case .connecting:
            engineStatus = "Connecting…"
        case .connected:
            engineStatus = "Connected"
        case .pairing:
            engineStatus = "Connected (Pairing…)"
        case .missing:
            engineStatus = "Soloist Missing"
        case .error:
            engineStatus = "Engine Error"
        }
    }

    private static func indicatorState(forStatus status: String) -> EngineIndicatorState {
        if status.hasPrefix("Engine Error: ") {
            let message = String(status.dropFirst("Engine Error: ".count))
            return .error(message)
        }
        switch status {
        case "Connected":
            return .connected
        case "Connected (Pairing…)", "Connected (Pairing...)":
            return .pairing
        case "Soloist Missing":
            return .missing
        case "Engine Error":
            return .error("")
        case "Disconnected", "Idle", "":
            return .idle
        default:
            break
        }
        if status.localizedCaseInsensitiveContains("pairing") {
            return .pairing
        }
        if status.localizedCaseInsensitiveContains("missing") {
            return .missing
        }
        if status.localizedCaseInsensitiveContains("error") {
            return .error(status)
        }
        if status.localizedCaseInsensitiveContains("connecting") {
            return .connecting
        }
        if status.localizedCaseInsensitiveContains("connected") {
            return .connected
        }
        return .idle
    }

    func updateNowPlaying(title: String?, artist: String?) {
        guard let title, !title.isEmpty else {
            currentNowPlayingText = nil
            currentTrackSummary = nil
            nowPlayingItem.title = "Not Playing"
            applyTitle()
            refreshIcon()
            updateMenuStates()
            return
        }
        let fullText = (artist?.isEmpty == false) ? "\(artist!) – \(title)" : title
        currentTrackSummary = fullText
        currentNowPlayingText = Self.truncateToWidth(
            fullText,
            maxWidth: Self.maxTitleWidth,
            font: .menuBarFont(ofSize: 0)
        )
        nowPlayingItem.title = fullText
        applyTitle()
        refreshIcon()
        updateMenuStates()
    }

    private func applyTitle() {
        guard let button = statusItem.button else { return }
        if showsTrackTitle, let text = currentNowPlayingText, !text.isEmpty {
            button.imagePosition = .imageLeading
            button.title = " " + text
        } else {
            button.imagePosition = .imageOnly
            button.title = ""
        }
        statusItem.length = showsTrackTitle && currentNowPlayingText != nil
            ? NSStatusItem.variableLength
            : NSStatusItem.squareLength
    }

    private func resolveSymbolName() -> String {
        if isSessionExpired {
            return "exclamationmark.triangle.fill"
        }
        if case .error = engineIndicatorState {
            return "exclamationmark.triangle.fill"
        }
        switch playbackState {
        case .playing:
            return "waveform"
        case .paused:
            guard hasActiveTrack else { return "music.note" }
            return NSImage(systemSymbolName: "waveform.slash", accessibilityDescription: nil) != nil
                ? "waveform.slash"
                : "music.note"
        case .stopped, .loading:
            return "music.note"
        }
    }

    private var statusTooltip: String {
        if isSessionExpired {
            return "PicoSpot — Spotify session expired"
        }
        if case .error(let message) = engineIndicatorState {
            return message.isEmpty
                ? "PicoSpot — Audio engine error"
                : "PicoSpot — Audio engine error: \(message)"
        }
        if hasActiveTrack, let summary = currentTrackSummary {
            switch playbackState {
            case .playing:
                return "PicoSpot — Playing \(summary)"
            case .paused:
                return "PicoSpot — Paused \(summary)"
            case .stopped, .loading:
                break
            }
        }
        switch engineIndicatorState {
        case .connecting:
            return "PicoSpot — Connecting…"
        case .pairing:
            return "PicoSpot — Pairing with Spotify…"
        case .missing:
            return "PicoSpot — Soloist missing"
        case .idle, .connected, .error:
            return "PicoSpot"
        }
    }

    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        let tooltip = statusTooltip
        let requestedSymbol = resolveSymbolName()
        var chosenSymbol = requestedSymbol
        var image = NSImage(systemSymbolName: requestedSymbol, accessibilityDescription: tooltip)
        if image == nil {
            chosenSymbol = "music.note"
            image = NSImage(systemSymbolName: chosenSymbol, accessibilityDescription: tooltip)
        }
        image?.isTemplate = true
        currentSymbolName = chosenSymbol
        button.image = image
        button.image?.isTemplate = true
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
    }

    static func truncateToWidth(_ text: String, maxWidth: CGFloat, font: NSFont) -> String {
        guard maxWidth > 0, !text.isEmpty else { return "" }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let fullWidth = (text as NSString).size(withAttributes: attributes).width
        if fullWidth <= maxWidth {
            return text
        }
        let ellipsis = "…"
        let ellipsisWidth = (ellipsis as NSString).size(withAttributes: attributes).width
        guard ellipsisWidth <= maxWidth else { return "" }
        var result = ""
        for character in text {
            let candidate = result + String(character) + ellipsis
            let width = (candidate as NSString).size(withAttributes: attributes).width
            if width <= maxWidth {
                result.append(character)
            } else {
                break
            }
        }
        while let last = result.last, last.isWhitespace {
            result.removeLast()
        }
        return result + ellipsis
    }

    @objc private func buttonClicked() {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isRightClick {
            showMenu()
        } else {
            onTogglePopover?()
        }
    }

    @objc private func playPauseAction() {
        onPlayPause?()
    }

    @objc private func nextTrackAction() {
        onNext?()
    }

    @objc private func previousTrackAction() {
        onPrevious?()
    }

    @objc private func toggleTitleAction() {
        showsTrackTitle.toggle()
        UserDefaults.standard.set(showsTrackTitle, forKey: Self.titlePreferenceKey)
        updateMenuStates()
        applyTitle()
    }

    @objc func toggleLaunchAtLoginAction() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled:
                try service.unregister()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            case .notRegistered, .notFound:
                try service.register()
            @unknown default:
                try service.register()
            }
        } catch {
            presentLaunchAtLoginError(error)
        }
        updateMenuStates()
    }

    private func presentLaunchAtLoginError(_ error: Error) {
        if let onLaunchAtLoginError {
            onLaunchAtLoginError(error.localizedDescription)
            return
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Couldn’t Update Launch at Login"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func reconnectEngineAction() {
        onReconnectEngine?()
    }

    @objc private func setSoloistKeyAction() {
        onSetSoloistKey?()
    }

    @objc private func installSoloistAction() {
        onInstallSoloist?()
    }

    @objc private func copyDiagnosticsAction() {
        onCopyDiagnostics?()
    }

    @objc func signInAgainAction() {
        onSignInAgain?()
    }

    @objc func signOutAction() {
        guard confirmSignOut else {
            onSignOut?()
            return
        }
        let confirmed: () -> Void = { [weak self] in
            self?.onSignOut?()
        }
        if let confirmSignOutOverride {
            confirmSignOutOverride(confirmed)
            return
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Sign Out of PicoSpot?"
        alert.informativeText = "Signing out stops playback and removes your saved Spotify credentials from this Mac."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        let signOutButton = alert.addButton(withTitle: "Sign Out")
        signOutButton.hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn {
            confirmed()
        }
    }

    @objc private func aboutAction() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quitAction() {
        onQuit?()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateMenuStates()
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusItem.menu === menu {
            statusItem.menu = nil
        }
    }
}

/// Top-level alias so callers can refer to either `EngineIndicatorState` or
/// `StatusBarController.EngineIndicatorState`.
typealias EngineIndicatorState = StatusBarController.EngineIndicatorState
