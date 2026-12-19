import Foundation

/// Only LightAgent's own single-rule policies are managed by the app.
/// Preserve custom rules, forks, subagents and other OpenCode clients' sessions.
public enum ToolAccess: String, Sendable {
    case allow, ask

    var rules: [[String: String]] { [["action": "*", "resource": "*", "effect": rawValue]] }
}

public struct Session: Decodable, Sendable, Identifiable {
    private struct Metadata: Decodable {
        private enum CodingKeys: String, CodingKey { case client }
        let client: String?

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            client = try? values.decode(String.self, forKey: .client)
        }
    }

    struct Fork: Decodable, Sendable {
        struct Boundary: Decodable, Sendable {
            let type: String
            let messageID: String
        }
        let sessionID: String
        let boundary: Boundary?
    }

    public struct Time: Decodable, Sendable {
        public let updated: Double
        public let busy: Double?
        public let idle: Double?
        public let archived: Double?
    }

    public struct Location: Codable, Sendable, Equatable {
        public let directory: String
    }

    private let metadata: Metadata?
    private let permissions: [[String: String]]?
    private let parentID: String?
    let fork: Fork?
    struct Revert: Decodable, Sendable {
        let messageID: String
        let snapshot: String?
        let partID: String?
    }
    let revert: Revert?
    public var hasPendingRevert: Bool { revert != nil }
    public let id: String
    public let title: String?
    public let model: ModelRef?
    public let time: Time
    public let location: Location

    public var originID: String? { fork?.sessionID }
    public var isBusy: Bool { (time.busy ?? 0) > (time.idle ?? 0) }
    public var updated: Date { Date(timeIntervalSince1970: time.updated / 1_000) }

    public var displayTitle: String {
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "新对话"
        }
        return title
    }

    public var managedToolAccess: ToolAccess? {
        guard metadata?.client == "LightAgent", parentID == nil, fork == nil else { return nil }
        if permissions == ToolAccess.ask.rules { return .ask }
        if permissions == ToolAccess.allow.rules { return .allow }
        return nil
    }
}
