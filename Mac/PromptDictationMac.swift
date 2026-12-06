import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import SwiftUI

@main
struct PromptDictationMac: App {
    @State private var dictation = MacDictation()

    var body: some Scene {
        MenuBarExtra("Kuro Speak", systemImage: dictation.symbol) {
            Text(dictation.status)
            if let shortcutError = dictation.shortcutError {
                Text(shortcutError)
            } else {
                Text("⌃⌥Space to start or stop")
            }
            if dictation.canStart {
                Button("Record to Copy") { dictation.toggle(from: .menu) }
            }
            if dictation.isRecording {
                Button("Finish Recording") { dictation.toggle(from: .menu) }
            }
            if let result = dictation.pendingText {
                Button("Copy Transcript") { dictation.copy(result) }
                Button("Discard Transcript") { dictation.discard() }
            }
            if !dictation.accessibilityEnabled {
                Button("Enable Insertion in Other Apps") { dictation.requestAccessibility() }
            }
            if dictation.canCancel {
                Button("Cancel Recording") { dictation.cancel() }
            }
            Divider()
            Button("Quit") {
                dictation.cleanupForTermination()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

@MainActor
@Observable
final class MacDictation {
    enum Trigger { case shortcut, menu }
    private enum Phase: Equatable { case idle, preparing(UUID), recording, processing(UUID) }
    private var phase = Phase.idle
    private let microphone = DictationMicrophone()
    private var hotKey: DictationHotKey?
    private var destination: InsertionTarget?
    private var preparation: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var processing: Task<Void, Never>?
    private var processingURL: URL?
    private var accessibilityRefresh: Task<Void, Never>?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var prepared = false

    private(set) var status = "Ready"
    private(set) var pendingText: String?
    private(set) var shortcutError: String?
    private(set) var accessibilityEnabled = AXIsProcessTrusted()
    var canStart: Bool { phase == .idle && pendingText == nil }
    var isRecording: Bool { phase == .recording }
    var canCancel: Bool {
        if case .preparing = phase { return true }
        return isRecording
    }
    var symbol: String {
        switch phase {
        case .idle: pendingText == nil ? "mic" : "doc.on.clipboard"
        case .preparing, .processing: "ellipsis.bubble"
        case .recording: "mic.fill"
        }
    }

    init() {
        microphone.onInterruption = { [weak self] in self?.handleMicrophoneInterruption() }
        let app = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observers = [
            (app, app.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cleanupForTermination() }
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAccessibility() }
            }),
            (distributed, distributed.addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleAccessibilityRefresh() }
            }),
        ]
        do {
            hotKey = try DictationHotKey { [weak self] in self?.toggle(from: .shortcut) }
        } catch {
            shortcutError = error.localizedDescription
        }
    }

    isolated deinit {
        accessibilityRefresh?.cancel()
        for (center, token) in observers { center.removeObserver(token) }
    }

    func requestAccessibility() {
        // The Objective-C SDK imports this constant as a mutable global.
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
        refreshAccessibility()
    }

    private func refreshAccessibility() { accessibilityEnabled = AXIsProcessTrusted() }

    private func scheduleAccessibilityRefresh() {
        accessibilityRefresh?.cancel()
        accessibilityRefresh = Task { [weak self] in
            // The trust check can lag behind the distributed notification.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.refreshAccessibility()
            self?.accessibilityRefresh = nil
        }
    }

    func copy(_ text: String) {
        let clipboard = NSPasteboard.general
        clipboard.prepareForNewContents(with: .currentHostOnly)
        if clipboard.setString(text, forType: .string) {
            pendingText = nil
            status = "Transcript copied"
        } else {
            status = "Could not copy the transcript."
        }
    }

    func discard() {
        pendingText = nil
        status = "Ready"
    }

    func cancel() {
        resetSession()
        status = "Recording canceled"
    }

    func cleanupForTermination() {
        accessibilityRefresh?.cancel()
        accessibilityRefresh = nil
        resetSession()
    }

    private func resetSession() {
        preparation?.cancel()
        preparation = nil
        limit?.cancel()
        limit = nil
        processing?.cancel()
        processing = nil
        microphone.deactivate()
        if let processingURL { try? FileManager.default.removeItem(at: processingURL) }
        processingURL = nil
        destination = nil
        phase = .idle
    }

    private func handleMicrophoneInterruption() {
        guard phase == .recording else { return }
        cancel()
        status = DictationError.microphoneInterrupted.localizedDescription
    }

    func toggle(from trigger: Trigger) {
        refreshAccessibility()
        switch phase {
        case .idle:
            guard canStart else {
                if trigger == .shortcut { NSSound.beep() }
                status = "Copy or discard the previous transcript in the menu."
                return
            }
            destination = trigger == .shortcut ? InsertionTarget.current() : nil
            let attempt = UUID()
            phase = .preparing(attempt)
            status = "Preparing microphone and English model…"
            preparation = Task { await start(attempt) }
        case .preparing:
            cancel()
        case .recording:
            finish()
        case .processing:
            break
        }
    }

    private func start(_ attempt: UUID) async {
        guard phase == .preparing(attempt) else { return }
        do {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard phase == .preparing(attempt) else { return }
            guard allowed else { throw DictationError.microphoneDenied }
            if !prepared {
                try await LocalSpeech.prepare()
                guard phase == .preparing(attempt) else { return }
                prepared = true
            }
            try microphone.activate()
            try microphone.begin()
            preparation = nil
            phase = .recording
            status = "Recording"
            limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        } catch {
            guard phase == .preparing(attempt) else { return }
            cancel()
            status = error.localizedDescription
        }
    }

    private func finish() {
        guard phase == .recording else { return }
        limit?.cancel()
        limit = nil
        let attempt = UUID()
        phase = .processing(attempt)
        status = "Transcribing…"
        do {
            let url = try microphone.finish()
            microphone.deactivate()
            processingURL = url
            processing = Task { await deliver(url, attempt: attempt) }
        } catch {
            cancel()
            status = error.localizedDescription
        }
    }

    private func deliver(_ url: URL, attempt: UUID) async {
        defer {
            try? FileManager.default.removeItem(at: url)
            if phase == .processing(attempt) {
                processing = nil
                processingURL = nil
                destination = nil
                phase = .idle
            }
        }
        guard phase == .processing(attempt), !Task.isCancelled else { return }
        do {
            let text = try await LocalSpeech.transcribe(url)
            guard phase == .processing(attempt), !Task.isCancelled else { return }
            switch destination?.insert(text) ?? .manualCopy {
            case .inserted:
                status = "Transcript inserted"
            case .pasteRequested:
                status = "Paste requested. Transcript is on the clipboard."
            case .clipboardOnly:
                pendingText = text
                status = "Destination changed. Transcript is on this Mac’s clipboard."
            case .manualCopy:
                pendingText = text
                status = "Transcript ready to copy"
            case .unconfirmed:
                pendingText = text
                status = "Check the destination before copying the transcript."
            }
        } catch {
            guard phase == .processing(attempt), !Task.isCancelled else { return }
            status = error.localizedDescription
        }
    }
}

@MainActor
private struct InsertionTarget {
    enum Outcome { case inserted, pasteRequested, clipboardOnly, manualCopy, unconfirmed }

    let pid: pid_t
    let window: AXUIElement?
    let field: AXUIElement
    let selection: NSRange
    let clipboardChangeCount: Int

    static func current() -> Self? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let field = readElement(root, kAXFocusedUIElementAttribute),
              let role = read(field, kAXRoleAttribute) as? String,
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
        guard isStillFocused else { return .manualCopy }

        let selectedText = kAXSelectedTextAttribute as CFString
        var canSet: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(field, selectedText, &canSet) == .success, canSet.boolValue {
            guard isStillFocused else { return .manualCopy }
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
              let up = CGEvent(keyboardEventSource: source, virtualKey: pasteKey, keyDown: false),
              isStillFocused, clipboard.changeCount == clipboardChangeCount else { return .manualCopy }
        let count = clipboard.prepareForNewContents(with: .currentHostOnly)
        guard clipboard.setString(text, forType: .string), clipboard.changeCount == count else {
            return .manualCopy
        }
        let destinationMatches = isStillFocused
        guard clipboard.changeCount == count else { return .manualCopy }
        guard destinationMatches else { return .clipboardOnly }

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
