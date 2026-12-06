import Darwin
import Foundation

@main
struct CheckLocalSpeech {
    @MainActor
    static func main() async throws {
        try checkRecordingCleanup()
        try await LocalSpeech.prepare()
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
    private static func checkRecordingCleanup() throws {
        let manager = FileManager.default
        let temp = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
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

    private struct FixtureMismatch: LocalizedError {
        let transcript: String

        var errorDescription: String? {
            "The synthetic phrase was transcribed as: \(transcript)"
        }
    }
}
