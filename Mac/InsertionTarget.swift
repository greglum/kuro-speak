import AppKit
import ApplicationServices
import Carbon
import Foundation

@MainActor
struct InsertionTarget {
    enum Outcome { case inserted, pasteRequested, clipboardOnly(changeCount: Int), focusChanged, clipboardChanged, manualCopy, unconfirmed }

    private static let messagingTimeout: Float = 0.5

    let pid: pid_t
    let window: AXUIElement?
    let field: AXUIElement
    let selection: NSRange
    let clipboardChangeCount: Int

    static func current() -> Self? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, messagingTimeout)
        guard let field = readElement(root, kAXFocusedUIElementAttribute) else { return nil }
        _ = AXUIElementSetMessagingTimeout(field, messagingTimeout)
        guard let role = read(field, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              (read(field, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              let selection = selectedRange(of: field) else { return nil }
        return Self(
            pid: app.processIdentifier, window: readElement(root, kAXFocusedWindowAttribute),
            field: field, selection: selection,
            clipboardChangeCount: NSPasteboard.general.changeCount
        )
    }

    func insert(_ text: String) -> Outcome {
        guard isStillFocused else { return .focusChanged }

        let selectedText = kAXSelectedTextAttribute as CFString
        var canSet: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(field, selectedText, &canSet) == .success, canSet.boolValue {
            guard isStillFocused else { return .focusChanged }
            switch AXUIElementSetAttributeValue(field, selectedText, text as CFString) {
            case .success: return .inserted
            case .attributeUnsupported, .notImplemented: break
            // An IPC error does not establish that the destination left the field untouched.
            default: return .unconfirmed
            }
        }

        let clipboard = NSPasteboard.general
        guard let source = CGEventSource(stateID: .privateState),
              let pasteKey = Self.pasteKeyCode(),
              let down = CGEvent(keyboardEventSource: source, virtualKey: pasteKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: pasteKey, keyDown: false) else { return .manualCopy }
        guard isStillFocused else { return .focusChanged }
        guard clipboard.changeCount == clipboardChangeCount else { return .clipboardChanged }
        let count = clipboard.prepareForNewContents(with: .currentHostOnly)
        let wroteString = clipboard.setString(text, forType: .string)
        guard clipboard.changeCount == count else { return .clipboardChanged }
        guard wroteString else { return .manualCopy }
        // Keep programmatic auto-paste transcripts out of third-party clipboard history managers.
        _ = clipboard.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        let destinationMatches = isStillFocused
        guard clipboard.changeCount == count else { return .clipboardChanged }
        guard destinationMatches else { return .clipboardOnly(changeCount: count) }

        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return .pasteRequested
    }

    private static func pasteKeyCode() -> CGKeyCode? {
        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        return withExtendedLifetime(inputSource) {
            guard let bytes = CFDataGetBytePtr(data) else { return nil }
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            for key in UInt16(0)..<128 {
                var deadKeyState: UInt32 = 0
                var length = 0
                var character: UniChar = 0
                let result = UCKeyTranslate(
                    layout, key, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                    UInt32(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, 1, &length, &character
                )
                if result == noErr, length == 1, character == UInt8(ascii: "v") || character == UInt8(ascii: "V") {
                    return key
                }
            }
            return nil
        }
    }

    private var isStillFocused: Bool {
        guard let current = Self.current(), pid == current.pid,
              CFEqual(field, current.field), selection == current.selection else { return false }
        switch (window, current.window) {
        case let (original?, focused?): return CFEqual(original, focused)
        case (nil, nil): return true
        default: return false
        }
    }

    private static func readElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = read(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func selectedRange(of field: AXUIElement) -> NSRange? {
        guard let value = read(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let rangeValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetValue(rangeValue, .cfRange, &range), range.location >= 0, range.length >= 0 else {
            return nil
        }
        return NSRange(location: range.location, length: range.length)
    }

    private static func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
}
