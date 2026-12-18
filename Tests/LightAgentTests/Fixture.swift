import Foundation
import Synchronization
@testable import LightCore

/// Isolated, in-process V2 responses for deterministic desktop and state tests.
/// Never read a real registration, transmit a request or display user history.
struct Fixture {
    let root: URL
    let defaults: UserDefaults
    let client: OpenCodeClient
    private let authorization: String
    private let service = MockService()

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LightAgent.\(UUID())")
        let locator = ServiceLocator(home: root, environment: [:])
        try FileManager.default.createDirectory(
            at: locator.registrationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        // Match by synthetic credentials so parallel tests never share a script.
        let password = UUID().uuidString
        authorization = "Basic " + Data("opencode:\(password)".utf8).base64EncodedString()
        let record = ["url": "http://127.0.0.1:1", "password": password]
        try JSONEncoder().encode(record).write(to: locator.registrationURL)
        defaults = UserDefaults(suiteName: root.lastPathComponent)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        client = OpenCodeClient(locator: locator, configuration: config)
        Stub.services.withLock { $0[authorization] = service }
    }

    typealias Reply = (status: Int, json: String)

    struct Request: Sendable {
        let route: String
        let query: [URLQueryItem]
        let body: Data

        func queryValue(_ key: String) -> String? { query.first { $0.name == key }?.value }

        func decode<T: Decodable>(_ type: T.Type) throws -> T {
            try JSONDecoder().decode(type, from: body)
        }
    }

    var requests: [Request] { service.state.withLock { $0.requests } }

    /// Replace the responses for one method/path. Unplanned routes keep the
    /// desktop sample. An extra call to a scripted route is always an error.
    func plan(_ route: String, _ replies: [Reply]) {
        service.state.withLock {
            $0.requests.removeAll { $0.route == route }
            $0.replies[route] = replies
        }
    }

    func close() {
        Stub.services.withLock { $0[authorization] = nil }
        defaults.removePersistentDomain(forName: root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }

    /// AppKit layout and WebKit startup can outlast a fixed animation delay.
    @MainActor
    func wait(until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class MockService: Sendable {
    struct State {
        var requests: [Fixture.Request] = []
        var replies: [String: [Fixture.Reply]] = [:]
    }
    let state = Mutex(State())

    func record(_ request: Fixture.Request) -> Fixture.Reply? {
        state.withLock {
            $0.requests.append(request)
            guard let replies = $0.replies[request.route] else { return nil }
            guard !replies.isEmpty else { return (500, #"{"message":"Unexpected request"}"#) }
            return $0.replies[request.route]?.removeFirst()
        }
    }
}

private final class Stub: URLProtocol, @unchecked Sendable {
    static let services = Mutex([String: MockService]())
    private static let model =
        #"{"providerID":"openai","id":"gpt-6.3-astra","name":"GPT-6.3 Astra","variants":[{"id":"low"},{"id":"medium"},{"id":"high"},{"id":"xhigh"},{"id":"max"},{"id":"persistent"}]}"#
    private static let luna =
        #"{"providerID":"openai","id":"gpt-6-luna","name":"GPT-6 Luna","variants":[{"id":"none"},{"id":"low"},{"id":"medium"},{"id":"high"},{"id":"xhigh"},{"id":"max"}]}"#
    private static let session =
        #"{"id":"ses_offline","title":"高斯积分的几何解释","model":{"providerID":"openai","id":"gpt-6.3-astra","variant":"high"},"time":{"updated":1780000000000},"location":{"directory":"/Examples"}}"#
    private static let fork =
        #"{"id":"ses_child","title":"高斯积分的几何解释 (fork)","fork":{"sessionID":"ses_offline","boundary":{"type":"through","messageID":"a"}},"time":{"updated":1780000000001},"location":{"directory":"/Examples"}}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "127.0.0.1", url.port == 1,
            let authorization = request.value(forHTTPHeaderField: "Authorization"),
            let service = Self.services.withLock({ $0[authorization] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let call = Fixture.Request(
            route: "\(request.httpMethod ?? "GET") \(url.path)",
            query: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [],
            body: readBody())
        if let reply = service.record(call) {
            send(reply, url: url)
            return
        }
        let response: String
        switch call.route {
        case "GET /api/info": response = #"{"version":"2.6.3"}"#
        case "GET /api/model": response = #"{"data":[\#(Self.model),\#(Self.luna)]}"#
        case "GET /api/model/default": response = #"{"data":\#(Self.model)}"#
        case "GET /api/session": response = #"{"data":[\#(Self.session)],"cursor":{}}"#
        case "GET /api/session/ses_offline": response = #"{"data":\#(Self.session)}"#
        case "POST /api/session/ses_offline/fork", "GET /api/session/ses_child":
            response = #"{"data":\#(Self.fork)}"#
        case "GET /api/session/ses_offline/message", "GET /api/session/ses_child/message":
            response = #"""
                {"data":[
                    {"id":"a","type":"assistant","finish":"stop","content":[{"type":"text","text":"关键是**把一维积分变成二维面积**。记原积分为 $I$，两份相同的积分相乘，恰好可以改写成极坐标：\n\n\\[\nI^2=\\iint_{\\mathbb{R}^2}e^{-(x^2+y^2)}\\,dx\\,dy=2\\pi\\int_0^\\infty re^{-r^2}\\,dr=\\pi.\n\\]\n\n被积函数处处为正，因此取正根，得到 $I=\\sqrt{\\pi}$。"}]},
                    {"id":"u","type":"user","text":"为什么高斯积分的结果里会出现 $\\pi$？"}
                ],"cursor":{}}
                """#
        case "GET /api/session/ses_offline/inbox", "GET /api/session/ses_child/inbox": response = #"{"data":[]}"#
        case "POST /api/experimental/generate/text":
            response = #"{"data":{"text":"对于任意半径为 $r$ 的圆，其面积为 $A=\\pi r^2$。半径增大一倍，面积就增大到原来的四倍。"}}"#
        case "GET /api/event": return  // Open stream, closed by cancellation.
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        send((200, response), url: url)
    }

    private func readBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    private func send(_ reply: Fixture.Reply, url: URL) {
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
