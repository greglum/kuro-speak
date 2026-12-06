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
                            ProgressView("Preparing dictation…")
                        } else if dictation.isActive {
                            Label("Microphone active", systemImage: "mic.fill")
                                .font(.headline)
                            Text("Dictate here or switch to the Kuro Speak keyboard in another app. The microphone stays on while this session is active.")
                            Button("End Keyboard Session", role: .destructive) { dictation.end() }
                        } else {
                            Button("Start Keyboard Session", systemImage: "mic") {
                                Task { await dictation.enable() }
                            }
                            .fontWeight(.bold)
                            .foregroundStyle(.primary)
                            Text("Dictate here or use the Kuro Speak keyboard in another app.")
                        }

                        if let message = dictation.message {
                            Text(message)
                        }
                    }

                    if dictation.isActive {
                        Section("Dictate here") {
                            switch dictation.phase {
                            case .ready, .failed:
                                Button("Start Recording", systemImage: "mic") { dictation.start() }
                                    .fontWeight(.bold)
                            case .recording:
                                Button("Finish Recording", systemImage: "stop.circle") { dictation.stop() }
                                    .fontWeight(.bold)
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

                    Section("Keyboard setup for other apps") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Add the keyboard").font(.headline)
                            Text("In Settings → General → Keyboard → Keyboards, tap Add New Keyboard and choose Kuro Speak.")
                        }
                        .accessibilityElement(children: .combine)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Allow Full Access").font(.headline)
                            Text("Tap Kuro Speak in the keyboard list and turn on Allow Full Access to connect the keyboard to this app.")
                        }
                        .accessibilityElement(children: .combine)

                        Text("English dictation stays on this device, with no saved history. The first session may download Apple’s speech model.")
                    }
                }
                .navigationTitle("Kuro Speak")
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
