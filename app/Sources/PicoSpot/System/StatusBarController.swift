import AppKit

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    var onTogglePopover: (() -> Void)?
    var onSetSoloistKey: (() -> Void)?
    var onSignOut: (() -> Void)?
    var onQuit: (() -> Void)?

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let titleToggleItem = NSMenuItem()
    private let soloistKeyItem = NSMenuItem()
    private let signOutItem = NSMenuItem()
    private var currentNowPlayingText: String?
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

        titleToggleItem.title = "Toggle Menu Bar Track Title"
        titleToggleItem.target = self
        titleToggleItem.action = #selector(toggleTitleAction)
        menu.addItem(titleToggleItem)

        soloistKeyItem.title = "Set Soloist API Key…"
        soloistKeyItem.target = self
        soloistKeyItem.action = #selector(setSoloistKeyAction)
        menu.addItem(soloistKeyItem)

        menu.addItem(.separator())

        signOutItem.title = "Disconnect / Sign Out"
        signOutItem.target = self
        signOutItem.action = #selector(signOutAction)
        menu.addItem(signOutItem)

        let quitItem = NSMenuItem(title: "Quit PicoSpot", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func updateMenuStates() {
        titleToggleItem.state = showsTrackTitle ? .on : .off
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
    }

    func updateNowPlaying(title: String?, artist: String?) {
        guard let title, !title.isEmpty else {
            currentNowPlayingText = nil
            applyTitle()
            return
        }
        let prefix = (artist?.isEmpty == false) ? "\(artist!) – \(title)" : title
        currentNowPlayingText = Self.truncate(prefix, maxLength: Self.maxTitleLength)
        applyTitle()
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

    @objc private func toggleTitleAction() {
        showsTrackTitle.toggle()
        UserDefaults.standard.set(showsTrackTitle, forKey: Self.titlePreferenceKey)
        updateMenuStates()
        applyTitle()
    }

    @objc private func setSoloistKeyAction() {
        onSetSoloistKey?()
    }

    @objc private func signOutAction() {
        onSignOut?()
    }

    @objc private func quitAction() {
        onQuit?()
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusItem.menu === menu {
            statusItem.menu = nil
        }
    }
}
