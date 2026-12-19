import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A snapshot of the chosen content. Neither sending nor retrying reads a path.
public struct PromptFile: Identifiable, Sendable, Encodable {
    public let id = UUID()
    public let name: String
    public let mime: String
    public let data: Data
    public let preview: Data?

    public static let maxCount = 10
    public static let maxBytes = 20_000_000

    public enum Failure: LocalizedError {
        case notFile, empty, tooLarge, tooMany, invalidImage, unsupported

        public var errorDescription: String? {
            switch self {
            case .notFile: "请添加普通文件，暂不支持文件夹或链接。"
            case .empty: "文件内容为空。"
            case .tooLarge: "每条消息的附件合计不能超过 20 MB。"
            case .tooMany: "每条消息最多添加 10 个附件。"
            case .invalidImage: "图片损坏或尺寸过大，请换一张图片。"
            case .unsupported: "请选择图片、PDF、UTF-8 文本或代码文件。"
            }
        }
    }

    public init(url: URL) throws {
        guard url.isFileURL else { throw Failure.notFile }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw Failure.notFile }
        guard (info.fileSize ?? 0) <= Self.maxBytes else { throw Failure.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: Self.maxBytes + 1) ?? Data()
        try self.init(name: url.lastPathComponent, data: bytes)
    }

    public init(name: String, data: Data, pastedImage: Bool = false) throws {
        guard !data.isEmpty else { throw Failure.empty }
        guard data.count <= Self.maxBytes else { throw Failure.tooLarge }
        let ext = (name as NSString).pathExtension
        if !pastedImage && data.starts(with: "%PDF-".utf8) {
            mime = "application/pdf"
            preview = nil
        } else if let source = CGImageSourceCreateWithData(data as CFData, nil),
            let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
            type.conforms(to: .image), type != .svg
        {
            guard let thumbnail = Self.thumbnail(source, size: 192),
                let jpeg = Self.encode(thumbnail, as: .jpeg)
            else { throw Failure.invalidImage }
            preview = jpeg
            if [.png, .jpeg, .gif, .webP].contains(type), let mime = type.preferredMIMEType {
                self.mime = mime
            } else {
                // Normalize screenshot TIFFs, HEIC and other native formats.
                guard let image = Self.thumbnail(source, size: 4096),
                    let png = Self.encode(image, as: .png)
                else { throw Failure.invalidImage }
                guard png.count <= Self.maxBytes else { throw Failure.tooLarge }
                self.data = png
                self.name = (name as NSString).deletingPathExtension + ".png"
                mime = "image/png"
                return
            }
        } else {
            guard !pastedImage, !data.contains(0), String(data: data, encoding: .utf8) != nil,
                ext.lowercased() != "pdf",
                ext.lowercased() == "svg" || UTType(filenameExtension: ext)?.conforms(to: .image) != true
            else { throw Failure.unsupported }
            mime = "text/plain"
            preview = nil
        }
        if pastedImage, let suffix = UTType(mimeType: mime)?.preferredFilenameExtension {
            self.name = (name as NSString).deletingPathExtension + "." + suffix
        } else {
            self.name = name
        }
        self.data = data
    }

    static func previewImage(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let thumbnail = thumbnail(source, size: 192)
        else { return nil }
        return encode(thumbnail, as: .jpeg)
    }

    private static func thumbnail(_ source: CGImageSource, size: Int) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            height > 0, width > 0, width <= 100_000_000 / height
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }

    private enum CodingKeys: String, CodingKey { case uri, name }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(name, forKey: .name)
        try values.encode("data:\(mime);base64,\(data.base64EncodedString())", forKey: .uri)
    }
}
