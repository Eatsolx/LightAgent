import Foundation
import LightCore
import Observation

@MainActor @Observable
final class Conversation {
    @ObservationIgnored private let client: OpenCodeClient
    @ObservationIgnored private var stream: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var olderTask: Task<Void, Never>?
    @ObservationIgnored private var lastSeenModel: ModelRef?
    @ObservationIgnored private var managedToolAccess: ToolAccess?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var unsent: (text: String, fileIDs: [UUID], edit: String?, id: String)?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var drafts: [String: MessageDraft] = [:]

    private(set) var id: String?
    private(set) var directory: String?
    private(set) var title: String?
    private(set) var transcript = Transcript()
    private(set) var loading = false
    private(set) var loadingOlder = false
    private(set) var loadFailed = false
    private(set) var submitting = false
    private(set) var importing = false
    private(set) var pendingRevert = false
    var attachmentError: String?
    private(set) var busy = false
    private(set) var stopping = false
    private(set) var activity = ""
    private(set) var permission: PermissionRequest?
    private(set) var form: OpenForm?
    private(set) var responding = false
    var model: ModelRef?
    var automaticToolAccess: Bool {
        didSet { defaults.set(automaticToolAccess, forKey: "automaticToolAccess") }
    }
    private var composer = MessageDraft()
    var draft: String {
        get { composer.text }
        set { if !submitting || editingID == nil { composer.text = newValue } }
    }
    var editingID: String? { composer.editingID }
    var laterTurns: Int { max(0, composer.affected.count - 1) }
    var files: [PromptFile] { composer.files }
    var canAttach: Bool { !importing && !submitting }
    var canBranch: Bool {
        id != nil && !running && !loading && !loadingOlder && !loadFailed && !responding && editingID == nil
            && !importing && !pendingRevert
    }
    private enum Recovery { case send, stop, reload, older }
    private var failure: (message: String, recovery: Recovery)?
    var error: String? { failure?.message }

    // An error in history, approval, or stop must never send the current draft.
    // Even a failed submission can only be retried verbatim.
    var canRetry: Bool {
        switch failure?.recovery {
        case .send: !running && !loading && !importing && !pendingRevert && matchesUnsent
        case .stop: busy && !stopping
        case .reload: id != nil
        case .older: transcript.older != nil && !loadingOlder
        case nil: false
        }
    }

