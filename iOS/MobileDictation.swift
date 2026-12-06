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
    private var deliveryText: String?
    private var deadline = ContinuousClock.now
    private var heartbeat: Task<Void, Never>?
    private var transcription: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var recoveryTimer: Task<Void, Never>?
    private var lastDelivery: (ticket: UUID, claim: UUID)?
    private var prepared = false

    private(set) var phase = KeyboardSession.Phase.ready
    var isStarting: Bool { startup != nil || startupTask != nil }
    var isActive: Bool { session != nil }
    private(set) var transcript: String?
    private(set) var message: String?

    init() { transport?.clear() }

    func beginEnabling() {
        guard !isStarting, !isActive else { return }
        startupTask = Task { await enable() }
    }

    func enable() async {
        guard startup == nil, !isActive else { return }
        let attempt = UUID()
        startup = attempt
        message = nil
        defer {
            if startup == attempt {
                startup = nil
                startupTask = nil
            }
        }
        do {
            guard transport != nil else { throw DictationError.sharedContainerUnavailable }
            guard await AVAudioApplication.requestRecordPermission() else {
                throw DictationError.microphoneDenied
            }
            guard startup == attempt, !Task.isCancelled else { return }
            if !prepared {
                try await LocalSpeech.prepare()
                guard startup == attempt, !Task.isCancelled else { return }
                prepared = true
            }
            guard UIApplication.shared.applicationState != .background else {
                end(message: "Open Kuro Speak to start a keyboard session.")
                return
            }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .allowBluetoothA2DP])
            try audio.setActive(true)
            try microphone.activate()
            recoveryTimer?.cancel()
            recoveryTimer = nil
            transcript = nil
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

    func end(message: String? = nil, preserveTranscript: Bool = false) {
        guard isActive || isStarting else { return }
        let wasActive = isActive
        let alreadyCompleted: Bool
        if wasActive, phase == .delivering, let delivery, let command = transport?.command(),
           command.ticket == ticket, case let .completeInsertion(claim) = command.action,
           claim == delivery.claim {
            alreadyCompleted = true
        } else {
            alreadyCompleted = false
        }
        startupTask?.cancel()
        startupTask = nil
        heartbeat?.cancel()
        heartbeat = nil
        transcription?.cancel()
        transcription = nil
        startup = nil
        session = nil
        lastDelivery = nil
        let retained = (wasActive && preserveTranscript && !alreadyCompleted) ? (transcript ?? deliveryText) : nil
        delivery = nil
        deliveryText = nil
        transport?.clear()
        microphone.deactivate()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .ready
        self.message = message
        guard wasActive else { return }
        recoveryTimer?.cancel()
        recoveryTimer = nil
        transcript = retained
        if retained != nil {
            recoveryTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.clearRetainedTranscript()
            }
        }
    }

    private func clearRetainedTranscript() {
        guard !isActive else { return }
        transcript = nil
        recoveryTimer = nil
    }

    func mediaServicesReset() {
        end(message: "Audio services restarted. Start a new session when ready.", preserveTranscript: true)
        microphone = DictationMicrophone()
    }

    func start() {
        guard isActive, phase == .ready || phase == .failed else { return }
        do {
            try microphone.begin()
            message = nil
            recoveryTimer?.cancel()
            recoveryTimer = nil
            transcript = nil
            transition(to: .recording, expiresIn: .seconds(180))
            _ = publishStatus()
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
            _ = publishStatus()
        } catch {
            end(message: error.localizedDescription)
        }
    }

    func cancelRecording() {
        guard phase == .recording else { return }
        do {
            try microphone.discardRecording()
            message = "Recording canceled."
            transition(to: .ready, expiresIn: .seconds(300))
            if isActive { _ = publishStatus() }
        } catch {
            end(message: "Could not discard the recording. Start a new session when ready.")
        }
    }

    func discard() {
        guard transcript != nil else { return }
        recoveryTimer?.cancel()
        recoveryTimer = nil
        if isActive, phase == .result || phase == .recovery {
            clearResult()
            _ = publishStatus()
        } else {
            transcript = nil
            delivery = nil
            deliveryText = nil
            message = nil
        }
    }

    func copy() {
        guard let text = transcript else { return }
        discard()
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
        message = "Transcript copied."
        if isActive { _ = publishStatus() }
    }

    private func tick() -> Bool {
        guard let transport, isActive else { return false }
        guard microphone.isActive else {
            end(message: "The microphone stopped. Start a new session when ready.", preserveTranscript: true)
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
                if let command, command.ticket == ticket, case let .completeInsertion(claim) = command.action,
                   delivery?.claim == claim {
                    clearResult()
                } else {
                    let unconfirmed = delivery
                    if let claim = unconfirmed?.claim { transport.removeDelivery(for: claim) }
                    lastDelivery = unconfirmed.map { (ticket: ticket, claim: $0.claim) }
                    transcript = deliveryText
                    deliveryText = nil
                    delivery = nil
                    message = "Insertion wasn’t confirmed. Check the draft before copying the transcript."
                    transition(to: .recovery, expiresIn: .seconds(45))
                }
            default:
                end(message: "Keyboard session ended. Start a new session to dictate.")
                return false
            }
        }
        if phase == .recovery, let command, let last = lastDelivery, command.ticket == last.ticket,
           case let .completeInsertion(claim) = command.action, claim == last.claim {
            clearResult()
        }
        if let command, command.ticket == ticket {
            switch command.action {
            case .start: start()
            case .stop: stop()
            case .cancelRecording: cancelRecording()
            case let .insert(claim):
                if phase == .result, let transcript {
                    do {
                        try transport.writeDelivery(transcript, for: claim)
                    } catch {
                        end(message: "Could not communicate with the keyboard.", preserveTranscript: true)
                        return false
                    }
                    deliveryText = transcript
                    self.transcript = nil
                    delivery = .init(claim: claim, expiresAt: KeyboardSession.monotonicNow() + 2)
                    transition(to: .delivering, expiresIn: .seconds(2))
                }
            case let .completeInsertion(claim):
                if delivery?.claim == claim { clearResult() }
            }
        }
        return publishStatus()
    }

    private func clearResult() {
        if let claim = delivery?.claim { transport?.removeDelivery(for: claim) }
        lastDelivery = nil
        recoveryTimer?.cancel()
        recoveryTimer = nil
        transcript = nil
        deliveryText = nil
        delivery = nil
        message = nil
        if isActive { transition(to: .ready, expiresIn: .seconds(300)) }
    }

    private func publishStatus() -> Bool {
        guard let transport, isActive else { return false }
        do {
            try transport.publish(.init(
                ticket: ticket, updated: KeyboardSession.monotonicNow(), phase: phase, delivery: delivery, message: message
            ))
            return true
        } catch {
            end(message: "Could not communicate with the keyboard.", preserveTranscript: true)
            return false
        }
    }

    private func transition(to phase: KeyboardSession.Phase, expiresIn duration: Duration) {
        self.phase = phase
        ticket = UUID()
        deadline = ContinuousClock.now.advanced(by: duration)
    }
}
