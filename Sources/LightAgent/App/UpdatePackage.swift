import Foundation
import Security

enum UpdateFailure: LocalizedError {
    case unsupported, invalid, incompatible, signature, destination, network, oldVersion

    var errorDescription: String? {
        switch self {
        case .unsupported: "当前应用使用了临时签名，无法验证更新。请先安装固定签名版。"
        case .invalid: "更新包不完整或版本信息有误。"
        case .incompatible: "这个版本暂未提供适用于本机的签名更新包。"
        case .signature: "更新签名与当前应用不匹配。请使用原签名身份打包的版本。"
        case .destination: "无法替换应用。请确认 LightAgent 位于可写的应用程序目录中。"
        case .network: "无法连接 GitHub，请检查网络后重试。"
        case .oldVersion: "更新版本过旧，已保留当前版本。"
        }
    }
}

struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    private let parts: [UInt]
    var description: String { parts.map(String.init).joined(separator: ".") }

    init?(_ text: String) {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        parts = fields.compactMap { UInt($0) }
        guard fields.count == 3, parts.count == 3, description == text else { return nil }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

/// Verify the archive with the key in the running app before unpacking it.
/// The extracted app must also satisfy the original designated requirement.
struct UpdatePackage: Sendable {
    let archive: Data
    let signature: Data
    static let limit = 64 * 1024 * 1024

    static func local(_ url: URL) throws -> Self {
        let sig = url.appendingPathExtension("sig")
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit,
            let length = try sig.resourceValues(forKeys: [.fileSizeKey]).fileSize, length <= 1024
        else { throw UpdateFailure.invalid }
        return try Self(archive: Data(contentsOf: url), signature: Data(contentsOf: sig))
    }

    private static func appCode(_ url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
        else { throw UpdateFailure.signature }
        return code
    }

    private static func certificate(_ code: SecStaticCode) throws -> SecCertificate {
        var info: CFDictionary?
        guard
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let details = info as? [String: Any],
            details[kSecCodeInfoIdentifier as String] as? String == "local.lightagent.mac",
            let certificates = details[kSecCodeInfoCertificates as String] as? [SecCertificate],
            let leaf = certificates.first
        else { throw UpdateFailure.unsupported }
        return leaf
    }

    static func verify(_ archive: Data, signature: Data, with key: SecKey) throws {
        guard !archive.isEmpty, archive.count <= limit,
            SecKeyVerifySignature(
                key, .rsaSignatureMessagePKCS1v15SHA256, archive as CFData, signature as CFData, nil)
        else { throw UpdateFailure.signature }
    }

    static func info(_ app: URL) throws -> (version: AppVersion, build: UInt) {
        let plist = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard let values = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
            values["CFBundleIdentifier"] as? String == "local.lightagent.mac",
            values["CFBundleExecutable"] as? String == "LightAgent",
            values["LightAgentUpdateFormat"] as? Int == 1,
            let name = values["CFBundleShortVersionString"] as? String, let version = AppVersion(name),
            let value = values["CFBundleVersion"] as? String, let build = UInt(value)
        else { throw UpdateFailure.invalid }
        return (version, build)
    }

    static func checkVersion(
        from current: (version: AppVersion, build: UInt), to next: (version: AppVersion, build: UInt),
        expected: AppVersion?
    ) throws {
        if let expected {
            guard expected == next.version else { throw UpdateFailure.invalid }
            guard next.version > current.version, next.build > current.build else { throw UpdateFailure.oldVersion }
        } else {
            // A local test may rebuild an unreleased version with the same number.
            guard next.version >= current.version, next.build >= current.build else { throw UpdateFailure.oldVersion }
        }
    }

    func prepare(for app: URL, expected: AppVersion?) throws -> Prepared {
        let fm = FileManager.default
        let parent = app.deletingLastPathComponent()
        guard app.pathExtension == "app", try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
            fm.isWritableFile(atPath: parent.path)
        else { throw UpdateFailure.destination }
        var running: SecCode?
        var originalCode: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
            SecCodeCopyStaticCode(running, [], &originalCode) == errSecSuccess, let original = originalCode
        else { throw UpdateFailure.unsupported }
        let signer = try Self.certificate(original)
        var requirement: SecRequirement?
        guard let key = SecCertificateCopyKey(signer),
            SecCodeCopyDesignatedRequirement(original, [], &requirement) == errSecSuccess, let requirement
        else { throw UpdateFailure.unsupported }
        guard SecStaticCodeCheckValidity(try Self.appCode(app), [], requirement) == errSecSuccess else {
            throw UpdateFailure.signature
        }
        try Self.verify(archive, signature: signature, with: key)

        let root = parent.appending(path: ".lightagent-update-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let file = root.appending(path: "update.zip")
            try archive.write(to: file, options: .withoutOverwriting)
            let unpack = Process()
            unpack.executableURL = URL(filePath: "/usr/bin/ditto")
            unpack.arguments = ["-x", "-k", file.path, root.path]
            try unpack.run()
            unpack.waitUntilExit()
            guard unpack.terminationStatus == 0 else { throw UpdateFailure.invalid }
            let next = root.appending(path: "LightAgent.app", directoryHint: .isDirectory)
            guard try next.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw UpdateFailure.invalid
            }
            let code = try Self.appCode(next)
            guard SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
                try SecCertificateCopyData(Self.certificate(code)) == SecCertificateCopyData(signer)
            else { throw UpdateFailure.signature }
            try Self.checkVersion(from: Self.info(app), to: Self.info(next), expected: expected)
            return Prepared(app: app, replacement: next)
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    struct Prepared: Sendable {
        let app: URL
        let replacement: URL

        /// Both bundles stay on the same volume. Swap again to roll back a launch failure.
        func swap() throws {
            guard renamex_np(app.path, replacement.path, UInt32(RENAME_SWAP)) == 0 else {
                throw UpdateFailure.destination
            }
        }

        func cleanUp() { try? FileManager.default.removeItem(at: replacement.deletingLastPathComponent()) }
    }
}
