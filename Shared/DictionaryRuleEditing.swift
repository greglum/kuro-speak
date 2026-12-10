import SwiftUI

// Dictionary-rule editing shared by the Mac and iOS settings views. Each view keeps its own rows and controls.

enum RuleField: Hashable {
    case trigger(UUID)
    case replacement(UUID)
}

@MainActor
extension Binding where Value == [TranscriptPolish.Rule] {
    /// One field of the rule with `id`. Writes only when the value changes.
    func field<Field: Equatable>(
        _ keyPath: WritableKeyPath<TranscriptPolish.Rule, Field>,
        ofRule id: UUID,
        default fallback: Field
    ) -> Binding<Field> {
        Binding<Field>(
            get: {
                wrappedValue.first { $0.id == id }?[keyPath: keyPath] ?? fallback
            },
            set: { newValue in
                guard let index = wrappedValue.firstIndex(where: { $0.id == id }),
                      wrappedValue[index][keyPath: keyPath] != newValue else { return }
                wrappedValue[index][keyPath: keyPath] = newValue
            }
        )
    }

    /// The multiline-snippet toggle. Releases replacement focus before the field changes shape,
    /// and flattens newlines when a snippet becomes a single-line rule.
    func snippet(ofRule id: UUID, focus: FocusState<RuleField?>.Binding) -> Binding<Bool> {
        Binding<Bool>(
            get: {
                wrappedValue.first { $0.id == id }?.isSnippet ?? false
            },
            set: { newValue in
                guard let index = wrappedValue.firstIndex(where: { $0.id == id }),
                      wrappedValue[index].isSnippet != newValue else { return }
                if focus.wrappedValue == .replacement(id) {
                    focus.wrappedValue = nil
                }
                var updated = wrappedValue[index]
                updated.isSnippet = newValue
                if !newValue {
                    updated.replacement = flattened(updated.replacement)
                }
                wrappedValue[index] = updated
            }
        )
    }
}

@MainActor
extension Binding where Value == String {
    /// Turns typed or pasted newlines into spaces.
    var singleLine: Binding<String> {
        Binding(
            get: { wrappedValue },
            set: { wrappedValue = flattened($0) }
        )
    }
}

private func flattened(_ text: String) -> String {
    text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
}
