import Foundation
import LightCore
import Testing
@testable import LightAgent

@Suite("OpenCode branches")
struct BranchingTests {
    private let messages = "GET /api/session/ses_offline/message"
    private let fork = "POST /api/session/ses_offline/fork"
    private let childHistory = "GET /api/session/ses_child/message"
    private let childPrompt = "POST /api/session/ses_child/prompt"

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
        let result = try await fixture.client.fork("ses_offline", at: "original", point: .afterTurn)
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
        let result = try await fixture.client.fork("ses_offline", at: "u", point: .afterTurn)
        #expect(result.id == "ses_child")
        let writes = fixture.requests.filter { $0.route.hasPrefix("POST ") }
        try #require(writes.count == 1 && writes[0].route == fork)
        #expect(try writes[0].decode([String: String].self).isEmpty)
    }

    @Test func staleMessagesAttachmentsAndRepeatingCursorsNeverCreateBranches() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let client = fixture.client
        let page = #"""
            {"data":[{"id":"m","type":"user","files":[{"name":"attachment.txt"}]}],"cursor":{"next":"same"}}
            """#
        fixture.plan(messages, Array(repeating: (200, page), count: 3))
        await #expect(throws: OpenCodeError.self) {
            try await client.fork("ses_offline", at: "m", point: .beforeMessage)
        }
        await #expect(throws: OpenCodeError.self) {
            try await client.fork("ses_offline", at: "missing", point: .afterTurn)
        }
        #expect(fixture.requests.filter { $0.route == messages }.count == 3)
        #expect(!fixture.requests.contains { $0.route == fork })
    }

    @Test func wrongProjectOrBoundaryIsRejected() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(fork, [(200, child(before: "u", directory: "/Other")), (200, child(before: "different"))])
        for _ in 0..<2 {
            await #expect(throws: OpenCodeError.self) {
                try await fixture.client.fork("ses_offline", at: "u", point: .beforeMessage)
            }
        }
        #expect(fixture.requests.filter { $0.route == fork }.count == 2)
        #expect(!fixture.requests.contains { $0.route == childPrompt })
    }

    @MainActor
    @Test func failedForkRetainsTheEditAndTheDisplacedDraft() async throws {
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
        fixture.plan(fork, [(409, #"{"message":"Session changed"}"#)])
        assistant.chat.send()
        assistant.chat.send()
        assistant.newChat()
        try await fixture.wait { !assistant.chat.submitting }
        #expect(assistant.chat.id == session.id && assistant.chat.error != nil)
        #expect(assistant.editingID == "u" && assistant.draft == "这次的修改")
        #expect(assistant.chat.transcript.lines == original)
        #expect(fixture.requests.filter { $0.route.hasPrefix("POST ") }.map(\.route) == [fork])
        assistant.cancelEdit()
        #expect(assistant.draft == "还没发的下一条")
    }

    @MainActor
    @Test func failedEditedPromptCanRetryInTheSameBranchWithoutTouchingTheOriginal() async throws {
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
        fixture.plan(fork, [(200, child(before: "u"))])
        fixture.plan(childHistory, [(200, #"{"data":[],"cursor":{}}"#)])
        fixture.plan("POST /api/session/ses_child/model", [(200, "{}")])
        fixture.plan(childPrompt, [(503, "{}"), (503, "{}")])
        assistant.chat.send()
        try await fixture.wait { !assistant.running }
        try #require(assistant.chat.id == "ses_child" && assistant.canRetry)
        #expect(assistant.draft == "修订后的问题" && assistant.editingID == nil)
        #expect(assistant.chat.transcript.lines.isEmpty)
        assistant.retry()
        try await fixture.wait { !assistant.running }
        let writes = fixture.requests.filter { !$0.route.hasPrefix("GET ") }
        try #require(writes.map(\.route) == [fork, "POST /api/session/ses_child/model", childPrompt, childPrompt])
        #expect(try writes[0].decode([String: String].self) == ["before": "u"])
        let prompt = try writes[2].decode([String: String].self)
        #expect(prompt["text"] == "修订后的问题" && prompt["id"] != nil)
        #expect(try writes[3].decode([String: String].self) == prompt)
        assistant.open(session)
        try await fixture.wait { !assistant.chat.loading }
        #expect(assistant.draft == "保留在原对话" && assistant.chat.transcript.lines == original)
    }
}
