import AVFoundation
import Darwin
import Foundation
import Speech

enum LocalSpeech {
    static func transcriber() throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else { throw DictationError.modelUnavailable }
        return SpeechTranscriber(locale: Locale(identifier: "en-US"), preset: .transcription)
    }

    /// `onInstall` runs only when speech files must be installed, just before the install starts.
    static func prepare(onInstall: @Sendable () async -> Void = {}) async throws {
        let modules = [try transcriber()]
        try Task.checkCancellation()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            let progress = request.progress
            await onInstall()
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await request.downloadAndInstall()
            } onCancel: {
                progress.cancel()
            }
        }
        try Task.checkCancellation()
    }

    /// `partial` means the recognizer failed after finalizing some text; that text is for copying only.
    static func transcribe(_ url: URL) async throws -> (text: String, partial: Bool) {
        try Task.checkCancellation()
        let audio = try AVAudioFile(forReading: url)
        guard audio.length > 0 else { throw DictationError.emptyRecording }
        let transcriber = try transcriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { await collect(from: transcriber) }
        defer { collector.cancel() }
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                guard let lastSample = try await analyzer.analyzeSequence(from: audio) else {
                    throw DictationError.emptyRecording
                }
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinish(through: lastSample)
                let (text, failure) = await collector.value
                try Task.checkCancellation()
                if let failure { throw failure }
                guard !text.isEmpty else { throw DictationError.emptyRecording }
                return (text, false)
            } catch {
                await analyzer.cancelAndFinishNow()
                collector.cancel()
                let text = await collector.value.text
                try Task.checkCancellation()
                guard !text.isEmpty else { throw error }
                return (text, true)
            }
        } onCancel: {
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func collect(from transcriber: SpeechTranscriber) async -> (text: String, failure: (any Error)?) {
        var text = ""
        var failure: (any Error)?
        do {
            for try await result in transcriber.results where result.isFinal {
                text += String(result.text.characters)
            }
        } catch {
            failure = error
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), failure)
    }
}

@MainActor
final class DictationMicrophone {
    private var engine: AVAudioEngine?
    private var engineID: UUID?
    private let recording = RecordingFile()
    private let recordingDirectory: URL
    private var format: AVAudioFormat?
    private var fileURL: URL?
    private var configurationObserver: (any NSObjectProtocol)?

    var onInterruption: (@MainActor () -> Void)?
    var isActive: Bool { format != nil && engine?.isRunning == true }

    init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        let bundle = Bundle.main.bundleIdentifier ?? "com.greglum.promptdictation"
        recordingDirectory = temporaryDirectory.appendingPathComponent("\(bundle).recordings")
        removeAbandonedRecordings()
    }

    isolated deinit {
        deactivate()
    }

    // Audio callbacks run off the main actor; keeping this nonisolated avoids a Swift 6 trap.
    private nonisolated func makeTapBlock() -> AVAudioNodeTapBlock {
        { [recording] buffer, _ in
            recording.append(buffer)
        }
    }

    func activate() throws {
        if format != nil, engine?.isRunning == true { return }
        tearDownEngine()
        let engine = AVAudioEngine()
        let id = UUID()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw DictationError.microphoneUnavailable
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: makeTapBlock())
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self, id] _ in
            Task { @MainActor [weak self] in
                self?.handleConfigurationChange(for: id)
            }
        }
        do {
            try engine.start()
            self.engine = engine
            self.engineID = id
            format = inputFormat
        } catch {
            removeConfigurationObserver()
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
    }

    private func handleConfigurationChange(for id: UUID) {
        guard engineID == id, format != nil, engine?.isRunning != true else { return }
        onInterruption?()
    }

    private func tearDownEngine() {
        removeConfigurationObserver()
        engineID = nil
        if let engine {
            if format != nil {
                engine.inputNode.removeTap(onBus: 0)
            }
            engine.stop()
            self.engine = nil
            format = nil
        }
    }

    private func removeConfigurationObserver() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
    }

    func begin() throws {
        guard let format, engine?.isRunning == true else { throw DictationError.microphoneUnavailable }
        let directory = recordingDirectory
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let url = directory.appendingPathComponent("\(getpid())-\(UUID().uuidString).caf")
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
        // Closing works after the engine has stopped, so an interrupted recording survives.
        do {
            try recording.close()
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func discardRecording() throws {
        guard let url = fileURL else { throw DictationError.emptyRecording }
        fileURL = nil
        // Closing releases the writer even if it reports an error from an earlier buffer.
        try? recording.close()
        try FileManager.default.removeItem(at: url)
    }

    private func removeAbandonedRecordings() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: recordingDirectory, includingPropertiesForKeys: nil
        ) else { return }

        for url in files where url.pathExtension == "caf" {
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let pid = pid_t(parts[0]), pid > 0, pid != getpid(),
                  UUID(uuidString: String(parts[1])) != nil else { continue }
            try? manager.removeItem(at: url)
        }
    }

    func deactivate() {
        tearDownEngine()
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
