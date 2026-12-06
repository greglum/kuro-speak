import AVFoundation
import Foundation
import Speech

enum DictationError: LocalizedError {
    case microphoneDenied, microphoneUnavailable, modelUnavailable, emptyRecording
    case sharedContainerUnavailable

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Allow microphone access in Settings, then try again."
        case .microphoneUnavailable: "No microphone is available."
        case .modelUnavailable: "On-device English transcription is unavailable on this device."
        case .emptyRecording: "No speech was recognized. Try again."
        case .sharedContainerUnavailable: "Keyboard sharing is unavailable. Check the app group and signing."
        }
    }
}

enum LocalSpeech {
    static func transcriber() throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else { throw DictationError.modelUnavailable }
        return SpeechTranscriber(locale: Locale(identifier: "en-US"), preset: .transcription)
    }

    static func prepare() async throws {
        let modules = [try transcriber()]
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
    }

    static func transcribe(_ url: URL) async throws -> String {
        let transcriber = try transcriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audio = try AVAudioFile(forReading: url)
        async let transcript = collect(from: transcriber)
        do {
            if let lastSample = try await analyzer.analyzeSequence(from: audio) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let text = try await transcript
            guard !text.isEmpty else { throw DictationError.emptyRecording }
            return text
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func collect(from transcriber: SpeechTranscriber) async throws -> String {
        var text = ""
        for try await result in transcriber.results where result.isFinal {
            text += String(result.text.characters)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class DictationMicrophone {
    private let engine = AVAudioEngine()
    private let recording = RecordingFile()
    private var format: AVAudioFormat?
    private var fileURL: URL?

    func activate() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw DictationError.microphoneUnavailable
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [recording] buffer, _ in
            recording.append(buffer)
        }
        do {
            try engine.start()
            format = inputFormat
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func begin() throws {
        guard let format, engine.isRunning else { throw DictationError.microphoneUnavailable }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        do {
            try recording.open(url, format: format)
            fileURL = url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func finish() throws -> URL {
        guard let url = fileURL else { throw DictationError.emptyRecording }
        fileURL = nil
        do {
            try recording.close()
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func deactivate() {
        if format != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            format = nil
        }
        try? recording.close()
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
            self.fileURL = nil
        }
    }
}

// The lock owns the file and its write error. Neither escapes to the audio callback's caller.
private final class RecordingFile: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var writeError: (any Error)?

    func open(_ url: URL, format: AVAudioFormat) throws {
        try lock.withLock {
            file = try AVAudioFile(
                forWriting: url, settings: format.settings,
                commonFormat: format.commonFormat, interleaved: format.isInterleaved
            )
            writeError = nil
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard writeError == nil, let file else { return }
            do { try file.write(from: buffer) }
            catch { writeError = error }
        }
    }

    func close() throws {
        try lock.withLock {
            file = nil
            defer { writeError = nil }
            if let writeError { throw writeError }
        }
    }
}
