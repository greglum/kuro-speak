import AppKit
import Carbon
import SwiftUI

@MainActor @Observable
private final class ShortcutRecorderModel {
    var isRecording = false
    var errorMessage: String?
    @ObservationIgnored private var monitor: Any?

    func start(onEvent: @escaping @MainActor (NSEvent) -> Void) {
        stop()
        errorMessage = nil
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard self != nil else { return false }
                onEvent(event)
                return true
            } ? nil : event
        }
    }

    func stop() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    isolated deinit { stop() }
}

@MainActor
struct ShortcutRecorderField: View {
    @Binding var shortcut: DictationShortcut
    var onChange: @MainActor (DictationShortcut) -> String?

    @State private var recorder = ShortcutRecorderModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(recorder.isRecording ? "Press shortcut…" : shortcut.displayString)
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
                            .stroke(recorder.isRecording ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                    .accessibilityLabel(recorder.isRecording ? "Recording shortcut" : "Current shortcut \(shortcut.displayString)")

                Button(recorder.isRecording ? "Cancel" : "Record") {
                    if recorder.isRecording {
                        recorder.stop()
                    } else {
                        let binding = $shortcut
                        let change = onChange
                        let model = recorder
                        recorder.start { [weak model] event in
                            guard let model else { return }
                            Self.handleKeyDown(event, model: model, binding: binding, onChange: change)
                        }
                    }
                }

                Button("Reset") {
                    recorder.stop()
                    Self.apply(.defaultShortcut, model: recorder, binding: $shortcut, onChange: onChange)
                }
                .disabled(shortcut == .defaultShortcut && !recorder.isRecording && recorder.errorMessage == nil)
            }

            if let errorMessage = recorder.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onDisappear { recorder.stop() }
    }

    private static func handleKeyDown(
        _ event: NSEvent,
        model: ShortcutRecorderModel,
        binding: Binding<DictationShortcut>,
        onChange: @MainActor (DictationShortcut) -> String?
    ) {
        let keyCode = UInt32(event.keyCode)
        let modifiers = DictationShortcut.carbonModifiers(from: event.modifierFlags)
        if keyCode == UInt32(kVK_Escape), modifiers == 0 {
            model.stop()
            return
        }
        let candidate = DictationShortcut(keyCode: keyCode, carbonModifiers: modifiers)
        guard candidate.isValid else {
            model.errorMessage = "\(candidate.displayString) is invalid. Include ⌘, ⌥, or ⌃, or use a function key."
            model.stop()
            return
        }
        model.stop()
        apply(candidate, model: model, binding: binding, onChange: onChange)
    }

    private static func apply(
        _ candidate: DictationShortcut,
        model: ShortcutRecorderModel,
        binding: Binding<DictationShortcut>,
        onChange: @MainActor (DictationShortcut) -> String?
    ) {
        if let error = onChange(candidate) {
            model.errorMessage = error
        } else {
            model.errorMessage = nil
            binding.wrappedValue = candidate
        }
    }
}
