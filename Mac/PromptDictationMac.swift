import AppKit
import SwiftUI

@main
struct PromptDictationMac: App {
    @State private var dictation = MacDictation()

    var body: some Scene {
        MenuBarExtra {
            Text(dictation.status)
            if let shortcutError = dictation.shortcutError {
                Text(shortcutError)
            } else {
                Text("⌃⇧Space to start or stop")
            }
            if dictation.canStart {
                Button("Record to Copy") { dictation.toggle(from: .menu) }
            }
            if dictation.isRecording {
                Button("Finish Recording") { dictation.toggle(from: .menu) }
            }
            if dictation.pendingText != nil {
                Button("Copy Transcript") { dictation.copy() }
                Button("Discard Transcript") { dictation.discard() }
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
}
