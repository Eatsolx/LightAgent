import Foundation
import LightCore
import Testing
@testable import LightAgent

private struct GenerationBody: Decodable, Equatable {
    let model: ModelRef
    let prompt: String
}

@Test func translationRetriesPreGenerationRejectionsOnlyOnce() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let route = "POST /api/experimental/generate/text"
    var requests: [Fixture.Request] { fixture.requests.filter { $0.route == route } }
    func generate() async throws -> String {
        try await fixture.client.translate("Good morning.", target: .chinese, model: .luna)
    }
    let scope = #"{"message":"Missing scopes: api.responses.write."}"#
    let success = #"{"data":{"text":"早上好。 "}}"#
    fixture.plan(route, [(502, scope), (200, success)])
    #expect(try await generate() == "早上好。")
    let calls = try requests.map { try $0.decode(GenerationBody.self) }
    try #require(calls.count == 2)
    #expect(calls[0] == calls[1])
    #expect(calls[0].model == .luna && calls[0].prompt.contains("Good morning."))

    fixture.plan(route, [(502, scope), (502, scope), (200, success)])
    await #expect(throws: OpenCodeError.self) { try await generate() }
    #expect(requests.count == 2)

    for rejection in [
        (401, scope), (502, #"{"message":"quota"}"#), (502, #"{"message":"ETIMEDOUT"}"#),
        (403, #"{"message":"ECONNRESET"}"#), (200, #"{"data":{"text":""}}"#),
    ] {
        fixture.plan(route, [rejection, (200, success)])
        await #expect(throws: OpenCodeError.self) { try await generate() }
        #expect(requests.count == 1)
    }
}

@Suite("Translation history")
@MainActor
struct TranslationHistoryTests {
    private let route = "POST /api/experimental/generate/text"
    private let reset = (
        502,
        #"{"message":"ECONNRESET: The socket connection was closed unexpectedly. For more information, pass `verbose: true` in the second argument to fetch()"}"#
    )

    @Test func connectionResetAfterCatalogRefreshRecoversInPlace() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(
            route,
            [(404, #"{"message":"Model not found"}"#), reset, (200, #"{"data":{"text":"根据面积公式，"}}"#)])
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.translateSelection("By the area formula,")
        try await fixture.wait { !assistant.running }
        #expect(assistant.error == nil)
        #expect(assistant.translation.lines.map(\.text) == ["By the area formula,", "根据面积公式，"])
        let calls = try fixture.requests.filter { $0.route == route }.map { try $0.decode(GenerationBody.self) }
        try #require(calls.count == 3)
        #expect(calls[0] == calls[1] && calls[1] == calls[2] && calls[2].model == .luna)
    }

    @Test func repeatedResetsAllowManualRetryWithoutDuplicatingTheSource() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(route, [reset, reset, reset, (200, #"{"data":{"text":"你好"}}"#)])
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.translateSelection("Hello")
        let id = assistant.translation.sourceID
        try await fixture.wait { !assistant.running }
        #expect(fixture.requests.filter { $0.route == route }.count == 3)
        #expect(assistant.error == "模型连接中断，请稍后重试。" && assistant.canRetry)
        assistant.retry()
        try await fixture.wait { !assistant.running }
        #expect(assistant.error == nil && assistant.translation.sourceID == id)
        #expect(assistant.translation.lines.map(\.text) == ["Hello", "你好"])
    }

    @Test func stoppingDuringResetBackoffPreventsAnotherRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(route, [reset, (200, #"{"data":{"text":"你好"}}"#)])
        let thread = Translation(client: fixture.client)
        thread.run("Hello")
        try await fixture.wait { fixture.requests.contains { $0.route == route } }
        thread.stop()
        try await Task.sleep(for: .milliseconds(750))
        #expect(fixture.requests.filter { $0.route == route }.count == 1)
        #expect(thread.error == nil && thread.lines.last?.text == "已停止翻译")
    }

    @Test func providerResetDoesNotReplayChat() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let prompt = "POST /api/session/ses_offline/prompt"
        fixture.plan(prompt, [reset])
        await #expect(throws: OpenCodeError.self) {
            try await fixture.client.prompt("Hello", session: "ses_offline", messageID: OpenCodeClient.messageID())
        }
        #expect(fixture.requests.filter { $0.route == prompt }.count == 1)
    }

    @Test func selectionsAndManualInputShareOneThreadWithoutSharingPrompts() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(
            route,
            [
                (200, #"{"data":{"text":"第一次划词"}}"#),
                (200, #"{"data":{"text":"Second paragraph"}}"#),
                (200, #"{"data":{"text":"第三次划词"}}"#),
            ])
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.draft = "Chat draft"
        assistant.translateSelection("First selection")
        try await fixture.wait { !assistant.running }
        let first = Timeline(assistant)
        assistant.draft = "第二段"
        assistant.submit()
        try await fixture.wait { !assistant.running }
        assistant.draft = "Translation draft"
        assistant.toggleTranslation()
        #expect(assistant.draft == "Chat draft" && assistant.chat.id == nil)
        assistant.newConversation()
        assistant.translateSelection("Third selection")
        try await fixture.wait { !assistant.running }
        let final = Timeline(assistant)
        #expect(assistant.translations.count == 1 && first.key == final.key)
        #expect(final.rows.starts(with: first.rows))
        #expect(
            final.rows.map(\.text) == [
                "First selection", "第一次划词", "第二段", "Second paragraph", "Third selection", "第三次划词",
            ])
        #expect(assistant.draft == "Translation draft")
        assistant.missingSelection(needsPermission: false)
        #expect(Timeline(assistant).rows == final.rows && assistant.draft == "Translation draft")
        let calls = try fixture.requests.filter { $0.route == route }.map { try $0.decode(GenerationBody.self) }
        try #require(calls.count == 3)
        #expect(calls.allSatisfy { $0.model == .luna })
        for (index, call) in calls.enumerated() {
            let included = final.rows.filter { call.prompt.contains($0.text) }
            #expect(included == [final.rows[2 * index]])
            #expect(!call.prompt.contains("draft"))
        }
        #expect(!fixture.requests.contains { $0.route.contains("/api/session") })
    }

    @Test func onlyExplicitNewTranslationSplitsHistoryAndRetainsDrafts() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.translateSelection("First thread")
        let original = assistant.translation
        assistant.draft = "Keep this draft"
        assistant.newConversation()
        let next = assistant.translation
        #expect(assistant.isTranslation && next.id != original.id && next.isEmpty)
        #expect(assistant.translations.count == 2 && !assistant.expanded)
        assistant.newConversation()
        #expect(assistant.translation === next && assistant.translations.count == 2)
        try await fixture.wait { !original.running }
        #expect(original.result != nil && next.lines.isEmpty)
        let previous = original.lines
        assistant.translateSelection("Another thread")
        try await fixture.wait { !assistant.running }
        assistant.draft = "Separate draft"
        assistant.popover = .history
        assistant.openTranslation(original.id)
        #expect(assistant.popover == nil && assistant.translation === original)
        #expect(assistant.draft == "Keep this draft" && Timeline(assistant).rows == previous)
        assistant.messageAction(.edit, id: try #require(next.sourceID), key: next.id)
        #expect(assistant.editingID == nil)
        assistant.translateSelection("Back to the first thread")
        try await fixture.wait { !assistant.running }
        #expect(original.count == 2 && original.lines.starts(with: previous))
        #expect(next.count == 1 && next.draft == "Separate draft")
        assistant.newConversation()
        assistant.openTranslation(next.id)
        #expect(assistant.translations.count == 2 && assistant.draft == "Separate draft")
        assistant.clearTranslation()
        #expect(next.isEmpty && !assistant.expanded && !assistant.canRetry)
        assistant.openTranslation(original.id)
        #expect(assistant.translations.count == 1 && original.count == 2)
        let relaunched = Assistant(client: fixture.client, defaults: fixture.defaults)
        #expect(relaunched.translations.count == 1 && relaunched.translation.isEmpty)
    }

    @Test func outOfOrderResultsStayWithTheirSources() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(
            route,
            [
                (200, #"{"data":{"text":"后发先到"}}"#),
                (200, #"{"data":{"text":"先发后到"}}"#),
            ])
        let thread = Translation(client: fixture.client)
        // Hold only the first request at its connection barrier.
        let (stream, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let connection = Task { for await _ in stream {} }
        thread.run("First", after: connection)
        thread.run("Second")
        try await fixture.wait { !thread.waiting }
        #expect(thread.running && thread.result == "后发先到")
        #expect(thread.lines.map(\.role) == [.user, .notice, .user, .assistant])
        let sources = thread.lines.filter { $0.role == .user }
        gate.finish()
        try await fixture.wait { !thread.running }
        #expect(thread.lines.map(\.text) == ["First", "先发后到", "Second", "后发先到"])
        #expect(thread.lines.filter { $0.role == .user } == sources)
        #expect(thread.source == "Second" && thread.result == "后发先到")
    }

    @Test func manualSubmissionsCanFollowAPendingSelection() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        assistant.translateSelection("First selection")
        for draft in ["第二段", "Third passage"] {
            #expect(assistant.running)
            assistant.draft = draft
            try #require(assistant.canSubmit)
            assistant.submit()
            #expect(assistant.draft.isEmpty && !assistant.canSubmit)
        }
        let pending = Timeline(assistant)
        #expect(pending.rows.map(\.role) == [.user, .notice, .user, .notice, .user])
        try await fixture.wait { !assistant.running }
        let complete = Timeline(assistant)
        #expect(complete.key == pending.key)
        #expect(complete.rows.filter { $0.role == .user }.map(\.text) == ["First selection", "第二段", "Third passage"])
        #expect(complete.rows.filter { $0.role == .assistant }.count == 3)
        #expect(fixture.requests.filter { $0.route == route }.count == 3)
    }

    @Test func editingRetryingAndRetargetingAnOlderSourceOnlyReplaceThatPair() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.plan(
            route,
            [
                (200, #"{"data":{"text":"你好"}}"#),
                (200, #"{"data":{"text":"再见"}}"#),
                (500, #"{"message":"Please retry"}"#),
                (200, #"{"data":{"text":"早上好"}}"#),
                (200, #"{"data":{"text":"Bonjour"}}"#),
            ])
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.translateSelection("Hello")
        try await fixture.wait { !assistant.running }
        assistant.translateSelection("Goodbye")
        try await fixture.wait { !assistant.running }
        let timeline = Timeline(assistant)
        let first = try #require(timeline.rows.first)
        assistant.messageAction(.edit, id: first.id, key: timeline.key)
        #expect(assistant.draft == "Hello")
        assistant.draft = "Good morning"
        assistant.submit()
        try await fixture.wait { !assistant.running }
        #expect(assistant.error == "Please retry" && assistant.canRetry)
        #expect(Timeline(assistant).rows.suffix(2) == timeline.rows.suffix(2))
        assistant.retry()
        try await fixture.wait { !assistant.running }
        #expect(assistant.error == nil && assistant.translation.result == "早上好")
        assistant.setTarget(.french)
        try await fixture.wait { !assistant.running }
        let updated = Timeline(assistant)
        #expect(updated.key == timeline.key && updated.rows.map(\.id) == timeline.rows.map(\.id))
        #expect(updated.rows.map(\.text) == ["Good morning", "Bonjour", "Goodbye", "再见"])
    }

    @Test func clearingWhileRequestsArePendingLeavesNoStaleResults() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let thread = Translation(client: fixture.client)
        let (stream, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let connection = Task { for await _ in stream {} }
        thread.run("First", after: connection)
        thread.run("Second", after: connection)
        thread.stop()
        #expect(!thread.running && thread.lines.map(\.role) == [.user, .notice, .user, .notice])
        thread.run("Third", after: connection)
        thread.clear()
        #expect(thread.isEmpty && !thread.running)
        gate.finish()
        thread.run("Fourth")
        try await fixture.wait { !thread.running }
        #expect(thread.count == 1 && thread.source == "Fourth" && thread.result != nil)
        #expect(fixture.requests.filter { $0.route == route }.count == 1)
    }
}
