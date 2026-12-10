import AVFoundation
import Shelfwake
import SwiftUI
import UIKit

@main
struct PromptDictationMobile: App {
    @State private var dictation = MobileDictation()

    var body: some Scene {
        WindowGroup {
            MobileDictationView(dictation: dictation)
        }
    }
}

private struct MobileDictationView: View {
    let dictation: MobileDictation
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private func recordingButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(Color.shelfwake.primaryForeground)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    @ViewBuilder private var transcriptActions: some View {
        if let transcript = dictation.transcript, !dictation.retainedTranscriptExpired {
            if scenePhase == .active {
                Text(transcript)
                Button("Copy Transcript") { dictation.copy() }
                Button("Discard Transcript", role: .destructive) { dictation.discard() }
                    .buttonStyle(.bordered)
                Text("Clears after 45 seconds.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Transcript hidden while inactive.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func announce(_ text: String) {
        // Nothing is spoken while recording, so VoiceOver stays out of the microphone.
        guard dictation.phase != .recording, scenePhase == .active, UIAccessibility.isVoiceOverRunning else { return }
        let announcement = NSAttributedString(
            string: text,
            attributes: [.accessibilitySpeechQueueAnnouncement: true]
        )
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Keyboard session") {
                    if dictation.isStarting {
                        ProgressView("Preparing dictation…")
                        // A tap delivered just after startup finishes ends the live session, so it gets no message.
                        Button("Cancel", role: .destructive) { dictation.end(message: dictation.isActive ? nil : "Preparation canceled.") }
                            .buttonStyle(.bordered)
                    } else if dictation.isActive {
                        Label("Microphone active", systemImage: "mic.fill")
                            .font(.headline)
                            .foregroundStyle(Color.shelfwake.success)
                        Text("Dictate here or switch to the Kuro Speak keyboard in another app. The microphone stays on while this session is active. An idle session ends after 5 minutes.")
                            .foregroundStyle(.secondary)
                    } else if dictation.canStartSession {
                        recordingButton("Start Keyboard Session", systemImage: "mic") {
                            dictation.beginEnabling()
                        }
                        Text("Dictate here or use the Kuro Speak keyboard in another app.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(dictation.isFinishingTranscription
                             ? "Wait for the transcription below to finish, or cancel it, before starting a new session."
                             : "Copy or discard the recovered transcript below before starting a new session.")
                            .foregroundStyle(.secondary)
                    }

                    if let message = dictation.message {
                        Text(message)
                    }
                }

                if dictation.isActive, dictation.phase != .result, dictation.phase != .recovery {
                    Section("Dictate here") {
                        switch dictation.phase {
                        case .ready, .failed:
                            recordingButton("Start Recording", systemImage: "mic") { dictation.start() }
                        case .recording:
                            recordingButton("Finish Recording", systemImage: "stop.circle") { dictation.stop() }
                            Button("Cancel Recording", role: .destructive) { dictation.cancelRecording() }
                                .buttonStyle(.bordered)
                            Text("Recording stops after 3 minutes.").font(.footnote).foregroundStyle(.secondary)
                        case .processing:
                            ProgressView("Transcribing…")
                            Button("Cancel Transcription", role: .destructive) { dictation.cancelTranscription() }
                                .buttonStyle(.bordered)
                        case .delivering:
                            ProgressView("Finishing keyboard insertion…")
                        case .result, .recovery:
                            EmptyView()
                        }
                    }
                }

                if dictation.transcript != nil || dictation.isFinishingTranscription {
                    Section(dictation.isActive && dictation.phase == .result ? "Transcript" : "Recovered transcript") {
                        if dictation.isFinishingTranscription {
                            ProgressView("Finishing transcription…")
                            Button("Cancel", role: .destructive) { dictation.cancelTranscription() }
                                .buttonStyle(.bordered)
                        }
                        transcriptActions
                    }
                }

                if dictation.isActive {
                    Section {
                        Button("End Keyboard Session", role: .destructive) {
                            // Ending mid-recording must transcribe the take, not delete it.
                            if dictation.phase == .recording {
                                dictation.interrupt(message: "Session ended.")
                            } else {
                                // With nothing to keep, end() sets no message of its own.
                                let idle = dictation.phase == .ready || dictation.phase == .failed
                                dictation.end(message: idle ? "Session ended." : nil, preserveTranscript: true)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Section("Text & Dictionary") {
                    NavigationLink("Transcript cleanup & rules") {
                        CompanionTextSettingsView(preferences: dictation.textPreferences)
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

                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }

                    Text("English dictation stays on this device, with no saved history. The first session may download Apple’s speech model.")
                }
            }
            .navigationTitle("Kuro Speak")
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { dictation.expireRetainedTranscript() }
            }
            .onChange(of: dictation.phase) { _, phase in
                switch phase {
                case .processing: announce("Transcribing")
                case .result: announce("Transcript ready")
                case .delivering: announce("Finishing keyboard insertion")
                case .ready, .recording, .recovery, .failed: break
                }
            }
            .onChange(of: dictation.message) { _, message in
                if let message { announce(message) }
            }
            .onChange(of: dictation.isActive) { _, active in
                if active { announce("Microphone active") }
            }
        }
        .shelfwakeTint()
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ==
                AVAudioSession.InterruptionType.began.rawValue else { return }
            dictation.interrupt(message: "The microphone was interrupted. Start a new session when ready.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { event in
            guard let raw = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            dictation.interrupt(message: "The audio route changed. Start a new session when ready.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification).receive(on: DispatchQueue.main)) { _ in
            dictation.mediaServicesReset()
        }
        // Quitting must not leave recorded audio or handoff files until the next launch. No hop: the process is about to exit.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            dictation.end()
            dictation.cancelTranscription()
        }
    }
}
