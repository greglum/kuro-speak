import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI

@main
struct PromptDictationMac: App {
    @State private var dictation = MacDictation()

    var body: some Scene {
        MenuBarExtra("Kuro Speak", systemImage: dictation.symbol) {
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
        }
    }
}

@MainActor
@Observable
final class MacDictation {
    enum Trigger { case shortcut, menu }
    private enum Phase: Equatable { case idle, preparing(UUID), recording, processing(UUID) }
    private var phase = Phase.idle
    private let microphone = DictationMicrophone()
    private var hotKey: DictationHotKey?
    private var destination: InsertionTarget?
    private var preparation: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var processing: Task<Void, Never>?
    private var processingURL: URL?
    private var accessibilityRefresh: Task<Void, Never>?
    @ObservationIgnored private var pendingTimer: Task<Void, Never>?
    @ObservationIgnored private var pendingToken: UUID?
    @ObservationIgnored private var trigger = Trigger.menu
    @ObservationIgnored private var missingDestinationStatus: String?
    @ObservationIgnored private var failureIndicator: Task<Void, Never>?
    @ObservationIgnored private var failureToken: UUID?
    private var showsFailure = false
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var prepared = false

    private(set) var status = "Ready"
    private(set) var pendingText: String?
    private(set) var shortcutError: String?
    private(set) var accessibilityEnabled = AXIsProcessTrusted()
    private(set) var microphoneDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied
    var canStart: Bool { phase == .idle && pendingText == nil }
    var isRecording: Bool { phase == .recording }
    var isProcessing: Bool {
        if case .processing = phase { return true }
        return false
    }
    var canCancel: Bool {
        if case .preparing = phase { return true }
        return isRecording
    }
    var symbol: String {
        switch phase {
        case .idle: pendingText == nil ? (showsFailure ? "mic.badge.xmark" : "mic") : "doc.on.clipboard"
        case .preparing: "ellipsis.circle"
        case .recording: "mic.fill"
        case .processing: "ellipsis.bubble"
        }
    }

