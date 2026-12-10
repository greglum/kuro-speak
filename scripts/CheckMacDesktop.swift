import AppKit
import AVFoundation
import Carbon
import CoreAudio
import Foundation
import Shelfwake
import Speech
import SwiftUI

struct FixtureFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
@main struct CheckMacDesktop {
    static func main() async throws {
        _ = NSApplication.shared
        try checkSettings()
        try checkDesignTokens()
        try checkInputFallback()
        try await checkMultichannelDownmix()
        try checkHistory()
        try checkShortcuts()
        try checkRewrite()
        try await checkClipboard()
        try await checkHUD()
        try checkWindowHost()
        try checkPermissionMonitor()
        try checkDictationRecoveryAndShortcuts()
        print("Mac desktop offline fixtures passed")
    }

    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw FixtureFailure(message: message) }
    }

    private static func checkSettings() throws {
        let suite = "CheckMacDesktop.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw FixtureFailure(message: "Could not create a fixture defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("{".utf8), forKey: "kuroSpeak.dictionaryRules")
        defaults.set("invalid", forKey: "kuroSpeak.triggerMode")
        defaults.set(10, forKey: "kuroSpeak.clipboardRestoreDelayMs")

        let settings = MacSettings(defaults: defaults)
        try require(settings.dictionaryRules.isEmpty, "Corrupt dictionary should fall back to no rules")
        try require(settings.rulesLoadFailed, "Corrupt dictionary load should flag rulesLoadFailed")
        try require(defaults.data(forKey: "kuroSpeak.dictionaryRules") == Data("{".utf8), "Corrupt dictionary load must leave stored data untouched")
        try require(settings.triggerModeRawValue == "toggle", "Invalid stored trigger mode should fall back to toggle")
        try require(settings.clipboardRestoreDelayMs == 200, "Stored delay should clamp to 200 ms")
        try require(!settings.saveHistoryToDisk && !settings.experimentalAICleanupEnabled, "Privacy opt-ins must default off")

        let duplicateID = UUID()
        let duplicateData = try JSONEncoder().encode([
            TranscriptPolish.Rule(id: duplicateID, trigger: "first", replacement: "one"),
            TranscriptPolish.Rule(id: duplicateID, trigger: "second", replacement: "two"),
        ])
        defaults.set(duplicateData, forKey: "kuroSpeak.dictionaryRules")
        let duplicateLoad = MacSettings(defaults: defaults)
        try require(duplicateLoad.dictionaryRules.isEmpty, "Duplicate-ID dictionary rules JSON must fall back to empty")
        try require(duplicateLoad.rulesLoadFailed, "Duplicate-ID dictionary load should flag rulesLoadFailed")
        try require(defaults.data(forKey: "kuroSpeak.dictionaryRules") == duplicateData, "Duplicate-ID load must leave stored dictionary data unchanged")

        let oversizedData = try JSONEncoder().encode([
            TranscriptPolish.Rule(trigger: "huge", replacement: String(repeating: "x", count: 256 * 1024 + 1)),
        ])
        try require(oversizedData.count > 256 * 1024, "Oversized dictionary rules fixture must exceed 256 KiB")
        defaults.set(oversizedData, forKey: "kuroSpeak.dictionaryRules")
        let oversizedLoad = MacSettings(defaults: defaults)
        try require(oversizedLoad.dictionaryRules.isEmpty, "Oversized dictionary rules JSON must fall back to empty")
        try require(oversizedLoad.rulesLoadFailed, "Oversized dictionary load should flag rulesLoadFailed")
        try require(defaults.data(forKey: "kuroSpeak.dictionaryRules") == oversizedData, "Oversized load must leave stored dictionary data unchanged")

        oversizedLoad.dictionaryRules = [
            TranscriptPolish.Rule(id: duplicateID, trigger: "dup1", replacement: "one"),
            TranscriptPolish.Rule(id: duplicateID, trigger: "dup2", replacement: "two"),
        ]
        try require(oversizedLoad.dictionaryRules.isEmpty, "Duplicate-ID rule assignment must revert to prior empty rules")
        try require(oversizedLoad.rulesLoadFailed, "Rejected duplicate-ID rule assignment must preserve rulesLoadFailed")
        try require(defaults.data(forKey: "kuroSpeak.dictionaryRules") == oversizedData, "Rejected duplicate-ID assignment must leave stored data untouched")

        oversizedLoad.dictionaryRules = [
            TranscriptPolish.Rule(trigger: "too-big", replacement: String(repeating: "y", count: 256 * 1024 + 1)),
        ]
        try require(oversizedLoad.dictionaryRules.isEmpty, "Oversized rule assignment must revert to prior empty rules")
        try require(oversizedLoad.rulesLoadFailed, "Rejected oversized rule assignment must preserve rulesLoadFailed")
        try require(defaults.data(forKey: "kuroSpeak.dictionaryRules") == oversizedData, "Rejected oversized assignment must leave stored data untouched")

        let legacyID = UUID()
        let legacyJSON = #"[{"id":"\#(legacyID.uuidString)","trigger":"legacy","replacement":"Legacy Value","caseSensitive":true,"isSnippet":false,"enabled":true}]"#
        defaults.set(Data(legacyJSON.utf8), forKey: "kuroSpeak.dictionaryRules")
        let legacy = MacSettings(defaults: defaults)
        try require(!legacy.rulesLoadFailed, "Valid 6-key legacy JSON must not flag rulesLoadFailed")
        try require(
            legacy.dictionaryRules == [
                TranscriptPolish.Rule(id: legacyID, trigger: "legacy", replacement: "Legacy Value", caseSensitive: true, isSnippet: false, enabled: true),
            ],
            "6-key legacy JSON must decode with exact fields"
        )

        settings.triggerModeRawValue = "hold"
        try require(settings.triggerMode == .hold, "triggerMode should reflect hold")
        settings.triggerModeRawValue = "invalid"
        try require(settings.triggerModeRawValue == "toggle" && settings.triggerMode == .toggle, "Invalid trigger assignment should fall back to toggle")
        let rule = TranscriptPolish.Rule(
            trigger: "ks", replacement: "Kuro Speak", caseSensitive: true, isSnippet: true, enabled: false
        )
        settings.dictionaryRules = [rule]
        try require(!settings.rulesLoadFailed, "Saving valid dictionary rules must clear rulesLoadFailed")
        let savedData = defaults.data(forKey: "kuroSpeak.dictionaryRules")
        let reloaded = MacSettings(defaults: defaults)
        try require(reloaded.dictionaryRules == [rule] && !reloaded.rulesLoadFailed, "Stored dictionary rules must round-trip cleanly")
        settings.dictionaryRules = [
            TranscriptPolish.Rule(trigger: "huge-write", replacement: String(repeating: "z", count: 256 * 1024 + 1)),
        ]
        try require(settings.dictionaryRules == [rule] && !settings.rulesLoadFailed, "Oversized rule assignment must revert to last valid rules")
        try require(defaults.data(forKey: "kuroSpeak.dictionaryRules") == savedData, "Oversized rule assignment must leave valid stored JSON untouched")
        for (delay, expected) in [(10, 200), (99_999, 2000)] {
            settings.clipboardRestoreDelayMs = delay
            try require(settings.clipboardRestoreDelayMs == expected, "Assigned delay should clamp to \(expected) ms")
            try require(defaults.integer(forKey: "kuroSpeak.clipboardRestoreDelayMs") == expected, "Store the clamped delay")
        }
    }

    private static func checkHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = directory.appendingPathComponent("history.json")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: directory) }

        let history = DictationHistory(maxEntries: 2, storageDirectory: directory)
        for index in 0..<3 {
            history.record(DictationHistoryEntry(
                id: UUID(), timestamp: Date(timeIntervalSince1970: Double(index)),
                text: "Fixture \(index)", localeIdentifier: "en_US", destinationApp: nil, outcomeLabel: "Delivered"
            ))
        }
        try require(!history.diskPersistenceEnabled && !manager.fileExists(atPath: file.path), "Default history must stay in memory")
        try require(history.entries.map(\.text) == ["Fixture 2", "Fixture 1"], "Keep only the newest maxEntries records")

        history.setDiskPersistenceEnabled(true)
        for (url, mode) in [(directory, 0o700), (file, 0o600)] {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            try require((attributes[.posixPermissions] as? NSNumber)?.intValue == mode, "Unexpected permissions on \(url.lastPathComponent)")
            let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            try require(values.isExcludedFromBackup == true, "Exclude \(url.lastPathComponent) from backup")
        }
        let leftoverTemps = try manager.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".history-") }
        try require(leftoverTemps.isEmpty, "History persist must not leave temporary files behind")

        if let lastID = history.entries.first?.id {
            history.remove(id: lastID)
            try require(manager.fileExists(atPath: file.path), "Removing one entry must keep remaining entries on disk")
        }
        if let finalID = history.entries.first?.id {
            history.remove(id: finalID)
            try require(!manager.fileExists(atPath: file.path), "Removing the final entry must delete history.json")
        }

        let clearedEntry = DictationHistoryEntry(
            id: UUID(), timestamp: .now, text: "To clear", localeIdentifier: "en_US", destinationApp: nil, outcomeLabel: "Delivered"
        )
        history.record(clearedEntry)
        try require(manager.fileExists(atPath: file.path), "Recording while persistence is on must write history.json")
        history.clear()
        try require(!manager.fileExists(atPath: file.path), "clear() must delete history.json")

        let corruptRecovery = DictationHistory(maxEntries: 2, storageDirectory: directory)
        let inMemoryEntry = DictationHistoryEntry(
            id: UUID(), timestamp: .now, text: "Keep in memory", localeIdentifier: "en_US", destinationApp: nil, outcomeLabel: "Delivered"
        )
        corruptRecovery.record(inMemoryEntry)
        try Data("{".utf8).write(to: file, options: .atomic)
        corruptRecovery.setDiskPersistenceEnabled(true)
        try require(corruptRecovery.entries == [inMemoryEntry], "Corrupt history.json must not drop in-memory entries")

        let freshHistory = DictationHistory(storageDirectory: directory)
        try require(!freshHistory.diskPersistenceEnabled, "Fresh history should start with persistence off")
        freshHistory.setDiskPersistenceEnabled(false)
        try require(!manager.fileExists(atPath: file.path), "Disabling persistence must delete a stale history file")
    }

    private static func checkShortcuts() throws {
        let control = UInt32(controlKey)
        let oversized = DictationShortcut(keyCode: 70_000, carbonModifiers: control)
        try require(!oversized.isValid && oversized.displayString == "⌃Key 70000", "Oversized shortcut must have a safe display fallback")

        for code in [0x80, kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_CapsLock,
                     kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl, kVK_Function] {
            try require(!DictationShortcut(keyCode: UInt32(code), carbonModifiers: control).isValid, "Invalid shortcut recognized: \(code)")
        }
        try require(!DictationShortcut(keyCode: UInt32(kVK_Escape), carbonModifiers: 0).isValid, "Bare Escape must be invalid")
        try require(!DictationShortcut(keyCode: UInt32(kVK_Space), carbonModifiers: control | UInt32(alphaLock)).isValid, "Alpha lock must be invalid")

        for (mode, releasedAt, expected) in [(DictationTriggerMode.hold, 30.249, false), (.hold, 30.25, true), (.toggle, 30.5, false)] {
            try require(HoldReleasePolicy.shouldFinishOnRelease(mode: mode, pressedAt: 30, releasedAt: releasedAt) == expected,
                        "Unexpected release decision for \(mode) at event time \(releasedAt)")
        }
    }

    private static func checkRewrite() throws {
        let source = "do not change src/main.swift"
        let cases: [(String, String, [String], Bool)] = [
            (source, "Do not change src/main.swift.", [], true), (source, "Do change src/main.swift.", [], false),
            (source, "Do not change src/Main.swift.", [], false), ("open https://example.com/a_b", "Open HTTPS://example.com/a_b.", [], false),
            ("use KuroSpeak now", "Use KuroSpeak now.", ["KuroSpeak"], true), ("use KuroSpeak now", "Use kurospeak now.", ["KuroSpeak"], false),
            ("call parseJSON first", "Call parsejson first.", [], false), ("hello", "   \n", [], false),
            ("hello world how are you", "Hello world, how are you?", [], true), ("say hello world.", "Say \"hello world.\"", [], true),
            ("git push --force", "Git push force.", [], false), ("git push --force", "Git push ---force.", [], false),
            ("it was -5 degrees", "It was 5 degrees.", [], false), ("it was –5 degrees", "It was 5 degrees", [], false),
            ("5%", "5", [], false), ("I paid 5", "I paid $5.", [], false), ("open main.swift", "Open Main.swift.", [], false), ("add #urgent", "Add urgent.", [], false), ("use c++ or c", "Use C or c++.", [], false), ("git add .", "git add", [], false),
            ("open /tmp/..", "Open /tmp/.", [], false), ("git commit -m \"hello world\"", "git commit -m hello world", [], false),
            ("open /tmp/O’Neil.txt", "Open /tmp/O'Neil.txt.", [], false), ("open example.com/K", "Open example.com/\u{212A}.", [], false),
            ("do it now", "Do IT now.", [], false), ("I met alice at Alice Springs", "I met Alice at alice Springs.", ["Alice"], false),
            ("if ready:\n    run()", "If ready run.", [], false), ("hello world", "Hello\nworld.", [], false),
            ("well, I’ll go", "Well, I ll go.", [], false), ("please re-sign", "Please re sign.", [], false),
            ("a well-known fix", "A well-known fix.", [], true), ("well... maybe", "Well… maybe.", [], true),
            ("wait — really?", "Wait, really?", [], true), ("wait—really?", "Wait, really?", [], true),
            ("¿cómo estás?", "¿Cómo estás?", [], true), ("i don’t know", "I don't know.", [], true), ("git add .", "git add !", [], false),
            ("it was —5 degrees", "It was 5 degrees.", [], false), ("echo \"a b\"", "echo \"a\" b\"", [], false),
        ]
        for (original, rewritten, vocabulary, expected) in cases {
            try require(
                RewriteGuard.accept(original: original, rewritten: rewritten, customVocabulary: vocabulary) == expected,
                "Unexpected rewrite decision: \(original.debugDescription) -> \(rewritten.debugDescription)"
            )
        }
    }

    static func waitUntil(_ message: String, condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !condition() {
            try require(clock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func checkDesignTokens() throws {
        let palette = ShelfwakePalette.oceanic
        let liveTokens: [(String, Color, KeyPath<ShelfwakeModeValues, ShelfwakeRGB>)] = [
            ("primaryTint", KuroDesign.primaryTint, \.primary),
            ("primaryForeground", KuroDesign.primaryForeground, \.primaryForeground),
            ("successTint", KuroDesign.successTint, \.success),
            ("warningTint", KuroDesign.warningTint, \.warning),
            ("errorTint", KuroDesign.errorTint, \.danger),
            ("errorForeground", KuroDesign.errorForeground, \.dangerForeground),
        ]
        func sample(_ color: Color, _ name: NSAppearance.Name) throws -> ShelfwakeRGB {
            guard let appearance = NSAppearance(named: name) else {
                throw FixtureFailure(message: "Missing appearance \(name.rawValue)")
            }
            let nsColor = NSColor(color)
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = nsColor.usingColorSpace(.sRGB)
            }
            guard let srgb = resolved else {
                throw FixtureFailure(message: "Could not resolve color under \(name.rawValue)")
            }
            return (Double(srgb.redComponent), Double(srgb.greenComponent), Double(srgb.blueComponent))
        }
        func differs(_ a: ShelfwakeRGB, _ b: ShelfwakeRGB) -> Bool {
            abs(a.red - b.red) > 0.01 || abs(a.green - b.green) > 0.01 || abs(a.blue - b.blue) > 0.01
        }
        func matches(_ a: ShelfwakeRGB, _ b: ShelfwakeRGB) -> Bool {
            abs(a.red - b.red) <= 0.01 && abs(a.green - b.green) <= 0.01 && abs(a.blue - b.blue) <= 0.01
        }
        let systemHC = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for (name, color, keyPath) in liveTokens {
            let light = try sample(color, .aqua)
            let dark = try sample(color, .darkAqua)
            try require(differs(light, dark), "\(name) should differ between light and dark")
            let expectedLight = palette.values(dark: false, highContrast: systemHC)[keyPath: keyPath]
            let expectedDark = palette.values(dark: true, highContrast: systemHC)[keyPath: keyPath]
            try require(matches(light, expectedLight), "\(name) did not match oceanic light token")
            try require(matches(dark, expectedDark), "\(name) did not match oceanic dark token")
        }
        let modeChecks: [(String, KeyPath<ShelfwakeModeValues, ShelfwakeRGB>)] = [
            ("primary", \.primary), ("ring", \.ring), ("success", \.success),
            ("warning", \.warning), ("danger", \.danger),
        ]
        for (name, keyPath) in modeChecks {
            let light = palette.values(dark: false, highContrast: false)[keyPath: keyPath]
            let dark = palette.values(dark: true, highContrast: false)[keyPath: keyPath]
            let lightHC = palette.values(dark: false, highContrast: true)[keyPath: keyPath]
            let darkHC = palette.values(dark: true, highContrast: true)[keyPath: keyPath]
            try require(differs(light, dark), "Shelfwake \(name) should differ between light and dark")
            try require(differs(light, lightHC), "Shelfwake \(name) should differ in light high contrast")
            try require(differs(dark, darkHC), "Shelfwake \(name) should differ in dark high contrast")
        }
    }

    private static func checkInputFallback() throws {
        let cases: [(String?, AudioDeviceID?, OSStatus?, Bool)] = [
            (nil, nil, nil, false), ("", nil, nil, false), ("mic", 42, noErr, false),
            ("gone", nil, nil, true), ("mic", 42, nil, true), ("mic", 42, -50, true),
        ]
        for (uid, device, status, expected) in cases {
            let actual = AudioInputDevices.preferredInputUnavailable(uid: uid, deviceID: device, bindStatus: status)
            try require(actual == expected, "Fallback notice for uid \(uid ?? "nil") status \(status.map(String.init) ?? "nil") should be \(expected)")
        }
    }

    private static func checkMultichannelDownmix() async throws {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
              let stereoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false),
              let layout4 = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4),
              let interleavedInt16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true),
              let stereoBuf = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: 4096),
              let int16Buf = AVAudioPCMBuffer(pcmFormat: interleavedInt16, frameCapacity: 4096),
              let safetyBuf = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: 4) else {
            throw FixtureFailure(message: "Could not allocate downmix fixture buffers")
        }
        let discrete4 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout4)
        guard let discreteBuf = AVAudioPCMBuffer(pcmFormat: discrete4, frameCapacity: 4096) else {
            throw FixtureFailure(message: "Could not allocate 4-channel discrete buffer")
        }
        func runFeed(_ buffer: AVAudioPCMBuffer) async throws -> Float {
            let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
            var feed = PCMFeed(format: target, continuation: cont)
            try feed.append(buffer)
            try feed.flush()
            cont.finish()
            var peak: Float = 0
            for await input in stream {
                let outBuffer = input.buffer
                withExtendedLifetime(outBuffer) {
                    guard let ch = outBuffer.int16ChannelData?[0] else { return }
                    for i in 0..<Int(outBuffer.frameLength) { peak = max(peak, Float(abs(Int32(ch[i]))) / 32768.0) }
                }
            }
            return peak
        }
        for (buf, chCount) in [(stereoBuf, 2), (discreteBuf, 4)] {
            buf.frameLength = 4096
            guard let ptrs = buf.floatChannelData else { throw FixtureFailure(message: "Missing float channels") }
            for ch in 0..<chCount {
                for f in 0..<4096 { ptrs[ch][f] = ch == 1 ? 0.8 * sin(Float(f) * 2 * .pi * 440 / 48_000) : 0 }
            }
        }
        let stereoPeak = try await runFeed(stereoBuf)
        try require(stereoPeak > 0.25 && stereoPeak <= 0.6, "Stereo ch2-only peak \(stereoPeak) out of expected range")
        let discretePeak = try await runFeed(discreteBuf)
        try require(discretePeak > 0.12 && discretePeak <= 0.35, "4ch discrete ch2-only peak \(discretePeak) out of expected range")
        int16Buf.frameLength = 4096
        guard let i16 = int16Buf.int16ChannelData?[0] else { throw FixtureFailure(message: "Missing Int16 samples") }
        for f in 0..<4096 { i16[f * 2] = 0; i16[f * 2 + 1] = 16_384 }
        let i16Peak = try await runFeed(int16Buf)
        try require(i16Peak > 0.15, "Interleaved Int16 ch2-only peak \(i16Peak) too low")
        safetyBuf.frameLength = 4
        guard let sPtr = safetyBuf.floatChannelData else { throw FixtureFailure(message: "Missing safety float channels") }
        sPtr[0][0] = 1.0; sPtr[1][0] = 1.0
        sPtr[0][1] = .nan; sPtr[1][1] = 0.5
        sPtr[0][2] = .greatestFiniteMagnitude; sPtr[1][2] = .greatestFiniteMagnitude
        sPtr[0][3] = -2.0; sPtr[1][3] = -2.0
        guard let mixed = PCMFeed.monoDownmix(safetyBuf), let out = mixed.floatChannelData?[0] else {
            throw FixtureFailure(message: "Safety monoDownmix returned nil")
        }
        try require(abs(out[0] - 1.0) < 0.01 && out[1].isFinite && abs(out[1] - 0.25) < 0.01
                        && out[2] == 1.0 && out[3] == -1.0,
                    "Safety downmix unexpected output: [\(out[0]), \(out[1]), \(out[2]), \(out[3])]")
    }

    private static func checkHUD() async throws {
        var controller: DictationHUDController? = DictationHUDController(
            deliveredAutoHide: .milliseconds(20), errorAutoHide: .milliseconds(20)
        )
        weak let weakController = controller
        for level: Float in [.nan, .infinity, -.infinity] {
            controller?.update(.recording(elapsedSeconds: 1, limitSeconds: 10, level: level,
                                          livePreview: "", showLivePreview: false, escapeCancelAvailable: false))
        }
        let noticePhase = DictationHUDState.Phase.recording(
            elapsedSeconds: 1, limitSeconds: 10, level: 0, livePreview: "", showLivePreview: false,
            escapeCancelAvailable: false, inputNotice: MacDictationSession.fallbackInputNotice
        )
        try require(noticePhase.usesExpandedWidth, "Default-microphone notice should widen the HUD")
        controller?.update(noticePhase)

        controller?.update(.delivered(message: "Delivered"))
        try require(controller?.isVisible == true, "Delivered HUD should be visible immediately")
        try await waitUntil("Delivered HUD did not auto-hide") {
            controller?.currentPhase == .hidden && controller?.isVisible == false
        }

        controller?.update(.error(message: "Fixture error"))
        await Task.yield()
        let phase = DictationHUDState.Phase.transcribing(message: "Transcribing")
        controller?.update(phase)
        try await Task.sleep(for: .milliseconds(100))
        try require(controller?.currentPhase == phase && controller?.isVisible == true, "Error timer hid a later HUD phase")
        controller?.update(.error(message: "Fixture teardown"))
        controller = nil
        try require(weakController == nil, "HUD did not deallocate with an auto-hide pending")
    }

    private static func checkWindowHost() throws {
        let host = MacWindowHost()
        defer { host.closeAll() }
        let title = "Desktop fixture window \(UUID())"
        let size = NSSize(width: 240, height: 120)
        host.present(id: "fixture", title: title, size: size) { Text("First") }
        guard let window = NSApplication.shared.windows.first(where: { $0.title == title }) else {
            throw FixtureFailure(message: "Window host did not create a fixture window")
        }
        let controller = window.contentViewController
        try require(controller != nil && window.delegate != nil, "Window host did not attach content and delegate")
        host.present(id: "fixture", title: title, size: size, resizable: true) { Text("Second") }
        let matches = NSApplication.shared.windows.filter { $0.title == title }
        try require(matches.count == 1 && matches.first === window && window.contentViewController === controller,
                    "Repeated presentation must reuse the window and its content controller")
        try require(window.styleMask.contains(.resizable), "Reused window did not update its style")
        window.close()
        try require(window.delegate == nil && window.contentViewController == nil, "Closing must detach the delegate and content controller")

        let onboardingTitle = "Onboarding fixture window \(UUID())"
        let onboardingSuite = "CheckMacDesktop.onboarding.\(UUID())"
        guard let onboardingDefaults = UserDefaults(suiteName: onboardingSuite) else {
            throw FixtureFailure(message: "Could not create an onboarding fixture defaults suite")
        }
        defer { onboardingDefaults.removePersistentDomain(forName: onboardingSuite) }
        host.present(id: "onboarding-fixture", title: onboardingTitle, size: OnboardingView.windowSize) {
            OnboardingView(settings: MacSettings(defaults: onboardingDefaults), permissions: PermissionMonitor()) {}
        }
        guard let onboardingWindow = NSApplication.shared.windows.first(where: { $0.title == onboardingTitle }) else {
            throw FixtureFailure(message: "Window host did not create an onboarding fixture window")
        }
        try require(
            onboardingWindow.contentLayoutRect.size == OnboardingView.windowSize,
            "Onboarding window content size \(onboardingWindow.contentLayoutRect.size) clips OnboardingView \(OnboardingView.windowSize)"
        )
    }

    private static func checkPermissionMonitor() throws {
        var monitor: PermissionMonitor? = PermissionMonitor()
        weak let weakMonitor = monitor
        monitor?.startMonitoring()
        monitor?.startMonitoring()
        try require(monitor?.isMonitoring == true, "Permission monitor did not start")
        monitor?.stopMonitoring()
        try require(monitor?.isMonitoring == true, "Permission monitor stopped while a second window was still monitoring")
        monitor?.stopMonitoring()
        try require(monitor?.isMonitoring == false, "Permission monitor stayed active after final stop")
        monitor?.stopMonitoring()
        monitor?.startMonitoring()
        monitor?.startMonitoring()
        monitor?.stopAllMonitoring()
        try require(monitor?.isMonitoring == false, "stopAllMonitoring must stop regardless of active window count")
        monitor?.startMonitoring()
        monitor = nil
        try require(weakMonitor == nil, "Permission monitor did not deallocate while monitoring")
    }

    private static func checkDictationRecoveryAndShortcuts() throws {
        let failedRecoveryCopy = MacDictation.resolveExplicitCopy(
            copied: false, clearRecovery: true, pendingText: "Draft", currentStatus: "Focus changed"
        )
        try require(
            !failedRecoveryCopy.clearPending
                && failedRecoveryCopy.hudPhase == .recovery(status: failedRecoveryCopy.announcement, preview: "Draft"),
            "Failed recovery copy must keep recovery HUD visible"
        )
        let historyDuringRecovery = MacDictation.resolveExplicitCopy(
            copied: true, clearRecovery: false, pendingText: "Draft", currentStatus: "Focus changed"
        )
        try require(
            !historyDuringRecovery.clearPending && historyDuringRecovery.status == "Focus changed"
                && historyDuringRecovery.hudPhase == .recovery(status: "Focus changed", preview: "Draft"),
            "History copy must not overwrite active recovery HUD"
        )
        let clearedRecovery = MacDictation.resolveExplicitCopy(
            copied: true, clearRecovery: true, pendingText: "Draft", currentStatus: "Focus changed"
        )
        try require(
            clearedRecovery.clearPending && clearedRecovery.hudPhase == .delivered(message: "Copied"),
            "Successful recovery copy must clear pending transcript and show Copied HUD"
        )
        let historyIdle = MacDictation.resolveExplicitCopy(
            copied: true, clearRecovery: false, pendingText: nil, currentStatus: "Ready"
        )
        try require(
            !historyIdle.clearPending && historyIdle.hudPhase == .delivered(message: "Copied"),
            "Idle history copy must show Copied HUD"
        )
        var invalidThrew = false
        do {
            _ = try DictationHotKey(shortcut: DictationShortcut(keyCode: UInt32(kVK_Escape), carbonModifiers: 0), onPress: { _ in })
        } catch {
            invalidThrew = true
        }
        try require(invalidThrew, "DictationHotKey must reject invalid shortcut")
        let session = MacDictationSession()
        session.tearDown()
        try require(!session.isCaptureActive, "MacDictationSession.tearDown() must leave capture inactive")
    }
}
