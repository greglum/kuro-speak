import AppKit
import AVFoundation
import Carbon
import Foundation

@MainActor
final class MacDictationSession {
    enum FinishReason {
        case stopped, limit, interrupted, recognitionFailed

        var emptyRecordingError: DictationError {
            self == .interrupted ? .microphoneInterrupted : .emptyRecording
        }

        /// Set when the session ended abnormally, so the text goes to copy recovery instead of the saved target.
        var recoveryMessage: String? {
            switch self {
            case .interrupted: "Microphone interrupted. Transcript ready to copy."
            case .recognitionFailed: "Speech recognition failed. Transcript ready to copy."
            case .stopped, .limit: nil
            }
        }
    }

    struct DeliveryResult {
        let outcome: InsertionTarget.Outcome
        let text: String
        let message: String
        let pending: Bool
        let requiresManualPaste: Bool
        var beep: Bool
        let label: String
        let appName: String?

        /// Retry would do nothing for a multiline terminal paste, and could insert twice after an unconfirmed write.
        var allowsRetry: Bool { !requiresManualPaste && outcome != .unconfirmed }
    }

    private let audioCapture = MacAudioCapture()
    private let rewriter = TranscriptRewriter()
    private var speechSession: StreamingSpeechSession?
    private var streamFinish: (@MainActor () async throws -> String)?
    private var streamCancel: (@MainActor () async -> Void)?
    private var prewarmTask: Task<Void, Never>?
    private var prewarmToken: UUID?
    private var rewritePrewarmTask: Task<Void, Never>?
    private var previousSpeechCleanup: Task<Void, Never>?
    private var cleanupToken: UUID?

    static let fallbackInputNotice = "Saved microphone unavailable. Using system default."
    private static let terminalMultilineMessage = "Kuro Speak only pastes single-line text into terminals. Copy this transcript to paste it manually."
    /// Set at capture start and kept until the next start, so the post-capture announcement can read it.
    private(set) var inputNotice: String?

    var onAudioInterruption: (@MainActor () -> Void)? {
        get { audioCapture.onInterruption }
        set { audioCapture.onInterruption = newValue }
    }
    var currentLevel: Float { audioCapture.currentLevel }
    var isCaptureActive: Bool { audioCapture.isActive }

    isolated deinit { tearDown() }

    static let secureInputMessage = "Secure Input is on, so Kuro Speak can’t insert."

    /// The language this recording started with. A change in Settings applies to the next one.
    private(set) var localeIdentifier: String?

    static func noTargetMessage(accessibilityEnabled: Bool) -> String {
        (IsSecureEventInputEnabled() ? secureInputMessage : accessibilityEnabled ? "Could not target the focused field." : "Enable insertion in other apps to auto-insert.") + " Transcript ready to copy."
    }

    static func retryDelivery(_ text: String, settings: MacSettings, accessibilityEnabled: Bool) -> DeliveryResult {
        let target = InsertionTarget.current()
        let message = target == nil ? noTargetMessage(accessibilityEnabled: accessibilityEnabled) : "Transcript ready to copy"
        return deliverText(text, to: target, settings: settings, missingMessage: message)
    }

    static func deliverText(_ text: String, to target: InsertionTarget?, settings: MacSettings, missingMessage: String) -> DeliveryResult {
        let appName = target.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        let options = InsertionTarget.DeliveryOptions(
            restoreClipboard: settings.restoreClipboardAfterPaste,
            restoreDelayMs: settings.clipboardRestoreDelayMs
        )
        let outcome = target?.insert(text, options: options) ?? .manualCopy
        let requiresManualPaste = outcome == .manualCopy && target?.kind == .pasteOnly(isTerminal: true)
            && text.contains(where: \.isNewline)
        // Secure Input makes the target check fail even though focus never moved.
        let secure = IsSecureEventInputEnabled()
        let blocked = secure ? secureInputMessage : "Destination changed."
        let info: (String, Bool, Bool, String) = switch outcome {
        case .inserted: ("Transcript inserted", false, false, "Inserted")
        case .pasteRequested: (InsertionTarget.willRestoreClipboard ? "Paste requested." : "Paste requested. Transcript is on the clipboard.", false, false, "Pasted")
        case .clipboardOnly: ("\(blocked) Transcript is on this Mac’s clipboard.", true, true, "Clipboard")
        case .focusChanged: ("\(blocked) Transcript ready to copy.", true, true, secure ? "Secure Input" : "Focus changed")
        case .clipboardChanged: ("Clipboard changed during dictation. Transcript ready to copy.", true, true, "Clipboard changed")
        case .manualCopy: (requiresManualPaste ? terminalMultilineMessage : missingMessage, true, true, "Ready to copy")
        case .unconfirmed: ("Check the destination before copying the transcript.", true, true, "Unconfirmed")
        }
        return DeliveryResult(outcome: outcome, text: text, message: info.0, pending: info.1,
                              requiresManualPaste: requiresManualPaste, beep: info.2, label: info.3, appName: appName)
    }

