import Carbon
import Foundation
import Observation
import ServiceManagement

struct DictionaryRule: Sendable, Codable, Equatable, Identifiable {
    var id: UUID
    var trigger: String
    var replacement: String
    var caseSensitive: Bool
    var isSnippet: Bool
    var enabled: Bool

    init(
        id: UUID = UUID(), trigger: String, replacement: String,
        caseSensitive: Bool = false, isSnippet: Bool = false, enabled: Bool = true
    ) {
        self.id = id
        self.trigger = trigger
        self.replacement = replacement
        self.caseSensitive = caseSensitive
        self.isSnippet = isSnippet
        self.enabled = enabled
    }
}

/// User preferences for the Mac app, persisted in `UserDefaults` under `kuroSpeak.*` keys.
/// Every setting is written through on change. Defaults favor privacy: nothing is saved to
/// disk and the experimental AI cleanup is off until the user opts in.
@MainActor @Observable
final class MacSettings {
    static let triggerModes = ["toggle", "hold"]
    static let clipboardRestoreDelayRange = 200...2000

    @ObservationIgnored private let defaults: UserDefaults

    var shortcutKeyCode: UInt32 {
        didSet { store(Int(shortcutKeyCode), "shortcutKeyCode") }
    }
    var shortcutModifiers: UInt32 {
        didSet { store(Int(shortcutModifiers), "shortcutModifiers") }
    }
    /// Either "toggle" or "hold". Any other value falls back to "toggle".
    var triggerModeRawValue: String {
        didSet {
            if !Self.triggerModes.contains(triggerModeRawValue) {
                triggerModeRawValue = "toggle"
            }
            store(triggerModeRawValue, "triggerMode")
        }
    }
    var localeIdentifier: String {
        didSet { store(localeIdentifier, "localeIdentifier") }
    }
    /// `nil` means the system default input device.
    var preferredInputDeviceUID: String? {
        didSet { store(preferredInputDeviceUID, "preferredInputDeviceUID") }
    }
    var removeFillers: Bool {
        didSet { store(removeFillers, "removeFillers") }
    }
    var capitalizeSentences: Bool {
        didSet { store(capitalizeSentences, "capitalizeSentences") }
    }
    var showLivePreviewInHUD: Bool {
        didSet { store(showLivePreviewInHUD, "showLivePreviewInHUD") }
    }
    var restoreClipboardAfterPaste: Bool {
        didSet { store(restoreClipboardAfterPaste, "restoreClipboardAfterPaste") }
    }
    /// Clamped to `clipboardRestoreDelayRange`.
    var clipboardRestoreDelayMs: Int {
        didSet {
            let clamped = Self.clamp(clipboardRestoreDelayMs)
            if clamped != clipboardRestoreDelayMs { clipboardRestoreDelayMs = clamped }
            store(clamped, "clipboardRestoreDelayMs")
        }
    }
    var saveHistoryToDisk: Bool {
        didSet { store(saveHistoryToDisk, "saveHistoryToDisk") }
    }
    /// Opt-in. Uses the on-device language model to fix punctuation and casing only.
    var experimentalAICleanupEnabled: Bool {
        didSet { store(experimentalAICleanupEnabled, "experimentalAICleanupEnabled") }
    }
    var onboardingCompleted: Bool {
        didSet { store(onboardingCompleted, "onboardingCompleted") }
    }
    var dictionaryRules: [DictionaryRule] {
        didSet { store(try? JSONEncoder().encode(dictionaryRules), "dictionaryRules") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func read<Value>(_ name: String, _ fallback: Value) -> Value {
            defaults.object(forKey: "kuroSpeak.\(name)") as? Value ?? fallback
        }
        shortcutKeyCode = UInt32(clamping: read("shortcutKeyCode", Int(kVK_Space)))
        shortcutModifiers = UInt32(clamping: read("shortcutModifiers", controlKey | shiftKey))
        let mode: String = read("triggerMode", "toggle")
        triggerModeRawValue = Self.triggerModes.contains(mode) ? mode : "toggle"
        localeIdentifier = read("localeIdentifier", "en_US")
        preferredInputDeviceUID = defaults.string(forKey: "kuroSpeak.preferredInputDeviceUID")
        removeFillers = read("removeFillers", false)
        capitalizeSentences = read("capitalizeSentences", false)
        showLivePreviewInHUD = read("showLivePreviewInHUD", false)
        restoreClipboardAfterPaste = read("restoreClipboardAfterPaste", true)
        clipboardRestoreDelayMs = Self.clamp(read("clipboardRestoreDelayMs", 500))
        saveHistoryToDisk = read("saveHistoryToDisk", false)
        experimentalAICleanupEnabled = read("experimentalAICleanupEnabled", false)
        onboardingCompleted = read("onboardingCompleted", false)
        dictionaryRules = (defaults.data(forKey: "kuroSpeak.dictionaryRules"))
            .flatMap { try? JSONDecoder().decode([DictionaryRule].self, from: $0) } ?? []
    }

    var launchAtLoginEnabled: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    private func store(_ value: Any?, _ name: String) {
        defaults.set(value, forKey: "kuroSpeak.\(name)")
    }

    private static func clamp(_ value: Int) -> Int {
        min(max(value, clipboardRestoreDelayRange.lowerBound), clipboardRestoreDelayRange.upperBound)
    }
}
