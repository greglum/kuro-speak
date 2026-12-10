import SwiftUI

@MainActor
struct DictionaryRulesSettings: View {
    @Bindable var settings: MacSettings
    @FocusState private var focusedField: RuleField?
    @State private var sample = ""

    var body: some View {
        Form {
            Section("Transcript Cleanup") {
                Toggle("Remove filler words (English only)", isOn: $settings.removeFillers)
                Toggle("Capitalize sentences", isOn: $settings.capitalizeSentences)
                Toggle("Experimental on-device AI cleanup", isOn: $settings.experimentalAICleanupEnabled)
                Label(
                    TranscriptRewriter.isAvailable ? "On-device model available." : "On-device model unavailable on this Mac.",
                    systemImage: TranscriptRewriter.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption).foregroundStyle(TranscriptRewriter.isAvailable ? KuroDesign.successTint : KuroDesign.warningTint)
                Text("Zero-cloud: runs strictly on-device. Adjusts only punctuation and capitalization while preserving every word, number, path, and identifier. Skipped when dictating into a terminal.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Custom Vocabulary & Snippets") {
                if settings.rulesLoadFailed {
                    Label("Stored rules could not be loaded. Adding or editing a rule will replace the saved data.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(KuroDesign.warningTint)
                }
                if settings.dictionaryRules.isEmpty {
                    Text("No custom vocabulary or snippet rules yet.").foregroundStyle(.secondary)
                }
                ForEach(settings.dictionaryRules) { rule in
                    dictionaryRuleRow(rule)
                }
                Button("Add Rule") {
                    let rule = TranscriptPolish.Rule(trigger: "", replacement: "")
                    settings.dictionaryRules.append(rule)
                    // The new row has to exist before it can take focus.
                    Task { focusedField = .trigger(rule.id) }
                }
            }
            Section("Try Your Rules") {
                TextField("Sample phrase", text: $sample)
                if !sample.isEmpty {
                    LabeledContent("Result") {
                        Text(TranscriptPolish.apply(String(sample.prefix(500)), options: .init(
                            rules: settings.dictionaryRules,
                            removeFillers: settings.removeFillers && settings.localeIdentifier.hasPrefix("en"),
                            capitalizeSentences: settings.capitalizeSentences
                        ))).textSelection(.enabled)
                    }
                }
                Text("Shows your rules and cleanup on typed text. AI cleanup is not included.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func dictionaryRuleRow(_ rule: TranscriptPolish.Rule) -> some View {
        let label = rule.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: $settings.dictionaryRules.field(\.enabled, ofRule: rule.id, default: true))
                    .labelsHidden()
                    .accessibilityLabel(label.isEmpty ? "Enable rule" : "Enable \(label)")
                TextField("Spoken trigger", text: $settings.dictionaryRules.field(\.trigger, ofRule: rule.id, default: ""), prompt: Text("Spoken trigger"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Spoken trigger")
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .trigger(rule.id))
                replacementField(for: rule)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .replacement(rule.id))
                Button(role: .destructive) {
                    let id = rule.id
                    if focusedField == .trigger(id) || focusedField == .replacement(id) {
                        focusedField = nil
                    }
                    settings.dictionaryRules.removeAll { $0.id == id }
                    announceForVoiceOver("Rule deleted")
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(label.isEmpty ? "Delete empty rule" : "Delete rule \(label)")
            }
            HStack(spacing: 16) {
                Toggle("Multiline snippet", isOn: $settings.dictionaryRules.snippet(ofRule: rule.id, focus: $focusedField))
                    .accessibilityLabel(label.isEmpty ? "Multiline snippet" : "Multiline snippet for \(label)")
                Toggle("Case sensitive", isOn: $settings.dictionaryRules.field(\.caseSensitive, ofRule: rule.id, default: false))
                    .accessibilityLabel(label.isEmpty ? "Case sensitive" : "Case sensitive for \(label)")
            }
            .font(.caption)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func replacementField(for rule: TranscriptPolish.Rule) -> some View {
        let base = $settings.dictionaryRules.field(\.replacement, ofRule: rule.id, default: "")
        if rule.isSnippet {
            TextField("Replacement", text: base, prompt: Text("Replacement"), axis: .vertical)
                .lineLimit(2...5)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Replacement")
        } else {
            TextField("Replacement", text: base.singleLine, prompt: Text("Replacement"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Replacement")
        }
    }
}
