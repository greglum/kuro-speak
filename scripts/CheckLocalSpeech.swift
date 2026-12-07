import AVFoundation
import Darwin
import Foundation

@main
struct CheckLocalSpeech {
    @MainActor
    static func main() async throws {
        let offline = CommandLine.arguments.dropFirst().contains("--offline")
        let temp = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try checkRecordingCleanup(in: temp)
        try checkKeyboardSession(in: temp)
        try runTranscriptPolishChecks()
        if offline { return }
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

    private static func checkKeyboardSession(in temp: URL) throws {
        let directory = temp.appendingPathComponent("keyboard-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let session = KeyboardSession(container: directory)
        let sessionFile = directory.appendingPathComponent("session.json")

        let ready = KeyboardSession.Status(
            ticket: UUID(), updated: 100.0, phase: .ready, delivery: nil, message: nil
        )
        try session.publish(ready)
        guard session.status(now: 100.5)?.ticket == ready.ticket else {
            throw SessionFixtureError(message: "Fresh status was not returned")
        }
        guard session.status(now: 103.5) == nil else {
            throw SessionFixtureError(message: "Stale status without delivery was returned")
        }

        let live = KeyboardSession.Status(
            ticket: UUID(), updated: KeyboardSession.monotonicNow(), phase: .ready, delivery: nil, message: nil
        )
        try session.publish(live)
        guard session.status()?.ticket == live.ticket else {
            throw SessionFixtureError(message: "Live monotonic status() failed")
        }

        let claim = UUID()
        let delivery = KeyboardSession.Delivery(claim: claim, expiresAt: 102.0)
        let delivering = KeyboardSession.Status(
            ticket: UUID(), updated: 100.0, phase: .delivering, delivery: delivery, message: nil
        )
        let deliveryFile = directory.appendingPathComponent("delivery-\(claim.uuidString).json")
        try session.writeDelivery("draft", for: claim, expiresAt: 102.0)
        try session.publish(delivering)
        let deliveryBackup = try deliveryFile.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        let sessionBackup = try sessionFile.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        guard deliveryBackup == true, sessionBackup == true else {
            throw SessionFixtureError(message: "Session files must be excluded from device backup")
        }
        guard session.status(now: 103.5) == nil, FileManager.default.fileExists(atPath: deliveryFile.path) else {
            throw SessionFixtureError(message: "Borderline stale delivery should remain until 5s")
        }
        guard session.status(now: 105.5) == nil,
              !FileManager.default.fileExists(atPath: deliveryFile.path),
              FileManager.default.fileExists(atPath: sessionFile.path) else {
            throw SessionFixtureError(message: "Expired delivery past 5s should delete payload without deleting session.json")
        }

        try session.writeDelivery("draft", for: claim, expiresAt: 102.0)
        try session.publish(delivering)
        guard session.status(now: 99.0) == nil,
              !FileManager.default.fileExists(atPath: deliveryFile.path),
              FileManager.default.fileExists(atPath: sessionFile.path) else {
            throw SessionFixtureError(message: "Negative-age delivery should delete payload without deleting session.json")
        }

        let orphan = UUID()
        let orphanFile = directory.appendingPathComponent("delivery-\(orphan.uuidString).json")
        let resultStatus = KeyboardSession.Status(
            ticket: UUID(), updated: 100.0, phase: .result, delivery: nil, message: nil
        )
        try session.writeDelivery("orphan", for: orphan, expiresAt: 102.0)
        try session.publish(resultStatus)
        guard session.status(now: 103.5) == nil, FileManager.default.fileExists(atPath: orphanFile.path) else {
            throw SessionFixtureError(message: "Borderline orphan delivery in non-delivering state should remain until 5s")
        }
        guard session.status(now: 105.5) == nil, !FileManager.default.fileExists(atPath: orphanFile.path) else {
            throw SessionFixtureError(message: "Expired orphan delivery in non-delivering state was not swept")
        }

        let orphanClaimed = directory.appendingPathComponent("claimed-\(orphan.uuidString)-\(UUID().uuidString).json")
        try session.writeDelivery("orphan", for: orphan, expiresAt: 102.0)
        try FileManager.default.moveItem(at: orphanFile, to: orphanClaimed)
        try? FileManager.default.removeItem(at: sessionFile)
        guard session.status(now: 103.5) == nil, FileManager.default.fileExists(atPath: orphanClaimed.path) else {
            throw SessionFixtureError(message: "Borderline orphan without session.json should remain until 5s")
        }
        guard session.status(now: 105.5) == nil, !FileManager.default.fileExists(atPath: orphanClaimed.path) else {
            throw SessionFixtureError(message: "Expired orphan claimed file without session.json was not swept")
        }

        try session.writeDelivery("orphan", for: orphan, expiresAt: 102.0)
        guard session.status(now: 99.0) == nil, !FileManager.default.fileExists(atPath: orphanFile.path) else {
            throw SessionFixtureError(message: "Post-reboot orphan without session.json was not swept")
        }

        try session.writeDelivery("draft", for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 100.5) == "draft",
              session.takeDelivery(for: claim, now: 100.5) == nil,
              !FileManager.default.fileExists(atPath: deliveryFile.path),
              claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError(message: "takeDelivery did not consume payload once")
        }

        try session.writeDelivery("expired", for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 102.5) == nil,
              !FileManager.default.fileExists(atPath: deliveryFile.path),
              claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError(message: "takeDelivery returned an expired payload")
        }

        try session.writeDelivery("reboot", for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 99.0) == nil,
              !FileManager.default.fileExists(atPath: deliveryFile.path),
              claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError(message: "takeDelivery returned a post-reboot payload")
        }

