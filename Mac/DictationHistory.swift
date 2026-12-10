import Darwin
import Foundation
import Observation

struct DictationHistoryEntry: Sendable, Codable, Equatable, Identifiable {
    var id: UUID
    var timestamp: Date
    var text: String
    var localeIdentifier: String
    var destinationApp: String?
    var outcomeLabel: String
}

/// Recent dictations, newest first. Memory-only until disk persistence is turned on.
/// On disk, the directory is `0o700`, `history.json` is `0o600`, and both are excluded
/// from backups. Turning persistence off deletes the file right away.
@MainActor @Observable
final class DictationHistory {
    let maxEntries: Int
    private(set) var entries: [DictationHistoryEntry] = []
    private(set) var diskPersistenceEnabled = false

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var fileURL: URL { directory.appendingPathComponent("history.json") }

    init(maxEntries: Int = 20, storageDirectory: URL? = nil) {
        self.maxEntries = max(1, maxEntries)
        directory = storageDirectory ?? URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.greglum.promptdictation.mac", isDirectory: true)
    }

    func setDiskPersistenceEnabled(_ enabled: Bool) {
        diskPersistenceEnabled = enabled
        // A crash between staging and rename can leave a full copy of the history behind.
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix(".history-") && url.pathExtension == "tmp" {
            try? FileManager.default.removeItem(at: url)
        }
        if enabled {
            let stored = (try? JSONDecoder().decode([DictationHistoryEntry].self, from: Data(contentsOf: fileURL))) ?? []
            var merged = entries
            for entry in stored where !merged.contains(where: { $0.id == entry.id }) { merged.append(entry) }
            entries = Array(merged.sorted { $0.timestamp > $1.timestamp }.prefix(maxEntries))
            persist()
        } else {
            removeFile()
        }
    }

    func record(_ entry: DictationHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > maxEntries { entries.removeLast(entries.count - maxEntries) }
        persist()
    }

    func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        persist()
    }

    func clear() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        guard diskPersistenceEnabled else { return }
        guard !entries.isEmpty else { return removeFile() }
        do {
            let manager = FileManager.default
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try excludeFromBackup(directory)
            let staged = directory.appendingPathComponent(".history-\(UUID().uuidString).tmp")
            do {
                try JSONEncoder().encode(entries).write(to: staged, options: .withoutOverwriting)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
                try excludeFromBackup(staged)
                if rename(staged.path, fileURL.path) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } catch {
                try? manager.removeItem(at: staged)
                throw error
            }
        } catch {
            // History is best effort. A failed write must never interrupt dictation.
        }
    }

    private func removeFile() {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            // Deletion failed, so blank the file rather than leave old transcripts behind.
            try? Data("[]".utf8).write(to: fileURL)
        }
    }

    private func excludeFromBackup(_ location: URL) throws {
        var location = location
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
    }
}
