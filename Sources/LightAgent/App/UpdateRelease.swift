import Foundation

struct UpdateRelease: Sendable {
    #if arch(arm64)
        static let filename = "LightAgent-macOS-arm64.zip"
    #else
        static let filename = "LightAgent-macOS-x86_64.zip"
    #endif
    private static let repository = "Eatsolx/LightAgent"
    private static let latest = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    let version: AppVersion
    let archiveURL: URL

    static func parse(_ data: Data, current: AppVersion) throws -> Self? {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String }
            let tag_name: String
            let draft: Bool
            let prerelease: Bool
            let assets: [Asset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data) else { throw UpdateFailure.invalid }
        guard !release.draft, !release.prerelease else { return nil }
        let tag = release.tag_name
        guard let version = AppVersion(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag) else {
            throw UpdateFailure.invalid
        }
        guard version > current else { return nil }
        let names = Set(release.assets.map(\.name))
        guard names.contains(filename), names.contains(filename + ".sig") else { throw UpdateFailure.incompatible }
        let base = "https://github.com/\(repository)/releases/download"
        return Self(version: version, archiveURL: URL(string: "\(base)/\(tag)/\(filename)")!)
    }

    static func check(current: AppVersion) async throws -> Self? {
        let (data, response) = try await session.data(from: latest)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }  // No published releases yet.
        guard status == 200, data.count < 2_000_000 else { throw UpdateFailure.network }
        return try parse(data, current: current)
    }

    func download() async throws -> UpdatePackage {
        async let signature = Self.fetch(archiveURL.appendingPathExtension("sig"), limit: 1024)
        async let archive = Self.fetch(archiveURL, limit: UpdatePackage.limit)
        return try await UpdatePackage(archive: archive, signature: signature)
    }

    private static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw UpdateFailure.network
        }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit else {
            throw UpdateFailure.invalid
        }
        return try Data(contentsOf: file)
    }
}
