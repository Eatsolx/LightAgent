import LightCore
import SwiftUI
import UniformTypeIdentifiers

enum AttachmentSource: Sendable {
    case file(URL)
    case image(Data)

    static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .init(UTType.jpeg.identifier), .init(UTType.webP.identifier), .init(UTType.gif.identifier), .tiff,
    ]
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + imageTypes

    @MainActor
    static func read(_ board: NSPasteboard) -> [Self] {
        if board.availableType(from: [.fileURL]) != nil,
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            return urls.map(Self.file)
        }
        if let type = board.availableType(from: imageTypes), let data = board.data(forType: type) {
            return [.image(data)]
        }
        return []
    }

    @concurrent
    static func load(_ sources: [Self], used: Int) async throws -> [PromptFile] {
        var total = used
        return try sources.map { item in
            let file: PromptFile
            switch item {
            case .file(let url): file = try PromptFile(url: url)
            case .image(let data):
                let suffix = UUID().uuidString.prefix(5)
                file = try PromptFile(name: "粘贴的图片-\(suffix).png", data: data, pastedImage: true)
            }
            total += file.data.count
            guard total <= PromptFile.maxBytes else { throw PromptFile.Failure.tooLarge }
            return file
        }
    }
}

struct AttachmentStrip: View {
    let chat: Conversation
    static let height: CGFloat = 46

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(chat.files) { file in
                    HStack(spacing: 6) {
                        if let bytes = file.preview, let image = NSImage(data: bytes) {
                            Image(nsImage: image).resizable().scaledToFill()
                                .frame(width: 32, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            Image(systemName: file.mime == "application/pdf" ? "doc.richtext" : "doc.text")
                                .font(.system(size: 19)).frame(width: 28).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: file.name).font(.system(size: 12, weight: .medium))
                                .lineLimit(1).truncationMode(.middle)
                            Text(file.data.count.formatted(.byteCount(style: .file)))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 125, alignment: .leading)
                        Button {
                            chat.removeFile(file.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(
                                width: 22, height: 30)
                        }
                        .buttonStyle(.plain).accessibilityLabel("移除 \(file.name)").disabled(!chat.canAttach)
                    }
                    .padding(.horizontal, 6).frame(height: 42)
                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
                    .help(file.name)
                }
                if chat.importing { ProgressView().controlSize(.small).padding(.horizontal, 8) }
            }
            .padding(.horizontal, 5).frame(height: Self.height)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.trailing, for: .sizeChanges)
        .frame(height: Self.height)
    }
}

/// Accept a drop on the glass around the text editor as well as in the editor.
final class AttachmentDropView: NSView {
    weak var assistant: Assistant?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let assistant, !assistant.isTranslation, assistant.chat.canAttach,
            sender.draggingSourceOperationMask.contains(.copy)
        else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let assistant else { return false }
        return assistant.acceptAttachments(sender.draggingPasteboard)
    }
}
