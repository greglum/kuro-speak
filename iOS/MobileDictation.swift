import AVFoundation
import Foundation
import UIKit

@MainActor
@Observable
final class MobileDictation {
    private let transport = KeyboardSession()
    private var microphone = DictationMicrophone()
    private var session: UUID?
    private var startup: UUID?
    private var ticket = UUID()
    private var delivery: KeyboardSession.Delivery?
    private var deadline = ContinuousClock.now
    private var heartbeat: Task<Void, Never>?
    private var transcription: Task<Void, Never>?
    private var prepared = false

    private(set) var phase = KeyboardSession.Phase.ready
    var isStarting: Bool { startup != nil }
    var isActive: Bool { session != nil }
    private(set) var transcript: String?
    private(set) var message: String?

    init() { transport?.clear() }

    func enable() async {
        guard !isStarting, !isActive else { return }
        let attempt = UUID()
        startup = attempt
        message = nil
        defer {
            if startup == attempt { startup = nil }
        }
        do {
            guard transport != nil else { throw DictationError.sharedContainerUnavailable }
            guard await AVAudioApplication.requestRecordPermission() else {
                throw DictationError.microphoneDenied
            }
            guard startup == attempt else { return }
            if !prepared {
                try await LocalSpeech.prepare()
                guard startup == attempt else { return }
                prepared = true
            }
            guard UIApplication.shared.applicationState != .background else {
                end(message: "Open Kuro Speak to start a keyboard session.")
                return
            }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
            try audio.setActive(true)
            try microphone.activate()
            session = UUID()
            transition(to: .ready, expiresIn: .seconds(300))
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    guard self?.tick() == true else { return }
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { return }
                }
            }
        } catch {
            if startup == attempt { end(message: error.localizedDescription) }
        }
    }

    func end(message: String? = nil) {
        guard isActive || isStarting else { return }
        heartbeat?.cancel()
        heartbeat = nil
        transcription?.cancel()
        transcription = nil
        startup = nil
        session = nil
        transcript = nil
        delivery = nil
        transport?.clear()
        microphone.deactivate()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .ready
        self.message = message
    }

    func mediaServicesReset() {
        end(message: "Audio services restarted. Start a new session when ready.")
        microphone = DictationMicrophone()
    }

    func start() {
        guard isActive, phase == .ready || phase == .failed else { return }
        do {
            try microphone.begin()
            message = nil
            transition(to: .recording, expiresIn: .seconds(180))
        } catch {
            end(message: error.localizedDescription)
        }
    }

    func stop() {
        guard let session, phase == .recording else { return }
        do {
            let url = try microphone.finish()
            transition(to: .processing, expiresIn: .seconds(45))
            transcription = Task {
                defer { try? FileManager.default.removeItem(at: url) }
                do {
                    let text = try await LocalSpeech.transcribe(url)
                    guard self.session == session, !Task.isCancelled else { return }
                    transcript = text
                    transition(to: .result, expiresIn: .seconds(45))
                } catch {
                    guard self.session == session, !Task.isCancelled else { return }
                    message = error.localizedDescription
                    transition(to: .failed, expiresIn: .seconds(300))
                }
            }
        } catch {
            end(message: error.localizedDescription)
        }
    }

    private func cancelRecording() {
        guard phase == .recording else { return }
        do {
            try microphone.discardRecording()
            message = "Recording canceled."
            transition(to: .ready, expiresIn: .seconds(300))
        } catch {
            end(message: "Could not discard the recording. Start a new session when ready.")
        }
    }

    func discard() {
        guard phase == .result || phase == .recovery else { return }
        clearResult()
        _ = publishStatus()
    }

    func copy() {
        guard phase == .result || phase == .recovery, let transcript else { return }
        discard()
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": transcript]], options: [.localOnly: true]
        )
    }

    private func tick() -> Bool {
        guard let transport, isActive else { return false }
        guard microphone.isActive else {
            end(message: "The microphone stopped. Start a new session when ready.")
            return false
        }
        let command = transport.command()
        if ContinuousClock.now >= deadline {
            switch phase {
            case .recording:
                if let command, command.ticket == ticket, case .cancelRecording = command.action {
                    cancelRecording()
                } else {
                    stop()
                }
            case .result, .recovery: clearResult()
            case .delivering:
                transcript = delivery?.text
                delivery = nil
                message = "Insertion wasn’t confirmed. Check the draft before copying the transcript."
                transition(to: .recovery, expiresIn: .seconds(45))
            default:
                end(message: "Keyboard session ended. Start a new session to dictate.")
                return false
            }
        }
        if let command, command.ticket == ticket {
            switch command.action {
            case .start: start()
            case .stop: stop()
            case .cancelRecording: cancelRecording()
            case let .insert(claim):
                if phase == .result, let transcript {
                    self.transcript = nil
                    delivery = .init(claim: claim, text: transcript, expiresAt: .now.addingTimeInterval(2))
                    transition(to: .delivering, expiresIn: .seconds(2))
                }
            case let .completeInsertion(claim):
                if delivery?.claim == claim { clearResult() }
            }
        }
        return publishStatus()
    }

    private func clearResult() {
        transcript = nil
        delivery = nil
        message = nil
        transition(to: .ready, expiresIn: .seconds(300))
    }

    private func publishStatus() -> Bool {
        guard let transport, isActive else { return false }
        do {
            try transport.publish(.init(
                ticket: ticket, updated: .now, phase: phase, delivery: delivery, message: message
            ))
            return true
        } catch {
            end(message: "Could not communicate with the keyboard.")
            return false
        }
    }

    private func transition(to phase: KeyboardSession.Phase, expiresIn duration: Duration) {
        self.phase = phase
        ticket = UUID()
        deadline = ContinuousClock.now.advanced(by: duration)
    }
}