    func prewarmIfInstalled(localeIdentifier: String) {
        let prior = prewarmTask
        prior?.cancel()
        let locale = Locale(identifier: localeIdentifier)
        let cleanup = previousSpeechCleanup
        let token = UUID()
        prewarmToken = token
        prewarmTask = Task { [weak self] in
            defer {
                if self?.prewarmToken == token { self?.prewarmTask = nil }
            }
            _ = await prior?.value
            _ = await cleanup?.value
            guard !Task.isCancelled, await SpeechAssets.status(for: locale) == .installed, !Task.isCancelled else { return }
            await StreamingSpeechSession.prewarm(locale: locale)
        }
    }

    func waitForIdleSpeech() async {
        while let pending = prewarmTask {
            pending.cancel()
            _ = await pending.value
            if Task.isCancelled { return }
        }
        while let cleanup = previousSpeechCleanup {
            _ = await cleanup.value
            if Task.isCancelled { return }
        }
    }

    func prewarmRewriterIfNeeded(enabled: Bool) {
        rewritePrewarmTask?.cancel()
        rewritePrewarmTask = nil
        guard enabled, TranscriptRewriter.isAvailable else { return }
        rewritePrewarmTask = Task { [rewriter] in
            guard !Task.isCancelled else { return }
            await rewriter.prewarm()
        }
    }

    func prepareAndStart(
        settings: MacSettings, onDownload: (@MainActor @Sendable () -> Void)? = nil,
        onVolatile: (@MainActor (String) -> Void)?, onFailure: (@MainActor (Error) -> Void)?
    ) async throws {
        localeIdentifier = settings.localeIdentifier
        // Progress below 1 means speech files are really downloading; an installed language reports only 1.
        let locale = try await SpeechAssets.ensureInstalled(locale: Locale(identifier: settings.localeIdentifier)) {
            if $0 < 1 { onDownload?() }
        }
        try Task.checkCancellation()
        prewarmRewriterIfNeeded(enabled: settings.experimentalAICleanupEnabled)
        await waitForIdleSpeech()
        try Task.checkCancellation()
        try startStreaming(
            locale: locale, preferredDeviceUID: settings.preferredInputDeviceUID,
            contextualStrings: TranscriptPolish.contextualVocabulary(from: settings.dictionaryRules),
            onVolatile: onVolatile, onFailure: onFailure
        )
    }

    func startStreaming(
        locale: Locale, preferredDeviceUID: String?, contextualStrings: [String],
        onVolatile: (@MainActor (String) -> Void)?, onFailure: (@MainActor (Error) -> Void)?
    ) throws {
        inputNotice = nil
        let capture = try audioCapture.start(preferredDeviceUID: preferredDeviceUID)
        inputNotice = capture.preferredInputUnavailable ? Self.fallbackInputNotice : nil
        let session = StreamingSpeechSession()
        speechSession = session
        let handles = session.run(
            config: StreamingConfig(locale: locale, contextualStrings: contextualStrings),
            inputFormat: capture.format, chunks: capture.buffers, onVolatile: onVolatile, onFailure: onFailure
        )
        streamFinish = handles.finish
        streamCancel = handles.cancel
    }

    func stopCaptureAndTakeFinish() -> (@MainActor () async throws -> String)? {
        audioCapture.stop()
        let finish = streamFinish
        streamFinish = nil
        return finish
    }

