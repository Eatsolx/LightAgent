import Foundation

public struct Line: Equatable, Identifiable, Sendable {
    public enum Role: String, Sendable { case user, assistant, notice }
    public let id: String
    public let role: Role
    public var text: String
    public let files: [Message.Attachment]
    public let hasReferences: Bool

    public init(id: String, role: Role, text: String, files: [Message.Attachment] = [], hasReferences: Bool = false) {
        self.id = id
        self.role = role
        self.text = text
        self.files = files
        self.hasReferences = hasReferences
    }
}

/// In-memory presentation of one session. The server remains the source of truth.
/// The API returns newest first, while the transcript is always chronological.
public struct Transcript: Sendable {
    public private(set) var lines: [Line] = []
    public private(set) var older: String?
    private var fragments: [String: [Int: String]] = [:]
    private var loadedOlder = false

    public init() {}

    private static func render(_ messages: [Message]) -> [Line] {
        var output: [Line] = []
        for message in messages.reversed() {
            switch message.type {
            case "user":
                output.append(
                    Line(
                        id: message.id, role: .user, text: message.text ?? "", files: message.files ?? [],
                        hasReferences: message.hasReferences))
            case "assistant":
                let parts = (message.content ?? []).compactMap { $0.type == "text" ? $0.text : nil }
                let text = parts.joined(separator: "\n\n")
                if !text.isEmpty { output.append(Line(id: message.id, role: .assistant, text: text)) }
                if let error = message.error, message.finish == "error" {
                    output.append(Line(id: "\(message.id):error", role: .notice, text: error.message))
                } else if message.finish == "length" {
                    output.append(Line(id: "\(message.id):length", role: .notice, text: "已到达回复长度上限。"))
                }
            case "idle":
                let notice: String?
                switch message.outcome {
                case "failed": notice = message.error?.message ?? "此次回复失败。"
                case "interrupted": notice = "已停止生成"
                default: notice = nil
                }
                if let notice, output.last?.role != .notice || output.last?.text != notice {
                    output.append(Line(id: message.id, role: .notice, text: notice))
                }
            default: break
            }
        }
        return output
    }

    public mutating func load(_ page: Page<Message>, queued: [QueuedMessage] = [], preservingStream: Bool = false) {
        var fresh = Self.render(page.data)
        if loadedOlder, let first = fresh.first, let index = lines.firstIndex(where: { $0.id == first.id }) {
            fresh.insert(contentsOf: lines[..<index], at: 0)
        } else {
            older = page.data.isEmpty ? nil : page.cursor.next
            loadedOlder = false
        }
        if preservingStream {
            // Events stop while the panel is hidden. Import any text that
            // arrived during the gap into the fragment map as well as the UI;
            // otherwise the next delta would overwrite it with a stale prefix.
            // An older snapshot may also arrive just after a live delta.
            for message in page.data where message.type == "assistant" {
                if message.finish != nil {
                    fragments.removeValue(forKey: message.id)
                    continue
                }
                var chunks = fragments[message.id] ?? [:]
                for (index, part) in (message.content ?? []).enumerated() where part.type == "text" {
                    if let text = part.text, text.utf8.count >= (chunks[index]?.utf8.count ?? 0) {
                        chunks[index] = text
                    }
                }
                fragments[message.id] = chunks
                if let row = fresh.firstIndex(where: { $0.id == message.id }) {
                    fresh[row].text = Self.join(chunks)
                }
            }
            for line in lines where fragments[line.id] != nil {
                if !fresh.contains(where: { $0.id == line.id }) {
                    fresh.append(line)
                }
            }
        } else {
            fragments.removeAll()
        }
        lines = fresh
        for item in queued where item.type == "user" {
            if let text = item.payload?.text { appendUser(id: item.id, text: text, files: item.payload?.files ?? []) }
        }
    }

    private static func join(_ parts: [Int: String]) -> String {
        parts.keys.sorted().compactMap { parts[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public mutating func prepend(_ page: Page<Message>) {
        let ids = Set(lines.map(\.id))
        lines.insert(contentsOf: Self.render(page.data).filter { !ids.contains($0.id) }, at: 0)
        older = page.data.isEmpty || page.cursor.next == older ? nil : page.cursor.next
        loadedOlder = true
    }

    public mutating func appendUser(id: String, text: String, files: [Message.Attachment] = []) {
        if !lines.contains(where: { $0.id == id }) { lines.append(Line(id: id, role: .user, text: text, files: files)) }
    }

    public mutating func truncate(from id: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines.removeSubrange(index...)
        fragments.removeAll()
    }

    public mutating func remove(id: String) {
        lines.removeAll { $0.id == id }
        fragments.removeValue(forKey: id)
    }

    public mutating func consume(_ event: SessionEvent) {
        let data = event.data
        if event.type == "session.inbox.enqueued", let id = data.inboxID,
            data.item?.type == "user", let text = data.item?.payload?.text
        {
            appendUser(id: id, text: text, files: data.item?.payload?.files ?? [])
            return
        }
        if event.type == "session.inbox.cancelled", let id = data.inboxID {
            remove(id: id)
            return
        }
        guard let id = data.assistantMessageID, let index = data.ordinal else { return }
        switch event.type {
        case "session.text.started":
            // A reconnect snapshot can already contain this part.
            if fragments[id]?[index] == nil { fragments[id, default: [:]][index] = "" }
        case "session.text.delta": fragments[id, default: [:]][index, default: ""] += data.delta ?? ""
        case "session.text.ended": fragments[id, default: [:]][index] = data.text
        default: return
        }
        let text = Self.join(fragments[id] ?? [:])
        if let row = lines.lastIndex(where: { $0.id == id }) {
            lines[row].text = text
        } else if !text.isEmpty {
            lines.append(Line(id: id, role: .assistant, text: text))
        }
    }
}
