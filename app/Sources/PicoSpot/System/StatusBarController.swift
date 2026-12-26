import AppKit
import ServiceManagement

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    var onTogglePopover: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSetSoloistKey: (() -> Void)?
    var onReconnectEngine: (() -> Void)?
    var onCopyDiagnostics: (() -> Void)?
    var onSignOut: (() -> Void)?
    var onQuit: (() -> Void)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let nowPlayingItem = NSMenuItem()
    private let playPauseItem = NSMenuItem()
    private let nextTrackItem = NSMenuItem()
    private let previousTrackItem = NSMenuItem()
    private let titleToggleItem = NSMenuItem()
    private let launchAtLoginItem = NSMenuItem()
    private let engineStatusItem = NSMenuItem()
    private let reconnectEngineItem = NSMenuItem()
    private let soloistKeyItem = NSMenuItem()
    private let copyDiagnosticsItem = NSMenuItem()
    private let signOutItem = NSMenuItem()
    private let versionItem = NSMenuItem()
    private var currentNowPlayingText: String?
    private var currentTrackSummary: String?
    private var engineStatus = "Connecting…"
    private(set) var showsTrackTitle: Bool
    private var isSignedIn = false
    private var isPlaying = false

    private static let titlePreferenceKey = "showsMenuBarTrackTitle"
    private static let maxTitleLength = 28

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        showsTrackTitle = UserDefaults.standard.bool(forKey: Self.titlePreferenceKey)
        super.init()
        configureButton()
        configureMenu()
        applyTitle()
    }

    var button: NSStatusBarButton? {
        statusItem.button
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "PicoSpot")
        button.image?.isTemplate = true
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = "PicoSpot"
        button.target = self
        button.action = #selector(buttonClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.font = .systemFont(ofSize: 11)
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        // Now Playing section
        nowPlayingItem.title = "Not Playing"
        nowPlayingItem.isEnabled = false
        menu.addItem(nowPlayingItem)

        playPauseItem.title = "Play"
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

        menu.addItem(.separator())

        copyDiagnosticsItem.title = "Copy Diagnostics"
        copyDiagnosticsItem.target = self
        copyDiagnosticsItem.action = #selector(copyDiagnosticsAction)
        menu.addItem(copyDiagnosticsItem)

        signOutItem.title = "Disconnect / Sign Out"
        signOutItem.target = self
        signOutItem.action = #selector(signOutAction)
        menu.addItem(signOutItem)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1"
        versionItem.title = "PicoSpot \(version)"
        versionItem.isEnabled = false
        menu.addItem(versionItem)

        let quitItem = NSMenuItem(title: "Quit PicoSpot", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func updateMenuStates() {
        let hasActiveTrack = isSignedIn && currentTrackSummary != nil
        nowPlayingItem.title = currentTrackSummary ?? "Not Playing"
        playPauseItem.title = isPlaying ? "Pause" : "Play"
        playPauseItem.isEnabled = hasActiveTrack
        nextTrackItem.isEnabled = hasActiveTrack
        previousTrackItem.isEnabled = hasActiveTrack
        titleToggleItem.state = showsTrackTitle ? .on : .off
        launchAtLoginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        engineStatusItem.title = "Audio Engine: \(engineStatus)"
        reconnectEngineItem.isEnabled = true
        soloistKeyItem.isEnabled = true
        copyDiagnosticsItem.isEnabled = true
        signOutItem.isEnabled = isSignedIn
    }

    func showMenu() {
        updateMenuStates()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func setSignedIn(_ signedIn: Bool) {
        isSignedIn = signedIn
        updateMenuStates()
    }

    func setPlaying(_ playing: Bool) {
        isPlaying = playing
        refreshIcon()
        updateMenuStates()
    }

    func setEngineStatus(_ status: String) {
        engineStatus = status
        engineStatusItem.title = "Audio Engine: \(status)"
    }

    func updateNowPlaying(title: String?, artist: String?) {
        guard let title, !title.isEmpty else {
            currentNowPlayingText = nil
            currentTrackSummary = nil
            nowPlayingItem.title = "Not Playing"
            applyTitle()
            updateMenuStates()
            return
        }
        let fullText = (artist?.isEmpty == false) ? "\(artist!) – \(title)" : title
        currentTrackSummary = fullText
        currentNowPlayingText = Self.truncate(fullText, maxLength: Self.maxTitleLength)
        nowPlayingItem.title = fullText
        applyTitle()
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

    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        let symbol = isPlaying ? "waveform" : "music.note"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "PicoSpot")
        image?.isTemplate = true
        button.image = image
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)) + "…"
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

    @objc private func toggleLaunchAtLoginAction() {
        let service = SMAppService.mainApp
        if service.status == .enabled {
            try? service.unregister()
        } else {
            try? service.register()
        }
        updateMenuStates()
    }

    @objc private func reconnectEngineAction() {
        onReconnectEngine?()
    }

    @objc private func setSoloistKeyAction() {
        onSetSoloistKey?()
    }

    @objc private func copyDiagnosticsAction() {
        onCopyDiagnostics?()
    }

    @objc private func signOutAction() {
        onSignOut?()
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
