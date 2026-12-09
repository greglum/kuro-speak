import SwiftUI

@MainActor
struct DictionaryRulesSettings: View {
    private enum RuleField: Hashable {
        case trigger(UUID)
        case replacement(UUID)
    }

    @Bindable var settings: MacSettings
    @FocusState private var focusedField: RuleField?

    var body: some View {
        Form {
            Section("Transcript Cleanup") {
                Toggle("Remove filler words", isOn: $settings.removeFillers)
                Toggle("Capitalize sentences", isOn: $settings.capitalizeSentences)
                Toggle("Experimental on-device AI cleanup", isOn: $settings.experimentalAICleanupEnabled)
                Label(
                    TranscriptRewriter.isAvailable ? "On-device model available." : "On-device model unavailable on this Mac.",
                    systemImage: TranscriptRewriter.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption).foregroundStyle(TranscriptRewriter.isAvailable ? KuroDesign.successTint : KuroDesign.warningTint)
                Text("Zero-cloud: runs strictly on-device. Adjusts only punctuation and capitalization while preserving every word, number, path, and identifier.")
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
                    settings.dictionaryRules.append(TranscriptPolish.Rule(trigger: "", replacement: ""))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func dictionaryRuleRow(_ rule: TranscriptPolish.Rule) -> some View {
        let label = rule.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: binding(for: rule.id, keyPath: \.enabled, default: true))
                    .labelsHidden()
                    .accessibilityLabel(label.isEmpty ? "Enable rule" : "Enable \(label)")
                TextField("Spoken trigger", text: binding(for: rule.id, keyPath: \.trigger, default: ""), prompt: Text("Spoken trigger"))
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
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(label.isEmpty ? "Delete empty rule" : "Delete rule \(label)")
            }
            HStack(spacing: 16) {
                Toggle("Multiline snippet", isOn: snippetBinding(for: rule.id))
                    .accessibilityLabel(label.isEmpty ? "Multiline snippet" : "Multiline snippet for \(label)")
                Toggle("Case sensitive", isOn: binding(for: rule.id, keyPath: \.caseSensitive, default: false))
                    .accessibilityLabel(label.isEmpty ? "Case sensitive" : "Case sensitive for \(label)")
            }
            .font(.caption)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func replacementField(for rule: TranscriptPolish.Rule) -> some View {
        let base = binding(for: rule.id, keyPath: \.replacement, default: "")
        if rule.isSnippet {
            TextField("Replacement", text: base, prompt: Text("Replacement"), axis: .vertical)
                .lineLimit(2...5)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Replacement")
        } else {
            let text = Binding(
                get: { base.wrappedValue },
                set: { base.wrappedValue = Self.singleLine($0) }
            )
            TextField("Replacement", text: text, prompt: Text("Replacement"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Replacement")
        }
    }

    private func snippetBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: {
                settings.dictionaryRules.first { $0.id == id }?.isSnippet ?? false
            },
            set: { newValue in
                guard let index = settings.dictionaryRules.firstIndex(where: { $0.id == id }),
                      settings.dictionaryRules[index].isSnippet != newValue else { return }
                if focusedField == .replacement(id) {
                    focusedField = nil
                }
                var updated = settings.dictionaryRules[index]
                updated.isSnippet = newValue
                if !newValue {
                    updated.replacement = Self.singleLine(updated.replacement)
                }
                settings.dictionaryRules[index] = updated
            }
        )
    }

    private func binding<Value: Equatable>(
        for id: UUID,
        keyPath: WritableKeyPath<TranscriptPolish.Rule, Value>,
        default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: {
                settings.dictionaryRules.first { $0.id == id }?[keyPath: keyPath] ?? fallback
            },
            set: { newValue in
                guard let index = settings.dictionaryRules.firstIndex(where: { $0.id == id }),
                      settings.dictionaryRules[index][keyPath: keyPath] != newValue else { return }
                settings.dictionaryRules[index][keyPath: keyPath] = newValue
            }
        )
    }

    private static func singleLine(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
    }
}
