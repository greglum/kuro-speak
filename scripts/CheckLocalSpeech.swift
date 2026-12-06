import AVFoundation
import Darwin
import Foundation

@main
struct CheckLocalSpeech {
    @MainActor
    static func main() async throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try checkRecordingCleanup(in: temp)
        try await LocalSpeech.prepare()
        try await checkEmptyAndSilentRecordings(in: temp)
        let audio = URL(fileURLWithPath: CommandLine.arguments[1])
        let transcript = try await LocalSpeech.transcribe(audio)
        let words = transcript.lowercased().split { !$0.isLetter }
        let expected = "review the blue and green changes in the swift project".split(separator: " ")
        guard words == expected else {
            throw FixtureMismatch(transcript: transcript)
        }
        print("Local speech fixture passed")
    }

    @MainActor
    private static func checkRecordingCleanup(in temp: URL) throws {
        let manager = FileManager.default
        let bundle = Bundle.main.bundleIdentifier ?? "com.greglum.promptdictation"
        let directory = temp.appendingPathComponent("\(bundle).recordings")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        let abandoned = directory.appendingPathComponent("2147483647-\(UUID()).caf")
        let active = directory.appendingPathComponent("\(getppid())-\(UUID()).caf")
        try Data().write(to: abandoned)
        try Data().write(to: active)

        _ = DictationMicrophone(temporaryDirectory: temp)

        guard !manager.fileExists(atPath: abandoned.path), manager.fileExists(atPath: active.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
        print("Recording cleanup fixture passed")
    }

    private static func checkEmptyAndSilentRecordings(in temp: URL) async throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let zeroURL = temp.appendingPathComponent("zero.caf")
        _ = try AVAudioFile(
            forWriting: zeroURL, settings: format.settings,
            commonFormat: format.commonFormat, interleaved: format.isInterleaved
        )
        try await expectEmptyRecording(for: zeroURL, label: "zero-frame")

        let silentURL = temp.appendingPathComponent("silent.caf")
        let file = try AVAudioFile(
            forWriting: silentURL, settings: format.settings,
            commonFormat: format.commonFormat, interleaved: format.isInterleaved
        )
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        try file.write(from: buffer)
        try await expectEmptyRecording(for: silentURL, label: "silent")
        print("Empty and silent recording fixtures passed")
    }

    private static func expectEmptyRecording(for url: URL, label: String) async throws {
        do {
            let text = try await LocalSpeech.transcribe(url)
            throw UnexpectedTranscript(label: label, transcript: text)
        } catch DictationError.emptyRecording {
            return
        }
    }

    private struct UnexpectedTranscript: LocalizedError {
        let label: String
        let transcript: String

        var errorDescription: String? {
            "Expected emptyRecording for \(label), got: \(transcript)"
        }
    }

    private struct FixtureMismatch: LocalizedError {
        let transcript: String

        var errorDescription: String? {
            "The synthetic phrase was transcribed as: \(transcript)"
        }
    }
}
