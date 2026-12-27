import AppKit
import Carbon
import Darwin

/// Global hotkey via Carbon `RegisterEventHotKey` (zero Accessibility permission).
@MainActor
final class GlobalHotkeyManager {
    var onHotkey: (() -> Void)?
    private(set) var isRegistered: Bool = false

    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?

    private static let signature: OSType = 0x50494D53 // 'PIMS'
    private static let hotKeyID: UInt32 = 1

    init() {
        installEventHandler()
        registerHotKey()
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

    private func registerHotKey() {
        let id = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let modifiers = UInt32(cmdKey | shiftKey)
        let status = RegisterEventHotKey(
            UInt32(kVK_Space),
            modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr {
            isRegistered = true
        } else {
            isRegistered = false
            fputs("[PicoSpot] RegisterEventHotKey failed (\(status))\n", stderr)
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        isRegistered = false
    }

    fileprivate func fire() {
        onHotkey?()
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
