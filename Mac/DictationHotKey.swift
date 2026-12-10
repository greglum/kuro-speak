import AppKit
import Carbon
import Foundation

struct DictationShortcut: Sendable, Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let defaultShortcut = DictationShortcut(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(controlKey | shiftKey)
    )

    private static let supportedModifierMask = UInt32(controlKey | optionKey | shiftKey | cmdKey)

    private static let functionKeyCodes: [UInt32] = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4), UInt32(kVK_F5),
        UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8), UInt32(kVK_F9), UInt32(kVK_F10),
        UInt32(kVK_F11), UInt32(kVK_F12), UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15),
        UInt32(kVK_F16), UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20),
    ]

    private static let modifierOnlyKeyCodes: [UInt32] = [
        UInt32(kVK_Command), UInt32(kVK_RightCommand),
        UInt32(kVK_Shift), UInt32(kVK_RightShift), UInt32(kVK_CapsLock),
        UInt32(kVK_Option), UInt32(kVK_RightOption),
        UInt32(kVK_Control), UInt32(kVK_RightControl),
        UInt32(kVK_Function),
    ]

    var isValid: Bool {
        let normalizedModifiers = carbonModifiers & Self.supportedModifierMask
        guard keyCode <= 0x7F else { return false }
        guard !Self.modifierOnlyKeyCodes.contains(keyCode) else { return false }
        guard carbonModifiers & ~Self.supportedModifierMask == 0 else { return false }
        if keyCode == UInt32(kVK_Escape), normalizedModifiers == 0 { return false }
        if normalizedModifiers & UInt32(cmdKey | optionKey | controlKey) != 0 { return true }
        return Self.functionKeyCodes.contains(keyCode)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }

    @MainActor
    var displayString: String {
        var glyphs = ""
        if carbonModifiers & UInt32(controlKey) != 0 { glyphs += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { glyphs += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { glyphs += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { glyphs += "⌘" }
        return glyphs + keyName
    }

    @MainActor
    private var keyName: String {
        switch keyCode {
        case UInt32(kVK_Space): return "Space"
        case UInt32(kVK_Return): return "Return"
        case UInt32(kVK_Tab): return "Tab"
        case UInt32(kVK_Escape): return "Esc"
        case UInt32(kVK_Delete): return "Delete"
        case UInt32(kVK_ForwardDelete): return "FwdDel"
        case UInt32(kVK_LeftArrow): return "←"
        case UInt32(kVK_RightArrow): return "→"
        case UInt32(kVK_DownArrow): return "↓"
        case UInt32(kVK_UpArrow): return "↑"
        default:
            if let index = Self.functionKeyCodes.firstIndex(of: keyCode) {
                return "F\(index + 1)"
            }
            return layoutName()
        }
    }

    /// Layout bytes from `TISGetInputSourceProperty` are interior to `inputSource`.
    /// Both objects stay alive for the whole `UCKeyTranslate` call so that pointer cannot dangle.
    @MainActor
    private func layoutName() -> String {
        let fallback = "Key \(keyCode)"
        guard let virtualKey = UInt16(exactly: keyCode) else { return fallback }
        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else {
            return fallback
        }
        return withExtendedLifetime(inputSource) { () -> String in
            guard let raw = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
                return fallback
            }
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
            return withExtendedLifetime(data) { () -> String in
                guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size else { return fallback }
                guard let bytes = CFDataGetBytePtr(data) else { return fallback }
                let layout = UnsafePointer<UCKeyboardLayout>(OpaquePointer(bytes))
                var deadKeyState: UInt32 = 0
                var characters = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(
                    layout,
                    virtualKey,
                    UInt16(kUCKeyActionDisplay),
                    0,
                    UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeyState,
                    characters.count,
                    &length,
                    &characters
                )
                guard status == noErr, length > 0 else { return fallback }
                let name = String(utf16CodeUnits: characters, count: length)
                guard name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                    return fallback
                }
                if name.count == 1, name.first?.isLetter == true { return name.uppercased() }
                return name
            }
        }
    }
}

enum DictationTriggerMode: String, Sendable, Codable, Equatable, CaseIterable {
    case toggle
    case hold
}

struct HoldReleasePolicy: Sendable {
    private static let minimumHoldSeconds: TimeInterval = 0.25

    static func shouldFinishOnRelease(mode: DictationTriggerMode, pressedAt: TimeInterval, releasedAt: TimeInterval) -> Bool {
        mode == .hold && releasedAt - pressedAt >= minimumHoldSeconds
    }
}

@MainActor
final class DictationHotKey {
    private static let signature: OSType = 0x50444943
    private static let primaryID: UInt32 = 1
    private static let escapeID: UInt32 = 2