        try session.writeDelivery("revoked", for: claim, expiresAt: 102.0)
        session.removeDelivery(for: claim)
        guard session.takeDelivery(for: claim, now: 100.5) == nil,
              claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError(message: "takeDelivery returned a revoked payload")
        }

        let activeStatus = KeyboardSession.Status(
            ticket: UUID(), updated: 105.0, phase: .ready, delivery: nil, message: nil
        )
        let staleClaimed = directory.appendingPathComponent("claimed-\(orphan.uuidString)-\(UUID().uuidString).json")
        try session.writeDelivery("stale-claimed", for: orphan, expiresAt: 102.0)
        try FileManager.default.moveItem(at: orphanFile, to: staleClaimed)
        try session.publish(activeStatus)
        guard session.status(now: 105.5) != nil, FileManager.default.fileExists(atPath: staleClaimed.path) else {
            throw SessionFixtureError(message: "Fresh status check should keep active session valid")
        }
        session.sweepExpiredDeliveries(now: 103.5)
        guard FileManager.default.fileExists(atPath: staleClaimed.path) else {
            throw SessionFixtureError(message: "Active sweep deleted borderline claimed file before 5s")
        }
        session.sweepExpiredDeliveries(now: 105.5)
        guard !FileManager.default.fileExists(atPath: staleClaimed.path),
              FileManager.default.fileExists(atPath: sessionFile.path) else {
            throw SessionFixtureError(message: "Active sweep did not remove expired claimed file")
        }

        let liveClaimed = directory.appendingPathComponent("claimed-\(claim.uuidString)-\(UUID().uuidString).json")
        try session.writeDelivery("discard-claimed", for: claim, expiresAt: 102.0)
        try FileManager.default.moveItem(at: deliveryFile, to: liveClaimed)
        session.removeDelivery(for: claim)
        guard FileManager.default.fileExists(atPath: liveClaimed.path) else {
            throw SessionFixtureError(message: "removeDelivery without includeClaimed should leave claimed file")
        }
        session.removeDelivery(for: claim, includeClaimed: true)
        guard !FileManager.default.fileExists(atPath: liveClaimed.path) else {
            throw SessionFixtureError(message: "removeDelivery(includeClaimed: true) did not delete claimed file")
        }

        let actions: [KeyboardSession.Command.Action] = [
            .start, .stop, .cancelRecording, .insert(claim), .completeInsertion(claim),
        ]
        for action in actions {
            let sent = KeyboardSession.Command(ticket: UUID(), action: action)
            try session.send(sent)
            guard let decoded = session.command(), decoded.ticket == sent.ticket,
                  actionsMatch(decoded.action, sent.action) else {
                throw SessionFixtureError(message: "Command round trip changed the ticket or action for \(action)")
            }
        }

        try session.publish(ready)
        try session.send(.init(ticket: ready.ticket, action: .cancelRecording))
        try session.writeDelivery("clear-queued", for: claim, expiresAt: 102.0)
        try FileManager.default.copyItem(at: deliveryFile, to: liveClaimed)
        try Data().write(to: directory.appendingPathComponent("keep.txt"))

        let seededFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let expectedFiles = [
            "session.json", "command.json", deliveryFile.lastPathComponent, liveClaimed.lastPathComponent,
        ]
        guard expectedFiles.allSatisfy(seededFiles.contains) else {
            throw SessionFixtureError(message: "Could not seed all four session files before clear()")
        }
        session.clear()
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard remaining == ["keep.txt"] else {
            throw SessionFixtureError(message: "clear() should leave only keep.txt, found \(remaining.sorted())")
        }
        print("Keyboard session fixture passed")
    }

    private static func actionsMatch(
        _ decoded: KeyboardSession.Command.Action, _ sent: KeyboardSession.Command.Action
    ) -> Bool {
        switch (decoded, sent) {
        case (.start, .start), (.stop, .stop), (.cancelRecording, .cancelRecording):
            return true
        case let (.insert(decodedClaim), .insert(sentClaim)),
             let (.completeInsertion(decodedClaim), .completeInsertion(sentClaim)):
            return decodedClaim == sentClaim
        default:
            return false
        }
    }

    private static func claimedFiles(in directory: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("claimed-") }
    }

    private struct SessionFixtureError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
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
