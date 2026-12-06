import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI

@main
struct PromptDictationMac: App {
    @State private var dictation = MacDictation()

    var body: some Scene {
        MenuBarExtra("Prompt Dictation", systemImage: dictation.symbol) {
            Text(dictation.status)
            Text("⌃⌥Space to start or stop")
            if let result = dictation.pendingText {
                Button("Copy Transcript") { dictation.copy(result) }
                Button("Discard Transcript") { dictation.pendingText = nil }
            }
            if !dictation.accessibilityEnabled {
                Button("Enable Insertion in Other Apps") { dictation.requestAccessibility() }
            }
            if dictation.isRecording {
                Button("Cancel Recording") { dictation.cancel() }
            }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

@MainActor
@Observable
final class MacDictation {
    private enum Phase { case idle, preparing, recording, processing }
    private var phase = Phase.idle
    private let microphone = DictationMicrophone()
    private var hotKey: DictationHotKey?
    private var destination: InsertionTarget?
    private var limit: Task<Void, Never>?
    private var prepared = false

    private(set) var status = "Ready"
    var pendingText: String?
    var isRecording: Bool { phase == .recording }
    var accessibilityEnabled: Bool { AXIsProcessTrusted() }
    var symbol: String {
        switch phase {
        case .idle: "mic"
        case .preparing, .processing: "ellipsis.bubble"
        case .recording: "mic.fill"
        }
    }

    init() {
        do {
            hotKey = try DictationHotKey { [weak self] in self?.toggle() }
        } catch {
            status = error.localizedDescription
        }
    }

    func requestAccessibility() {
        // The Objective-C SDK imports this constant as a mutable global.
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
    }

    func copy(_ text: String) {
        if putOnClipboard(text) { pendingText = nil }
        else { status = "Could not copy the transcript." }
    }

    func cancel() {
        limit?.cancel()
        limit = nil
        microphone.deactivate()
        destination = nil
        phase = .idle
        status = "Recording canceled"
    }

    private func toggle() {
        switch phase {
        case .idle:
            guard pendingText == nil else {
                status = "Copy or discard the previous transcript in the menu."
                return
            }
            destination = InsertionTarget.current()
            phase = .preparing
            status = "Preparing microphone and English model…"
            Task { await start() }
        case .recording:
            finish()
        case .preparing, .processing:
            break
        }
    }

    private func start() async {
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw DictationError.microphoneDenied
            }
            if !prepared {
                try await LocalSpeech.prepare()
                prepared = true
            }
            try microphone.activate()
            try microphone.begin()
            phase = .recording
            status = "Recording"
            limit = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(180)) }
                catch { return }
                self?.finish()
            }
        } catch {
            cancel()
            status = error.localizedDescription
        }
    }

    private func finish() {
        limit?.cancel()
        limit = nil
        phase = .processing
        status = "Transcribing…"
        do {
            let url = try microphone.finish()
            microphone.deactivate()
            Task { await deliver(url) }
        } catch {
            cancel()
            status = error.localizedDescription
        }
    }

    private func deliver(_ url: URL) async {
        defer {
            try? FileManager.default.removeItem(at: url)
            phase = .idle
            destination = nil
        }
        do {
            let text = try await LocalSpeech.transcribe(url)
            if let destination, destination.isStillFocused, paste(text) {
                status = "Transcript inserted"
            } else {
                pendingText = text
                status = "Transcript ready to copy"
            }
        } catch {
            status = error.localizedDescription
        }
    }

    private func paste(_ text: String) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false),
              putOnClipboard(text) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private func putOnClipboard(_ text: String) -> Bool {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        return clipboard.setString(text, forType: .string)
    }
}

@MainActor
private struct InsertionTarget {
    let pid: pid_t
    let field: AXUIElement
    let selection: CFTypeRef

    static func current() -> Self? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let value = read(root, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let field = value as! AXUIElement
        guard let role = read(field, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              (read(field, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              let selection = read(field, kAXSelectedTextRangeAttribute) else { return nil }
        return Self(pid: app.processIdentifier, field: field, selection: selection)
    }

    var isStillFocused: Bool {
        guard let current = Self.current() else { return false }
        return pid == current.pid && CFEqual(field, current.field) && CFEqual(selection, current.selection)
    }

    private static func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
}
