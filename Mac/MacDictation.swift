import AppKit
import Foundation
import Observation

@MainActor @Observable
final class MacDictation {
    enum Trigger { case shortcut, menu }
    private enum Phase: Equatable { case idle, preparing(UUID), recording(UUID), processing(UUID) }
    private enum TaskKey { case ax, prep, hud, limit, process, pending, fail }
    private typealias VoidTask = Task<Void, Never>
    private struct ActiveContext {
        var target: InsertionTarget?
        var noTargetMsg: String?
        var trigger = Trigger.menu
        var pressStart: TimeInterval?
        var startedAt: ContinuousClock.Instant?
        var livePreviewText = ""
    }

    let settings = MacSettings()
    let history = DictationHistory()
    let permissions = PermissionMonitor()
    @ObservationIgnored private let windowHost = MacWindowHost()
    @ObservationIgnored private let hud = DictationHUDController()
    @ObservationIgnored private let session = MacDictationSession()
    @ObservationIgnored private var hotKey: DictationHotKey?

    private var phase = Phase.idle
    private var showsFailure = false
    private(set) var status = "Ready"
    private var pendingDelivery: MacDictationSession.DeliveryResult?
    private(set) var shortcutError: String?

    @ObservationIgnored private var active = ActiveContext()
    @ObservationIgnored private var tasks: [TaskKey: VoidTask] = [:]
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    var accessibilityEnabled: Bool { permissions.accessibilityGranted }
    var microphoneDenied: Bool { permissions.microphone == .denied || permissions.microphone == .restricted }
    var shortcutDisplay: String { shortcut.displayString }
    var pendingText: String? { pendingDelivery?.text }
    var recentEntries: [DictationHistoryEntry] { Array(history.entries.prefix(5)) }
    var canStart: Bool { phase == .idle && pendingText == nil }
    var isRecording: Bool { if case .recording = phase { true } else { false } }
    var isProcessing: Bool { if case .processing = phase { true } else { false } }
    var canCancel: Bool { if case .preparing = phase { true } else { isRecording } }
    var symbol: String {
        switch phase {
        case .idle: pendingText == nil ? (showsFailure ? "mic.badge.xmark" : "mic") : "doc.on.clipboard"
        case .preparing: "ellipsis.circle"
        case .recording: "mic.fill"
        case .processing: "ellipsis.bubble"
        }
    }
    var menuBarLabel: String {
        switch phase {
        case .idle: pendingText != nil ? "Kuro Speak, Transcript ready" : (showsFailure ? "Kuro Speak, Error" : "Kuro Speak")
        case .preparing: "Kuro Speak, Preparing"
        case .recording: "Kuro Speak, Recording"
        case .processing: "Kuro Speak, Transcribing"
        }
    }
    private var shortcut: DictationShortcut { .init(keyCode: settings.shortcutKeyCode, carbonModifiers: settings.shortcutModifiers) }

