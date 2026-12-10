import AVFoundation
import Foundation
import UIKit

@MainActor
@Observable
final class MobileDictation {
    private let transport = KeyboardSession()
    let textPreferences = CompanionTextPreferences()
    private var microphone = DictationMicrophone()
    private var session: UUID?
    private var startup: (id: UUID, task: Task<Void, Never>)?
    private var ticket = UUID()
    private var delivery: KeyboardSession.Delivery?
    private var deliveryText: String?
    private var deadline = ContinuousClock.now
    private var heartbeat: Task<Void, Never>?
    private var transcription: Task<Void, Never>?
    private var transcriptionID: UUID?
    private var transcriptionURL: URL?
    private var recoveryTimer: Task<Void, Never>?
    private var lastDelivery: (ticket: UUID, claim: UUID)?
    private var backgroundTask: (id: UIBackgroundTaskIdentifier, job: UUID)?
    private var prepared = false
    private var installing: UUID?

    private(set) var phase = KeyboardSession.Phase.ready
    var isStarting: Bool { startup != nil }
    var isInstallingSpeech: Bool { startup != nil && startup?.id == installing }
    var isActive: Bool { session != nil }
    var isFinishingTranscription: Bool { !isActive && transcription != nil }
    var hasPendingRecovery: Bool { !isActive && (transcript != nil || transcription != nil) }
    var canStartSession: Bool { !isStarting && !isActive && !hasPendingRecovery }
    private(set) var transcript: String?
    private(set) var message: String?

    init() {
        transport?.clear()
        configureMicrophone()
    }

    isolated deinit {
        startup?.task.cancel()
        heartbeat?.cancel()
        clearRecoveryTimer()
        clearTranscription()
    }

    private func configureMicrophone() {
        microphone.onInterruption = { [weak self] in
            self?.interrupt(message: "The microphone stopped. Start a new session when ready.")
        }
    }

    func beginEnabling() {
        guard canStartSession else { return }
        let attempt = UUID()
        message = nil
        let task = Task { [weak self] in
            guard let self else { return }
            await self.enable(attempt: attempt)
        }
        startup = (attempt, task)
    }

