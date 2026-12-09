import AppKit
import Carbon
import CoreAudio
import Foundation
import Shelfwake
import SwiftUI
import Synchronization

private struct FixtureFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class PasteboardReadProbe: NSObject, NSPasteboardItemDataProvider {
    private let readCount = Mutex(0)
    var reads: Int { readCount.withLock { $0 } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        readCount.withLock { $0 += 1 }
        item.setData(Data("fixture".utf8), forType: type)
    }
}

@MainActor
@main struct CheckMacDesktop {
    static func main() async throws {
        _ = NSApplication.shared
        try checkSettings()
        try checkDesignTokens()
        try checkInputFallback()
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

    private static func require(_ condition: Bool, _ message: String) throws {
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

        for (mode, milliseconds, expected) in [(DictationTriggerMode.hold, 249, false), (.hold, 250, true), (.toggle, 500, false)] {
            try require(HoldReleasePolicy.shouldFinishOnRelease(mode: mode, heldFor: .milliseconds(milliseconds)) == expected,
                        "Unexpected release decision for \(mode) at \(milliseconds) ms")
        }
    }

    private static func checkRewrite() throws {
        let original = "do not change src/main.swift"
        try require(RewriteGuard.accept(original: original, rewritten: "Do not change src/main.swift."), "Accept punctuation and casing cleanup")
        try require(!RewriteGuard.accept(original: original, rewritten: "Do change src/main.swift."), "Reject dropped negation")
        try require(!RewriteGuard.accept(original: original, rewritten: "Do not change src/Main.swift."), "Preserve technical token casing")
        try require(
            RewriteGuard.accept(original: "use KuroSpeak now", rewritten: "Use KuroSpeak now.", customVocabulary: ["KuroSpeak"]),
            "Accept preserved custom vocabulary"
        )
        try require(
            !RewriteGuard.accept(original: "use KuroSpeak now", rewritten: "Use kurospeak now.", customVocabulary: ["KuroSpeak"]),
            "Reject modified custom vocabulary"
        )
        try require(
            !RewriteGuard.accept(original: "open https://example.com/a_b", rewritten: "Open HTTPS://example.com/a_b."),
            "Preserve verbatim URL tokens"
        )
        try require(
            RewriteGuard.accept(original: "call parseJSON first", rewritten: "Call parseJSON first."),
            "Accept preserved camelCase identifier"
        )
        try require(
            !RewriteGuard.accept(original: "call parseJSON first", rewritten: "Call parsejson first."),
            "Reject changed camelCase identifier"
        )
        try require(!RewriteGuard.accept(original: "hello", rewritten: "   \n"), "Reject whitespace-only candidate")
    }

    private static func checkClipboard() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        for identifier in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"] {
            guard case .skippedProtected = try captureLazyItem(identifier, on: pasteboard) else {
                throw FixtureFailure(message: "Protected type was not skipped: \(identifier)")
            }
        }
        for identifier in ["public.tiff", "public.png", "com.apple.pasteboard.promised-file-url"] {
            guard case .skippedUnsupportedOrOversized = try captureLazyItem(identifier, on: pasteboard) else {
                throw FixtureFailure(message: "Unsupported type was not skipped: \(identifier)")
            }
        }

        let maxTotalBytes = 8
        let sizeFixtureItems = try ["12345678", "9", "123456789"].map { text in
            let item = NSPasteboardItem()
            try require(item.setData(Data(text.utf8), forType: .string), "Could not prepare clipboard size fixture")
            return item
        }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        try require(pasteboard.writeObjects(sizeFixtureItems), "Could not write clipboard size fixture")
        guard let sizeItems = pasteboard.pasteboardItems, sizeItems.count == 3 else {
            throw FixtureFailure(message: "Could not read the three clipboard size fixture items")
        }
        guard case .captured = ClipboardSnapshot.capture(items: [sizeItems[0]], maxTotalBytes: maxTotalBytes) else {
            throw FixtureFailure(message: "Clipboard capture should accept a payload at the byte limit")
        }
        guard case .skippedUnsupportedOrOversized = ClipboardSnapshot.capture(items: [sizeItems[2]], maxTotalBytes: maxTotalBytes) else {
            throw FixtureFailure(message: "Clipboard capture should skip a single item over the byte limit")
        }
        guard case .skippedUnsupportedOrOversized = ClipboardSnapshot.capture(items: Array(sizeItems.prefix(2)), maxTotalBytes: maxTotalBytes) else {
            throw FixtureFailure(message: "Clipboard capture should skip items that together exceed the byte limit")
        }

