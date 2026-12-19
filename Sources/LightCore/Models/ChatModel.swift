/// A selection keeps the catalog ID (including aliases like "-fast"), which
/// can differ from the provider's underlying `modelID`.
public struct ModelRef: Codable, Sendable, Hashable {
    public let id: String
    public let providerID: String
    public var variant: String?

    public init(id: String, providerID: String, variant: String? = nil) {
        self.id = id
        self.providerID = providerID
        self.variant = variant
    }

    public var key: String { "\(providerID)/\(id)" }

    public static let luna = ModelRef(id: "gpt-6-luna", providerID: "openai", variant: "none")
}

public struct ChatModel: Decodable, Sendable, Equatable {
    public let id: String
    public let providerID: String
    public let name: String
    public let variants: [String]
    public let enabled: Bool
    public let inputs: [String]?

    private enum CodingKeys: CodingKey { case id, providerID, name, variants, enabled, type, capabilities }
    private struct Capabilities: Decodable { let input: [String]? }
    private struct Variant: Decodable { let id: String }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        providerID = try values.decode(String.self, forKey: .providerID)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? id
        variants = try values.decodeIfPresent([Variant].self, forKey: .variants)?.map(\.id) ?? []
        let type = try values.decodeIfPresent(String.self, forKey: .type) ?? "chat"
        inputs = try values.decodeIfPresent(Capabilities.self, forKey: .capabilities)?.input
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) != false && type == "chat"
    }

    public var key: String { "\(providerID)/\(id)" }

    public func reference(variant: String? = nil) -> ModelRef {
        ModelRef(id: id, providerID: providerID, variant: variant.flatMap { variants.contains($0) ? $0 : nil })
    }
}

public enum Effort {
    public static func title(_ variant: String?) -> String {
        switch variant {
        case nil: "默认"
        case "none": "无思考"
        case "minimal": "极低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "极高"
        case "max": "最大"
        case "persistent": "持续"
        case "thinking": "开启思考"
        case .some(let other): other
        }
    }
}
