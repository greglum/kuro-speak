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
    }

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
        guard let status = read(Status.self, "session.json") else { return nil }
        let current = now ?? Self.monotonicNow()
        let age = current - status.updated
        if (0..<3).contains(age) { return status }
        if let delivery = status.delivery, age < 0 || age >= 5 {
            removeDelivery(for: delivery.claim)
        }
        return nil
    }

    func publish(_ status: Status) throws {
        try write(status, "session.json")
    }

    func writeDelivery(_ text: String, for claim: UUID) throws {
        try write(Payload(text: text), deliveryName(for: claim))
    }

    func takeDelivery(for claim: UUID) -> String? {
        let name = deliveryName(for: claim)
        let text = read(Payload.self, name)?.text
        removeDelivery(for: claim)
        return text
    }

    func removeDelivery(for claim: UUID) {
        try? FileManager.default.removeItem(at: container.appendingPathComponent(deliveryName(for: claim)))
    }

    func command() -> Command? { read(Command.self, "command.json") }

    func send(_ command: Command) throws { try write(command, "command.json") }

    func clear() {
        try? FileManager.default.removeItem(at: container.appendingPathComponent("session.json"))
        try? FileManager.default.removeItem(at: container.appendingPathComponent("command.json"))
        guard let files = try? FileManager.default.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) else {
            return
        }
        for url in files where url.lastPathComponent.hasPrefix("delivery-") && url.pathExtension == "json" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func deliveryName(for claim: UUID) -> String { "delivery-\(claim.uuidString).json" }

    private func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: container.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write(_ value: some Encodable, _ name: String) throws {
        try JSONEncoder().encode(value).write(
            to: container.appendingPathComponent(name),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}
