import Foundation

struct KeyboardSession {
    enum Phase: String, Codable {
        case ready, recording, processing, result, delivering, recovery, failed
    }

    struct Delivery: Codable {
        var claim: UUID
        var text: String
        var expiresAt: Date
    }

    struct Status: Codable {
        var ticket: UUID
        var updated: Date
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

    init?() {
        guard let url = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.greglum.promptdictation"
        ) else { return nil }
        container = url
    }

    func status() -> Status? {
        guard let status = read(Status.self, "session.json"),
              (0..<3).contains(Date.now.timeIntervalSince(status.updated)) else { return nil }
        return status
    }

    func publish(_ status: Status) throws {
        try write(status, "session.json")
    }

    func command() -> Command? { read(Command.self, "command.json") }

    func send(_ command: Command) throws { try write(command, "command.json") }

    func clear() {
        try? FileManager.default.removeItem(at: container.appendingPathComponent("session.json"))
        try? FileManager.default.removeItem(at: container.appendingPathComponent("command.json"))
    }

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
