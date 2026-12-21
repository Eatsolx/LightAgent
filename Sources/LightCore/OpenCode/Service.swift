import Foundation

public enum OpenCodeError: Error, LocalizedError, Sendable {
    case missingService
    case invalidService
    case invalidRequest
    case invalidWorkspace
    case invalidFork
    case staleMessage
    case unexpectedReply
    case server(Int, String)
    case disconnected
    case noModels
    case emptyTranslation

    var isProviderConnectionReset: Bool {
        guard case .server(502, let message) = self else { return false }
        return message.contains("ECONNRESET")
    }

    public var errorDescription: String? {
        if isProviderConnectionReset { return "模型连接中断，请稍后重试。" }
        return switch self {
        case .missingService: "没有找到本机 OpenCode。请打开 OpenCode 后重试。"
        case .invalidService: "OpenCode 服务地址或认证信息无效。仅支持本机的 OpenCode 2。"
        case .invalidRequest: "OpenCode 请求地址无效。"
        case .invalidWorkspace: "无法使用 lightagent 工作目录，请检查目录与访问权限。"
        case .invalidFork: "OpenCode 没有返回预期的分支，原会话已保留。"
        case .staleMessage: "原消息已变更或当前会话正在运行，请刷新后重试。"
        case .unexpectedReply: "无法解析 OpenCode 的回复，请检查服务版本。"
        case .server(401, _), .server(403, _): "OpenCode 认证失败，请重新连接。"
        case .server(502, let message) where message.contains("Missing scopes: api.responses.write"):
            "模型提供商未授予生成权限。请在 OpenCode 中重新登录提供商，或切换模型。"
        case .server(let code, let message): message.isEmpty ? "OpenCode 请求失败（\(code)）。" : message
        case .disconnected: "无法连接本机 OpenCode，请检查服务是否已启动。"
        case .noModels: "没有可用的对话模型，请在 OpenCode 中连接提供商。"
        case .emptyTranslation: "模型没有返回译文，请重试或切换模型。"
        }
    }
}

/// The V2 service registration is managed entirely by OpenCode. Never use the
/// remote endpoint or copy credentials into the app's preferences or logs.
struct LocalEndpoint: Sendable {
    let url: URL
    private let authorization: String

    init(registration: Data) throws {
        struct Registration: Decodable {
            let url: String
            let password: String
        }
        guard let record = try? JSONDecoder().decode(Registration.self, from: registration),
            let components = URLComponents(string: record.url),
            components.scheme == "http",
            let host = components.host, ["127.0.0.1", "[::1]", "::1", "localhost"].contains(host),
            let port = components.port, (1...65535).contains(port),
            components.user == nil, components.password == nil,
            components.path == "" || components.path == "/",
            components.query == nil, components.fragment == nil,
            let url = components.url, !record.password.isEmpty
        else {
            throw OpenCodeError.invalidService
        }
        self.url = url
        authorization = "Basic " + Data("opencode:\(record.password)".utf8).base64EncodedString()
    }

    func request(_ components: [String], query: [URLQueryItem] = []) throws -> URLRequest {
        var target = url.appendingPathComponent("api")
        for component in components {
            guard !component.isEmpty, component != ".", component != "..",
                !component.contains("/"), !component.contains("\\")
            else {
                throw OpenCodeError.invalidRequest
            }
            target.appendPathComponent(component)
        }
        if !query.isEmpty {
            // V2 decodes queries as form data. URLQueryItem leaves a literal
            // plus unescaped, changing e.g. "C++" or a path containing '+'.
            guard var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) else {
                throw OpenCodeError.invalidRequest
            }
            parts.queryItems = query
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = parts.url else { throw OpenCodeError.invalidRequest }
            target = url
        }
        var request = URLRequest(url: target)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

struct ServiceLocator: Sendable {
    let registrationURL: URL
    let home: URL

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.home = home
        let state =
            environment["XDG_STATE_HOME"].flatMap {
                $0.hasPrefix("/") ? URL(filePath: $0) : nil
            } ?? home.appending(path: ".local/state")
        registrationURL = state.appending(path: "opencode/service.json")
    }

    func endpoint() throws -> LocalEndpoint {
        guard let file = try? Data(contentsOf: registrationURL) else { throw OpenCodeError.missingService }
        return try LocalEndpoint(registration: file)
    }

    /// Only used when the registered service is absent or no longer listening.
    /// No shell, no credentials on the command line, and no private server.
    func start() async throws {
        let candidates = [
            "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode",
            home.appending(path: ".opencode/bin/opencode").path,
            home.appending(path: ".local/bin/opencode").path,
            "/Applications/OpenCode.app/Contents/MacOS/opencode-cli",
        ]
        guard let binary = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw OpenCodeError.missingService
        }
        let process = Process()
        process.executableURL = URL(filePath: binary)
        process.arguments = ["service", "start"]
        process.currentDirectoryURL = home
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        for _ in 0..<100 {
            try Task.checkCancellation()
            if !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        if process.isRunning { process.terminate() }
    }
}

final class LocalOnlyDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
