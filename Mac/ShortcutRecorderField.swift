import AppKit
import Carbon
import SwiftUI

@MainActor @Observable
private final class ShortcutRecorderModel {
    static let prompt = "Press a shortcut or Esc to cancel."
    private(set) var isRecording = false
    private(set) var errorMessage: String?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var onCaptureChange: (@MainActor (Bool) throws -> Void)?

    func start(
        onCaptureChange: @escaping @MainActor (Bool) throws -> Void,
        onChange: @escaping @MainActor (DictationShortcut) -> String?
    ) {
        guard let window = NSApp.keyWindow else { return }
        do {
            try onCaptureChange(true)
        } catch {
            showError(error.localizedDescription)
            return
        }
        self.window = window
        self.onCaptureChange = onCaptureChange
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.window else { return false }
                self.handleKeyDown(event, onChange: onChange)
                return true
            } ? nil : event
        }
        guard monitor != nil else {
            showError("Could not start shortcut capture.")
            stop()
            return
        }
        errorMessage = nil
        isRecording = true
        announce(Self.prompt)
    }

    func stop() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        window = nil
        if let onCaptureChange {
            self.onCaptureChange = nil
            do { try onCaptureChange(false) } catch { showError(error.localizedDescription) }
        }
    }

    func stopIfCapturing(in notification: Notification) {
        if let window, notification.object as? NSWindow === window { stop() }
    }

    func showError(_ message: String?) {
        errorMessage = message
        if let message { announce(message) }
    }

    private func announce(_ message: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func handleKeyDown(_ event: NSEvent, onChange: @MainActor (DictationShortcut) -> String?) {
        let modifiers = DictationShortcut.carbonModifiers(from: event.modifierFlags)
        if modifiers == 0 {
            switch Int(event.keyCode) {
            case kVK_Escape, kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter:
                stop()
                return
            default: break
            }
        }
        let candidate = DictationShortcut(keyCode: UInt32(event.keyCode), carbonModifiers: modifiers)
        guard candidate.isValid else {
            showError("\(candidate.displayString) is invalid. Include ⌘, ⌥, or ⌃, or use a function key.")
            stop()
            return
        }
        stop()
        showError(onChange(candidate))
    }

    isolated deinit { stop() }
}

@MainActor
struct ShortcutRecorderField: View {
    let shortcut: DictationShortcut
    var onCaptureChange: @MainActor (Bool) throws -> Void
    var onChange: @MainActor (DictationShortcut) -> String?

    @State private var recorder = ShortcutRecorderModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(recorder.isRecording ? ShortcutRecorderModel.prompt : shortcut.displayString)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(recorder.isRecording ? .secondary : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minWidth: 130, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(recorder.isRecording ? KuroDesign.focusRing : Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                    .accessibilityLabel(recorder.isRecording ? "Recording shortcut" : "Current shortcut \(shortcut.displayString)")

                Button(recorder.isRecording ? "Cancel" : "Record") {
                    if recorder.isRecording {
                        recorder.stop()
                    } else {
                        recorder.start(onCaptureChange: onCaptureChange, onChange: onChange)
                    }
                }

                Button("Reset") {
                    recorder.stop()
                    recorder.showError(onChange(.defaultShortcut))
                }
                .disabled(shortcut == .defaultShortcut && !recorder.isRecording && recorder.errorMessage == nil)
            }

            if let errorMessage = recorder.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(KuroDesign.errorTint)
            }
        }
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { recorder.stopIfCapturing(in: $0) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { recorder.stopIfCapturing(in: $0) }
    }
}
