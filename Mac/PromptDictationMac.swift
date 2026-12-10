import AppKit
import SwiftUI

@main
struct PromptDictationMac: App {
    @State private var dictation = MacDictation()

    var body: some Scene {
        MenuBarExtra {
            Text(dictation.status)
            Text(dictation.shortcutError ?? "\(dictation.shortcutDisplay) to start or stop")

            if dictation.canStart {
                Button("Record to Copy") { dictation.toggle(from: .menu) }
            }
            if dictation.isRecording {
                Button("Finish Recording") { dictation.toggle(from: .menu) }
            }
            if dictation.pendingText != nil {
                Button("Copy Transcript") { dictation.copy() }
                if dictation.canRetryInsert {
                    Button("Retry Insert") { dictation.retryInsert() }
                }
                Button("Dismiss Transcript") { dictation.discard() }
            }
            if !dictation.accessibilityEnabled {
                Button("Enable Insertion in Other Apps") { dictation.requestAccessibility() }
            }
            if dictation.microphoneDenied {
                Button("Open Microphone Settings") { dictation.openMicrophoneSettings() }
            }
            if dictation.canCancel {
                Button("Cancel Recording") { dictation.cancel() }
            }
            if dictation.isProcessing {
                Button("Cancel Transcription") { dictation.cancel() }
            }
            if !dictation.recentEntries.isEmpty {
                Divider()
                Menu("Recent Dictations") {
                    ForEach(dictation.recentEntries) { entry in
                        Button(truncatedPreview(entry.text)) {
                            dictation.copyHistoryText(entry.text)
                        }
                    }
                    Divider()
                    Button("Clear History") { dictation.history.clear(); announceForVoiceOver("Recent dictations cleared") }
                }
            }
            Divider()
            Button("Settings…") { dictation.openSettings() }
                .keyboardShortcut(",")
            Button("Setup Guide…") { dictation.openOnboarding() }
            Divider()
            Button("Quit") {
                dictation.cleanupForTermination()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            Image(systemName: dictation.symbol).accessibilityLabel(dictation.menuBarLabel)
        }
    }

    private func truncatedPreview(_ text: String) -> String {
        let singleLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > 48 else { return singleLine }
        return "\(singleLine.prefix(47))…"
    }
}
