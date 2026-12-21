import Foundation

struct Envelope<Value: Decodable & Sendable>: Decodable, Sendable {
    let data: Value
}

public struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
    public struct Cursor: Decodable, Sendable {
        public let next: String?
    }

    public let data: [Item]
    public let cursor: Cursor
}

/// A small, typed client for the shared OpenCode V2 server.
public actor OpenCodeClient {
    public nonisolated let workspace: Workspace
    private let locator: ServiceLocator
    private let http: URLSession
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    public init() {
        self.init(locator: ServiceLocator(), configuration: .ephemeral)
    }

    init(locator: ServiceLocator, configuration config: URLSessionConfiguration) {
        self.locator = locator
        workspace = Workspace(home: locator.home)
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 86_400
        config.httpMaximumConnectionsPerHost = 8
        config.connectionProxyDictionary = [:]
        http = URLSession(configuration: config, delegate: LocalOnlyDelegate(), delegateQueue: nil)
    }

    deinit { http.invalidateAndCancel() }

    private struct ErrorBody: Decodable {
        let message: String?
    }

    private func validate(_ response: URLResponse, data: Data? = nil) throws {
        guard let response = response as? HTTPURLResponse else { throw OpenCodeError.unexpectedReply }
        guard (200...299).contains(response.statusCode) else {
            let error = data.flatMap { try? decoder.decode(ErrorBody.self, from: $0) }
            throw OpenCodeError.server(response.statusCode, String((error?.message ?? "").prefix(500)))
        }
    }

    @discardableResult
    func perform(
        _ path: [String], query: [URLQueryItem] = [], method: String = "GET",
        body: (any Encodable & Sendable)? = nil, timeout: TimeInterval = 25
    ) async throws -> Data {
        var request = try locator.endpoint().request(path, query: query)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(body)
        }
        let (data, response) = try await http.data(for: request)
        try validate(response, data: data)
        return data
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try decoder.decode(type, from: data) } catch { throw OpenCodeError.unexpectedReply }
    }

    public func connect(autostart: Bool = true) async throws -> String {
        struct Info: Decodable { let version: String }
        func check() async throws -> String {
            let info = try decode(Info.self, await perform(["info"], timeout: 4))
            guard info.version.hasPrefix("2.") else { throw OpenCodeError.invalidService }
            return info.version
        }
        do {
            return try await check()
        } catch {
            guard autostart else { throw error }
            switch error {
            case OpenCodeError.missingService, URLError.cannotConnectToHost, URLError.networkConnectionLost:
                try await locator.start()
                return try await check()
            default: throw error
            }
        }
    }

    // MARK: - Model catalog

    private func location(_ directory: String?) throws -> [URLQueryItem] {
        let directory = try directory ?? workspace.prepare().path
        return [URLQueryItem(name: "location[directory]", value: directory)]
    }

    public func models(directory: String? = nil) async throws -> [ChatModel] {
        let query = try location(directory)
        // On a cold start the service can accept requests before its providers
        // have registered. Only retry a successful but empty catalog read.
        for delay in [Duration.zero, .milliseconds(250), .milliseconds(750)] {
            if delay > .zero { try await Task.sleep(for: delay) }
            let result = try await perform(["model"], query: query)
            let models = try decode(Envelope<[ChatModel]>.self, result).data.filter(\.enabled)
            if !models.isEmpty { return models }
        }
        throw OpenCodeError.noModels
    }

    public func defaultModel(directory: String? = nil) async throws -> ChatModel? {
        let result = try await perform(["model", "default"], query: location(directory))
        return try decode(Envelope<ChatModel?>.self, result).data
    }

    // MARK: - Session management

    public func sessions(
        search: String = "", archived: Bool = false, cursor: String? = nil,
        scope: Workspace.Scope = .lightAgent
    ) async throws -> Page<Session> {
        var query: [URLQueryItem] = [.init(name: "limit", value: "40")]
        if let cursor {
            query.append(.init(name: "cursor", value: cursor))
        } else {
            query.append(.init(name: "parentID", value: "null"))
            query.append(.init(name: "archived", value: String(archived)))
            if scope == .lightAgent {
                query.append(.init(name: "directory", value: workspace.directory.path))
            }
            if !search.isEmpty { query.append(.init(name: "search", value: search)) }
        }
        return try decode(Page<Session>.self, await perform(["session"], query: query))
    }

    public func session(_ id: String) async throws -> Session {
        try decode(Envelope<Session>.self, await perform(["session", id])).data
    }

    public func create(model: ModelRef, access: ToolAccess) async throws -> Session {
        struct Body: Encodable {
            let model: ModelRef
            let metadata = ["client": "LightAgent"]
            let location: Session.Location
            let permissions: [[String: String]]
        }
        let directory = try workspace.prepare().path
        let body = Body(model: model, location: .init(directory: directory), permissions: access.rules)
        let result = try await perform(["session"], method: "POST", body: body)
        let created = try decode(Envelope<Session>.self, result).data
        guard workspace.contains(created) else { throw OpenCodeError.invalidWorkspace }
        return created
    }

    /// Refresh ownership and rule contents just before changing an older
    /// session. Merely browsing a conversation never changes permissions.
    public func updateToolAccess(_ access: ToolAccess, session id: String) async throws -> ToolAccess? {
        let current = try await session(id)
        guard current.id == id, let previous = current.managedToolAccess else { return nil }
        if previous != access {
            try await perform(["session", id], method: "PATCH", body: ["permissions": access.rules])
        }
        return access
    }

    public func select(_ model: ModelRef, session id: String) async throws {
        try await perform(["session", id, "model"], method: "POST", body: ["model": model])
    }

    public func rename(_ id: String, title: String) async throws {
        try await perform(["session", id], method: "PATCH", body: ["title": title])
    }

    public func archive(_ id: String, archived: Bool) async throws {
        try await perform(["session", id], method: "PATCH", body: ["archived": archived])
    }

    // MARK: - Messages and interactions

    public func messages(_ id: String, cursor: String? = nil, limit: Int = 60) async throws -> Page<Message> {
        var query: [URLQueryItem] = [.init(name: "limit", value: String(limit))]
        if let cursor {
            query.append(.init(name: "cursor", value: cursor))
        } else {
            query.append(.init(name: "order", value: "desc"))
        }
        return try decode(Page<Message>.self, await perform(["session", id, "message"], query: query))
    }

    public func inbox(_ id: String) async throws -> [QueuedMessage] {
        try decode(Envelope<[QueuedMessage]>.self, await perform(["session", id, "inbox"])).data
    }

    public nonisolated static func messageID() -> String {
        // OpenCode message IDs sort by their leading 48-bit timestamp/counter.
        let timestamp = (UInt64(Date.now.timeIntervalSince1970 * 1_000) << 12) & 0xFFFFFFFFFFFF
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(14)
        return "msg_" + String(format: "%012llx", timestamp) + suffix
    }

    public func prompt(_ text: String, session id: String, messageID: String, files: [PromptFile] = []) async throws {
        struct Prompt: Encodable {
            let text: String
            let id: String
            let files: [PromptFile]?
        }
        // A repeated submission with the same message ID is idempotent.
        let body = Prompt(text: text, id: messageID, files: files.isEmpty ? nil : files)
        let data = try await perform(["session", id, "prompt"], method: "POST", body: body)
        _ = try decode(Envelope<QueuedMessage>.self, data)
    }

    public func interrupt(_ id: String) async throws {
        try await perform(["session", id, "interrupt"], method: "POST")
    }

    public func permissions(_ id: String) async throws -> [PermissionRequest] {
        try decode(Envelope<[PermissionRequest]>.self, await perform(["session", id, "permission"])).data
    }

    public func respond(_ requestID: String, session id: String, allowOnce: Bool) async throws {
        try await perform(
            ["session", id, "permission", requestID, "reply"], method: "POST",
            body: ["decision": allowOnce ? "once" : "reject"])
    }

    public func forms(_ id: String) async throws -> [OpenForm] {
        try decode(Envelope<[OpenForm]>.self, await perform(["session", id, "form"])).data
    }

    public func reply(_ formID: String, session id: String, answers: [String: Answer]?) async throws {
        let path = ["session", id, "form", formID]
        if let answers {
            try await perform(path + ["reply"], method: "POST", body: ["answer": answers])
        } else {
            try await perform(path, method: "DELETE")
        }
    }

    // MARK: - Stateless translation

    public func translate(_ text: String, target: TranslationTarget, model: ModelRef) async throws -> String {
        struct Generation: Encodable {
            let model: ModelRef
            let prompt: String
        }
        struct Output: Decodable { let text: String }
        let body = Generation(model: model, prompt: target.prompt(for: text))
        let path = ["experimental", "generate", "text"]
        var retries = 0
        while true {
            try Task.checkCancellation()
            let result: Data
            do {
                result = try await perform(path, method: "POST", body: body, timeout: 120)
            } catch let error as OpenCodeError {
                let delay = try await translationRetryDelay(error, model: model, retries: retries)
                try await Task.sleep(for: delay)
                retries += 1
                continue
            }
            let translation = try decode(Envelope<Output>.self, result).data.text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard !translation.isEmpty else { throw OpenCodeError.emptyTranslation }
            return translation
        }
    }

    // Only stateless translation may replay a provider reset. A cold catalog
    // can reject the first request before the reset occurs.
    private func translationRetryDelay(_ error: OpenCodeError, model: ModelRef, retries: Int) async throws -> Duration {
        if error.isProviderConnectionReset, retries < 2 {
            return retries == 0 ? .milliseconds(600) : .milliseconds(1500)
        }
        guard retries == 0 else { throw error }
        switch error {
        case .server(404, let message) where message.contains("Model not found"):
            guard try await models().contains(where: { $0.key == model.key }) else { throw error }
        case .server(502, let message) where message.contains("Missing scopes: api.responses.write"):
            guard model.providerID == "openai" else { throw error }
        default: throw error
        }
        return .milliseconds(400)
    }

    // MARK: - Event stream

    /// V2 events are live-only. Callers reload durable state after reconnecting.
    public func listen(session id: String, receive: @Sendable (SessionEvent) async -> Void) async throws {
        let query = SessionEvent.subscribedTypes.map { URLQueryItem(name: "types", value: $0) }
        var request = try locator.endpoint().request(["event"], query: query)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 90
        let (bytes, response) = try await http.bytes(for: request)
        try validate(response)
        // OpenCode frames each event as a single JSON `data:` line.
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:"), line.contains(id) || line.contains("server.connected") else { continue }
            guard let event = try? decoder.decode(SessionEvent.self, from: Data(line.dropFirst(5).utf8)),
                event.type == "server.connected" || event.sessionID == id
            else { continue }
            await receive(event)
        }
        throw OpenCodeError.disconnected
    }
}
