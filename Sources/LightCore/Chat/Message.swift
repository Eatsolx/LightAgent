import Foundation

public struct MessageError: Decodable, Sendable {
    public let message: String
}

/// Deliberately ignore tool inputs/results, reasoning, provider metadata and auth fields.
public struct Message: Decodable, Sendable, Identifiable {
    public struct Part: Decodable, Sendable {
        public let type: String
        public let text: String?
    }

    public struct Attachment: Decodable, Sendable, Equatable {
        public let name: String?
        public let preview: Data?

        public init(_ file: PromptFile) {
            name = file.name
            preview = file.preview
        }

        private enum CodingKeys: CodingKey { case name, mime, data }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name)
            if let mime = try? values.decode(String.self, forKey: .mime), mime.hasPrefix("image/"),
                let bytes = try? values.decode(Data.self, forKey: .data), bytes.count <= PromptFile.maxBytes
            {
                preview = PromptFile.previewImage(bytes)
            } else {
                preview = nil
            }
        }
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

    public var hasReferences: Bool {
        agents?.isEmpty == false || skills?.isEmpty == false
    }
}

public struct QueuedMessage: Decodable, Sendable {
    public struct Payload: Decodable, Sendable {
        public let text: String?
        public let files: [Message.Attachment]?
    }
    public let id: String
    public let type: String
    public let payload: Payload?
}
