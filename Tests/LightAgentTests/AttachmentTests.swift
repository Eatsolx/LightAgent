import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LightAgent
@testable import LightCore

extension Fixture {
    static func redImage(type: UTType = .png) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let data = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(output))
        return data as Data
    }
}

@Suite("Chat attachments")
@MainActor
struct AttachmentTests {
    @Test func imageFormatsAndValidation() throws {
        let png = try Fixture.redImage()
        let image = try PromptFile(name: "screen.png", data: png)
        #expect(image.data == png && image.preview != nil && image.mime == "image/png")
        let tiff = try PromptFile(name: "shot.tiff", data: Fixture.redImage(type: .tiff))
        #expect(tiff.name == "shot.png" && tiff.mime == "image/png")
        #expect(tiff.data.starts(with: [137, 80, 78, 71]))
        #expect(try PromptFile(name: "notes.pdf", data: Data("%PDF-1.7".utf8)).mime == "application/pdf")
        for contents in [Data(), Data([0, 1, 2]), Data("invalid".utf8), Data(count: PromptFile.maxBytes + 1)] {
            #expect(throws: PromptFile.Failure.self) { try PromptFile(name: "test.png", data: contents) }
        }
    }

    @Test func pasteAndEditKeepDraftFilesSeparate() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        let chat = assistant.chat
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("ordinary text", forType: .string)
        #expect(!assistant.acceptAttachments(board))
        board.clearContents()
        let data = try Fixture.redImage()
        board.setData(data, forType: .png)
        #expect(assistant.acceptAttachments(board))
        try await fixture.wait { !chat.importing }
        let file = try #require(chat.files.first)
        #expect(file.data == data && assistant.canSubmit && assistant.draft.isEmpty)
        assistant.toggleTranslation()
        #expect(!assistant.acceptAttachments(board) && !assistant.canSubmit)
        assistant.toggleTranslation()
        let session = try #require(try await fixture.client.sessions().data.first)
        assistant.open(session)
        try await fixture.wait { !chat.loading }
        #expect(chat.files.isEmpty)
        let url = fixture.root.appending(path: "说明.md")
        try Data("# 标题".utf8).write(to: url)
        board.clearContents()
        board.writeObjects([url as NSURL])
        #expect(assistant.acceptAttachments(board))
        try await fixture.wait { !chat.importing }
        #expect(chat.files.first?.name == "说明.md")
        chat.edit("u")
        #expect(chat.files.isEmpty && chat.editingID == "u")
        chat.cancelEdit()
        #expect(chat.files.first?.name == "说明.md")
        assistant.newChat()
        #expect(chat.files.first?.id == file.id)
        chat.removeFile(file.id)
        #expect(!assistant.canSubmit)
    }

    @Test func failuresKeepTheOriginalBytesAndDeduplicateRetries() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let chat = Conversation(client: fixture.client, defaults: fixture.defaults)
        let session = try #require(try await fixture.client.sessions().data.first)
        chat.open(session, fallbackModel: .luna)
        try await fixture.wait { !chat.loading }
        let route = "POST /api/session/\(session.id)/prompt"
        fixture.plan(route, [(503, "{}"), (503, "{}")])
        let url = fixture.root.appending(path: "sample.swift")
        let data = Data("let x = 1".utf8)
        try data.write(to: url)
        chat.attach([.file(url)])
        try await fixture.wait { !chat.importing }
        try Data("changed".utf8).write(to: url)
        chat.send()
        try await fixture.wait { !chat.running }
        try #require(chat.canRetry && chat.files.first?.data == data)
        chat.retry()
        try await fixture.wait { !chat.running }
        struct Payload: Decodable {
            let files: [[String: String]]
            let id: String
            let text: String
        }
        let sends = try fixture.requests.filter { $0.route == route }.map { try $0.decode(Payload.self) }
        try #require(sends.count == 2)
        #expect(sends[0].id == sends[1].id && sends[0].text.isEmpty)
        #expect(
            sends[1].files == [["name": "sample.swift", "uri": "data:text/plain;base64,\(data.base64EncodedString())"]])
        chat.removeFile(try #require(chat.files.first?.id))
        #expect(!chat.canRetry)
    }

    @Test func rejectedBatchAndModelLimitations() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = #"{"id":"text","providerID":"p","capabilities":{"input":["text"]}}"#
        fixture.plan("GET /api/model", [(200, #"{"data":[\#(model)]}"#)])
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        let chat = assistant.chat
        chat.attach(Array(repeating: .file(fixture.root), count: PromptFile.maxCount + 1))
        #expect(chat.attachmentError == PromptFile.Failure.tooMany.localizedDescription)
        let image = try Fixture.redImage()
        chat.attach([.image(image), .file(fixture.root)])
        try await fixture.wait { !chat.importing }
        #expect(chat.attachmentError != nil && chat.files.isEmpty)
        chat.attach([.image(image)])
        try await fixture.wait { !chat.importing }
        #expect(assistant.fileWarning?.contains("不支持图片") == true && !assistant.canSubmit)
    }
}
