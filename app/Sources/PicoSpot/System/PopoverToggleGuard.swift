import Foundation

/// Pure decision helper for the macOS transient-popover click race.
///
/// Clicking the menu bar icon while a `.transient` popover is open closes the
/// popover as an outside-click and then delivers the button click. Without a
/// guard the click would immediately reopen the popover. If the popover closed
/// within `raceWindow` seconds, a status-button click is treated as the tail of
/// that dismissal. Hotkey toggles are exempt from the guard.
struct PopoverToggleGuard: Equatable, Sendable {
    let raceWindow: TimeInterval

    init(raceWindow: TimeInterval = 0.2) {
        self.raceWindow = raceWindow
    }

    func isRecentDismissal(lastCloseDate: Date?, now: Date) -> Bool {
        guard let lastCloseDate else { return false }
        let elapsed = now.timeIntervalSince(lastCloseDate)
        return elapsed >= 0 && elapsed < raceWindow
    }

    func allowsToggle(isShown: Bool, fromStatusButton: Bool, lastCloseDate: Date?, now: Date) -> Bool {
        if isShown { return true }
        guard fromStatusButton else { return true }
        return !isRecentDismissal(lastCloseDate: lastCloseDate, now: now)
    }
}

/// Plain-language notice for a global hotkey that could not be registered.
enum HotkeyConflictNotice {
    static func message(shortcut: String) -> String {
        "\(shortcut) is already in use by another app or Siri. Click the menu bar icon instead."
    }
}
