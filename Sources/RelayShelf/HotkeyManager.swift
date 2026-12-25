import Carbon.HIToolbox
import Foundation

enum ShortcutChoice: String, CaseIterable {
    case optionCommandR
    case optionCommandSpace
    case controlOptionR
    case shiftCommandR
    case disabled

    var displayName: String {
        switch self {
        case .optionCommandR: return "⌥⌘R"
        case .optionCommandSpace: return "⌥⌘Space"
        case .controlOptionR: return "⌃⌥R"
        case .shiftCommandR: return "⇧⌘R"
        case .disabled: return "已关闭"
        }
    }

    var keyCode: UInt32? {
        switch self {
        case .optionCommandR, .controlOptionR, .shiftCommandR:
            return UInt32(kVK_ANSI_R)
        case .optionCommandSpace:
            return UInt32(kVK_Space)
        case .disabled:
            return nil
        }
    }

    var carbonModifiers: UInt32? {
        switch self {
        case .optionCommandR, .optionCommandSpace:
            return UInt32(cmdKey) | UInt32(optionKey)
        case .controlOptionR:
            return UInt32(controlKey) | UInt32(optionKey)
        case .shiftCommandR:
            return UInt32(shiftKey) | UInt32(cmdKey)
        case .disabled:
            return nil
        }
    }
}

private let relayShelfHotKeySignature: OSType = 0x524C5348 // "RLSH"
private let relayShelfHotKeyID: UInt32 = 1

private func relayShelfHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return noErr }
    var identifier = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &identifier
    )
    if status == noErr,
       identifier.signature == relayShelfHotKeySignature,
       identifier.id == relayShelfHotKeyID {
        let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        // Carbon delivers application-target hotkey events on the main thread.
        manager.fire()
    }
    return noErr
}

/// Registers one system-wide hotkey through Carbon's RegisterEventHotKey. This
/// path does not require Accessibility or Input Monitoring permission and is
/// independent of the pointer/mouse event monitors used for edge gestures.
final class HotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private(set) var currentShortcut: ShortcutChoice = .disabled
    private(set) var lastRegistrationStatus: OSStatus = noErr
    var onPressed: (() -> Void)?

    init() {
        installHandler()
    }

    deinit {
        unregister()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    @discardableResult
    func setShortcut(_ choice: ShortcutChoice) -> Bool {
        unregister()
        currentShortcut = choice
        lastRegistrationStatus = noErr
        guard let keyCode = choice.keyCode, let modifiers = choice.carbonModifiers else {
            return true
        }

        let identifier = EventHotKeyID(signature: relayShelfHotKeySignature, id: relayShelfHotKeyID)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            identifier,
            GetApplicationEventTarget(),
            0,
            &reference
        )
        lastRegistrationStatus = status
        guard status == noErr, let reference else {
            return false
        }
        hotKeyRef = reference
        return true
    }

    func fire() {
        onPressed?()
    }

    /// Development self-test hook: posts the same Carbon event a physical
    /// hotkey produces to the application event target. This verifies the
    /// installed handler's event parsing and target action without synthesizing
    /// system keyboard input. It does not replace a manual OS-level key check.
    @discardableResult
    func postHotKeyEventForTesting() -> OSStatus {
        var event: EventRef?
        let createStatus = CreateEvent(
            nil,
            OSType(kEventClassKeyboard),
            UInt32(kEventHotKeyPressed),
            0,
            EventAttributes(kEventAttributeNone),
            &event
        )
        guard createStatus == noErr, let event else { return createStatus }
        defer { ReleaseEvent(event) }
        var identifier = EventHotKeyID(signature: relayShelfHotKeySignature, id: relayShelfHotKeyID)
        let setStatus = SetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size,
            &identifier
        )
        guard setStatus == noErr else { return setStatus }
        return SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    private func installHandler() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            relayShelfHotKeyHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )
        if status != noErr {
            lastRegistrationStatus = status
        }
    }

    private func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }
}
