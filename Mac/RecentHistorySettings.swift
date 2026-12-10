import SwiftUI

struct RecentHistorySettings: View {
    let history: DictationHistory
    @Binding var search: String
    let onCopy: @MainActor (String) -> Void

    var body: some View {
        Section("Recent History") {
            HStack {
                TextField("Search history", text: $search)
                Button("Clear All", role: .destructive) { history.clear(); announceForVoiceOver("Recent dictations cleared") }.disabled(history.entries.isEmpty)
                    .accessibilityLabel("Clear all history")
            }
            if filteredHistory.isEmpty {
                Text(history.entries.isEmpty ? "No dictations recorded yet." : "No matching entries.").foregroundStyle(.secondary)
            } else {
                ForEach(filteredHistory) { historyEntryRow($0) }
            }
            Text("Keeps the \(history.maxEntries) most recent dictations.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func historyEntryRow(_ entry: DictationHistoryEntry) -> some View {
        // Seconds keep the button labels apart when two dictations share a minute.
        let summary = entry.timestamp.formatted(date: .abbreviated, time: .standard)
        return VStack(alignment: .leading, spacing: 4) {
            Text(entry.text).lineLimit(3)
            HStack(spacing: 8) {
                Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                Text(entry.localeIdentifier)
                if let app = entry.destinationApp, !app.isEmpty { Text(app) }
                Text(entry.outcomeLabel)
                Spacer()
                Button("Copy") { onCopy(entry.text) }
                    .accessibilityLabel("Copy dictation from \(summary)")
                Button("Delete", role: .destructive) { history.remove(id: entry.id); announceForVoiceOver("Dictation deleted") }
                    .accessibilityLabel("Delete dictation from \(summary)")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var filteredHistory: [DictationHistoryEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history.entries }
        return history.entries.filter {
            $0.text.localizedCaseInsensitiveContains(query) || ($0.destinationApp ?? "").localizedCaseInsensitiveContains(query)
        }
    }
}
