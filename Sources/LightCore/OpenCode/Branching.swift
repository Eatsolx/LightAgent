import Foundation

extension OpenCodeClient {
    public func fork(_ id: String, at messageID: String) async throws -> Session {
        let original = try await session(id)
        guard original.id == id, !original.isBusy else { throw OpenCodeError.staleMessage }
        let before = try await turns(in: id, from: messageID).dropFirst().first
        // The API only supports an exclusive `before` boundary. An empty object
        // copies the entire conversation, including the last completed reply.
        let body = before.map { ["before": $0] } ?? [:]
        let data = try await perform(["session", id, "fork"], method: "POST", body: body)
        let result = try decode(Envelope<Session>.self, data).data
        guard result.id != id, result.originID == id, result.location == original.location,
            let boundary = result.fork?.boundary,
            before.map({ boundary.type == "before" && boundary.messageID == $0 }) ?? (boundary.type == "through")
        else { throw OpenCodeError.invalidFork }
        return result
    }

    /// Resolve against the service: displayed rows can be stale or paginated.
    /// An edit must not discard a later prompt added from another client.
    private func turns(in id: String, from messageID: String) async throws -> [String] {
        var seen = Set<String>()
        var cursor: String?
        var ids: [String] = []
        repeat {
            var query = [URLQueryItem(name: "type", value: "user"), .init(name: "limit", value: "60")]
            if let cursor {
                guard seen.insert(cursor).inserted else { throw OpenCodeError.unexpectedReply }
                query.append(.init(name: "cursor", value: cursor))
            } else {
                query.append(.init(name: "order", value: "desc"))
            }
            let data = try await perform(["session", id, "message"], query: query)
            let page = try decode(Page<Message>.self, data)
            for message in page.data where message.type == "user" {
                ids.append(message.id)
                if message.id == messageID { return ids.reversed() }
            }
            cursor = page.data.isEmpty ? nil : page.cursor.next
        } while cursor != nil
        throw OpenCodeError.staleMessage
    }

    /// Fetch file contents only when the user explicitly asks to edit a turn.
    /// Never follow an old path, network URL or mention in a stored message.
    public func editFiles(session id: String, messageID: String) async throws -> [PromptFile] {
        struct Stored: Decodable {
            struct File: Decodable {
                let name: String?
                let data: Data
                let mention: Mention?
                struct Mention: Decodable {}
            }
            let id: String
            let type: String
            let files: [File]
        }
        let data = try await perform(["session", id, "message", messageID])
        let message = try decode(Envelope<Stored>.self, data).data
        guard message.id == messageID, message.type == "user", !message.files.isEmpty,
            message.files.allSatisfy({ $0.mention == nil })
        else { throw OpenCodeError.staleMessage }
        guard message.files.count <= PromptFile.maxCount else { throw PromptFile.Failure.tooMany }
        guard message.files.reduce(0, { $0 + $1.data.count }) <= PromptFile.maxBytes else {
            throw PromptFile.Failure.tooLarge
        }
        return try message.files.map { try PromptFile(name: $0.name ?? "附件", data: $0.data) }
    }

    /// OpenCode commits its staged history boundary when it accepts the next
    /// prompt. Never commit separately: an unsuccessful send should be reversible.
    public func replace(
        _ affected: [String], session id: String, text: String, messageID: String, files: [PromptFile]
    ) async throws {
        struct Stage: Encodable {
            let messageID: String
            let files = false
        }
        guard let first = affected.first, try await turns(in: id, from: first) == affected,
            try await inbox(id).isEmpty
        else { throw OpenCodeError.staleMessage }
        let current = try await session(id)
        guard current.id == id, !current.isBusy, !current.hasPendingRevert else { throw OpenCodeError.staleMessage }
        let path = ["session", id, "revert"]
        let data = try await perform(path + ["stage"], method: "POST", body: Stage(messageID: first))
        let stage = try decode(Envelope<Session.Revert>.self, data).data
        guard stage.messageID == first, stage.partID == nil, stage.snapshot == nil else {
            throw OpenCodeError.staleMessage
        }
        do {
            try await prompt(text, session: id, messageID: messageID, files: files)
        } catch {
            // A lost HTTP response may mean the new turn is already running.
            // Only clear the same, still-pending, history-only boundary.
            if let latest = try? await session(id), !latest.isBusy,
                let pending = latest.revert, pending.messageID == first,
                pending.snapshot == nil, pending.partID == nil
            {
                try await perform(path, method: "DELETE")
            }
            throw error
        }
    }
}
