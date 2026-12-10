import Shelfwake
import SwiftUI

struct CompanionTextSettingsView: View {
    @Bindable var preferences: CompanionTextPreferences
    @FocusState private var focusedField: RuleField?
    @State private var sample = ""

    var body: some View {
        Form {
            Section("Transcript Cleanup") {
                Toggle("Remove filler words", isOn: $preferences.removeFillers)
                Toggle("Capitalize sentences", isOn: $preferences.capitalizeSentences)
                Text("Cleanup runs on-device before display, copy, or keyboard insertion and stays local to this app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Custom Vocabulary & Snippets") {
                if preferences.rulesLoadFailed {
                    Label(
                        "Stored rules could not be loaded. Adding or editing a rule will replace the saved data.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(Color.shelfwake.warning)
                }
                if preferences.dictionaryRules.isEmpty {
                    Text("No custom vocabulary or snippet rules yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(preferences.dictionaryRules) { rule in
                    ruleRow(rule)
                }
                .onDelete(perform: deleteRules)
                Button("Add Rule") {
                    let rule = TranscriptPolish.Rule(trigger: "", replacement: "")
                    preferences.dictionaryRules.append(rule)
                    // The new row has to exist before it can take focus.
                    Task { focusedField = .trigger(rule.id) }
                }
            }

            Section("Try Your Rules") {
                TextField("Sample phrase", text: $sample)
                if !sample.isEmpty {
                    LabeledContent("Result") {
                        Text(TranscriptPolish.apply(String(sample.prefix(500)), options: preferences.polishOptions))
                            .textSelection(.enabled)
                    }
                }
                Text("Shows your rules and cleanup on typed text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Text & Dictionary")
    }

    private func ruleRow(_ rule: TranscriptPolish.Rule) -> some View {
        let label = rule.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Spoken trigger", text: $preferences.dictionaryRules.field(\.trigger, ofRule: rule.id, default: ""))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .trigger(rule.id))
                    replacementField(for: rule)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .replacement(rule.id))
                }
                Button(role: .destructive) {
                    deleteRule(id: rule.id)
                } label: {
                    Image(systemName: "trash")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(label.isEmpty ? "Delete empty rule" : "Delete rule \(label)")
            }
            Toggle(
                label.isEmpty ? "Enable rule" : "Enable \(label)",
                isOn: $preferences.dictionaryRules.field(\.enabled, ofRule: rule.id, default: true)
            )
            .font(.subheadline)
            Toggle("Multiline snippet", isOn: $preferences.dictionaryRules.snippet(ofRule: rule.id, focus: $focusedField))
                .font(.subheadline)
                .accessibilityLabel(label.isEmpty ? "Multiline snippet" : "Multiline snippet for \(label)")
            Toggle("Case sensitive", isOn: $preferences.dictionaryRules.field(\.caseSensitive, ofRule: rule.id, default: false))
                .font(.subheadline)
                .accessibilityLabel(label.isEmpty ? "Case sensitive" : "Case sensitive for \(label)")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func replacementField(for rule: TranscriptPolish.Rule) -> some View {
        let text = $preferences.dictionaryRules.field(\.replacement, ofRule: rule.id, default: "")
        if rule.isSnippet {
            TextField("Replacement", text: text, axis: .vertical)
                .lineLimit(2...5)
        } else {
            TextField("Replacement", text: text.singleLine)
        }
    }

    private func deleteRules(at offsets: IndexSet) {
        let deletedIDs = Set(offsets.compactMap { offset in
            preferences.dictionaryRules.indices.contains(offset) ? preferences.dictionaryRules[offset].id : nil
        })
        if case let .trigger(id) = focusedField, deletedIDs.contains(id) {
            focusedField = nil
        } else if case let .replacement(id) = focusedField, deletedIDs.contains(id) {
            focusedField = nil
        }
        preferences.dictionaryRules.remove(atOffsets: offsets)
    }

    private func deleteRule(id: UUID) {
        if focusedField == .trigger(id) || focusedField == .replacement(id) {
            focusedField = nil
        }
        preferences.dictionaryRules.removeAll { $0.id == id }
    }
}
