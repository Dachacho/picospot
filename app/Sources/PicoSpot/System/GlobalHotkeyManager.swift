import AppKit
import Carbon
import Darwin

/// Global hotkey via Carbon `RegisterEventHotKey` (zero Accessibility permission).
@MainActor
final class GlobalHotkeyManager {
    var onHotkey: (() -> Void)?
    private(set) var isRegistered: Bool = false
    private(set) var lastRegistrationStatus: OSStatus = noErr
    private(set) var keyCode: UInt32
    private(set) var modifiers: UInt32

    var hasConflict: Bool { !isRegistered }

    var shortcutDisplayString: String {
        Self.formatShortcut(keyCode: keyCode, modifiers: modifiers)
    }

    private let defaults: UserDefaults
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?

    private static let signature: OSType = 0x50494D53 // 'PIMS'
    private static let hotKeyID: UInt32 = 1
    private static let keyCodeDefaultsKey = "hotkeyKeyCode"
    private static let modifiersDefaultsKey = "hotkeyModifiers"
    static let defaultKeyCode = UInt32(kVK_Space)
    static let defaultModifiers = UInt32(cmdKey | shiftKey)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.keyCodeDefaultsKey) != nil,
           defaults.object(forKey: Self.modifiersDefaultsKey) != nil {
            self.keyCode = UInt32(truncatingIfNeeded: defaults.integer(forKey: Self.keyCodeDefaultsKey))
            self.modifiers = UInt32(truncatingIfNeeded: defaults.integer(forKey: Self.modifiersDefaultsKey))
        } else {
            self.keyCode = Self.defaultKeyCode
            self.modifiers = Self.defaultModifiers
        }
        installEventHandler()
        registerHotKey(keyCode: keyCode, modifiers: modifiers)
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotKeyHandler,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            fputs("[PicoSpot] InstallEventHandler failed (\(status))\n", stderr)
        }
    }

    @discardableResult
    private func registerHotKey(keyCode: UInt32, modifiers: UInt32) -> OSStatus {
        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        lastRegistrationStatus = status
        if status == noErr {
            hotKeyRef = ref
            self.keyCode = keyCode
            self.modifiers = modifiers
            isRegistered = true
        } else {
            hotKeyRef = nil
            isRegistered = false
            fputs("[PicoSpot] RegisterEventHotKey failed (\(status))\n", stderr)
        }
        return status
    }

    /// Attempts to register a new shortcut, persisting it on success. If the new
    /// shortcut cannot be registered (for example `eventHotKeyExistsErr` when
    /// another app/system feature owns it), restores the previous registration.
    @discardableResult
    func updateShortcut(keyCode: UInt32, modifiers: UInt32) -> Bool {
        let previousKeyCode = self.keyCode
        let previousModifiers = self.modifiers
        let wasRegistered = isRegistered

        unregisterHotKey()

        let status = registerHotKey(keyCode: keyCode, modifiers: modifiers)
        if status == noErr {
            persistShortcut()
            return true
        }

        let failureStatus = status
        if wasRegistered {
            registerHotKey(keyCode: previousKeyCode, modifiers: previousModifiers)
        } else {
            self.keyCode = previousKeyCode
            self.modifiers = previousModifiers
        }
        // Keep the failure status visible to callers even after rollback.
        lastRegistrationStatus = failureStatus
        return false
    }

    private func persistShortcut() {
        defaults.set(Int(keyCode), forKey: Self.keyCodeDefaultsKey)
        defaults.set(Int(modifiers), forKey: Self.modifiersDefaultsKey)
    }

    private func unregisterHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        isRegistered = false
    }

    func unregister() {
        unregisterHotKey()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        isRegistered = false
    }

    fileprivate func fire() {
        onHotkey?()
    }

    nonisolated static func formatShortcut(keyCode: UInt32, modifiers: UInt32) -> String {
        var result = ""
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        result += keyName(for: keyCode)
        return result
    }

    private nonisolated static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return "Key \(keyCode)"
        }
    }
}

private func globalHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return noErr }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr,
          hotKeyID.signature == 0x50494D53,
          hotKeyID.id == 1 else {
        return noErr
    }
    let userDataBits = UInt(bitPattern: userData)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: userDataBits) else { return }
        let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(pointer).takeUnretainedValue()
        manager.fire()
    }
    return noErr
}
