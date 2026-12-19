import Foundation
import LightCore
import Testing
@testable import LightAgent

@Suite("OpenCode branches")
struct BranchingTests {
    private let messages = "GET /api/session/ses_offline/message"
    private let fork = "POST /api/session/ses_offline/fork"
    private let stage = "POST /api/session/ses_offline/revert/stage"
    private let prompt = "POST /api/session/ses_offline/prompt"
    private let staged = #"{"data":{"messageID":"u","files":[]}}"#

    private func child(before id: String, directory: String = "/Examples") -> String {
        #"""
        {"data":{"id":"ses_child","time":{"updated":1},"location":{"directory":"\#(directory)"},
        "fork":{"sessionID":"ses_offline","boundary":{"type":"before","messageID":"\#(id)"}}}}
        """#
    }

    @Test func forkStopsBeforeTheNextUserTurnEvenAcrossPages() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let recent = #"""
            {"data":[{"id":"latest","type":"user"},{"id":"next","type":"user"}],"cursor":{"next":"page+2"}}
            """#
        let older = #"""
            {"data":[{"id":"reply","type":"assistant"},{"id":"original","type":"user"}],"cursor":{}}
            """#
        fixture.plan(messages, [(200, recent), (200, older)])
        fixture.plan(fork, [(200, child(before: "next"))])
        let result = try await fixture.client.fork("ses_offline", at: "original")
        #expect(result.id == "ses_child" && result.originID == "ses_offline")
        let pages = fixture.requests.filter { $0.route == messages }
        try #require(pages.count == 2)
        #expect(pages[0].queryValue("order") == "desc" && pages[0].queryValue("type") == "user")
        #expect(pages[1].queryValue("cursor") == "page+2")
        let writes = fixture.requests.filter { $0.route.hasPrefix("POST ") }
        try #require(writes.count == 1 && writes[0].route == fork)
        #expect(try writes[0].decode([String: String].self) == ["before": "next"])
    }

    @Test func lastTurnIncludesItsAnswerAndNeverResendsTheQuestion() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let result = try await fixture.client.fork("ses_offline", at: "u")
        #expect(result.id == "ses_child")
        let writes = fixture.requests.filter { $0.route.hasPrefix("POST ") }
        try #require(writes.count == 1 && writes[0].route == fork)
        #expect(try writes[0].decode([String: String].self).isEmpty)
    }

    @Test func staleMessagesAndRepeatingCursorsNeverWrite() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let client = fixture.client
        let page = #"""
            {"data":[{"id":"m","type":"user","files":[{"name":"attachment.txt"}]}],"cursor":{"next":"same"}}
            """#
        fixture.plan(messages, Array(repeating: (200, page), count: 3))
        await #expect(throws: OpenCodeError.self) {
            try await client.replace(["m", "later"], session: "ses_offline", text: "new", messageID: "id", files: [])
        }
        await #expect(throws: OpenCodeError.self) {
            try await client.fork("ses_offline", at: "missing")
        }
        #expect(fixture.requests.filter { $0.route == messages }.count == 3)
        #expect(!fixture.requests.contains { $0.route.hasPrefix("POST") })
    }

    @Test func wrongProjectOrBoundaryIsRejected() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(fork, [(200, child(before: "u", directory: "/Other")), (200, child(before: "different"))])
        for _ in 0..<2 {
            await #expect(throws: OpenCodeError.self) {
                try await fixture.client.fork("ses_offline", at: "u")
            }
        }
        #expect(fixture.requests.filter { $0.route == fork }.count == 2)
        #expect(!fixture.requests.contains { $0.route.hasSuffix("/prompt") })
    }

    @MainActor
    @Test func failedStageRetainsTheEditAndTheDisplacedDraft() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let session = try await fixture.client.session("ses_offline")
        assistant.open(session)
        try await fixture.wait { !assistant.chat.loading }
        let original = assistant.chat.transcript.lines
        assistant.draft = "还没发的下一条"
        assistant.messageAction(.edit, id: "u", key: session.id)
        assistant.draft = "这次的修改"
        fixture.plan(stage, [(409, #"{"message":"Session changed"}"#)])
        assistant.chat.send()
        assistant.chat.send()
        assistant.newChat()
        try await fixture.wait { !assistant.chat.submitting && !assistant.chat.loading }
        #expect(assistant.chat.id == session.id && assistant.chat.error != nil)
        #expect(assistant.editingID == "u" && assistant.draft == "这次的修改")
        #expect(assistant.chat.transcript.lines == original)
        #expect(fixture.requests.filter { $0.route.hasPrefix("POST ") }.map(\.route) == [stage])
        assistant.cancelEdit()
        #expect(assistant.draft == "还没发的下一条")
    }

    @MainActor
    @Test func failedEditedPromptRestoresHistoryAndRetriesInPlace() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let session = try await fixture.client.session("ses_offline")
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.open(session)
        try await fixture.wait { !assistant.chat.loading }
        let original = assistant.chat.transcript.lines
        assistant.draft = "保留在原对话"
        assistant.messageAction(.edit, id: "u", key: session.id)
        assistant.draft = "修订后的问题"
        let base = #""id":"ses_offline","time":{"updated":1},"location":{"directory":"/Examples"}"#
        let model = #"{"providerID":"openai","id":"gpt-6.3-astra","variant":"high"}"#
        let current = #"{"data":{\#(base),"model":\#(model)}}"#
        let pending = #"{"data":{\#(base),"revert":{"messageID":"u"}}}"#
        let clear = "DELETE /api/session/ses_offline/revert"
        fixture.plan(
            "GET /api/session/ses_offline",
            [
                (200, current), (200, pending), (200, current),
                (200, current), (200, pending), (200, current),
            ])
        fixture.plan(stage, [(200, staged), (200, staged)])
        fixture.plan(clear, [(204, ""), (204, "")])
        fixture.plan(prompt, [(503, "{}"), (503, "{}")])
        assistant.chat.send()
        try await fixture.wait { !assistant.running && !assistant.chat.loading }
        try #require(assistant.chat.id == session.id && assistant.canRetry)
        #expect(assistant.draft == "修订后的问题" && assistant.editingID == "u")
        #expect(assistant.chat.transcript.lines == original)
        assistant.retry()
        try await fixture.wait { !assistant.running && !assistant.chat.loading }
        let writes = fixture.requests.filter { !$0.route.hasPrefix("GET ") }
        try #require(writes.map(\.route) == [stage, prompt, clear, stage, prompt, clear])
        struct Stage: Decodable { let messageID: String; let files: Bool }
        let body = try writes[0].decode(Stage.self)
        #expect(body.messageID == "u" && !body.files)
        let sent = try writes[1].decode([String: String].self)
        #expect(sent["text"] == "修订后的问题" && sent["id"] != nil)
        #expect(try writes[4].decode([String: String].self) == sent)
        assistant.cancelEdit()
        #expect(assistant.draft == "保留在原对话" && assistant.chat.transcript.lines == original)
    }
}