    private var registration: EventHotKeyRef?
    private var escapeRegistration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var shortcut: DictationShortcut
    private var shortcutCaptureActive = false
    private var wantsEscapeCancel = false
    private let onPress: @MainActor (EventTime) -> Void
    private let onRelease: (@MainActor (EventTime) -> Void)?
    private let onEscape: (@MainActor () -> Void)?

    var isRegistered: Bool { registration != nil }
    var isEscapeCancelRegistered: Bool { escapeRegistration != nil }

    init(
        shortcut: DictationShortcut = .defaultShortcut,
        onPress: @escaping @MainActor (EventTime) -> Void,
        onRelease: (@MainActor (EventTime) -> Void)? = nil,
        onEscape: (@MainActor () -> Void)? = nil
    ) throws {
        self.shortcut = shortcut
        self.onPress = onPress
        self.onRelease = onRelease
        self.onEscape = onEscape
        guard shortcut.isValid else {
            throw ShortcutUnavailable(message: "\(shortcut.displayString) is not a valid dictation shortcut.")
        }
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let read = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard read == noErr else { return read }
                guard hotKeyID.signature == DictationHotKey.signature else { return OSStatus(eventNotHandledErr) }
                let kind = GetEventKind(event)
                let key = Unmanaged<DictationHotKey>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    guard !key.shortcutCaptureActive else { return }
                    if hotKeyID.id == DictationHotKey.primaryID {
                        let stamped = GetEventTime(event)
                        let time = stamped > 0 ? stamped : GetCurrentEventTime()
                        if kind == UInt32(kEventHotKeyPressed) { key.onPress(time) }
                        else if kind == UInt32(kEventHotKeyReleased) { key.onRelease?(time) }
                    } else if hotKeyID.id == DictationHotKey.escapeID, kind == UInt32(kEventHotKeyPressed) {
                        key.onEscape?()
                    }
                }
                return noErr
            }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard status == noErr else {
            removeHandler()
            throw ShortcutUnavailable(message: "Could not register \(shortcut.displayString).")
        }
        guard let registered = registerHotKey(shortcut.keyCode, shortcut.carbonModifiers, id: Self.primaryID) else {
            removeHandler()
            throw ShortcutUnavailable(message: "Could not register \(shortcut.displayString).")
        }
        registration = registered
    }

    func setShortcutCaptureActive(_ active: Bool) throws {
        guard active != shortcutCaptureActive else { return }
        shortcutCaptureActive = active
        if active {
            if let registration {
                UnregisterEventHotKey(registration)
                self.registration = nil
            }
            unregisterEscape()
            return
        }
        setEscapeCancelEnabled(wantsEscapeCancel)
        guard let restored = registerHotKey(shortcut.keyCode, shortcut.carbonModifiers, id: Self.primaryID) else {
            throw ShortcutUnavailable(message: "Could not restore \(shortcut.displayString).")
        }
        registration = restored
    }

    func updateShortcut(_ newShortcut: DictationShortcut) throws {
        guard newShortcut.isValid else {
            throw ShortcutUnavailable(message: "\(newShortcut.displayString) is not a valid dictation shortcut.")
        }
        if newShortcut == shortcut && registration != nil { return }
        let previous = shortcut
        if let registration {
            UnregisterEventHotKey(registration)
            self.registration = nil
        }
        if let registered = registerHotKey(newShortcut.keyCode, newShortcut.carbonModifiers, id: Self.primaryID) {
            registration = registered
            shortcut = newShortcut
            return
        }
        if let restored = registerHotKey(previous.keyCode, previous.carbonModifiers, id: Self.primaryID) {
            registration = restored
            throw ShortcutUnavailable(message: "Could not register \(newShortcut.displayString).")
        }
        throw ShortcutUnavailable(
            message: "Could not register \(newShortcut.displayString), and the previous shortcut could not be restored."
        )
    }

    @discardableResult
    func setEscapeCancelEnabled(_ enabled: Bool) -> Bool {
        wantsEscapeCancel = enabled
        if !enabled {
            unregisterEscape()
            return true
        }
        guard !shortcutCaptureActive else { return false }
        if escapeRegistration != nil { return true }
        guard let registered = registerHotKey(UInt32(kVK_Escape), 0, id: Self.escapeID) else { return false }
        escapeRegistration = registered
        return true
    }

    private func unregisterEscape() {
        if let escapeRegistration {
            UnregisterEventHotKey(escapeRegistration)
            self.escapeRegistration = nil
        }
    }

    isolated deinit {
        if let registration { UnregisterEventHotKey(registration) }
        unregisterEscape()
        if let handler { RemoveEventHandler(handler) }
    }

    private func registerHotKey(_ keyCode: UInt32, _ modifiers: UInt32, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        return status == noErr ? ref : nil
    }

    private func removeHandler() {
        if let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    private struct ShortcutUnavailable: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
