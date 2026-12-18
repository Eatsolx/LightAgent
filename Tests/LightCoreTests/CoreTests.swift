import Foundation
import Testing
@testable import LightCore

private func decode<T: Decodable>(_ text: String, as: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(text.utf8))
}

@Suite("OpenCode V2")
struct CoreTests {
    @Test func registrationIsLocalOnly() throws {
        func endpoint(_ url: String) throws -> LocalEndpoint {
            try LocalEndpoint(registration: JSONEncoder().encode(["url": url, "password": "test"]))
        }
        for url in [
            "https://example.org", "http://localhost.example:1234", "http://localhost:42/path",
            "http://127.0.0.1:80@evil.example", "http://127.0.0.1:1?q=2", "file:///tmp/secret",
        ] {
            #expect(throws: OpenCodeError.self) { try endpoint(url) }
        }
        let local = try endpoint("http://127.0.0.1:4096")
        let request = try local.request(["session"], query: [.init(name: "search", value: "a & b / 译")])
        #expect(request.url?.path == "/api/session")
        #expect(request.url?.absoluteString.contains("test") == false)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic b3BlbmNvZGU6dGVzdA==")
        let search = try local.request(["session"], query: [.init(name: "search", value: "C++ & Swift")])
        #expect(search.url?.absoluteString.hasSuffix("?search=C%2B%2B%20%26%20Swift") == true)
        #expect(throws: OpenCodeError.self) { try local.request(["session", "../model"]) }
        let xdg = ServiceLocator(environment: ["XDG_STATE_HOME": "/custom/state"])
        #expect(xdg.registrationURL.path == "/custom/state/opencode/service.json")
    }