    func finishDeliveredSession() {
        rewritePrewarmTask?.cancel()
        rewritePrewarmTask = nil
        streamFinish = nil
        streamCancel = nil
        speechSession = nil
    }

    func transcribeAndDeliver(
        finish: @escaping @MainActor () async throws -> String, target: InsertionTarget?,
        settings: MacSettings, missingMessage: String, reason: FinishReason
    ) async throws -> DeliveryResult {
        var reason = reason
        var recognizerError: (any Error)?
        let raw: String
        do {
            raw = try await finish()
        } catch DictationError.emptyRecording {
            throw reason.emptyRecordingError
        } catch let failure as PartialTranscriptError {
            raw = failure.finalized
            recognizerError = failure.underlying
            reason = .recognitionFailed
        }
        try Task.checkCancellation()
        let text = await polishAndRewrite(
            raw, rules: settings.dictionaryRules,
            // The filler list is English; "um" and "er" are real words in German and Portuguese.
            removeFillers: settings.removeFillers && (localeIdentifier ?? settings.localeIdentifier).hasPrefix("en"),
            capitalizeSentences: settings.capitalizeSentences,
            // A shell command must arrive exactly as spoken, so terminals skip the model rewrite.
            aiCleanupEnabled: settings.experimentalAICleanupEnabled && target?.kind != .pasteOnly(isTerminal: true)
        )
        try Task.checkCancellation()
        guard !text.isEmpty else { throw recognizerError ?? reason.emptyRecordingError }
        if let recoveryMessage = reason.recoveryMessage {
            var result = Self.deliverText(text, to: nil, settings: settings, missingMessage: recoveryMessage)
            result.beep = true
            return result
        }
        var result = Self.deliverText(text, to: target, settings: settings, missingMessage: missingMessage)
        // Without a saved target, manual copy is the expected result and does not beep.
        if result.outcome == .manualCopy { result.beep = target != nil }
        return result
    }

    func polishAndRewrite(
        _ raw: String, rules: [TranscriptPolish.Rule], removeFillers: Bool, capitalizeSentences: Bool, aiCleanupEnabled: Bool
    ) async -> String {
        var text = TranscriptPolish.apply(
            raw, options: .init(rules: rules, removeFillers: removeFillers, capitalizeSentences: capitalizeSentences)
        )
        guard !text.isEmpty else { return "" }
        if aiCleanupEnabled, TranscriptRewriter.isAvailable {
            text = await rewriter.polishPunctuationAndCasing(text, customVocabulary: TranscriptPolish.contextualVocabulary(from: rules))
        }
        return text
    }

    func cancelActive(trackCleanup: Bool = true, awaitedPrewarm: Task<Void, Never>? = nil) {
        rewritePrewarmTask?.cancel()
        rewritePrewarmTask = nil
        audioCapture.stop()
        streamFinish = nil
        let pendingPrewarm = awaitedPrewarm ?? prewarmTask
        pendingPrewarm?.cancel()
        if let cancelSpeech = streamCancel {
            streamCancel = nil
            let session = speechSession
            speechSession = nil
            session?.requestCancel()
            let prev = previousSpeechCleanup
            if trackCleanup {
                let token = UUID()
                cleanupToken = token
                previousSpeechCleanup = Task { [weak self] in
                    defer {
                        if self?.cleanupToken == token { self?.previousSpeechCleanup = nil }
                    }
                    _ = await pendingPrewarm?.value
                    _ = await prev?.value
                    await cancelSpeech()
                    _ = session
                }
            } else {
                cleanupToken = nil
                previousSpeechCleanup = nil
                Task {
                    _ = await pendingPrewarm?.value
                    _ = await prev?.value
                    await cancelSpeech()
                    _ = session
                }
            }
        } else {
            speechSession = nil
            if !trackCleanup {
                cleanupToken = nil
                previousSpeechCleanup = nil
            }
        }
    }

    func tearDown() {
        let pendingPrewarm = prewarmTask
        prewarmTask = nil
        prewarmToken = nil
        pendingPrewarm?.cancel()
        cancelActive(trackCleanup: false, awaitedPrewarm: pendingPrewarm)
    }
}
