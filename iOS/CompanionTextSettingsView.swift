import Shelfwake
import SwiftUI

struct CompanionTextSettingsView: View {
    private enum RuleField: Hashable {
        case trigger(UUID)
        case replacement(UUID)
    }

    @Bindable var preferences: CompanionTextPreferences
    @FocusState private var focusedField: RuleField?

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
                    preferences.dictionaryRules.append(TranscriptPolish.Rule(trigger: "", replacement: ""))
                }
            }
        }
        .navigationTitle("Text & Dictionary")
    }

    private func ruleRow(_ rule: TranscriptPolish.Rule) -> some View {
        let label = rule.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Spoken trigger", text: binding(for: rule.id, keyPath: \.trigger, default: ""))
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
                isOn: binding(for: rule.id, keyPath: \.enabled, default: true)
            )
            .font(.subheadline)
            Toggle("Multiline snippet", isOn: isSnippetBinding(for: rule.id))
                .font(.subheadline)
                .accessibilityLabel(label.isEmpty ? "Multiline snippet" : "Multiline snippet for \(label)")
            Toggle("Case sensitive", isOn: binding(for: rule.id, keyPath: \.caseSensitive, default: false))
                .font(.subheadline)
                .accessibilityLabel(label.isEmpty ? "Case sensitive" : "Case sensitive for \(label)")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func replacementField(for rule: TranscriptPolish.Rule) -> some View {
        let rawBinding = binding(for: rule.id, keyPath: \.replacement, default: "")
        let text = rule.isSnippet ? rawBinding : Binding(
            get: { rawBinding.wrappedValue },
            set: { rawBinding.wrappedValue = Self.singleLine($0) }
        )
        if rule.isSnippet {
            TextField("Replacement", text: text, axis: .vertical)
                .lineLimit(2...5)
        } else {
            TextField("Replacement", text: text)
        }
    }

    private func isSnippetBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: {
                preferences.dictionaryRules.first { $0.id == id }?.isSnippet ?? false
            },
            set: { newValue in
                guard let index = preferences.dictionaryRules.firstIndex(where: { $0.id == id }),
                      preferences.dictionaryRules[index].isSnippet != newValue else { return }
                if focusedField == .replacement(id) {
                    focusedField = nil
                }
                if !newValue {
                    let sanitized = Self.singleLine(preferences.dictionaryRules[index].replacement)
                    var updated = preferences.dictionaryRules[index]
                    updated.isSnippet = false
                    updated.replacement = sanitized
                    preferences.dictionaryRules[index] = updated
                } else {
                    preferences.dictionaryRules[index].isSnippet = true
                }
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
                preferences.dictionaryRules.first { $0.id == id }?[keyPath: keyPath] ?? fallback
            },
            set: { newValue in
                guard let index = preferences.dictionaryRules.firstIndex(where: { $0.id == id }),
                      preferences.dictionaryRules[index][keyPath: keyPath] != newValue else { return }
                preferences.dictionaryRules[index][keyPath: keyPath] = newValue
            }
        )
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

    private static func singleLine(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
    }
}
