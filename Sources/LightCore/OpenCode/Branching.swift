import Foundation

public enum BranchPoint: Sendable {
    /// Edit: omit the selected prompt and its reply before sending a replacement.
    case beforeMessage
    /// Fork: keep the selected prompt and the agent's whole turn.
    case afterTurn
}

extension OpenCodeClient {
    public func fork(_ id: String, at messageID: String, point: BranchPoint) async throws -> Session {
        let original = try await session(id)
        guard original.id == id, !original.isBusy else { throw OpenCodeError.staleMessage }
        let before = try await boundary(in: id, for: messageID, point: point)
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

    /// Resolve against the service: displayed rows can be stale, paginated or
    /// missing tool messages. The first newer user prompt starts the next turn.
    private func boundary(in id: String, for messageID: String, point: BranchPoint) async throws -> String? {
        var seen = Set<String>()
        var cursor: String?
        var newer: String?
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
                if message.id == messageID {
                    if point == .afterTurn { return newer }
                    guard !message.hasAttachments else { throw OpenCodeError.staleMessage }
                    return message.id
                }
                newer = message.id
            }
            cursor = page.data.isEmpty ? nil : page.cursor.next
        } while cursor != nil
        throw OpenCodeError.staleMessage
    }
}
