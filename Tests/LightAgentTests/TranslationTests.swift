import Foundation
import LightCore
import Testing

@Test func translationRetriesOnlyAnExplicitPreGenerationRejection() async throws {
    struct Body: Decodable, Equatable {
        let model: ModelRef
        let prompt: String
    }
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
    let calls = try requests.map { try $0.decode(Body.self) }
    try #require(calls.count == 2)
    #expect(calls[0] == calls[1])
    #expect(calls[0].model == .luna && calls[0].prompt.contains("Good morning."))

    fixture.plan(route, [(502, scope), (502, scope), (200, success)])
    await #expect(throws: OpenCodeError.self) { try await generate() }
    #expect(requests.count == 2)

    for rejection in [(401, scope), (502, #"{"message":"quota"}"#), (200, #"{"data":{"text":""}}"#)] {
        fixture.plan(route, [rejection, (200, success)])
        await #expect(throws: OpenCodeError.self) { try await generate() }
        #expect(requests.count == 1)
    }
}
