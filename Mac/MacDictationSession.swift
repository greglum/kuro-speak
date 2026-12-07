import AppKit
import AVFoundation
import Foundation

@MainActor
final class MacDictationSession {
    struct DeliveryResult {
        let outcome: InsertionTarget.Outcome
        let text: String
        let message: String
        let pending: Bool
        let beep: Bool
        let label: String
        let appName: String?
    }

    private let audioCapture = MacAudioCapture()
    private let rewriter = TranscriptRewriter()
    private var speechSession: StreamingSpeechSession?
    private var streamFinish: (@MainActor () async throws -> String)?
    private var streamCancel: (@MainActor () async -> Void)?
    private var audioBridgeTask: Task<Void, Never>?
    private var audioBridgeContinuation: AsyncStream<StreamingPCMChunk>.Continuation?
    private var prewarmTask: Task<Void, Never>?
    private var prewarmToken: UUID?
    private var rewritePrewarmTask: Task<Void, Never>?
    private var previousSpeechCleanup: Task<Void, Never>?
    private var cleanupToken: UUID?

    var onAudioInterruption: (@MainActor () -> Void)? {
        get { audioCapture.onInterruption }
        set { audioCapture.onInterruption = newValue }
    }
    var currentLevel: Float { audioCapture.currentLevel }
    var isCaptureActive: Bool { audioCapture.isActive }

    isolated deinit { tearDown() }

    static func noTargetMessage(accessibilityEnabled: Bool) -> String {
        (accessibilityEnabled ? "Could not target the focused field." : "Enable insertion in other apps to auto-insert.") + " Transcript ready to copy."
    }

    static func deliverText(_ text: String, to target: InsertionTarget?, settings: MacSettings, missingMessage: String) -> DeliveryResult {
        let appName = target.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        let options = InsertionTarget.DeliveryOptions(
            restoreClipboard: settings.restoreClipboardAfterPaste,
            restoreDelayMs: settings.clipboardRestoreDelayMs,
            allowPasteboardReadPrompt: false
        )
        let outcome = target?.insert(text, options: options) ?? .manualCopy
        let info: (String, Bool, Bool, String) = switch outcome {
        case .inserted: ("Transcript inserted", false, false, "Inserted")
        case .pasteRequested: ("Paste requested. Transcript is on the clipboard.", false, false, "Pasted")
        case .clipboardOnly: ("Destination changed. Transcript is on this Mac’s clipboard.", true, true, "Clipboard")
        case .focusChanged: ("Destination changed. Transcript ready to copy.", true, true, "Focus changed")
        case .clipboardChanged: ("Clipboard changed while recording. Transcript ready to copy.", true, true, "Clipboard changed")
        case .manualCopy: (missingMessage, true, true, "Ready to copy")
        case .unconfirmed: ("Check the destination before copying the transcript.", true, true, "Unconfirmed")
        }
        return DeliveryResult(outcome: outcome, text: text, message: info.0, pending: info.1, beep: info.2, label: info.3, appName: appName)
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
        settings: MacSettings, onVolatile: (@MainActor (String) -> Void)?, onFailure: (@MainActor (Error) -> Void)?
    ) async throws {
        let locale = try await SpeechAssets.ensureInstalled(locale: Locale(identifier: settings.localeIdentifier))
        try Task.checkCancellation()
        prewarmRewriterIfNeeded(enabled: settings.experimentalAICleanupEnabled)
        await waitForIdleSpeech()
        try Task.checkCancellation()
        let rules = Self.polishRules(from: settings.dictionaryRules)
        try startStreaming(
            locale: locale, preferredDeviceUID: settings.preferredInputDeviceUID,
            contextualStrings: TranscriptPolish.contextualVocabulary(from: rules), onVolatile: onVolatile, onFailure: onFailure
        )
    }

    func startStreaming(
        locale: Locale, preferredDeviceUID: String?, contextualStrings: [String],
        onVolatile: (@MainActor (String) -> Void)?, onFailure: (@MainActor (Error) -> Void)?
    ) throws {
        let capture = try audioCapture.start(preferredDeviceUID: preferredDeviceUID)
        let (chunks, continuation) = AsyncStream.makeStream(of: StreamingPCMChunk.self, bufferingPolicy: .bufferingNewest(128))
        audioBridgeContinuation = continuation
        audioBridgeTask = Task {
            defer { continuation.finish() }
            for await item in capture.buffers {
                if Task.isCancelled { break }
                continuation.yield(StreamingPCMChunk(buffer: item.buffer))
            }
        }
        let session = StreamingSpeechSession()
        speechSession = session
        let handles = session.run(
            config: StreamingConfig(locale: locale, contextualStrings: contextualStrings),
            inputFormat: capture.format, chunks: chunks, onVolatile: onVolatile, onFailure: onFailure
        )
        streamFinish = handles.finish
        streamCancel = handles.cancel
    }

    func stopCaptureAndTakeFinish() -> (@MainActor () async throws -> String)? {
        _ = audioCapture.stop()
        let finish = streamFinish
        streamFinish = nil
        return finish
    }

    func finishDeliveredSession() {
        audioBridgeTask?.cancel()
        audioBridgeTask = nil
        rewritePrewarmTask?.cancel()
        rewritePrewarmTask = nil
        audioBridgeContinuation?.finish()
        audioBridgeContinuation = nil
        streamFinish = nil
        streamCancel = nil
        speechSession = nil
    }

    func transcribeAndDeliver(
        finish: @escaping @MainActor () async throws -> String, target: InsertionTarget?,
        settings: MacSettings, missingMessage: String
    ) async throws -> DeliveryResult {
        let raw = try await finish()
        try Task.checkCancellation()
        let text = await polishAndRewrite(
            raw, rules: Self.polishRules(from: settings.dictionaryRules), removeFillers: settings.removeFillers,
            capitalizeSentences: settings.capitalizeSentences, aiCleanupEnabled: settings.experimentalAICleanupEnabled
        )
        try Task.checkCancellation()
        guard !text.isEmpty else { throw DictationError.emptyRecording }
        return Self.deliverText(text, to: target, settings: settings, missingMessage: missingMessage)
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
        audioBridgeTask?.cancel()
        audioBridgeTask = nil
        rewritePrewarmTask?.cancel()
        rewritePrewarmTask = nil
        audioBridgeContinuation?.finish()
        audioBridgeContinuation = nil
        audioCapture.cancel()
        streamFinish = nil
        let pendingPrewarm = awaitedPrewarm ?? prewarmTask
        pendingPrewarm?.cancel()
        if let cancelSpeech = streamCancel {
            streamCancel = nil
            let session = speechSession
            speechSession = nil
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
        rewritePrewarmTask?.cancel()
        rewritePrewarmTask = nil
        cancelActive(trackCleanup: false, awaitedPrewarm: pendingPrewarm)
    }

    private static func polishRules(from rules: [DictionaryRule]) -> [TranscriptPolish.Rule] {
        rules.map { .init(id: $0.id, trigger: $0.trigger, replacement: $0.replacement, caseSensitive: $0.caseSensitive, isSnippet: $0.isSnippet, enabled: $0.enabled) }
    }
}
