import AVFoundation
import SwiftUI

@main
struct PromptDictationMobile: App {
    @State private var dictation = MobileDictation()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Form {
                    Section("Keyboard session") {
                        if dictation.isStarting {
                            ProgressView("Preparing on-device English dictation…")
                        } else if dictation.isActive {
                            Label("Session active", systemImage: "mic.fill")
                            Text("Switch to Prompt Dictation in another app and tap the mic. The microphone stays active until the session ends.")
                            Button("End Keyboard Session", role: .destructive) { dictation.end() }
                        } else {
                            Button("Start Keyboard Session") { Task { await dictation.enable() } }
                        }

                        if let message = dictation.message {
                            Text(message).foregroundStyle(.secondary)
                        }
                    }

                    if dictation.isActive {
                        Section("Dictate here") {
                            switch dictation.phase {
                            case .ready, .failed:
                                Button("Start Recording", systemImage: "mic") { dictation.start() }
                            case .recording:
                                Button("Finish Recording", systemImage: "stop.circle") { dictation.stop() }
                            case .processing:
                                ProgressView("Transcribing…")
                            case .result, .recovery:
                                if let transcript = dictation.transcript {
                                    Text(transcript).textSelection(.enabled)
                                    Button("Copy Transcript") { dictation.copy() }
                                    Button("Discard Transcript", role: .destructive) { dictation.discard() }
                                }
                            case .delivering:
                                ProgressView("Finishing keyboard insertion…")
                            }
                        }
                    }

                    Section("Keyboard setup") {
                        Text("Go to Settings → General → Keyboard → Keyboards. Add Prompt Dictation, then turn on Allow Full Access so the keyboard can communicate with this app.")
                        Text("English speech is processed on this device. The first session may download Apple’s speech model.")
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Prompt Dictation")
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
                guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ==
                    AVAudioSession.InterruptionType.began.rawValue else { return }
                dictation.end(message: "The microphone was interrupted. Start a new session when ready.")
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
                dictation.mediaServicesReset()
            }
        }
    }
}
