import Foundation
import Observation

/// User preferences for on-device transcript cleanup and custom vocabulary rules in the iOS companion app.
/// Persisted in companion `UserDefaults.standard` under `kuroSpeak.*` keys.
@MainActor
@Observable
final class CompanionTextPreferences {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var revertingRules = false
    private(set) var rulesLoadFailed = false

    var removeFillers: Bool {
        didSet { store(removeFillers, "removeFillers") }
    }

    var capitalizeSentences: Bool {
        didSet { store(capitalizeSentences, "capitalizeSentences") }
    }

    var dictionaryRules: [TranscriptPolish.Rule] {
        didSet {
            guard !revertingRules else { return }
            guard let data = TranscriptPolish.encodeRules(dictionaryRules) else {
                revertingRules = true
                dictionaryRules = oldValue
                revertingRules = false
                return
            }
            rulesLoadFailed = false
            store(data, "dictionaryRules")
        }
    }

    var polishOptions: TranscriptPolish.Options {
        TranscriptPolish.Options(
            rules: dictionaryRules,
            removeFillers: removeFillers,
            capitalizeSentences: capitalizeSentences
        )
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func read<Value>(_ name: String, _ fallback: Value) -> Value {
            defaults.object(forKey: "kuroSpeak.\(name)") as? Value ?? fallback
        }
        removeFillers = read("removeFillers", false)
        capitalizeSentences = read("capitalizeSentences", false)
        let stored = TranscriptPolish.decodeStoredRules(defaults.data(forKey: "kuroSpeak.dictionaryRules"))
        dictionaryRules = stored.rules
        rulesLoadFailed = stored.failed
    }

    func polish(_ raw: String) -> String? {
        let result = TranscriptPolish.apply(raw, options: polishOptions)
        return result.isEmpty ? nil : result
    }

    private func store(_ value: Any?, _ name: String) {
        defaults.set(value, forKey: "kuroSpeak.\(name)")
    }
}