    @Test func catalogUsesVariantIDsAndPreservesAliases() throws {
        let model: ChatModel = try decode(
            #"{"id":"a-fast","modelID":"a","providerID":"local","name":"A","variants":[{"id":"none"},{"id":"high"}]}"#)
        #expect(model.key == "local/a-fast")
        #expect(model.reference(variant: "high").variant == "high")
        #expect(model.reference(variant: "missing").variant == nil)
        #expect(model.enabled)
        #expect(ModelRef.luna.key == "openai/gpt-6-luna")
        #expect(ModelRef.luna.variant == "none")
    }

    @Test func automaticTranslationDetectsChineseIncludingShortAndMixedSelections() {
        for text in [
            "雨", "数学", "面積", "今天天氣很好。", "你、我、他。", "OpenCode 怎么用？", "用 SwiftUI 开发 App",
            "AppKit 和 SwiftUI 有什么区别？", "中文 $x+y$", #"面积 \(\frac{a+b}{2}\)"#,
            #"\[\int_0^\infty e^{-x^2} dx\] 的值"#, "请看 `let x = many.other.words()`",
            "[文档](https://example.org/language/details)",
        ] {
            let source = TranslationSource(text)
            #expect(source == .chinese && source.target == .english, "\(text)")
            let prompt = TranslationTarget.automatic.prompt(for: text)
            #expect(prompt.contains("翻译为英语") && prompt.contains(text))
        }
    }

    @Test func automaticTranslationTargetsChineseForEnglishAndOtherLanguages() {
        for text in [
            "apple", "A", "Good morning.", "Explain the expression 你好 in English.",
            "What is the English for ‘中华人民共和国’?", "The area of a circle is $A=\\pi r^2$.",
            "こんにちは世界", "今日の天気はいいです。", "Bonjour le monde !", "한국어", "123",
        ] {
            #expect(TranslationSource(text).target == .chinese, "\(text)")
            let prompt = TranslationTarget.automatic.prompt(for: text)
            #expect(prompt.contains("翻译为简体中文") && prompt.contains(text))
        }
        #expect(TranslationSource("The fit is excellent.") == .english)
        #expect(TranslationTarget.japanese.prompt(for: "你好").contains("翻译为日语"))
    }

    @Test func busyStateAccountsForOldBusyTimestamp() throws {
        let session: Session = try decode(
            #"{"id":"ses1","location":{"directory":"/"},"time":{"updated":9,"busy":2,"idle":3}}"#)
        #expect(!session.isBusy)
        let running: Session = try decode(
            #"{"id":"ses1","location":{"directory":"/"},"time":{"updated":9,"busy":4,"idle":3}}"#)
        #expect(running.isBusy)
    }

    @Test func onlyManageLightAgentToolRules() throws {
        func access(client: String = #""LightAgent""#, effect: String = "ask", more: String = "") throws -> ToolAccess?
        {
            let session: Session = try decode(
                #"""
                {"id":"ses_test","location":{"directory":"/"},"time":{"updated":1},"metadata":{"client":\#(client)},
                 "permissions":[{"resource":"*","effect":"\#(effect)","action":"*"}]\#(more)}
                """#)
            return session.managedToolAccess
        }
        #expect(try access() == .ask)
        #expect(try access(effect: "allow") == .allow)
        #expect(try access(effect: "deny") == nil)
        #expect(try access(client: #""Other""#) == nil)
        #expect(try access(client: #"{"name":"other"}"#) == nil)
        #expect(try access(more: #","parentID":"ses_main""#) == nil)
        #expect(try access(more: #","fork":{"sessionID":"ses_source"}"#) == nil)
        let custom: Session = try decode(
            #"""
            {"id":"ses_test","location":{"directory":"/"},"time":{"updated":1},"metadata":{"client":"LightAgent"},
             "permissions":[{"resource":"*","effect":"ask","action":"*"},{"resource":"*","effect":"deny","action":"shell"}]}
            """#)
        #expect(custom.managedToolAccess == nil)
    }

    @Test func historyStreamsAndReconciles() throws {
        var transcript = Transcript()
        let page: Page<Message> = try decode(
            #"""
            {"data":[{"id":"m3","type":"assistant","content":[{"type":"reasoning","text":"private"},{"type":"text","text":"A"},{"type":"tool","name":"read"}]},
            {"id":"m2","type":"synthetic","text":"not for display"},{"id":"m1","type":"user","text":"Q"}],"cursor":{"next":"older"}}
            """#)
        transcript.load(page, preservingStream: true)
        #expect(transcript.lines.map(\.text) == ["Q", "A"])
        transcript.consume(
            try decode(
                #"{"type":"session.text.delta","data":{"sessionID":"s","assistantMessageID":"m3","ordinal":1,"delta":"B"}}"#
            ))
        transcript.consume(
            try decode(
                #"{"type":"session.text.ended","data":{"sessionID":"s","assistantMessageID":"m3","ordinal":1,"text":"ABC"}}"#
            ))
        transcript.consume(
            try decode(
                #"{"type":"session.text.delta","data":{"sessionID":"s","assistantMessageID":"m3","ordinal":3,"delta":"D"}}"#
            ))
        transcript.load(page, preservingStream: true)
        #expect(transcript.lines.map(\.text) == ["Q", "ABC\n\nD"])
        let older: Page<Message> = try decode(#"{"data":[{"id":"m0","type":"user","text":"earlier"}],"cursor":{}}"#)
        transcript.prepend(older)
        transcript.load(page)
        #expect(transcript.lines.map(\.text) == ["earlier", "Q", "A"])
        #expect(transcript.older == nil)
    }

    @Test func inboxDoesNotDuplicateOptimisticMessage() throws {
        var transcript = Transcript()
        transcript.appendUser(id: "msg_1", text: "hello")
        transcript.consume(
            try decode(
                #"{"type":"session.inbox.enqueued","data":{"sessionID":"s","inboxID":"msg_1","item":{"type":"user","payload":{"text":"hello"}}}}"#
            ))
        #expect(transcript.lines.count == 1)
        transcript.consume(
            try decode(#"{"type":"session.inbox.cancelled","data":{"sessionID":"s","inboxID":"msg_1"}}"#))
        #expect(transcript.lines.isEmpty)
        let id = OpenCodeClient.messageID()
        #expect(id.hasPrefix("msg_") && id.count == 30 && id != OpenCodeClient.messageID())
    }

    @Test func reconnectPreservesTheMissingPartOfAReply() throws {
        var transcript = Transcript()
        func page(_ text: String, finished: Bool = false) throws -> Page<Message> {
            let flag = finished ? #","finish":"stop""# : ""
            return try decode(
                #"""
                {"data":[{"id":"m","type":"assistant","content":[{"type":"reasoning","text":"hidden"},{"type":"text","text":"\#(text)"}]\#(flag)}],"cursor":{}}
                """#)
        }
        transcript.load(try page("一"), preservingStream: true)
        transcript.load(try page("一二三"), preservingStream: true)
        transcript.consume(
            try decode(
                #"{"type":"session.text.started","data":{"sessionID":"s","assistantMessageID":"m","ordinal":1}}"#))
        transcript.consume(
            try decode(
                #"{"type":"session.text.delta","data":{"sessionID":"s","assistantMessageID":"m","ordinal":1,"delta":"四"}}"#
            ))
        transcript.load(try page("一二"), preservingStream: true)
        #expect(transcript.lines.map(\.text) == ["一二三四"])
        transcript.load(try page("最终稿", finished: true), preservingStream: true)
        #expect(transcript.lines.map(\.text) == ["最终稿"])
    }

    @Test func formsEncodePrimitiveAnswers() throws {
        let form: OpenForm = try decode(
            #"{"id":"f","title":"Question","fields":[{"key":"a","type":"string","when":[{"key":"b","op":"eq","value":true}]}]}"#
        )
        #expect(!form.fields[0].visible(given: [:]))
        #expect(form.fields[0].visible(given: ["b": .flag(true)]))
        let answers: [String: Answer] = [
            "a": .text("yes"), "b": .flag(true), "c": .choices(["1", "2"]), "d": .number(3),
        ]
        let encoded = try JSONEncoder().encode(answers)
        #expect(try JSONDecoder().decode([String: Answer].self, from: encoded) == answers)
    }
}
