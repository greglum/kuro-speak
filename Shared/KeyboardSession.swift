import Darwin
import Foundation

struct KeyboardSession {
    enum Phase: String, Codable {
        case ready, recording, processing, result, delivering, recovery, failed
    }

    struct Delivery: Codable {
        var claim: UUID
        var expiresAt: Double
    }

    private struct Payload: Codable {
        var text: String
        var expiresAt: Double
    }

    /// Shown when the recognizer failed after finalizing some text. That text can be copied, never inserted.
    static let partialMessage = "Speech recognition failed. Check the transcript before copying."

    struct Status: Codable {
        var ticket: UUID
        var updated: Double
        var phase: Phase
        var delivery: Delivery?
        var message: String?
    }

    struct Command: Codable {
        enum Action: Codable {
            case start, stop, cancelRecording
            case insert(UUID)
            case completeInsertion(UUID)
        }
        var ticket: UUID
        var action: Action

        func completes(ticket: UUID, claim: UUID?) -> Bool {
            guard self.ticket == ticket, case let .completeInsertion(completed) = action else { return false }
            return completed == claim
        }
    }

    private let container: URL

    static func monotonicNow() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

    init(container: URL) { self.container = container }

    init?() {
        guard let url = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.greglum.promptdictation"
        ) else { return nil }
        container = url
    }

    func status(now: Double? = nil) -> Status? {
        if let status = read(Status.self, "session.json") {
            let current = now ?? Self.monotonicNow()
            if (0..<3).contains(current - status.updated) { return status }
        }
        sweepExpiredDeliveries(now: now)
        return nil
    }

    func publish(_ status: Status) throws {
        try write(status, "session.json")
    }

    func writeDelivery(_ text: String, for claim: UUID, expiresAt: Double) throws {
        try write(Payload(text: text, expiresAt: expiresAt), deliveryName(for: claim))
    }

    func takeDelivery(for claim: UUID, now: Double? = nil) -> String? {
        let source = container.appendingPathComponent(deliveryName(for: claim))
        let claimed = container.appendingPathComponent("claimed-\(claim.uuidString)-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: source, to: claimed)
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: claimed) }
        guard let payload = read(Payload.self, claimed.lastPathComponent) else { return nil }
        let current = now ?? Self.monotonicNow()
        guard current < payload.expiresAt, payload.expiresAt - current <= 2.5 else { return nil }
        return payload.text
    }

    func removeDelivery(for claim: UUID, includeClaimed: Bool = false) {
        try? FileManager.default.removeItem(at: container.appendingPathComponent(deliveryName(for: claim)))
        guard includeClaimed,
              let files = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) else {
            return
        }
        let prefix = "claimed-\(claim.uuidString)-"
        for url in files where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "json" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func command() -> Command? { read(Command.self, "command.json") }

    func send(_ command: Command) throws { try write(command, "command.json") }

    func clear() {
        try? FileManager.default.removeItem(at: container.appendingPathComponent("session.json"))
        try? FileManager.default.removeItem(at: container.appendingPathComponent("command.json"))
        guard let files = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) else {
            return
        }
        for url in files where isDeliveryFile(url) || isStagingFile(url) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func sweepExpiredDeliveries(now: Double? = nil) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) else {
            return
        }
        // A write interrupted before its rename can leave transcript text behind. The age check spares live writes.
        for url in files where isStagingFile(url) {
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, modified.timeIntervalSinceNow < -10 { try? FileManager.default.removeItem(at: url) }
        }
        for url in files where isDeliveryFile(url) {
            guard let payload = read(Payload.self, url.lastPathComponent) else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            let current = now ?? Self.monotonicNow()
            if current >= payload.expiresAt + 3 || payload.expiresAt - current > 2.5 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func isDeliveryFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return url.pathExtension == "json" && (name.hasPrefix("delivery-") || name.hasPrefix("claimed-"))
    }

    private func isStagingFile(_ url: URL) -> Bool {
        url.pathExtension == "json" && url.lastPathComponent.hasPrefix(".tmp-")
    }

    private func deliveryName(for claim: UUID) -> String { "delivery-\(claim.uuidString).json" }

    private func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: container.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write(_ value: some Encodable, _ name: String) throws {
        let destination = container.appendingPathComponent(name)
        var staged = container.appendingPathComponent(".tmp-\(UUID().uuidString)-\(name)")
        do {
            try JSONEncoder().encode(value).write(
                to: staged,
                options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication]
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try staged.setResourceValues(values)
            if rename(staged.path, destination.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }
}