    private func enable(attempt: UUID) async {
        guard startup?.id == attempt, !Task.isCancelled else { return }
        defer { if startup?.id == attempt { startup = nil } }
        do {
            guard transport != nil else { throw DictationError.sharedContainerUnavailable }
            guard await AVAudioApplication.requestRecordPermission() else {
                throw DictationError.microphoneDenied
            }
            guard startup?.id == attempt, !Task.isCancelled else { return }
            if !prepared {
                try await LocalSpeech.prepare { @MainActor [weak self] in if self?.startup?.id == attempt { self?.installing = attempt } }
                guard startup?.id == attempt, !Task.isCancelled else { return }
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
            clearRecoveryTimer()
            clearTranscription()
            transcript = nil
            message = nil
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
            if startup?.id == attempt { end(message: error.localizedDescription) }
        }
    }

    /// Ends a session the user did not choose to end, transcribing anything already recorded.
    func interrupt(message: String) {
        var canceled = false  // A cancel the keyboard already sent must still discard the audio.
        if let command = transport?.command(), command.ticket == ticket, case .cancelRecording = command.action { canceled = true }
        if phase == .recording, !canceled, let session, let url = try? microphone.finish() {
            transcribe(url, for: session, interrupted: true)
        }
        end(message: message, preserveTranscript: true)
    }

    func end(message: String? = nil, preserveTranscript: Bool = false) {
        guard isActive || isStarting else { return }
        let wasActive = isActive
        let keepTranscription = wasActive && preserveTranscript && phase == .processing && transcription != nil
        let command = (wasActive && (phase == .delivering || phase == .recovery)) ? transport?.command() : nil
        let alreadyCompleted = wasActive && (
            (phase == .delivering && command?.completes(ticket: ticket, claim: delivery?.claim) == true) ||
            (phase == .recovery && lastDelivery.map { command?.completes(ticket: $0.ticket, claim: $0.claim) == true } == true)
        )
        startup?.task.cancel()
        startup = nil
        heartbeat?.cancel()
        heartbeat = nil
        let wasRecovery = wasActive && phase == .recovery && lastDelivery != nil
        let wasDelivering = wasActive && phase == .delivering
        var endMessage = message
        var keptTranscription = false
        if keepTranscription, let job = transcriptionID {
            if !beginBackgroundTranscription(for: job) {
                clearTranscription()
                endMessage = "Transcription stopped in the background. Start a new session when ready."
            } else {
                keptTranscription = true
            }
        } else if !keepTranscription {
            clearTranscription()
        }
        session = nil
        lastDelivery = nil
        let retained = (wasActive && preserveTranscript && !alreadyCompleted) ? (transcript ?? deliveryText) : nil
        let partial = self.message == KeyboardSession.partialMessage
        if retained != nil && (wasRecovery || wasDelivering || partial) {
            let warning = partial ? KeyboardSession.partialMessage : "Insertion wasn’t confirmed. Check the draft before copying the transcript."
            endMessage = "\(endMessage ?? "Session ended.") \(warning)"
        } else if endMessage == nil, wasActive {
            // Every ended session says so, or the screen can change with nothing shown or spoken.
            endMessage = keptTranscription ? "Session ended. Finishing transcription below."
                : retained != nil ? "Session ended. Copy or discard the transcript below." : "Session ended."
        }
        delivery = nil
        deliveryText = nil
        transport?.clear()
        microphone.deactivate()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .ready
        self.message = endMessage
        guard wasActive else { return }
        clearRecoveryTimer()
        transcript = nil
        if let retained { retainTranscript(retained) }
    }

    private func clearRecoveryTimer() {
        recoveryTimer?.cancel()
        recoveryTimer = nil
    }

    private func clearTranscription() {
        transcription?.cancel()
        transcription = nil
        transcriptionID = nil
        if let transcriptionURL {
            try? FileManager.default.removeItem(at: transcriptionURL)
            self.transcriptionURL = nil
        }
        endBackgroundTask()
    }

    private func retainTranscript(_ text: String, message: String? = nil) {
        if let message { self.message = message }
        clearRecoveryTimer()
        // A wall-clock deadline, so time spent suspended counts toward the 45 seconds.
        let expiry = ContinuousClock.now.advanced(by: .seconds(45))
        deadline = expiry
        recoveryTimer = Task { [weak self] in
            do { try await Task.sleep(until: expiry, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireRetainedTranscript()
        }
        transcript = text
    }

    var retainedTranscriptExpired: Bool { !isActive && transcript != nil && ContinuousClock.now >= deadline }

    /// Also called when the app becomes active, before a stale transcript can be shown.
    func expireRetainedTranscript() {
        guard retainedTranscriptExpired else { return }
        transcript = nil
        clearRecoveryTimer()
        message = "Transcript cleared after 45 seconds."
    }

    private func beginBackgroundTranscription(for job: UUID) -> Bool {
        if backgroundTask?.job == job { return true }
        endBackgroundTask()
        let id = UIApplication.shared.beginBackgroundTask(withName: "FinishTranscription") { [weak self] in
            self?.expireBackgroundTranscription(for: job)
        }
        guard id != .invalid else { return UIApplication.shared.applicationState != .background }
        backgroundTask = (id, job)
        return true
    }

    private func expireBackgroundTranscription(for job: UUID) {
        guard !isActive, transcriptionID == job else {
            endBackgroundTask(for: job)
            return
        }
        clearTranscription()
        message = "Transcription stopped in the background. Start a new session when ready."
    }

    private func endBackgroundTask(for job: UUID? = nil) {
        guard let task = backgroundTask, job == nil || task.job == job else { return }
        UIApplication.shared.endBackgroundTask(task.id)
        backgroundTask = nil
    }

    func mediaServicesReset() {
        interrupt(message: "Audio services restarted. Start a new session when ready.")
        microphone = DictationMicrophone()
        configureMicrophone()
    }

    func start() {
        guard isActive, phase == .ready || phase == .failed else { return }
        do {
            try microphone.begin()
            message = nil
            clearRecoveryTimer()
            transport?.sweepExpiredDeliveries()
            transcript = nil
            transition(to: .recording, expiresIn: .seconds(180))
            _ = publishStatus()
        } catch {
            end(message: error.localizedDescription)
        }
    }

    func stop(reachedLimit: Bool = false) {
        guard let session, phase == .recording else { return }
        guard microphone.isActive else {
            interrupt(message: "The microphone stopped. Start a new session when ready.")
            return
        }
        do {
            let url = try microphone.finish()
            message = reachedLimit ? "Recording stopped at 3-minute limit." : nil
            transcribe(url, for: session)
            _ = publishStatus()
        } catch {
            end(message: error.localizedDescription)
        }
    }

    private func transcribe(_ url: URL, for session: UUID, interrupted: Bool = false) {
        transcriptionURL = url
        transition(to: .processing, expiresIn: .seconds(120))
        let job = UUID()
        transcriptionID = job
        _ = beginBackgroundTranscription(for: job)
        transcription = Task { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: url)
                if let self, self.transcriptionID == job {
                    self.transcription = nil
                    self.transcriptionID = nil
                    self.transcriptionURL = nil
                }
                self?.endBackgroundTask(for: job)
            }
            do {
                let (raw, partial) = try await LocalSpeech.transcribe(url)
                guard let self, self.transcriptionID == job, !Task.isCancelled else { return }
                guard let text = self.textPreferences.polish(raw) else { throw DictationError.emptyRecording }
                if self.session == session {
                    self.transcript = text
                    if partial { self.message = KeyboardSession.partialMessage }
                    self.transition(to: partial ? .recovery : .result, expiresIn: .seconds(45))
                    _ = self.publishStatus()
                } else if !self.isActive {
                    self.retainTranscript(text, message: partial ? KeyboardSession.partialMessage : "Transcript recovered. Copy or discard below.")
                }
            } catch {
                guard let self, self.transcriptionID == job, !Task.isCancelled else { return }
                if self.session == session {
                    self.message = error.localizedDescription
                    self.transition(to: .failed, expiresIn: .seconds(300))
                    _ = self.publishStatus()
                } else if !self.isActive {
                    // Nothing was said before the interruption: keep that message.
                    if interrupted, case DictationError.emptyRecording = error { return }
                    self.message = error.localizedDescription
                }
            }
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

    func cancelTranscription() {
        let processing = isActive && phase == .processing
        guard processing || isFinishingTranscription else { return }
        clearTranscription()
        message = "Transcription canceled."
        guard processing else { return }
        transition(to: .ready, expiresIn: .seconds(300))
        _ = publishStatus()
    }

    func discard() {
        guard transcript != nil else { return }
        let publish = isActive && (phase == .result || phase == .recovery)
        clearResult(message: "Transcript discarded.")
        if publish { _ = publishStatus() }
    }

    func copy() {
        guard let text = transcript else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
        let publish = isActive && (phase == .result || phase == .recovery)
        clearResult(message: "Transcript copied.")
        if publish { _ = publishStatus() }
    }

    private func tick() -> Bool {
        guard let transport, isActive else { return false }
        guard microphone.isActive else {
            interrupt(message: "The microphone stopped. Start a new session when ready.")
            return false
        }
        let command = transport.command()
        if ContinuousClock.now >= deadline {
            switch phase {
            case .recording:
                if let command, command.ticket == ticket, case .cancelRecording = command.action {
                    cancelRecording()
                } else {
                    stop(reachedLimit: true)
                }
            case .result, .recovery: clearResult(message: "Transcript cleared after 45 seconds.")
            case .delivering:
                if command?.completes(ticket: ticket, claim: delivery?.claim) == true {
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
            case .processing:
                end(message: "Session timed out while transcribing.", preserveTranscript: true)
                return false
            default:
                end(message: "Keyboard session ended. Start a new session to dictate.")
                return false
            }
        }
        // A keyboard killed mid-claim leaves its claimed file behind; do not wait for recovery to end.
        if phase == .recovery { transport.sweepExpiredDeliveries() }
        if phase == .recovery, let last = lastDelivery, command?.completes(ticket: last.ticket, claim: last.claim) == true {
            clearResult()
        }
        if let command, command.ticket == ticket {
            switch command.action {
            case .start: start()
            case .stop: stop()
            case .cancelRecording: cancelRecording()
            case let .insert(claim):
                if phase == .result, let transcript {
                    let expiresAt = KeyboardSession.monotonicNow() + 2
                    do {
                        try transport.writeDelivery(transcript, for: claim, expiresAt: expiresAt)
                    } catch {
                        end(message: "Could not communicate with the keyboard.", preserveTranscript: true)
                        return false
                    }
                    deliveryText = transcript
                    self.transcript = nil
                    delivery = .init(claim: claim, expiresAt: expiresAt)
                    transition(to: .delivering, expiresIn: .seconds(2))
                }
            case let .completeInsertion(claim):
                if delivery?.claim == claim { clearResult() }
            }
        }
        return publishStatus()
    }

    private func clearResult(message: String? = nil) {
        if let claim = delivery?.claim ?? lastDelivery?.claim { transport?.removeDelivery(for: claim, includeClaimed: true) }
        transport?.sweepExpiredDeliveries()
        lastDelivery = nil
        clearRecoveryTimer()
        transcript = nil
        deliveryText = nil
        delivery = nil
        self.message = message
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
            interrupt(message: "Could not communicate with the keyboard.")
            return false
        }
    }

    private func transition(to phase: KeyboardSession.Phase, expiresIn duration: Duration) {
        self.phase = phase
        ticket = UUID()
        deadline = ContinuousClock.now.advanced(by: duration)
    }
}
