import AppKit
import Carbon
import Foundation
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
        try checkHistory()
        try checkShortcuts()
        try checkRewrite()
        try await checkClipboard()
        try await checkHUD()
        try checkWindowHost()
        try checkPermissionMonitor()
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
        try require(settings.triggerModeRawValue == "toggle", "Invalid stored trigger mode should fall back to toggle")
        try require(settings.clipboardRestoreDelayMs == 200, "Stored delay should clamp to 200 ms")
        try require(!settings.saveHistoryToDisk && !settings.experimentalAICleanupEnabled, "Privacy opt-ins must default off")

        settings.triggerModeRawValue = "hold"
        settings.triggerModeRawValue = "invalid"
        try require(settings.triggerModeRawValue == "toggle", "Invalid trigger assignment should fall back to toggle")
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
        for text in ["First dictation", "Second dictation"] {
            let outcome = InsertionTarget.deliverViaPasteboard(
                text, options: options, pasteboard: pasteboard, postPaste: {
                    posted.append(pasteboard.string(forType: .string) ?? "")
                }
            )
            try require(outcome == .pasteRequested, "Expected scripted paste request for \(text)")
        }
        try require(posted == ["First dictation", "Second dictation"], "Each paste should see its own dictation")
        try await waitUntil("Overlapping pastes did not restore the original clipboard") {
            pasteboard.string(forType: .string) == payloads[0].1
        }
        try checkPayloads(payloads, on: pasteboard)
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

    private static func checkHUD() async throws {
        var controller: DictationHUDController? = DictationHUDController(
            deliveredAutoHide: .milliseconds(20), errorAutoHide: .milliseconds(20)
        )
        weak let weakController = controller
        for level: Float in [.nan, .infinity, -.infinity] {
            controller?.update(.recording(elapsedSeconds: 1, limitSeconds: 10, level: level,
                                          livePreview: "", showLivePreview: false, escapeCancelAvailable: false))
        }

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
    }

    private static func checkPermissionMonitor() throws {
        var monitor: PermissionMonitor? = PermissionMonitor()
        weak let weakMonitor = monitor
        monitor?.startMonitoring()
        monitor?.stopMonitoring()
        monitor?.startMonitoring()
        monitor = nil
        try require(weakMonitor == nil, "Permission monitor did not deallocate while monitoring")
    }
}
