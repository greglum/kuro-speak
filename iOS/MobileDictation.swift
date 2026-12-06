import AVFoundation
import Foundation
import UIKit

@MainActor
@Observable
final class MobileDictation {
    private let transport = KeyboardSession()
    private let microphone = DictationMicrophone()
    private var session: UUID?
    private var lastCommand: UUID?
    private var deadline = Date.distantPast
    private var heartbeat: Task<Void, Never>?
    private var transcription: Task<Void, Never>?
    private var prepared = false

    private(set) var phase = KeyboardSession.Phase.ready
    private(set) var isStarting = false
    private(set) var isActive = false
    private(set) var transcript: String?
    private(set) var message: String?

    init() { transport?.clear() }

    func enable() async {
        guard !isStarting, !isActive else { return }
        isStarting = true
        message = nil
        defer { isStarting = false }
        do {
            guard transport != nil else { throw DictationError.sharedContainerUnavailable }
            guard await AVAudioApplication.requestRecordPermission() else {
                throw DictationError.microphoneDenied
            }
            if !prepared {
                try await LocalSpeech.prepare()
                prepared = true
            }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .default)
            try audio.setActive(true)
            try microphone.activate()
            session = UUID()
            isActive = true
            phase = .ready
            deadline = .now.addingTimeInterval(300)
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    guard self?.tick() == true else { return }
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { return }
                }
            }
        } catch {
            end(message: error.localizedDescription)
        }
    }

    func end(message: String? = nil) {
        guard isActive || isStarting else { return }
        heartbeat?.cancel()
        heartbeat = nil
        transcription?.cancel()
        transcription = nil
        session = nil
        transcript = nil
        transport?.clear()
        microphone.deactivate()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isActive = false
        phase = .ready
        self.message = message
    }

    func start() {
        guard isActive, phase == .ready || phase == .failed else { return }
        do {
            try microphone.begin()
            phase = .recording
            message = nil
            deadline = .now.addingTimeInterval(180)
        } catch {
            end(message: error.localizedDescription)
        }
    }

    func stop() {
        guard let session, phase == .recording else { return }
        do {
            let url = try microphone.finish()
            phase = .processing
            deadline = .now.addingTimeInterval(45)
            transcription = Task {
                defer { try? FileManager.default.removeItem(at: url) }
                do {
                    let text = try await LocalSpeech.transcribe(url)
                    guard self.session == session, !Task.isCancelled else { return }
                    transcript = text
                    phase = .result
                    deadline = .now.addingTimeInterval(45)
                } catch {
                    guard self.session == session, !Task.isCancelled else { return }
                    message = error.localizedDescription
                    phase = .failed
                    deadline = .now.addingTimeInterval(300)
                }
            }
        } catch {
            end(message: error.localizedDescription)
        }
    }

    func discard() {
        guard phase == .result else { return }
        transcript = nil
        phase = .ready
        deadline = .now.addingTimeInterval(300)
        _ = tick()
    }

    func copy() {
        guard let transcript else { return }
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": transcript]], options: [.localOnly: true]
        )
        discard()
    }

    private func tick() -> Bool {
        guard let transport, let session else { return false }
        if Date.now >= deadline {
            switch phase {
            case .recording: stop()
            case .result:
                transcript = nil
                phase = .ready
                deadline = .now.addingTimeInterval(300)
            default:
                end(message: "Keyboard session ended. Start a new session to dictate.")
                return false
            }
        }
        if let command = transport.command(), command.session == session, command.id != lastCommand {
            lastCommand = command.id
            switch command.action {
            case .start: start()
            case .stop: stop()
            case .discard:
                if phase == .result {
                    transcript = nil
                    phase = .ready
                    deadline = .now.addingTimeInterval(300)
                }
            }
        }
        guard isActive else { return false }
        do {
            try transport.publish(.init(
                session: session, updated: .now, phase: phase, text: transcript, message: message
            ))
            return true
        } catch {
            end(message: "Could not communicate with the keyboard.")
            return false
        }
    }
}
