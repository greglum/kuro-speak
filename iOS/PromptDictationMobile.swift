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

    @ViewBuilder private var transcriptActions: some View {
        if let transcript = dictation.transcript {
            if scenePhase == .active {
                Text(transcript)
                Button("Copy Transcript") { dictation.copy() }
                Button("Discard Transcript", role: .destructive) { dictation.discard() }
            } else {
                Text("Transcript hidden while inactive.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func announce(_ text: String) {
        guard scenePhase == .active, UIAccessibility.isVoiceOverRunning else { return }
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
                        Button("Cancel", role: .destructive) { dictation.end() }
                    } else if dictation.isActive {
                        Label("Microphone active", systemImage: "mic.fill")
                            .font(.headline)
                            .foregroundStyle(Color.shelfwake.success)
                        Text("Dictate here or switch to the Kuro Speak keyboard in another app. The microphone stays on while this session is active.")
                        Button("End Keyboard Session", role: .destructive) { dictation.end(preserveTranscript: true) }
                    } else {
                        Button("Start Keyboard Session", systemImage: "mic") {
                            dictation.beginEnabling()
                        }
                        .fontWeight(.bold)
                        .foregroundStyle(dictation.canStartSession ? .primary : .secondary)
                        .disabled(!dictation.canStartSession)
                        Text(dictation.hasPendingRecovery
                            ? "Finish, copy, or discard the recovered transcript below before starting a new session."
                            : "Dictate here or use the Kuro Speak keyboard in another app.")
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
                            Button("Cancel Recording", role: .destructive) { dictation.cancelRecording() }
                        case .processing:
                            ProgressView("Transcribing…")
                            Button("Cancel Transcription", role: .destructive) { dictation.cancelTranscription() }
                        case .result, .recovery:
                            transcriptActions
                        case .delivering:
                            ProgressView("Finishing keyboard insertion…")
                        }
                    }
                }

                if dictation.hasPendingRecovery {
                    Section("Recovered transcript") {
                        if dictation.isFinishingTranscription {
                            ProgressView("Finishing transcription…")
                            Button("Cancel", role: .destructive) { dictation.cancelTranscription() }
                        }
                        transcriptActions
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
            .onChange(of: dictation.phase) { _, phase in
                switch phase {
                case .recording: announce("Recording")
                case .processing: announce("Transcribing")
                case .result: announce("Transcript ready")
                case .delivering: announce("Finishing keyboard insertion")
                case .ready, .recovery, .failed: break
                }
            }
            .onChange(of: dictation.message) { _, message in
                if let message { announce(message) }
            }
        }
        .shelfwakeTint()
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ==
                AVAudioSession.InterruptionType.began.rawValue else { return }
            dictation.end(
                message: "The microphone was interrupted. Start a new session when ready.",
                preserveTranscript: true
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { event in
            guard let raw = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            dictation.end(
                message: "The audio route changed. Start a new session when ready.",
                preserveTranscript: true
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification).receive(on: DispatchQueue.main)) { _ in
            dictation.mediaServicesReset()
        }
    }
}
