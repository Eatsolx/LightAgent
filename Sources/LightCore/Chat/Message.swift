public struct MessageError: Decodable, Sendable {
    public let message: String
}

/// Deliberately ignore tool inputs/results, reasoning, provider metadata and auth fields.
public struct Message: Decodable, Sendable, Identifiable {
    public struct Part: Decodable, Sendable {
        public let type: String
        public let text: String?
    }

    public struct Attachment: Decodable, Sendable {
        public let name: String?
    }

    public let id: String
    public let type: String
    public let text: String?
    public let files: [Attachment]?
    private let agents: [Attachment]?
    private let skills: [Attachment]?
    public let content: [Part]?
    public let error: MessageError?
    public let outcome: String?
    public let finish: String?

    public var hasAttachments: Bool {
        files?.isEmpty == false || agents?.isEmpty == false || skills?.isEmpty == false
    }
}

public struct QueuedMessage: Decodable, Sendable {
    public struct Payload: Decodable, Sendable {
        public let text: String?
    }
    public let id: String
    public let type: String
    public let payload: Payload?
}
