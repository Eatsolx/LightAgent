import Foundation
import LightCore
import Testing

@Suite("LightAgent workspace")
struct WorkspaceTests {
    @Test func newSessionsUseAPrivateDirectoryAndRejectAnUnexpectedLocation() async throws {
        struct Creation: Decodable {
            let location: Session.Location
            let metadata: [String: String]
            let model: ModelRef
        }

        let fixture = try Fixture()
        defer { fixture.close() }
        let client = fixture.client
        let path = client.workspace.directory.path
        #expect(path == fixture.root.appending(path: "Library/Application Support/lightagent").path)
        let route = "POST /api/session"
        func session(in directory: String) -> String {
            #"""
            {"data":{"id":"s","time":{"updated":1},"location":{"directory":"\#(directory)"}}}
            """#
        }
        fixture.plan(route, [(200, session(in: path)), (200, session(in: "/Other"))])
        let created = try await client.create(model: .luna, access: .ask)
        #expect(client.workspace.contains(created))
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        let call = try #require(fixture.requests.first)
        let body = try call.decode(Creation.self)
        #expect(body.location.directory == path && body.metadata["client"] == "LightAgent")
        #expect(body.model == .luna)
        await #expect(throws: OpenCodeError.self) { try await client.create(model: .luna, access: .ask) }
    }

    @Test func symbolicLinkNeverRedirectsNewConversations() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let directory = fixture.client.workspace.directory
        let manager = FileManager.default
        try manager.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: directory, withDestinationURL: fixture.root)
        await #expect(throws: (any Error).self) { try await fixture.client.create(model: .luna, access: .allow) }
        #expect(fixture.requests.isEmpty)
    }

    @Test func onlyAnExplicitScopeChangeShowsOtherProjects() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let client = fixture.client
        _ = try await client.sessions(search: "C++ & 中文", archived: true)
        _ = try await client.sessions(cursor: "page+2")
        _ = try await client.sessions(scope: .all)
        let calls = fixture.requests
        try #require(calls.count == 3)
        #expect(calls[0].queryValue("directory") == client.workspace.directory.path)
        #expect(calls[0].queryValue("search") == "C++ & 中文" && calls[0].queryValue("archived") == "true")
        #expect(calls[1].queryValue("cursor") == "page+2" && calls[1].queryValue("directory") == nil)
        #expect(calls[2].queryValue("directory") == nil && calls[2].queryValue("archived") == "false")
    }
}
