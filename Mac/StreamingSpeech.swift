import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import Speech
import Synchronization

struct StreamingConfig: Sendable {
    var locale: Locale
    var contextualStrings: [String] = []
}

@MainActor
final class StreamingSpeechSession {
    private var task: Task<String, Error>?
    private static let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)

    isolated deinit { task?.cancel() }

    func requestCancel() { task?.cancel() }

    static func prewarm(locale: Locale) async {
        guard !Task.isCancelled else { return }
        guard let resolved = await SpeechAssets.canonicalLocale(for: locale.identifier), !Task.isCancelled else { return }
        let transcriber = SpeechAssets.transcriber(locale: resolved)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              !Task.isCancelled else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        await withTaskCancellationHandler {
            try? await analyzer.prepareToAnalyze(in: format)
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
        if Task.isCancelled {
            await analyzer.cancelAndFinishNow()
        }
    }

    // The producer closes chunks on stop, then finish() waits for the buffered audio and final text.
    func run(
        config: StreamingConfig,
        inputFormat: AVAudioFormat,
        chunks: AsyncStream<CapturedAudioBuffer>,
        onVolatile: (@MainActor (String) -> Void)? = nil,
        onFailure: (@MainActor (Error) -> Void)? = nil
    ) -> (finish: @MainActor () async throws -> String, cancel: @MainActor () async -> Void) {
        guard task == nil else { return ({ throw StreamingError.alreadyRunning }, {}) }

        let (stop, stopContinuation) = AsyncStream<Void>.makeStream()
        let task = Task { [weak self] in
            defer { self?.task = nil }
            do {
                return try await Self.transcribe(
                    config: config, inputFormat: inputFormat, chunks: chunks, stop: stop, onVolatile: onVolatile
                )
            } catch {
                if !Task.isCancelled { onFailure?(error) }
                throw error
            }
        }
        self.task = task
        return (
            finish: {
                stopContinuation.finish()
                return try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
            },
            cancel: {
                stopContinuation.finish()
                task.cancel()
                _ = await task.result
            }
        )
    }

    private static func transcribe(
        config: StreamingConfig,
        inputFormat: AVAudioFormat,
        chunks: AsyncStream<CapturedAudioBuffer>,
        stop: AsyncStream<Void>,
        onVolatile: (@MainActor (String) -> Void)?
    ) async throws -> String {
        try Task.checkCancellation()
        guard let resolved = await SpeechAssets.canonicalLocale(for: config.locale.identifier) else {
            throw DictationError.modelUnavailable
        }
        let transcriber = SpeechAssets.transcriber(locale: resolved)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: inputFormat)
            ?? inputFormat
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        return try await withTaskCancellationHandler {
            do {
                if !config.contextualStrings.isEmpty {
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = config.contextualStrings
                    // Context is a recognition hint. Continue with the model defaults if it is rejected.
                    try? await analyzer.setContext(context)
                }
                try await analyzer.prepareToAnalyze(in: format)
                try Task.checkCancellation()
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }

            let (input, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            let finalized = FinalizedText()
            do { return try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    defer { continuation.finish() }
                    var feed = PCMFeed(format: format, continuation: continuation)
                    for await chunk in chunks {
                        try Task.checkCancellation()
                        try feed.append(chunk.buffer)
                    }
                    try Task.checkCancellation()
                    try feed.flush()
                    return nil
                }
                group.addTask {
                    let end = try await analyzer.analyzeSequence(input)
                    var stopIterator = stop.makeAsyncIterator()
                    _ = await stopIterator.next()
                    try Task.checkCancellation()
                    // Let the group cancel the analyzer after it receives the empty-input error.
                    guard let end else { throw DictationError.emptyRecording }
                    try await analyzer.finalizeAndFinish(through: end)
                    return nil
                }
                group.addTask {
                    var committed = ""
                    var pendingVolatile = ""
                    var lastPreview = ""
                    for try await result in transcriber.results {
                        try Task.checkCancellation()
                        let text = String(result.text.characters)
                        if result.isFinal {
                            committed += text
                            finalized.set(committed)
                            pendingVolatile = ""
                        } else {
                            pendingVolatile = text
                        }
                        let preview = committed + pendingVolatile
                        if preview != lastPreview {
                            lastPreview = preview
                            await onVolatile?(preview)
                        }
                    }
                    return (committed + pendingVolatile).trimmingCharacters(in: .whitespacesAndNewlines)
                }

                do {
                    var transcript = ""
                    while let result = try await group.next() {
                        try Task.checkCancellation()
                        if let result { transcript = result }
                    }
                    guard !transcript.isEmpty else { throw DictationError.emptyRecording }
                    return transcript
                } catch {
                    group.cancelAll()
                    continuation.finish()
                    await analyzer.cancelAndFinishNow()
                    throw error
                }
            } } catch {
                // Read the finalized text only after the group has joined the results task.
                throw PartialTranscriptError.wrapping(error, finalized: finalized.value)
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

/// A recognizer failure after some speech was finalized, so that text can still reach copy recovery.
struct PartialTranscriptError: LocalizedError {
    let finalized: String
    let underlying: any Error

    var errorDescription: String? { underlying.localizedDescription }

    /// Keeps cancellation, empty recordings, and failures before any final result unchanged.
    static func wrapping(_ error: any Error, finalized: String) -> any Error {
        let text = finalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || Task.isCancelled || error is CancellationError || error is PartialTranscriptError { return error }
        if let dictationError = error as? DictationError, case .emptyRecording = dictationError { return error }
        return PartialTranscriptError(finalized: text, underlying: error)
    }
}

private final class FinalizedText: Sendable {
    private let storage = Mutex("")
    var value: String { storage.withLock { $0 } }
    func set(_ text: String) { storage.withLock { $0 = text } }
}

private enum StreamingError: LocalizedError {
    case alreadyRunning, audioConversionFailed

    var errorDescription: String? {
        switch self {
        case .alreadyRunning: "A speech session is already active."
        case .audioConversionFailed: "Could not convert audio for speech recognition."
        }
    }
}

struct PCMFeed {
    let format: AVAudioFormat
    let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var converter: AVAudioConverter?
    private var frames: Int64 = 0
    private var lastSampleTime: CMTime = .zero

    init(format: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) {
        self.format = format
        self.continuation = continuation
    }

    mutating func append(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        let input = (format.channelCount == 1 && buffer.format.channelCount > 1)
            ? (Self.monoDownmix(buffer) ?? buffer)
            : buffer
        if input.format == format {
            try flush()
            yield(input, startTime: nil)
            return
        }
        if converter?.inputFormat != input.format {
            try flush()
            let next = AVAudioConverter(from: input.format, to: format)
            if input.format.channelCount > format.channelCount {
                next?.downmix = true
            }
            converter = next
        }
        guard let converter else { throw StreamingError.audioConversionFailed }
        try convert(input, using: converter)
    }

    static func monoDownmix(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameCount = Int(source.frameLength)
        let channels = Int(source.format.channelCount)
        guard frameCount > 0 else { return nil }
        guard channels > 1 else { return source }
        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: source.format.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let output = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: source.frameLength),
        let dst = output.floatChannelData?[0] else {
            return nil
        }
        output.frameLength = source.frameLength
        let interleaved = source.format.isInterleaved
        let scale = Double(channels)
        if let src = source.floatChannelData {
            mixToMono(src: src, dst: dst, frameCount: frameCount, channels: channels, interleaved: interleaved, scale: scale) {
                $0.isFinite ? Double($0) : 0
            }
        } else if let src = source.int16ChannelData {
            mixToMono(src: src, dst: dst, frameCount: frameCount, channels: channels, interleaved: interleaved, scale: scale) {
                Double($0) / 32768.0
            }
        } else if let src = source.int32ChannelData {
            mixToMono(src: src, dst: dst, frameCount: frameCount, channels: channels, interleaved: interleaved, scale: scale) {
                Double($0) / 2_147_483_648.0
            }
        } else {
            return nil
        }
        return output
    }

    private static func mixToMono<Sample>(
        src: UnsafePointer<UnsafeMutablePointer<Sample>>,
        dst: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int,
        interleaved: Bool,
        scale: Double,
        normalize: (Sample) -> Double
    ) {
        if interleaved {
            let samples = src[0]
            for frame in 0..<frameCount {
                let base = frame * channels
                var sum = 0.0
                for ch in 0..<channels {
                    sum += normalize(samples[base + ch])
                }
                dst[frame] = Float(min(max(sum / scale, -1.0), 1.0))
            }
        } else {
            for frame in 0..<frameCount {
                var sum = 0.0
                for ch in 0..<channels {
                    sum += normalize(src[ch][frame])
                }
                dst[frame] = Float(min(max(sum / scale, -1.0), 1.0))
            }
        }
    }

    mutating func flush() throws {
        guard let converter else { return }
        try convert(nil, using: converter)
        self.converter = nil
    }

    private mutating func convert(_ buffer: AVAudioPCMBuffer?, using converter: AVAudioConverter) throws {
        let input = ConverterInput(buffer)
        let exhausted: AVAudioConverterInputStatus = buffer == nil ? .endOfStream : .noDataNow
        while true {
            try Task.checkCancellation()
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
                throw StreamingError.audioConversionFailed
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, flag in
                let next = input.take()
                flag.pointee = next == nil ? exhausted : .haveData
                return next
            }
            if let error { throw error }
            guard status != .error else { throw StreamingError.audioConversionFailed }
            if output.frameLength > 0 { yield(output, startTime: lastSampleTime) }
            if status != .haveData { return }
        }
    }

    private mutating func yield(_ buffer: AVAudioPCMBuffer, startTime: CMTime?) {
        frames += Int64(buffer.frameLength)
        if let scale = CMTimeScale(exactly: format.sampleRate) {
            lastSampleTime = CMTime(value: frames, timescale: scale)
        } else {
            lastSampleTime = CMTime(seconds: Double(frames) / format.sampleRate, preferredTimescale: 1_000_000_000)
        }
        if let startTime {
            continuation.yield(AnalyzerInput(buffer: buffer, bufferStartTime: startTime))
        } else {
            continuation.yield(AnalyzerInput(buffer: buffer))
        }
    }
}

private final class ConverterInput: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer?) { self.buffer = buffer }

    func take() -> AVAudioPCMBuffer? {
        lock.withLock {
            defer { buffer = nil }
            return buffer
        }
    }
}
