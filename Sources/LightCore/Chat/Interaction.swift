public struct PermissionRequest: Decodable, Identifiable, Sendable {
    public let id: String
    public let action: String
    public let resources: [String]
    public let message: String?
}

/// Form answers are JSON primitives or arrays, without a type discriminator.
public enum Answer: Codable, Sendable, Equatable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case choices([String])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else if let flag = try? container.decode(Bool.self) {
            self = .flag(flag)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else {
            self = .choices(try container.decode([String].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let text): try value.encode(text)
        case .flag(let flag): try value.encode(flag)
        case .number(let number): try value.encode(number)
        case .choices(let values): try value.encode(values)
        }
    }
}

public struct OpenForm: Decodable, Identifiable, Sendable {
    public struct Field: Decodable, Sendable {
        public struct Option: Decodable, Sendable {
            public let value: String
            public let label: String
            public let description: String?
        }
        public struct Condition: Decodable, Sendable {
            public let key: String
            public let op: String
            public let value: Answer
        }
        public let key: String
        public let type: String
        public let title: String?
        public let description: String?
        public let placeholder: String?
        public let options: [Option]?
        public let required: Bool?
        public let hidden: Bool?
        public let custom: Bool?
        public let `default`: Answer?
        public let when: [Condition]?
        public let url: String?

        public func visible(given answers: [String: Answer]) -> Bool {
            hidden != true
                && (when ?? []).allSatisfy {
                    $0.op == "eq" ? answers[$0.key] == $0.value : answers[$0.key] != $0.value
                }
        }
    }
    public let id: String
    public let title: String
    public let fields: [Field]
}