        let payloads: [(NSPasteboard.PasteboardType, String)] = [
            (.string, "Original fixture"), (.rtf, #"{\rtf1 Fixture}"#),
            (.html, "<p>Fixture</p>"), (.URL, "https://example.invalid/fixture"),
        ]
        let item = NSPasteboardItem()
        for (type, value) in payloads {
            try require(item.setData(Data(value.utf8), forType: type), "Could not prepare \(type.rawValue)")
        }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        try require(pasteboard.writeObjects([item]), "Could not write rich clipboard fixture")
        guard case let .captured(snapshot) = ClipboardRestore.captureIfSafe(from: pasteboard) else {
            throw FixtureFailure(message: "Supported clipboard data was not captured")
        }

        let originalCount = pasteboard.changeCount
        try require(ClipboardRestore.copyExplicit("New clipboard content", to: pasteboard), "Could not replace fixture clipboard")
        try require(!ClipboardRestore.restore(snapshot, to: pasteboard, expectedChangeCount: originalCount), "Restore must skip if the clipboard changed")
        try require(pasteboard.string(forType: .string) == "New clipboard content", "Skipped restore must preserve current clipboard data")
        try require(ClipboardRestore.restore(snapshot, to: pasteboard, expectedChangeCount: pasteboard.changeCount), "Could not restore rich clipboard fixture")
        try checkPayloads(payloads, on: pasteboard)

        let options = InsertionTarget.DeliveryOptions(restoreClipboard: true, restoreDelayMs: 20)
        var posted: [String] = []
        var sawTransient = true
        for text in ["First dictation", "Second dictation"] {
            let outcome = InsertionTarget.deliverViaPasteboard(
                text, options: options, pasteboard: pasteboard, postPaste: {
                    if pasteboard.data(forType: .init("org.nspasteboard.TransientType")) == nil { sawTransient = false }
                    posted.append(pasteboard.string(forType: .string) ?? "")
                }
            )
            try require(outcome == .pasteRequested, "Expected scripted paste request for \(text)")
        }
        try require(sawTransient && posted == ["First dictation", "Second dictation"], "Each paste should see its own transient dictation")
        try await waitUntil("Overlapping pastes did not restore the original clipboard") {
            pasteboard.string(forType: .string) == payloads[0].1
        }
        try checkPayloads(payloads, on: pasteboard)

        var unfocusedPosted = false
        let unfocusedOutcome = InsertionTarget.deliverViaPasteboard(
            "Unfocused draft",
            options: options,
            pasteboard: pasteboard,
            isDestinationFocused: { false },
            postPaste: { unfocusedPosted = true }
        )
        try require(
            unfocusedOutcome == .clipboardOnly && !unfocusedPosted && pasteboard.string(forType: .string) == "Unfocused draft",
            "Lost destination focus must return clipboardOnly without posting Cmd-V"
        )

        try require(ClipboardRestore.copyExplicit("Before external override", to: pasteboard), "Could not seed override fixture")
        try require(
            InsertionTarget.deliverViaPasteboard(
                "Dictation before external copy",
                options: InsertionTarget.DeliveryOptions(restoreClipboard: true, restoreDelayMs: 60),
                pasteboard: pasteboard
            ) == .pasteRequested,
            "Expected scripted paste before external override"
        )
        try require(ClipboardRestore.copyExplicit("User override", to: pasteboard), "Could not simulate user clipboard write")
        try await Task.sleep(for: .milliseconds(100))
        try require(
            pasteboard.string(forType: .string) == "User override",
            "Pending restore timer must not overwrite an external clipboard write"
        )

        try require(ClipboardRestore.copyExplicit("Keep me", to: pasteboard), "Could not seed self-restore fixture")
        try require(
            InsertionTarget.deliverViaPasteboard(
                "Dictation 1",
                options: InsertionTarget.DeliveryOptions(restoreClipboard: true, restoreDelayMs: 30),
                pasteboard: pasteboard
            ) == .pasteRequested,
            "Expected scripted paste request before self-restore"
        )
        let countDuringDictation2 = pasteboard.changeCount
        try await waitUntil("Self-restore timer did not restore clipboard") {
            pasteboard.string(forType: .string) == "Keep me"
        }
        try require(
            InsertionTarget.isClipboardUnchanged(
                initialChangeCount: countDuringDictation2,
                currentChangeCount: pasteboard.changeCount,
                pasteboardName: pasteboard.name
            ),
            "Self-triggered clipboard restore must not trip clipboardChanged for the next dictation"
        )
        try require(ClipboardRestore.copyExplicit("External write", to: pasteboard), "Could not write external change")
        try require(
            !InsertionTarget.isClipboardUnchanged(
                initialChangeCount: countDuringDictation2,
                currentChangeCount: pasteboard.changeCount,
                pasteboardName: pasteboard.name
            ),
            "External clipboard write after self-restore must still trip clipboardChanged"
        )
    }

    private static func captureLazyItem(_ identifier: String, on pasteboard: NSPasteboard) throws -> ClipboardSnapshotResult {
        let item = NSPasteboardItem()
        let probe = PasteboardReadProbe()
        try require(item.setDataProvider(probe, forTypes: [.string, .init(identifier)]), "Could not prepare lazy type \(identifier)")
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        try require(pasteboard.writeObjects([item]), "Could not write lazy clipboard fixture")
        let result = ClipboardRestore.captureIfSafe(from: pasteboard)
        try require(probe.reads == 0, "Capture requested data before rejecting \(identifier)")
        _ = pasteboard.data(forType: .string)
        try require(probe.reads == 1, "Lazy data probe did not observe a direct read")
        return result
    }

    private static func checkPayloads(_ payloads: [(NSPasteboard.PasteboardType, String)], on pasteboard: NSPasteboard) throws {
        for (type, value) in payloads {
            try require(pasteboard.data(forType: type) == Data(value.utf8), "Restore changed \(type.rawValue) bytes")
        }
    }

    private static func waitUntil(_ message: String, condition: () -> Bool) async throws {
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
            _ = try DictationHotKey(shortcut: DictationShortcut(keyCode: UInt32(kVK_Escape), carbonModifiers: 0), onPress: {})
        } catch {
            invalidThrew = true
        }
        try require(invalidThrew, "DictationHotKey must reject invalid shortcut")
        let session = MacDictationSession()
        session.tearDown()
        try require(!session.isCaptureActive, "MacDictationSession.tearDown() must leave capture inactive")
    }
}
