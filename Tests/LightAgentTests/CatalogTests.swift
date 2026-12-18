import Foundation
import LightCore
import Testing

@Test func catalogWaitsForProviderStartupInTheRequestedDirectory() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let route = "GET /api/model"
    var directories: [String?] {
        fixture.requests.filter { $0.route == route }.map { $0.queryValue("location[directory]") }
    }
    let empty = #"{"data":[]}"#
    let disabled = #"{"data":[{"providerID":"local","id":"offline","enabled":false}]}"#
    let ready = #"{"data":[{"providerID":"local","id":"chat"}]}"#

    fixture.plan(route, [(200, empty), (200, disabled), (200, ready)])
    let models = try await fixture.client.models()
    #expect(models.map(\.key) == ["local/chat"])
    #expect(directories == Array(repeating: fixture.client.workspace.directory.path, count: 3))

    let path = "/Other/C++ Project"
    fixture.plan(route, Array(repeating: (200, empty), count: 3))
    await #expect(throws: OpenCodeError.self) { try await fixture.client.models(directory: path) }
    #expect(directories == [path, path, path])

    for rejection in [(401, "{}"), (200, "invalid")] {
        fixture.plan(route, [rejection, (200, ready)])
        await #expect(throws: OpenCodeError.self) { try await fixture.client.models(directory: path) }
        #expect(directories == [path])
    }
}
