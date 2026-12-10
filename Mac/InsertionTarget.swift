import AppKit
import ApplicationServices
import Carbon
import Foundation

@MainActor
struct InsertionTarget {
    enum Outcome { case inserted, pasteRequested, clipboardOnly, focusChanged, clipboardChanged, manualCopy, unconfirmed }

    enum TargetKind: Sendable, Equatable {
        case directAX(selection: NSRange)
        case pasteOnly(isTerminal: Bool)
    }

    struct DeliveryOptions: Sendable {
        var restoreClipboard = false
        var restoreDelayMs = 500
    }

    private static let messagingTimeout: Float = 0.5
    private static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]
    private static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty",
        "com.github.wez.wezterm", "com.raphaelamorim.rio", "org.tabby",
        "co.zeit.hyper", "com.panic.Prompt",
    ]
    private static var axConfiguredPIDs: Set<pid_t> = []
    @MainActor private static var pendingRestoreTask: Task<Void, Never>?
    @MainActor private static var pendingRestore: (snapshot: ClipboardSnapshot, expectedChangeCount: Int, pasteboardName: NSPasteboard.Name)?
    /// True while a clipboard restore is scheduled for the last paste.
    @MainActor static var willRestoreClipboard: Bool { pendingRestore != nil }
    @MainActor private static var lastSelfRestore: (pasteboardName: NSPasteboard.Name, fromChangeCount: Int, toChangeCount: Int)?

    let pid: pid_t
    let window: AXUIElement?
    let field: AXUIElement?
    let kind: TargetKind
    let clipboardChangeCount: Int

    static func current() -> Self? {
        guard !IsSecureEventInputEnabled(),
              AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, messagingTimeout)

        let livePIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        axConfiguredPIDs.formIntersection(livePIDs)
        var field = readElement(root, kAXFocusedUIElementAttribute)
        if field == nil, !axConfiguredPIDs.contains(pid) {
            let manual = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            var enhanced: AXError = .success
            if let bundleID = app.bundleIdentifier, chromiumBundleIDs.contains(bundleID) {
                enhanced = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
            if isAXSetupComplete(manual), isAXSetupComplete(enhanced) { axConfiguredPIDs.insert(pid) }
            field = readElement(root, kAXFocusedUIElementAttribute)
        }
        if let field {
            _ = AXUIElementSetMessagingTimeout(field, messagingTimeout)
            if (read(field, kAXSubroleAttribute) as? String) == kAXSecureTextFieldSubrole {
                return nil
            }
        }

        let window = readElement(root, kAXFocusedWindowAttribute)
        let isTerminal = app.bundleIdentifier.map { terminalBundleIDs.contains($0) } ?? false
        guard let kind = targetKind(field: field, window: window, isTerminal: isTerminal) else { return nil }

        return Self(pid: pid, window: window, field: field, kind: kind, clipboardChangeCount: NSPasteboard.general.changeCount)
    }

    func insert(_ text: String, options: DeliveryOptions) -> Outcome {
        guard isStillFocused else { return .focusChanged }
        if case .pasteOnly(true) = kind, text.contains(where: \.isNewline) {  // "\r\n" is one Character, so match by property
            return .manualCopy
        }

        if case .directAX = kind, let field,
           Self.isAttributeSettable(field, kAXSelectedTextAttribute) {
            guard isStillFocused else { return .focusChanged }
            switch AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) {
            case .success: return .inserted
            case .attributeUnsupported, .notImplemented: break
            // An IPC error does not establish that the destination left the field untouched.
            default: return .unconfirmed
            }
        }

        guard let source = CGEventSource(stateID: .privateState),
              let pasteKey = Self.pasteKeyCode(),
              let down = CGEvent(keyboardEventSource: source, virtualKey: pasteKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: pasteKey, keyDown: false) else { return .manualCopy }
        guard isStillFocused else { return .focusChanged }
        guard Self.isClipboardUnchanged(
            initialChangeCount: clipboardChangeCount,
            currentChangeCount: NSPasteboard.general.changeCount
        ) else { return .clipboardChanged }

        return Self.deliverViaPasteboard(text, options: options, pasteboard: .general, isDestinationFocused: { isStillFocused }) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }

    static func isClipboardUnchanged(
        initialChangeCount: Int,
        currentChangeCount: Int,
        pasteboardName: NSPasteboard.Name = .general
    ) -> Bool {
        if currentChangeCount == initialChangeCount { return true }
        guard let restore = lastSelfRestore,
              restore.pasteboardName == pasteboardName,
              restore.fromChangeCount == initialChangeCount,
              restore.toChangeCount == currentChangeCount else {
            return false
        }
        return true
    }

    static func deliverViaPasteboard(
        _ text: String,
        options: DeliveryOptions,
        pasteboard: NSPasteboard,
        isDestinationFocused: () -> Bool = { true },
        postPaste: () -> Void = {}
    ) -> Outcome {
        let clipboard: NSPasteboard = pasteboard
        let startChangeCount = clipboard.changeCount
        pendingRestoreTask?.cancel()
        pendingRestoreTask = nil

        let previousPending = pendingRestore
        pendingRestore = nil
        if lastSelfRestore?.pasteboardName == clipboard.name { lastSelfRestore = nil }

        let capturedSnapshot: ClipboardSnapshot? = if !options.restoreClipboard {
            nil
        } else if let previousPending,
                  previousPending.pasteboardName == clipboard.name,
                  clipboard.changeCount == previousPending.expectedChangeCount {
            previousPending.snapshot
        } else if case let .captured(snapshot) = ClipboardRestore.captureIfSafe(from: clipboard) {
            snapshot
        } else {
            nil
        }
        // Reading the snapshot can take a while; a copy made meanwhile must not be cleared below.
        guard clipboard.changeCount == startChangeCount else { return .clipboardChanged }

        let count = clipboard.prepareForNewContents(with: .currentHostOnly)
        // Keep auto-paste transcripts out of clipboard history managers. The marker goes first so no reader sees the text without it.
        _ = clipboard.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        let wroteString = clipboard.setString(text, forType: .string)
        guard clipboard.changeCount == count else { return .clipboardChanged }
        guard wroteString else {
            if let capturedSnapshot {
                if ClipboardRestore.restore(capturedSnapshot, to: clipboard, expectedChangeCount: count) {
                    lastSelfRestore = (pasteboardName: clipboard.name, fromChangeCount: count, toChangeCount: clipboard.changeCount)
                }
            }
            return .manualCopy
        }
        let destinationMatches = isDestinationFocused()
        guard clipboard.changeCount == count else { return .clipboardChanged }
        guard destinationMatches else { return .clipboardOnly }

        postPaste()

        if let capturedSnapshot {
            let delayMs = max(0, options.restoreDelayMs)
            pendingRestore = (snapshot: capturedSnapshot, expectedChangeCount: count, pasteboardName: clipboard.name)
            pendingRestoreTask = Task { @MainActor in
                if delayMs > 0 {
                    do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                if ClipboardRestore.restore(capturedSnapshot, to: clipboard, expectedChangeCount: count) {
                    lastSelfRestore = (pasteboardName: clipboard.name, fromChangeCount: count, toChangeCount: clipboard.changeCount)
                }
                if pendingRestore?.expectedChangeCount == count, pendingRestore?.pasteboardName == clipboard.name {
                    pendingRestore = nil
                    pendingRestoreTask = nil
                }
            }
        }
        return .pasteRequested
    }

    private static func pasteKeyCode() -> CGKeyCode? {
        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return withExtendedLifetime(inputSource) {
            guard let property = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
            return withExtendedLifetime(data) {
                guard CFDataGetLength(data) >= MemoryLayout<UCKeyboardLayout>.size,
                      let bytes = CFDataGetBytePtr(data) else { return nil }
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
    }

    private static func isAXSetupComplete(_ status: AXError) -> Bool {
        status == .success || status == .attributeUnsupported || status == .notImplemented
    }

    private var isStillFocused: Bool {
        guard !IsSecureEventInputEnabled(), let current = Self.current() else { return false }
        return pid == current.pid && kind == current.kind
            && Self.elementsEqual(field, current.field) && Self.elementsEqual(window, current.window)
    }

    private static func targetKind(field: AXUIElement?, window: AXUIElement?, isTerminal: Bool) -> TargetKind? {
        if isTerminal {
            guard field != nil || window != nil else { return nil }
            return .pasteOnly(isTerminal: true)
        }
        guard let field, isTextInputElement(field) else { return nil }
        if let selection = selectedRange(of: field) {
            return .directAX(selection: selection)
        }
        return .pasteOnly(isTerminal: false)
    }

    private static func isTextInputElement(_ field: AXUIElement) -> Bool {
        let role = read(field, kAXRoleAttribute) as? String
        if let role, [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
            return true
        }
        if (read(field, kAXSubroleAttribute) as? String) == kAXSearchFieldSubrole {
            return true
        }
        if role == "AXWebArea" || role == kAXGroupRole {
            return isEditable(field)
        }
        return false
    }

    private static func isEditable(_ element: AXUIElement) -> Bool {
        if let editable = read(element, "AXEditable") as? Bool {
            return editable
        }
        return isAttributeSettable(element, kAXSelectedTextAttribute)
            || isAttributeSettable(element, kAXValueAttribute)
    }

    private static func isAttributeSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var canSet: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &canSet) == .success && canSet.boolValue
    }

    private static func elementsEqual(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
        switch (lhs, rhs) {
        case let (left?, right?): return CFEqual(left, right)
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
