import Foundation
import Security
import Testing
@testable import LightAgent

@Suite("LightAgent updates")
struct UpdateTests {
    @Test
    func versionsAreNumericAndCanonical() throws {
        let oldest = try #require(AppVersion("1.9.15"))
        let next = try #require(AppVersion("1.10.0"))
        #expect(oldest < next)
        #expect(next.description == "1.10.0")
        for tag in ["v1.0.0", "1..0", "1.1", "1.0.0-beta", "01.0.0", "1.1.1/other", "-1.0.0", "1.2.3.4"] {
            #expect(AppVersion(tag) == nil)
        }
    }

    @Test
    func onlyMatchingOfficialReleaseAssetsAreEligible() throws {
        let current = try #require(AppVersion("1.5.0"))
        let zip = UpdateRelease.filename
        func release(
            _ tag: String, draft: Bool = false, preview: Bool = false, signature: Bool = true
        ) throws
            -> UpdateRelease?
        {
            let json: [String: Any] = [
                "tag_name": tag, "draft": draft, "prerelease": preview,
                "assets": (signature ? [zip, zip + ".sig"] : [zip]).map {
                    ["name": $0, "browser_download_url": "https://unrelated.example/asset"]
                },
            ]
            return try UpdateRelease.parse(JSONSerialization.data(withJSONObject: json), current: current)
        }
        let entry = try #require(try release("v1.10.0"))
        #expect(
            entry.archiveURL.absoluteString == "https://github.com/Eatsolx/LightAgent/releases/download/v1.10.0/\(zip)")
        #expect(try release("1.5.0") == nil)
        #expect(try release("v1.4.0") == nil)
        #expect(try release("v2.0.0", draft: true) == nil)
        #expect(try release("v2.0.0", preview: true) == nil)
        #expect(throws: UpdateFailure.incompatible) { try release("v1.6.0", signature: false) }
        #expect(throws: UpdateFailure.invalid) { try release("v2.0.0/..") }
    }

    @Test
    func publicUpdatesMustAdvanceBothVersions() throws {
        let v1 = try #require(AppVersion("1.5.0"))
        let v2 = try #require(AppVersion("1.6.0"))
        try UpdatePackage.checkVersion(from: (v1, 9), to: (v2, 10), expected: v2)
        try UpdatePackage.checkVersion(from: (v1, 9), to: (v1, 9), expected: nil)
        #expect(throws: UpdateFailure.oldVersion) {
            try UpdatePackage.checkVersion(from: (v1, 9), to: (v1, 9), expected: v1)
        }
        #expect(throws: UpdateFailure.oldVersion) {
            try UpdatePackage.checkVersion(from: (v1, 9), to: (v2, 8), expected: v2)
        }
        #expect(throws: UpdateFailure.invalid) {
            try UpdatePackage.checkVersion(from: (v1, 9), to: (v1, 10), expected: v2)
        }
        #expect(throws: UpdateFailure.oldVersion) {
            try UpdatePackage.checkVersion(from: (v2, 10), to: (v1, 9), expected: nil)
        }
    }

    @Test
    func verifiesBeforeExtraction() throws {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        let key = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let publicKey = try #require(SecKeyCopyPublicKey(key))
        let bytes = Data("test archive".utf8)
        let signed = try #require(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, bytes as CFData, nil))
        try UpdatePackage.verify(bytes, signature: signed as Data, with: publicKey)
        #expect(throws: UpdateFailure.signature) {
            try UpdatePackage.verify(bytes + Data([0]), signature: signed as Data, with: publicKey)
        }
    }

    @Test
    func swapAndRollback() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let app = parent.appending(path: "LightAgent.app")
        let staged = parent.appending(path: "staged/LightAgent.app")
        defer { try? fm.removeItem(at: parent) }
        for (url, text) in [(app, "old"), (staged, "new")] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url.appending(path: "version"))
        }
        let update = UpdatePackage.Prepared(app: app, replacement: staged)
        try update.swap()
        #expect(try String(contentsOf: app.appending(path: "version"), encoding: .utf8) == "new")
        try update.swap()
        update.cleanUp()
        #expect(try String(contentsOf: app.appending(path: "version"), encoding: .utf8) == "old")
        #expect(!fm.fileExists(atPath: staged.path))
    }
}