    init() {
        history.setDiskPersistenceEnabled(settings.saveHistoryToDisk)
        session.onAudioInterruption = { [weak self] in self?.finish(.interrupted) }
        hud.configureActions(
            onStop: { [weak self] in self?.finish() }, onCancel: { [weak self] in self?.cancel() },
            onCopyRecovery: { [weak self] in self?.copy() }, onDiscardRecovery: { [weak self] in self?.discard() },
            onRetryInsert: { [weak self] in self?.retryInsert() }
        )
        do { hotKey = try makeHotKey(shortcut) } catch { shortcutError = error.localizedDescription }
        observers = [
            observe(.default, NSApplication.didFinishLaunchingNotification) {
                $0.session.prewarmIfInstalled(localeIdentifier: $0.settings.localeIdentifier)
                if !$0.settings.onboardingCompleted { $0.openOnboarding() }
            },
            observe(.default, NSApplication.willTerminateNotification) { $0.cleanupForTermination() },
            observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) { $0.permissions.refresh() },
            observe(DistributedNotificationCenter.default(), .init("com.apple.accessibility.api")) {
                // The trust check can lag behind the distributed notification.
                $0.after(.ax, .milliseconds(200)) { $0.permissions.refresh() }
            },
        ]
    }
    isolated deinit { tearDown() }

    func cleanupForTermination() { clearFailure(); clearPending(); tearDown(); status = "Ready" }
    func requestAccessibility() { clearFailure(); permissions.promptAccessibilityAccess() }
    func openMicrophoneSettings() { clearFailure(); permissions.openMicrophoneSettings() }
    func openSettings() {
        windowHost.present(id: "settings", title: "Kuro Speak Settings", size: .init(width: 680, height: 480), resizable: true) {
            SettingsView(
                settings: settings, history: history, permissions: permissions,
                onShortcutCapture: { [weak self] in try self?.setShortcutCaptureActive($0) },
                onShortcutChange: { [weak self] in self?.updateShortcut($0) },
                onTriggerModeChange: { [weak self] in self?.updateTriggerMode($0) },
                onCopyHistory: { [weak self] in self?.copyHistoryText($0) },
                onOpenOnboarding: { [weak self] in self?.openOnboarding() }
            )
        }
    }
    func openOnboarding() {
        windowHost.present(id: "onboarding", title: "Welcome to Kuro Speak", size: OnboardingView.windowSize) {
            OnboardingView(settings: settings, permissions: permissions) { [weak self] in self?.windowHost.close(id: "onboarding") }
        }
    }

    private func setShortcutCaptureActive(_ enabled: Bool) throws {
        active.pressStart = nil
        guard let hotKey else { return }
        do { try hotKey.setShortcutCaptureActive(enabled) }
        catch { shortcutError = error.localizedDescription; throw error }
        if !enabled { shortcutError = nil }
    }

    func updateShortcut(_ newShortcut: DictationShortcut) -> String? {
        active.pressStart = nil
        do {
            if let hotKey { try hotKey.updateShortcut(newShortcut) } else { hotKey = try makeHotKey(newShortcut) }
            settings.shortcutKeyCode = newShortcut.keyCode
            settings.shortcutModifiers = newShortcut.carbonModifiers
            shortcutError = nil
            return nil
        } catch {
            if hotKey?.isRegistered != true { shortcutError = error.localizedDescription }
            return error.localizedDescription
        }
    }
    func updateTriggerMode(_ mode: DictationTriggerMode) {
        settings.triggerModeRawValue = mode.rawValue
        active.pressStart = nil
    }

    func copy() {
        guard phase == .idle, let text = pendingText else { return }
        applyExplicitCopy(ClipboardRestore.copyExplicit(text), clearRecovery: true)
    }
    func copyHistoryText(_ text: String) {
        let copied = ClipboardRestore.copyExplicit(text)
        if phase == .idle { applyExplicitCopy(copied, clearRecovery: false) }
    }
    func discard() {
        guard phase == .idle, pendingText != nil else { return }
        clearFailure()
        clearPending(status: "Ready")
        hud.hide()
        announce(status)
    }
    func retryInsert() {
        guard phase == .idle, let pendingDelivery else { return }
        if pendingDelivery.requiresManualPaste {
            status = pendingDelivery.message
            announce(status)
            return
        }
        clearFailure()
        applyOutcome(MacDictationSession.retryDelivery(pendingDelivery.text, settings: settings, accessibilityEnabled: accessibilityEnabled), beepOnRecovery: false)
    }
    func cancel(announcing: Bool = true) {
        guard phase != .idle else { return }
        let old = phase
        clearFailure()
        resetSession()
        hud.hide()
        status = switch old {
        case .preparing: "Preparation canceled"
        case .processing: "Transcription canceled"
        default: "Recording canceled"
        }
        if announcing { announce(status) }
    }

    func toggle(from source: Trigger) {
        permissions.refresh()
        switch phase {
        case .idle:
            guard canStart else {
                status = "Copy or discard the previous transcript in the menu."
                beepIfShortcut(source)
                return
            }
            clearFailure()
            active.trigger = source
            active.target = source == .shortcut ? InsertionTarget.current() : nil
            active.noTargetMsg = (source == .shortcut && active.target == nil)
                ? MacDictationSession.noTargetMessage(accessibilityEnabled: accessibilityEnabled) : nil
            let attempt = UUID()
            phase = .preparing(attempt)
            hotKey?.setEscapeCancelEnabled(true)
            active.livePreviewText = ""
            status = "Preparing microphone and speech model…"
            hud.update(.preparing(message: status))
            tasks[.prep] = Task { await start(attempt) }
        case .preparing:
            cancel()
        case .recording: finish()
        case .processing: beepIfShortcut(source)
        }
    }

    struct ExplicitCopyDecision: Equatable { let clearPending: Bool; let status: String; let hudPhase: DictationHUDState.Phase; let announcement: String }

    static func resolveExplicitCopy(copied: Bool, clearRecovery: Bool, pendingText: String?, currentStatus: String) -> ExplicitCopyDecision {
        let message = copied ? "Transcript copied" : "Could not copy the transcript."
        if copied && clearRecovery {
            return .init(clearPending: true, status: message, hudPhase: .delivered(message: "Copied"), announcement: message)
        }
        if let pendingText {
            let recoveryStatus = clearRecovery ? message : currentStatus
            return .init(clearPending: false, status: recoveryStatus, hudPhase: .recovery(status: recoveryStatus, preview: pendingText), announcement: message)
        }
        return .init(clearPending: false, status: message, hudPhase: copied ? .delivered(message: "Copied") : .error(message: message), announcement: message)
    }

    private func applyExplicitCopy(_ copied: Bool, clearRecovery: Bool) {
        clearFailure()
        let decision = Self.resolveExplicitCopy(
            copied: copied, clearRecovery: clearRecovery, pendingText: pendingText, currentStatus: status
        )
        if decision.clearPending { clearPending(status: decision.status) } else { status = decision.status }
        hud.update(decision.hudPhase)
        announce(decision.announcement)
    }
    private func observe(_ c: NotificationCenter, _ n: Notification.Name, _ f: @escaping @MainActor (MacDictation) -> Void) -> (NotificationCenter, any NSObjectProtocol) {
        (c, c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self { f(self) } } })
    }
    private func makeHotKey(_ shortcut: DictationShortcut) throws -> DictationHotKey {
        try DictationHotKey(
            shortcut: shortcut,
            onPress: { [weak self] time in
                guard let self else { return }
                active.pressStart = canStart ? time : nil
                toggle(from: .shortcut)
            },
            onRelease: { [weak self] in self?.handleHotKeyRelease($0) },
            onEscape: { [weak self] in
                guard let self, canCancel else { return }
                cancel()
            }
        )
    }
    private func beepIfShortcut(_ source: Trigger) {
        guard source == .shortcut else { return }
        NSSound.beep()
        announce(status)
    }
    private func handleHotKeyRelease(_ time: TimeInterval) {
        let pressed = active.pressStart
        active.pressStart = nil
        guard let pressed else { return }
        guard HoldReleasePolicy.shouldFinishOnRelease(mode: settings.triggerMode, pressedAt: pressed, releasedAt: time) else { return }
        if isRecording {
            finish()
        } else if case .preparing = phase {
            cancel()
        }
    }
    private func failRecording(_ message: String) {
        let src = active.trigger
        resetSession()
        signalFailure(message, from: src)
    }
    private func isPreparing(_ id: UUID) -> Bool { phase == .preparing(id) && !Task.isCancelled }
    private func isProcessing(_ id: UUID) -> Bool { phase == .processing(id) && !Task.isCancelled }

    private func start(_ id: UUID) async {
        guard isPreparing(id) else { return }
        do {
            let micOK = await permissions.requestMicrophoneAccess()
            guard isPreparing(id) else { return }
            guard micOK else { throw DictationError.microphoneDenied }
            try await session.prepareAndStart(
                settings: settings,
                onVolatile: { [weak self] preview in
                    guard let self, phase == .recording(id) else { return }
                    active.livePreviewText = preview
                    if settings.showLivePreviewInHUD { pushHUD() }
                },
                onFailure: { [weak self] error in
                    if let self, phase == .recording(id) { failRecording(error.localizedDescription) }
                }
            )
            guard isPreparing(id) else { return }
            tasks[.prep] = nil
            phase = .recording(id)
            active.startedAt = .now
            hotKey?.setEscapeCancelEnabled(true)
            status = session.inputNotice ?? "Recording"
            pushHUD()
            tasks[.hud] = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(66))
                    guard let self, phase == .recording(id), !Task.isCancelled else { return }
                    pushHUD()
                }
            }
            after(.limit, .seconds(180)) { $0.finish(.limit) }
        } catch {
            guard isPreparing(id) else { return }
            let src = active.trigger
            resetSession()
            permissions.refresh()
            signalFailure(error.localizedDescription, from: src)
        }
    }

    private func finish(_ reason: MacDictationSession.FinishReason = .stopped) {
        guard isRecording else { return }
        hotKey?.setEscapeCancelEnabled(false)
        cancelTasks(.limit, .hud)
        active.pressStart = nil
        active.startedAt = nil
        let src = active.trigger
        guard let fn = session.stopCaptureAndTakeFinish() else {
            cancel(announcing: false)
            signalFailure(reason.emptyRecordingError.localizedDescription, from: src)
            return
        }
        let id = UUID()
        phase = .processing(id)
        status = "Transcribing…"
        hud.update(.transcribing(message: status))
        let atLimit = reason == .limit
        if atLimit, src == .shortcut { NSSound.beep() }
        announce((atLimit ? "Recording stopped at 3-minute limit." : status) + (session.inputNotice.map { " " + $0 } ?? ""))
        tasks[.process] = Task { await deliver(fn, src, id, reason: reason) }
    }

    private func deliver(
        _ fn: @escaping @MainActor () async throws -> String, _ src: Trigger, _ id: UUID, reason: MacDictationSession.FinishReason
    ) async {
        defer {
            if phase == .processing(id) {
                tasks[.process] = nil
                session.finishDeliveredSession()
                active = ActiveContext()
                phase = .idle
            }
        }
        guard isProcessing(id) else { return }
        do {
            let result = try await session.transcribeAndDeliver(
                finish: fn, target: active.target, settings: settings,
                missingMessage: active.noTargetMsg ?? "Transcript ready to copy", reason: reason
            )
            guard isProcessing(id) else { return }
            let shouldBeep = result.outcome == .manualCopy ? (src == .shortcut && active.target != nil) : (src == .shortcut && result.beep)
            applyOutcome(result, beepOnRecovery: shouldBeep)
            history.record(.init(id: UUID(), timestamp: .now, text: result.text, localeIdentifier: settings.localeIdentifier, destinationApp: result.appName, outcomeLabel: result.label))
        } catch {
            guard isProcessing(id) else { return }
            signalFailure(error.localizedDescription, from: src)
        }
    }

    private func applyOutcome(_ result: MacDictationSession.DeliveryResult, beepOnRecovery: Bool) {
        if result.pending {
            retainPending(result)
            if beepOnRecovery { NSSound.beep() }
        } else {
            clearPending(status: result.message)
            hud.update(.delivered(message: result.message))
        }
        announce(result.message)
    }

    private func pushHUD() {
        let elapsed = active.startedAt.map { Int($0.duration(to: .now).components.seconds) } ?? 0
        hud.update(.recording(
            elapsedSeconds: max(0, elapsed), limitSeconds: 180, level: session.currentLevel,
            livePreview: active.livePreviewText, showLivePreview: settings.showLivePreviewInHUD,
            escapeCancelAvailable: hotKey?.isEscapeCancelRegistered ?? false,
            inputNotice: session.inputNotice
        ))
    }
    private func cancelTasks(_ keys: TaskKey...) { for key in keys { tasks.removeValue(forKey: key)?.cancel() } }
    private func after(_ key: TaskKey, _ delay: Duration, _ work: @escaping @MainActor (MacDictation) -> Void) {
        cancelTasks(key)
        tasks[key] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            tasks[key] = nil
            work(self)
        }
    }
    private func resetSession(trackCleanup: Bool = true) {
        cancelTasks(.prep, .limit, .process, .hud)
        hotKey?.setEscapeCancelEnabled(false)
        if trackCleanup { session.cancelActive() } else { session.tearDown() }
        active = ActiveContext()
        phase = .idle
    }
    private func tearDown() {
        cancelTasks(.ax, .pending, .fail)
        resetSession(trackCleanup: false)
        hotKey = nil
        hud.hide()
        permissions.stopAllMonitoring()
        windowHost.closeAll()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }
    private func clearPending(status newStatus: String? = nil) {
        cancelTasks(.pending)
        pendingDelivery = nil
        if let newStatus { status = newStatus }
    }
    private func retainPending(_ result: MacDictationSession.DeliveryResult) {
        clearFailure()
        pendingDelivery = result
        status = result.message
        hud.update(.recovery(status: status, preview: result.text))
        after(.pending, .seconds(45)) { d in
            let expired = "Transcript cleared from the Kuro Speak menu after 45 seconds."
            d.clearPending(status: expired)
            d.hud.hide()
            d.announce(expired)
        }
    }
    private func clearFailure() {
        cancelTasks(.fail)
        showsFailure = false
    }
    private func signalFailure(_ message: String, from source: Trigger) {
        clearFailure()
        status = message
        hud.update(.error(message: message))
        if source == .shortcut { NSSound.beep() }
        announce(message)
        showsFailure = true
        after(.fail, .seconds(10)) { $0.clearFailure() }
    }
    private func announce(_ message: String) {
        guard !session.isCaptureActive, !isRecording, NSWorkspace.shared.isVoiceOverEnabled, let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested,
                           userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