    init() {
        microphone.onInterruption = { [weak self] in self?.handleMicrophoneInterruption() }
        let app = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observers = [
            (app, app.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cleanupForTermination() }
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPermissions() }
            }),
            (distributed, distributed.addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleAccessibilityRefresh() }
            }),
        ]
        do {
            hotKey = try DictationHotKey { [weak self] in self?.toggle(from: .shortcut) }
        } catch {
            shortcutError = error.localizedDescription
        }
    }

    isolated deinit {
        accessibilityRefresh?.cancel()
        preparation?.cancel()
        limit?.cancel()
        processing?.cancel()
        pendingTimer?.cancel()
        failureIndicator?.cancel()
        microphone.deactivate()
        if let processingURL { try? FileManager.default.removeItem(at: processingURL) }
        for (center, token) in observers { center.removeObserver(token) }
    }

    func requestAccessibility() {
        clearFailure()
        // The Objective-C SDK imports this constant as a mutable global.
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
        refreshPermissions()
    }

    func openMicrophoneSettings() {
        clearFailure()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    private func refreshPermissions() {
        accessibilityEnabled = AXIsProcessTrusted()
        microphoneDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied
    }

    private func scheduleAccessibilityRefresh() {
        accessibilityRefresh?.cancel()
        accessibilityRefresh = Task { [weak self] in
            // The trust check can lag behind the distributed notification.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.refreshPermissions()
            self?.accessibilityRefresh = nil
        }
    }

    private func clearPending(status newStatus: String? = nil) {
        pendingTimer?.cancel()
        pendingTimer = nil
        pendingToken = nil
        pendingText = nil
        if let newStatus { status = newStatus }
    }

    private func clearFailure() {
        failureIndicator?.cancel()
        failureIndicator = nil
        failureToken = nil
        showsFailure = false
    }

    private func signalFailure(_ message: String, from trigger: Trigger) {
        clearFailure()
        status = message
        if trigger == .shortcut { NSSound.beep() }
        let token = UUID()
        failureToken = token
        showsFailure = true
        failureIndicator = Task { [weak self] in
            try? await Task.sleep(until: ContinuousClock.now.advanced(by: .seconds(10)), clock: .continuous)
            guard !Task.isCancelled, let self, self.failureToken == token else { return }
            self.clearFailure()
        }
    }

    private func retainPending(_ text: String, status newStatus: String) {
        clearFailure()
        pendingTimer?.cancel()
        let token = UUID()
        pendingToken = token
        pendingText = text
        status = newStatus

        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        pendingTimer = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self, self.pendingToken == token else { return }
            self.clearPending(status: "Transcript cleared after 45 seconds.")
        }
    }

    func copy() {
        guard let text = pendingText else { return }
        clearFailure()
        let clipboard = NSPasteboard.general
        clipboard.prepareForNewContents(with: .currentHostOnly)
        if clipboard.setString(text, forType: .string) {
            clearPending(status: "Transcript copied")
        } else {
            status = "Could not copy the transcript."
        }
    }

    func discard() {
        clearFailure()
        clearPending(status: "Ready")
    }

    func cancel() {
        let wasProcessing = isProcessing
        clearFailure()
        resetSession()
        status = wasProcessing ? "Transcription canceled" : "Recording canceled"
    }

    func cleanupForTermination() {
        accessibilityRefresh?.cancel()
        accessibilityRefresh = nil
        clearFailure()
        clearPending()
        resetSession()
    }

    private func resetSession() {
        preparation?.cancel()
        preparation = nil
        limit?.cancel()
        limit = nil
        processing?.cancel()
        processing = nil
        microphone.deactivate()
        if let processingURL { try? FileManager.default.removeItem(at: processingURL) }
        processingURL = nil
        destination = nil
        missingDestinationStatus = nil
        trigger = .menu
        phase = .idle
    }

    private func handleMicrophoneInterruption() {
        guard phase == .recording else { return }
        let activeTrigger = trigger
        cancel()
        signalFailure(DictationError.microphoneInterrupted.localizedDescription, from: activeTrigger)
    }

    func toggle(from trigger: Trigger) {
        refreshPermissions()
        switch phase {
        case .idle:
            guard canStart else {
                if trigger == .shortcut { NSSound.beep() }
                status = "Copy or discard the previous transcript in the menu."
                return
            }
            clearFailure()
            self.trigger = trigger
            if trigger == .shortcut {
                destination = InsertionTarget.current()
                if destination == nil {
                    missingDestinationStatus = accessibilityEnabled
                        ? "Could not target the focused field. Transcript ready to copy."
                        : "Enable insertion in other apps to auto-insert. Transcript ready to copy."
                } else {
                    missingDestinationStatus = nil
                }
            } else {
                destination = nil
                missingDestinationStatus = nil
            }
            let attempt = UUID()
            phase = .preparing(attempt)
            status = "Preparing microphone and English model…"
            preparation = Task { await start(attempt) }
        case .preparing:
            cancel()
        case .recording:
            finish()
        case .processing:
            if trigger == .shortcut { NSSound.beep() }
        }
    }

    private func start(_ attempt: UUID) async {
        guard phase == .preparing(attempt) else { return }
        do {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard phase == .preparing(attempt) else { return }
            guard allowed else { throw DictationError.microphoneDenied }
            refreshPermissions()
            if !prepared {
                try await LocalSpeech.prepare()
                guard phase == .preparing(attempt) else { return }
                prepared = true
            }
            try microphone.activate()
            try microphone.begin()
            preparation = nil
            phase = .recording
            status = "Recording"
            limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        } catch {
            guard phase == .preparing(attempt) else { return }
            let activeTrigger = trigger
            cancel()
            refreshPermissions()
            signalFailure(error.localizedDescription, from: activeTrigger)
        }
    }

    private func finish() {
        guard phase == .recording else { return }
        limit?.cancel()
        limit = nil
        let attempt = UUID()
        phase = .processing(attempt)
        status = "Transcribing…"
        do {
            let url = try microphone.finish()
            microphone.deactivate()
            processingURL = url
            processing = Task { await deliver(url, attempt: attempt) }
        } catch {
            let activeTrigger = trigger
            cancel()
            signalFailure(error.localizedDescription, from: activeTrigger)
        }
    }

    private func deliver(_ url: URL, attempt: UUID) async {
        defer {
            try? FileManager.default.removeItem(at: url)
            if phase == .processing(attempt) {
                processing = nil
                processingURL = nil
                destination = nil
                missingDestinationStatus = nil
                trigger = .menu
                phase = .idle
            }
        }
        guard phase == .processing(attempt), !Task.isCancelled else { return }
        do {
            let text = try await LocalSpeech.transcribe(url)
            guard phase == .processing(attempt), !Task.isCancelled else { return }
            switch destination?.insert(text) ?? .manualCopy {
            case .inserted:
                status = "Transcript inserted"
            case .pasteRequested:
                status = "Paste requested. Transcript is on the clipboard."
            case .clipboardOnly:
                retainPending(text, status: "Destination changed. Transcript is on this Mac’s clipboard.")
            case .manualCopy:
                retainPending(text, status: missingDestinationStatus ?? "Transcript ready to copy")
            case .unconfirmed:
                retainPending(text, status: "Check the destination before copying the transcript.")
            }
        } catch {
            guard phase == .processing(attempt), !Task.isCancelled else { return }
            signalFailure(error.localizedDescription, from: trigger)
        }
    }
}
