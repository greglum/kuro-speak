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
        try checkCompanionTextPreferences(in: temp)
        if offline { return }
        try await LocalSpeech.prepare()
        try await checkEmptyAndSilentRecordings(in: temp)
        let audio = URL(fileURLWithPath: CommandLine.arguments[1])
        let (transcript, partial) = try await LocalSpeech.transcribe(audio)
        let words = transcript.lowercased().split { !$0.isLetter }
        let expected = "review the blue and green changes in the swift project".split(separator: " ")
        // A clean run must not be marked partial: iOS makes partial text copy-only.
        guard words == expected, !partial else {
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
        let active = directory.appendingPathComponent("\(getpid())-\(UUID()).caf")
        try Data().write(to: abandoned)
        try Data().write(to: active)

        _ = DictationMicrophone(temporaryDirectory: temp)

        guard !manager.fileExists(atPath: abandoned.path), manager.fileExists(atPath: active.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
        print("Recording cleanup fixture passed")
    }

    private static func checkKeyboardSession(in temp: URL) throws {
        let fm = FileManager.default
        let directory = temp.appendingPathComponent("keyboard-session-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let session = KeyboardSession(container: directory)
        let sessionFile = directory.appendingPathComponent("session.json")
        let exists = { (url: URL) in fm.fileExists(atPath: url.path) }

        let ready = KeyboardSession.Status(
            ticket: UUID(), updated: 100.0, phase: .ready, delivery: nil, message: nil
        )
        try session.publish(ready)
        guard session.status(now: 100.5)?.ticket == ready.ticket else {
            throw SessionFixtureError("Fresh status was not returned")
        }
        guard session.status(now: 103.5) == nil else {
            throw SessionFixtureError("Stale status without delivery was returned")
        }

        let live = KeyboardSession.Status(
            ticket: UUID(), updated: KeyboardSession.monotonicNow(), phase: .ready, delivery: nil, message: nil
        )
        try session.publish(live)
        guard session.status()?.ticket == live.ticket else {
            throw SessionFixtureError("Live monotonic status() failed")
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
            throw SessionFixtureError("Session files must be excluded from device backup")
        }
        guard session.status(now: 103.5) == nil, exists(deliveryFile) else {
            throw SessionFixtureError("Borderline stale delivery should remain until 5s")
        }
        guard session.status(now: 105.5) == nil, !exists(deliveryFile), exists(sessionFile) else {
            throw SessionFixtureError("Expired delivery past 5s should delete payload without deleting session.json")
        }

        try session.writeDelivery("draft", for: claim, expiresAt: 102.0)
        try session.publish(delivering)
        guard session.status(now: 99.0) == nil, !exists(deliveryFile), exists(sessionFile) else {
            throw SessionFixtureError("Negative-age delivery should delete payload without deleting session.json")
        }

        let orphan = UUID()
        let orphanFile = directory.appendingPathComponent("delivery-\(orphan.uuidString).json")
        let resultStatus = KeyboardSession.Status(
            ticket: UUID(), updated: 100.0, phase: .result, delivery: nil, message: nil
        )
        try session.writeDelivery("orphan", for: orphan, expiresAt: 102.0)
        try session.publish(resultStatus)
        guard session.status(now: 103.5) == nil, exists(orphanFile) else {
            throw SessionFixtureError("Borderline orphan delivery in non-delivering state should remain until 5s")
        }
        guard session.status(now: 105.5) == nil, !exists(orphanFile) else {
            throw SessionFixtureError("Expired orphan delivery in non-delivering state was not swept")
        }

        let orphanClaimed = directory.appendingPathComponent("claimed-\(orphan.uuidString)-\(UUID().uuidString).json")
        try session.writeDelivery("orphan", for: orphan, expiresAt: 102.0)
        try fm.moveItem(at: orphanFile, to: orphanClaimed)
        try? fm.removeItem(at: sessionFile)
        guard session.status(now: 103.5) == nil, exists(orphanClaimed) else {
            throw SessionFixtureError("Borderline orphan without session.json should remain until 5s")
        }
        guard session.status(now: 105.5) == nil, !exists(orphanClaimed) else {
            throw SessionFixtureError("Expired orphan claimed file without session.json was not swept")
        }

        try session.writeDelivery("orphan", for: orphan, expiresAt: 102.0)
        guard session.status(now: 99.0) == nil, !exists(orphanFile) else {
            throw SessionFixtureError("Post-reboot orphan without session.json was not swept")
        }

        try session.writeDelivery("draft", for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 100.5) == "draft",
              session.takeDelivery(for: claim, now: 100.5) == nil,
              !exists(deliveryFile), claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError("takeDelivery did not consume payload once")
        }

        try session.writeDelivery("expired", for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 102.5) == nil,
              !exists(deliveryFile), claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError("takeDelivery returned an expired payload")
        }

        try session.writeDelivery("reboot", for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 99.0) == nil,
              !exists(deliveryFile), claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError("takeDelivery returned a post-reboot payload")
        }

        try session.writeDelivery("revoked", for: claim, expiresAt: 102.0)
        session.removeDelivery(for: claim)
        guard session.takeDelivery(for: claim, now: 100.5) == nil, claimedFiles(in: directory).isEmpty else {
            throw SessionFixtureError("takeDelivery returned a revoked payload")
        }

        let activeStatus = KeyboardSession.Status(
            ticket: UUID(), updated: 105.0, phase: .ready, delivery: nil, message: nil
        )
        let staleClaimed = directory.appendingPathComponent("claimed-\(orphan.uuidString)-\(UUID().uuidString).json")
        try session.writeDelivery("stale-claimed", for: orphan, expiresAt: 102.0)
        try fm.moveItem(at: orphanFile, to: staleClaimed)
        try session.publish(activeStatus)
        guard session.status(now: 105.5) != nil, exists(staleClaimed) else {
            throw SessionFixtureError("Fresh status check should keep active session valid")
        }
        session.sweepExpiredDeliveries(now: 103.5)
        guard exists(staleClaimed) else {
            throw SessionFixtureError("Active sweep deleted borderline claimed file before 5s")
        }
        session.sweepExpiredDeliveries(now: 105.5)
        guard !exists(staleClaimed), exists(sessionFile) else {
            throw SessionFixtureError("Active sweep did not remove expired claimed file")
        }

        let liveClaimed = directory.appendingPathComponent("claimed-\(claim.uuidString)-\(UUID().uuidString).json")
        try session.writeDelivery("discard-claimed", for: claim, expiresAt: 102.0)
        try fm.moveItem(at: deliveryFile, to: liveClaimed)
        session.removeDelivery(for: claim)
        guard exists(liveClaimed) else {
            throw SessionFixtureError("removeDelivery without includeClaimed should leave claimed file")
        }
        session.removeDelivery(for: claim, includeClaimed: true)
        guard !exists(liveClaimed) else {
            throw SessionFixtureError("removeDelivery(includeClaimed: true) did not delete claimed file")
        }

        let actions: [KeyboardSession.Command.Action] = [
            .start, .stop, .cancelRecording, .insert(claim), .completeInsertion(claim),
        ]
        for action in actions {
            let sent = KeyboardSession.Command(ticket: UUID(), action: action)
            try session.send(sent)
            guard let decoded = session.command(), decoded.ticket == sent.ticket,
                  actionsMatch(decoded.action, sent.action) else {
                throw SessionFixtureError("Command round trip changed the ticket or action for \(action)")
            }
        }
        let commandFile = directory.appendingPathComponent("command.json")
        let commandBackup = try commandFile.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        guard commandBackup == true else {
            throw SessionFixtureError("command.json must be excluded from device backup")
        }
        let strayTemps = try fm.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".tmp-") }
        guard strayTemps.isEmpty else {
            throw SessionFixtureError("Staging temporary files leaked: \(strayTemps)")
        }
        let missingDir = temp.appendingPathComponent("missing-\(UUID().uuidString)")
        var publishFailed = false
        do {
            try KeyboardSession(container: missingDir).publish(ready)
        } catch {
            publishFailed = true
        }
        guard publishFailed, !exists(missingDir) else {
            throw SessionFixtureError("Failed publish must throw without creating missing container directories")
        }

        let stagingFile = directory.appendingPathComponent(".tmp-\(UUID().uuidString)-delivery.json")
        try Data().write(to: stagingFile)
        session.sweepExpiredDeliveries()
        guard exists(stagingFile) else { throw SessionFixtureError("Sweep removed an in-progress staging file") }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: stagingFile.path)
        session.sweepExpiredDeliveries()
        guard !exists(stagingFile) else { throw SessionFixtureError("Sweep kept an abandoned staging file") }
        try session.publish(ready)
        try session.send(.init(ticket: ready.ticket, action: .cancelRecording))
        try session.writeDelivery("clear-queued", for: claim, expiresAt: 102.0)
        try fm.copyItem(at: deliveryFile, to: liveClaimed)
        try Data().write(to: stagingFile)
        try Data().write(to: directory.appendingPathComponent("keep.txt"))

        let seededFiles = try fm.contentsOfDirectory(atPath: directory.path)
        let expectedFiles = [
            "session.json", "command.json", deliveryFile.lastPathComponent,
            liveClaimed.lastPathComponent, stagingFile.lastPathComponent,
        ]
        guard expectedFiles.allSatisfy(seededFiles.contains) else {
            throw SessionFixtureError("Could not seed all five session files before clear()")
        }
        session.clear()
        let remaining = try fm.contentsOfDirectory(atPath: directory.path)
        guard remaining == ["keep.txt"] else {
            throw SessionFixtureError("clear() should leave only keep.txt, found \(remaining.sorted())")
        }
        print("Keyboard session fixture passed")
    }

    @MainActor
    private static func checkCompanionTextPreferences(in temp: URL) throws {
        let suite = "CheckLocalSpeech.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = CompanionTextPreferences(defaults: defaults)
        guard !initial.removeFillers, !initial.capitalizeSentences,
              initial.dictionaryRules.isEmpty, !initial.rulesLoadFailed else {
            throw SessionFixtureError("Companion text preferences must default to off and empty")
        }

        let corruptData = Data("{corrupt".utf8)
        defaults.set(corruptData, forKey: "kuroSpeak.dictionaryRules")
        let corruptRecovered = CompanionTextPreferences(defaults: defaults)
        guard corruptRecovered.dictionaryRules.isEmpty, corruptRecovered.rulesLoadFailed,
              defaults.data(forKey: "kuroSpeak.dictionaryRules") == corruptData else {
            throw SessionFixtureError("Corrupt dictionary rules JSON must fall back to empty without overwriting defaults")
        }

        let duplicateID = UUID()
        let duplicateRules: [TranscriptPolish.Rule] = [
            .init(id: duplicateID, trigger: "first", replacement: "one"),
            .init(id: duplicateID, trigger: "second", replacement: "two"),
        ]
        let duplicateData = try JSONEncoder().encode(duplicateRules)
        defaults.set(duplicateData, forKey: "kuroSpeak.dictionaryRules")
        let duplicateRecovered = CompanionTextPreferences(defaults: defaults)
        guard duplicateRecovered.dictionaryRules.isEmpty, duplicateRecovered.rulesLoadFailed,
              defaults.data(forKey: "kuroSpeak.dictionaryRules") == duplicateData else {
            throw SessionFixtureError("Duplicate-ID dictionary rules JSON must fall back to empty without overwriting defaults")
        }

        let oversizedRules: [TranscriptPolish.Rule] = [
            .init(trigger: "huge", replacement: String(repeating: "x", count: 256 * 1024 + 1)),
        ]
        let oversizedData = try JSONEncoder().encode(oversizedRules)
        guard oversizedData.count > 256 * 1024 else {
            throw SessionFixtureError("Oversized dictionary rules fixture must exceed 256 KiB")
        }
        defaults.set(oversizedData, forKey: "kuroSpeak.dictionaryRules")
        let oversizedRecovered = CompanionTextPreferences(defaults: defaults)
        guard oversizedRecovered.dictionaryRules.isEmpty, oversizedRecovered.rulesLoadFailed,
              defaults.data(forKey: "kuroSpeak.dictionaryRules") == oversizedData else {
            throw SessionFixtureError("Oversized dictionary rules JSON must fall back to empty without overwriting defaults")
        }

        oversizedRecovered.dictionaryRules = duplicateRules
        guard oversizedRecovered.dictionaryRules.isEmpty, oversizedRecovered.rulesLoadFailed,
              defaults.data(forKey: "kuroSpeak.dictionaryRules") == oversizedData else {
            throw SessionFixtureError("Assigning duplicate-ID rules must revert without overwriting stored data")
        }
        oversizedRecovered.dictionaryRules = oversizedRules
        guard oversizedRecovered.dictionaryRules.isEmpty, oversizedRecovered.rulesLoadFailed,
              defaults.data(forKey: "kuroSpeak.dictionaryRules") == oversizedData else {
            throw SessionFixtureError("Assigning oversized rules must revert without overwriting stored data")
        }

        let rules: [TranscriptPolish.Rule] = [
            .init(trigger: "kuro", replacement: "Kuro Speak", caseSensitive: false),
            .init(trigger: "sig", replacement: "Best,\nGreg.", isSnippet: true),
        ]
        corruptRecovered.removeFillers = true
        corruptRecovered.capitalizeSentences = true
        corruptRecovered.dictionaryRules = rules
        guard !corruptRecovered.rulesLoadFailed else {
            throw SessionFixtureError("Saving valid rules must clear rulesLoadFailed")
        }
        let validData = defaults.data(forKey: "kuroSpeak.dictionaryRules")

        corruptRecovered.dictionaryRules = oversizedRules
        guard corruptRecovered.dictionaryRules == rules, !corruptRecovered.rulesLoadFailed,
              defaults.data(forKey: "kuroSpeak.dictionaryRules") == validData else {
            throw SessionFixtureError("Assigning oversized rules after valid save must revert to prior rules")
        }

        let reloaded = CompanionTextPreferences(defaults: defaults)
        guard reloaded.removeFillers, reloaded.capitalizeSentences,
              reloaded.dictionaryRules == rules, !reloaded.rulesLoadFailed else {
            throw SessionFixtureError("Companion text preferences did not round-trip through UserDefaults")
        }

        guard let polished = reloaded.polish("um, kuro works. sig") else {
            throw SessionFixtureError("Expected non-empty polished transcript")
        }
        let expected = "Kuro Speak works. Best,\nGreg."
        guard polished == expected else {
            throw SessionFixtureError("Expected \(expected.debugDescription), got \(polished.debugDescription)")
        }

        let directory = temp.appendingPathComponent("companion-polish-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let session = KeyboardSession(container: directory)
        let claim = UUID()
        try session.writeDelivery(polished, for: claim, expiresAt: 102.0)
        guard session.takeDelivery(for: claim, now: 100.5) == expected else {
            throw SessionFixtureError("Keyboard delivery changed polished transcript")
        }

        reloaded.dictionaryRules = [.init(trigger: "blank", replacement: "   ")]
        guard reloaded.polish("Um.") == nil, reloaded.polish("blank") == nil else {
            throw SessionFixtureError("Empty-after-polish transcripts must return nil")
        }
        print("Companion text preferences fixture passed")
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
        let errorDescription: String?
        init(_ message: String) { self.errorDescription = message }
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
            let text = try await LocalSpeech.transcribe(url).text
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
