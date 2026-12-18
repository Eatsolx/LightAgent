import Foundation

/// OpenCode resolves a project from the session's working directory. A missing
/// location silently selects the server's own directory (often the user's home).
public struct Workspace: Sendable {
    public enum Scope: Sendable {
        case lightAgent
        case all
    }

    public let directory: URL

    init(home: URL) {
        directory = home.appending(path: "Library/Application Support/lightagent", directoryHint: .isDirectory)
    }

    /// Never fall back to a less specific directory when creation fails.
    @discardableResult
    public func prepare() throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw OpenCodeError.invalidWorkspace
        }
        return directory
    }

    public func contains(_ session: Session) -> Bool {
        let path = URL(filePath: session.location.directory, directoryHint: .isDirectory)
        return path.standardizedFileURL.path == directory.standardizedFileURL.path
    }
}
