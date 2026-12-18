/// The subset of a V2 event needed for live display and reconciliation.
public struct SessionEvent: Decodable, Sendable {
    public struct Payload: Decodable, Sendable {
        public struct Status: Decodable, Sendable {
            public let type: String
        }
        public struct FormReference: Decodable, Sendable {
            public let sessionID: String
        }
        public struct InboxItem: Decodable, Sendable {
            public let type: String
            public let payload: QueuedMessage.Payload?
        }

        public let sessionID: String?
        public let assistantMessageID: String?
        public let ordinal: Int?
        public let delta: String?
        public let text: String?
        public let name: String?
        public let title: String?
        public let model: ModelRef?
        public let status: Status?
        public let form: FormReference?
        public let inboxID: String?
        public let item: InboxItem?
    }
    public let type: String
    public let data: Payload
    public var sessionID: String? { data.sessionID ?? data.form?.sessionID }

    static let subscribedTypes = [
        "session.execution.started", "session.execution.failed", "session.execution.interrupted",
        "session.execution.succeeded", "session.status", "session.idle", "session.retry.scheduled",
        "session.text.started", "session.text.delta", "session.text.ended", "session.reasoning.started",
        "session.tool.input.started", "session.inbox.enqueued", "session.inbox.delivered",
        "session.inbox.cancelled", "session.renamed", "session.model.selected", "session.deleted",
        "session.archived", "session.revert.committed", "permission.asked", "permission.replied",
        "form.created", "form.cancelled", "form.replied",
    ]
}