    private var matchesUnsent: Bool {
        guard let unsent else { return false }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines) == unsent.text
            && files.map(\.id) == unsent.fileIDs && editingID == unsent.edit
    }

    func retry() {
        guard canRetry, let recovery = failure?.recovery else { return }
        failure = nil
        switch recovery {
        case .send: send()
        case .stop: stop()
        case .reload: reload()
        case .older: loadOlder()
        }
    }

    func dismissError() {
        if loadFailed { reload() } else { failure = nil }
    }

    var running: Bool { busy || submitting || stopping }
    var hasTimeline: Bool { id != nil || !transcript.lines.isEmpty || running }

    init(client: OpenCodeClient, defaults: UserDefaults) {
        self.client = client
        self.defaults = defaults
        automaticToolAccess = defaults.object(forKey: "automaticToolAccess") as? Bool ?? true
    }

    // MARK: - Window and session lifecycle

    func setVisible(_ visible: Bool) {
        self.visible = visible
        if visible {
            if let id { watch(id) }
        } else {
            disconnect()
        }
    }

    private func disconnect() {
        stream?.cancel()
        stream = nil
        watchdog?.cancel()
        watchdog = nil
        connected = false
    }

    func reset() {
        guard !submitting else { return }
        if !draft.isEmpty || !files.isEmpty || editingID != nil {
            drafts[id ?? ""] = composer
        } else {
            drafts.removeValue(forKey: id ?? "")
        }
        generation += 1
        importing = false
        attachmentError = nil
        pendingRevert = false
        disconnect()
        refresh?.cancel()
        olderTask?.cancel()
        id = nil
        title = nil
        directory = nil
        lastSeenModel = nil
        managedToolAccess = nil
        composer = drafts[""] ?? MessageDraft()
        transcript = Transcript()
        loading = false
        loadingOlder = false
        loadFailed = false
        stopping = false
        responding = false
        permission = nil
        form = nil
        busy = false
        activity = ""
        failure = nil
        unsent = nil
    }

    func open(_ session: Session, fallbackModel: ModelRef?) {
        guard !submitting else { return }
        reset()
        adopt(session)
        model = session.model ?? fallbackModel
        composer = drafts.removeValue(forKey: session.id) ?? MessageDraft()
        loading = true
        watch(session.id)
        reload()
    }

    private func adopt(_ session: Session) {
        id = session.id
        title = session.title
        directory = session.location.directory
        if model == lastSeenModel || model == nil { model = session.model ?? model }
        lastSeenModel = session.model
        managedToolAccess = session.managedToolAccess
        pendingRevert = session.hasPendingRevert
        busy = session.isBusy
    }

    func updateTitle(_ text: String) { title = text }

    // MARK: - Attachment drafts

    func attach(_ sources: [AttachmentSource]) {
        guard canAttach, !sources.isEmpty else { return }
        attachmentError = nil
        guard files.count + sources.count <= PromptFile.maxCount else {
            attachmentError = PromptFile.Failure.tooMany.localizedDescription
            return
        }
        let revision = generation
        let used = files.reduce(0) { $0 + $1.data.count }
        importing = true
        Task {
            defer { if revision == generation { importing = false } }
            do {
                let batch = try await AttachmentSource.load(sources, used: used)
                guard revision == generation else { return }
                composer.files += batch
            } catch {
                if revision == generation { attachmentError = userMessage(error) }
            }
        }
    }

    func removeFile(_ id: UUID) {
        guard canAttach else { return }
        composer.files.removeAll { $0.id == id }
        attachmentError = nil
    }

    // MARK: - Message editing and forks

    func edit(_ messageID: String) {
        guard canBranch, let id, let index = transcript.lines.firstIndex(where: { $0.id == messageID }),
            transcript.lines[index].role == .user, !transcript.lines[index].hasReferences
        else { return }
        let line = transcript.lines[index]
        let affected = transcript.lines[index...].filter { $0.role == .user }.map(\.id)
        failure = nil
        attachmentError = nil
        if line.files.isEmpty {
            composer.edit(line.id, text: line.text, affected: affected)
            return
        }
        let revision = generation
        importing = true
        Task {
            defer { if revision == generation { importing = false } }
            do {
                let originals = try await client.editFiles(session: id, messageID: line.id)
                guard revision == generation, !running, originals.count == line.files.count else { return }
                composer.edit(line.id, text: line.text, affected: affected, files: originals)
            } catch {
                if revision == generation { attachmentError = "无法还原原消息的附件：\(userMessage(error))" }
            }
        }
    }

    func cancelEdit() {
        guard !submitting, !importing else { return }
        attachmentError = nil
        if failure?.recovery == .send { failure = nil }
        composer.cancelEdit()
    }

    func fork(_ messageID: String) {
        guard canBranch, let original = id,
            transcript.lines.contains(where: { $0.id == messageID && $0.role == .user })
        else { return }
        let selection = model
        submitting = true
        activity = "正在创建分支"
        failure = nil
        refresh?.cancel()
        Task {
            do {
                let child = try await client.fork(original, at: messageID)
                submitting = false
                open(child, fallbackModel: selection)
            } catch {
                submitting = false
                activity = ""
                failure = (userMessage(error), .reload)
            }
        }
    }

    // MARK: - Submission

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = files
        guard !text.isEmpty || !attachments.isEmpty, let model, !running, !loading, !loadFailed,
            !importing, !pendingRevert
        else { return }
        let edit = editingID
        let affected = composer.affected
        let messageID = (matchesUnsent ? unsent?.id : nil) ?? OpenCodeClient.messageID()
        unsent = (text, attachments.map(\.id), edit, messageID)
        failure = nil
        attachmentError = nil
        loadFailed = false
        submitting = true
        activity = "正在发送"
        refresh?.cancel()
        let original = transcript
        if let edit {
            transcript.truncate(from: edit)
        } else {
            composer.consume()
            drafts.removeValue(forKey: id ?? "")
        }
        transcript.appendUser(id: messageID, text: text, files: attachments.map(Message.Attachment.init))

        let access: ToolAccess = automaticToolAccess ? .allow : .ask
        Task {
            do {
                if let id {
                    if let previous = managedToolAccess, previous != access {
                        managedToolAccess = try await client.updateToolAccess(access, session: id)
                    }
                } else {
                    let session = try await client.create(model: model, access: access)
                    adopt(session)
                    watch(session.id)
                }
                guard let id else { throw OpenCodeError.unexpectedReply }
                if lastSeenModel != model {
                    try await client.select(model, session: id)
                    lastSeenModel = model
                }
                if edit != nil {
                    try await client.replace(
                        affected, session: id, text: text, messageID: messageID, files: attachments)
                    composer.consume()
                } else {
                    try await client.prompt(text, session: id, messageID: messageID, files: attachments)
                }
                unsent = nil
                submitting = false
                busy = true
                if activity == "正在发送" { activity = "正在回复" }
                // A very short response can finish before the prompt request returns.
                reload(after: .milliseconds(350))
            } catch {
                submitting = false
                busy = false
                activity = ""
                if edit != nil {
                    transcript = original
                    loading = true
                    reload()
                } else {
                    transcript.remove(id: messageID)
                    composer.files = attachments
                    if !text.isEmpty { draft = draft.isEmpty ? text : text + "\n" + draft }
                }
                failure = (userMessage(error), .send)
            }
        }
    }

    func stop() {
        guard let id, busy, !submitting, !stopping else { return }
        stopping = true
        activity = "正在停止"
        let revision = generation
        Task {
            do {
                try await client.interrupt(id)
                guard generation == revision else { return }
                stopping = false
                reload()
            } catch {
                guard generation == revision else { return }
                stopping = false
                failure = (userMessage(error), .stop)
            }
        }
    }

    // MARK: - Synchronization

    /// Reconcile after a durable transition, reconnect or missed event. Never
    /// append snapshots to the live text: the server already includes it.
    func reload(after delay: Duration = .zero) {
        guard let id, !submitting else { return }
        refresh?.cancel()
        let revision = generation
        refresh = Task {
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                async let metadata = client.session(id)
                async let history = client.messages(id)
                async let pending = client.inbox(id)
                let (session, messages, queued) = try await (metadata, history, pending)
                guard !Task.isCancelled, revision == generation, !submitting else { return }
                adopt(session)
                let waiting = queued.contains { $0.type == "user" }
                transcript.load(messages, queued: queued, preservingStream: busy || waiting)
                if let unsent, matchesUnsent, transcript.lines.contains(where: { $0.id == unsent.id }) {
                    composer.consume()
                    self.unsent = nil
                    failure = nil
                }
                if loadFailed { failure = nil }
                loadFailed = false
                loading = false
                if busy || waiting {
                    busy = true
                    if activity.isEmpty { activity = "正在回复" }
                    async let approvals = client.permissions(id)
                    async let questions = client.forms(id)
                    let (permissions, forms) = try await (approvals, questions)
                    guard !Task.isCancelled, revision == generation else { return }
                    self.permission = permissions.first
                    self.form = forms.first
                } else {
                    activity = ""
                    permission = nil
                    form = nil
                }
            } catch {
                guard !Task.isCancelled, revision == generation else { return }
                loading = false
                loadFailed = true
                failure = (userMessage(error), .reload)
            }
        }
    }

    func loadOlder() {
        guard let id, !loadingOlder, let cursor = transcript.older else { return }
        loadingOlder = true
        olderTask = Task {
            defer { if !Task.isCancelled { loadingOlder = false } }
            do {
                let page = try await client.messages(id, cursor: cursor)
                guard !Task.isCancelled, transcript.older == cursor else { return }
                transcript.prepend(page)
            } catch {
                if !Task.isCancelled { failure = (userMessage(error), .older) }
            }
        }
    }

    private func watch(_ id: String) {
        guard visible, stream == nil else { return }
        let revision = generation
        stream = Task { [weak self, client] in
            var backoff = 1
            while !Task.isCancelled {
                do {
                    try await client.listen(session: id) { [weak self] event in
                        await self?.receive(event, revision: revision)
                    }
                } catch {
                    guard !Task.isCancelled, let self, revision == self.generation else { break }
                    if self.connected { backoff = 1 }
                    self.connected = false
                    self.reload()
                    try? await Task.sleep(for: .seconds(backoff))
                    backoff = min(backoff * 2, 20)
                }
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.connected == true ? 10 : 2))
                guard !Task.isCancelled, let self, revision == self.generation else { break }
                if self.busy || self.loading || self.loadFailed { self.reload() }
            }
        }
    }

    private func receive(_ event: SessionEvent, revision: Int) {
        guard revision == generation, visible, !Task.isCancelled else { return }
        switch event.type {
        case "server.connected":
            connected = true
            if !loading { reload() }
        case "session.renamed":
            title = event.data.title
        case "session.model.selected":
            if model == lastSeenModel { model = event.data.model }
            lastSeenModel = event.data.model
        case "session.inbox.enqueued", "session.inbox.cancelled":
            transcript.consume(event)
        case "session.execution.started", "session.inbox.delivered":
            busy = true
            activity = "正在回复"
        case "session.reasoning.started":
            activity = "正在思考"
        case "session.retry.scheduled":
            activity = "OpenCode 正在重试"
        case "session.tool.input.started":
            activity = "正在使用 \(event.data.name ?? "工具")"
        case "session.text.started", "session.text.delta", "session.text.ended":
            busy = true
            activity = ""
            transcript.consume(event)
        case "session.status" where event.data.status?.type != "idle":
            busy = true
        case "session.status", "session.execution.succeeded", "session.execution.failed",
            "session.execution.interrupted", "session.idle", "session.revert.committed",
            "permission.asked", "permission.replied", "form.created", "form.replied", "form.cancelled":
            reload(after: .milliseconds(90))
        case "session.deleted", "session.archived":
            if !submitting { reset() }
        default: break
        }
    }

    // MARK: - Permissions and forms

    func decide(allow: Bool) {
        guard let permission else { return }
        respond { client, id in try await client.respond(permission.id, session: id, allowOnce: allow) }
    }

    func answer(_ answers: [String: Answer]?) {
        guard let form else { return }
        respond { client, id in try await client.reply(form.id, session: id, answers: answers) }
    }

    private func respond(_ action: @escaping (OpenCodeClient, String) async throws -> Void) {
        guard let id, !responding else { return }
        responding = true
        let revision = generation
        Task {
            do {
                try await action(client, id)
                guard revision == generation else { return }
                responding = false
                permission = nil
                form = nil
                reload()
            } catch {
                guard revision == generation else { return }
                responding = false
                failure = (userMessage(error), .reload)
            }
        }
    }
}
