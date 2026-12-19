import Foundation
import Testing
@testable import LightCore
@testable import LightAgent

/// Explicit opt-in. Clean up only the test sessions and their verified forks.
@Suite("OpenCode integration", .enabled(if: ProcessInfo.processInfo.environment["LIGHTAGENT_LIVE"] == "1"))
@MainActor
struct LiveTests {
    @Test(.timeLimit(.minutes(2)))
    func attachments() async throws {
        let client = OpenCodeClient()
        let code = String(UUID().uuidString.prefix(8))
        let files = try [
            PromptFile(name: "测试.txt", data: Data(code.utf8)),
            PromptFile(name: "sample.png", data: Fixture.redImage()),
        ]
        let session = try await client.create(model: .luna, access: .ask)
        do {
            let messageID = OpenCodeClient.messageID()
            try await client.prompt(
                "只回复文本附件里的编号和图片的颜色（中文单字），不要调用工具。", session: session.id, messageID: messageID, files: files)
            try await wait {
                guard let page = try? await client.messages(session.id) else { return false }
                return page.data.contains { $0.type == "idle" }
            }
            var transcript = Transcript()
            transcript.load(try await client.messages(session.id))
            let rows = transcript.lines
            #expect(rows.first?.files.map(\.name) == files.map(\.name))
            #expect(rows.first?.files.last?.preview != nil)
            #expect(rows.last?.role == .assistant)
            #expect(rows.last?.text.contains(code) == true)
            #expect(rows.last?.text.contains("红") == true)
            let recovered = try await client.editFiles(session: session.id, messageID: messageID)
            #expect(recovered.map(\.data) == files.map(\.data))
            let replacement = OpenCodeClient.messageID()
            try await client.replace(
                [messageID], session: session.id, text: "只回复附件里的编号，不调用工具", messageID: replacement,
                files: [recovered[0]])
            try await wait {
                guard let page = try? await client.messages(session.id) else { return false }
                return page.data.contains { $0.id == replacement } && page.data.first?.type == "idle"
            }
            #expect(try await !client.session(session.id).hasPendingRevert)
            transcript.load(try await client.messages(session.id))
            #expect(transcript.lines.filter { $0.role == .user }.map(\.id) == [replacement])
            #expect(transcript.lines.first?.files.count == 1)
            #expect(transcript.lines.last?.text.contains(code) == true)
            // Send only an attachment from the composer, then replace both turns.
            let store = try Fixture()
            defer { store.close() }
            let assistant = Assistant(client: client, defaults: store.defaults)
            assistant.connect()
            try await wait { !assistant.connecting }
            assistant.open(try await client.session(session.id))
            let chat = assistant.chat
            chat.setVisible(true)
            defer { chat.setVisible(false) }
            try await wait { !chat.loading }
            chat.attach([.image(files[1].data)])
            try await wait { !chat.importing }
            try #require(assistant.canSubmit, "\(assistant.fileWarning ?? "cannot submit attachment")")
            assistant.submit()
            try await wait { !chat.running || chat.error != nil }
            try #require(chat.error == nil, "\(chat.error ?? "")")
            let users = chat.transcript.lines.filter { $0.role == .user }
            try #require(users.count == 2 && users.last?.files.first?.preview != nil)
            assistant.messageAction(.edit, id: replacement, key: session.id)
            try await wait { !chat.importing }
            try #require(chat.laterTurns == 1 && chat.files.first?.data == files.first?.data)
            assistant.draft = "只输出编号，勿调用工具。"
            assistant.submit()
            try await wait { !chat.running || chat.error != nil }
            try #require(chat.error == nil, "\(chat.error ?? "")")
            #expect(chat.id == session.id && chat.transcript.lines.filter { $0.role == .user }.count == 1)
            #expect(chat.transcript.lines.last?.text.contains(code) == true)
        } catch {
            try await removeTestSession(session.id)
            throw error
        }
        try await removeTestSession(session.id)
    }

    /// This exercises the server's policy evaluator. It does not run a tool.
    @Test(.timeLimit(.minutes(1)))
    func toolPermissions() async throws {
        let client = OpenCodeClient()
        let session = try await client.create(model: .luna, access: .allow)
        do {
            #expect(session.managedToolAccess == .allow)
            #expect(client.workspace.contains(session))
            #expect(session.location.directory == client.workspace.directory.path)
            #expect(try await client.updateToolAccess(.ask, session: session.id) == .ask)
            #expect(try await client.session(session.id).managedToolAccess == .ask)
            #expect(try await client.updateToolAccess(.allow, session: session.id) == .allow)
            #expect(try await client.session(session.id).managedToolAccess == .allow)
            let urlSession = URLSession(configuration: .ephemeral, delegate: LocalOnlyDelegate(), delegateQueue: nil)
            defer { urlSession.invalidateAndCancel() }
            for action in ["shell", "edit", "read"] {
                var request = try ServiceLocator().endpoint().request(["session", session.id, "permission"])
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["action": action, "resources": ["test"]])
                let (data, _) = try await urlSession.data(for: request)
                let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let evaluation = envelope?["data"] as? [String: Any]
                #expect(evaluation?["effect"] as? String == "allow")
            }
            #expect(try await client.permissions(session.id).isEmpty)
        } catch {
            try await removeTestSession(session.id)
            throw error
        }
        try await removeTestSession(session.id)
    }

    @Test(.timeLimit(.minutes(3)))
    func chatAndHistory() async throws {
        let suite = "LightAgent.Live.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let assistant = Assistant(defaults: store)
        let client = assistant.client
        let chat = assistant.chat
        let version = try await client.connect(autostart: false)
        print("OpenCode \(version)")
        assistant.connect()
        try await wait { !assistant.connecting }
        try #require(assistant.connectionError == nil, "\(assistant.connectionError ?? "")")
        try #require(assistant.selectedModel != nil)
        let luna = try #require(assistant.models.first { $0.key == ModelRef.luna.key })
        try #require(luna.variants.contains("none"))
        try #require(assistant.selected == .luna && assistant.pinned)
        #expect(chat.id == nil)
        chat.setVisible(true)
        defer { chat.setVisible(false) }

        let prompt = #"只回复以下公式，保留两侧的双美元符号，不调用工具：$$f(x)=x^3+7$$"#
        assistant.draft = prompt
        try #require(assistant.canSubmit)
        assistant.submit()
        try await wait { chat.id != nil || !chat.submitting }
        let created = try #require(chat.id, "\(chat.error ?? "no session")")
        var children: [String] = []
        do {
            try await wait { !chat.running || chat.error != nil || chat.permission != nil }
            try #require(chat.error == nil, "\(chat.error ?? "")")
            try #require(chat.permission == nil)
            let first = chat.transcript.lines
            try #require(first.map(\.role) == [.user, .assistant])
            #expect(first.first?.text == prompt)
            #expect(first.last?.text.contains("x^3") == true)
            let persisted = try await client.session(created)
            #expect(client.workspace.contains(persisted))
            #expect(persisted.model == .luna && persisted.managedToolAccess == .allow)
            #expect(try await client.inbox(created).isEmpty)
            #expect(try await client.permissions(created).isEmpty)
            #expect(try await client.forms(created).isEmpty)
            print("First turn, persisted model and message reconciliation complete")

            let title = "LightAgent test " + UUID().uuidString.prefix(8)
            try await client.rename(created, title: title)
            let page = try await client.sessions(search: title)
            let session = try #require(page.data.first { $0.id == created })
            assistant.newChat()
            assistant.open(session)
            try await wait { !chat.loading }
            try #require(chat.transcript.lines == first)
            #expect(chat.title == title)
            let alternate = luna.reference(variant: "low")
            if alternate.variant != nil {
                try await client.select(alternate, session: created)
                #expect(try await client.session(created).model == alternate)
                try await client.select(.luna, session: created)
            }

            let events = EventCounter()
            let listener = Task {
                try await client.listen(session: created) { event in await events.record(event.type) }
            }
            defer { listener.cancel() }
            try await wait { await events.has("server.connected") || listener.isCancelled }
            assistant.choose(.luna)
            assistant.draft = #"对上一个函数求导，只回复带美元符号的 LaTeX 结果，不调用工具。"#
            try #require(assistant.canSubmit)
            assistant.submit()
            try await wait { !chat.running || chat.error != nil || chat.permission != nil }
            try #require(chat.error == nil, "\(chat.error ?? "")")
            let lines = chat.transcript.lines
            #expect(lines.map(\.role) == [.user, .assistant, .user, .assistant])
            #expect(lines.last?.text.contains("3") == true && lines.last?.text.contains("2") == true)
            #expect(await events.has("session.text.delta"))
            print("Second turn events: \(await events.summary())")
            let recent = try await client.messages(created, limit: 2)
            let cursor = try #require(recent.cursor.next)
            let earlier = try await client.messages(created, cursor: cursor, limit: 2)
            #expect(Set(earlier.data.map(\.id)).isDisjoint(with: recent.data.map(\.id)))

            // A fork at turn 1 must preserve its answer, without copying turn 2.
            let one = try #require(lines.first)
            assistant.draft = "temporary draft for original"
            assistant.messageAction(.fork, id: one.id, key: created)
            try await wait { !chat.submitting && !chat.loading }
            let branch = try #require(chat.id, "\(chat.error ?? "")")
            try #require(branch != created, "\(chat.error ?? "Fork failed")")
            children.append(branch)
            let fork = try await client.session(branch)
            #expect(fork.originID == created && client.workspace.contains(fork))
            #expect(chat.transcript.lines.map(\.text) == first.map(\.text))
            #expect(assistant.draft.isEmpty)
            #expect(try await client.sessions(search: title).data.contains { $0.id == branch })
            assistant.open(session)
            try await wait { !chat.loading }
            #expect(assistant.draft == "temporary draft for original")
            try #require(chat.transcript.lines == lines)

            // Editing a turn reuses the session, independent of the explicit fork.
            let two = try #require(lines.last { $0.role == .user })
            assistant.messageAction(.edit, id: two.id, key: created)
            try #require(assistant.draft == two.text && assistant.editingID == two.id)
            let edited = "只回复 EDIT-OK，不调用工具。"
            assistant.draft = edited
            try #require(assistant.canSubmit)
            assistant.submit()
            try await wait { !chat.submitting }
            let replacement = try #require(chat.id)
            try #require(replacement == created, "\(chat.error ?? "Edit failed")")
            try await wait { !chat.running || chat.error != nil || chat.permission != nil }
            try #require(chat.error == nil, "\(chat.error ?? "")")
            #expect(chat.transcript.lines.filter { $0.role == .user }.map(\.text) == [prompt, edited])
            #expect(chat.transcript.lines.last?.text.contains("EDIT-OK") == true)
            #expect(assistant.draft == "temporary draft for original" && assistant.editingID == nil)
            let updated = try await client.session(replacement)
            #expect(updated.originID == nil && !updated.hasPendingRevert && updated.managedToolAccess == .allow)
            assistant.open(session)
            try await wait { !chat.loading }
            #expect(assistant.draft == "temporary draft for original")
            #expect(chat.transcript.lines.filter { $0.role == .user }.map(\.text) == [prompt, edited])
            print("Explicit Fork and in-place resubmission verified")
            chat.setVisible(false)
            assistant.newChat()
            while let child = children.last {
                try await removeTestSession(child, origin: created)
                children.removeLast()
            }
            try await client.archive(created, archived: true)
            #expect(try await client.sessions(search: title, archived: true).data.contains { $0.id == created })
            try await client.archive(created, archived: false)
            #expect(try await client.session(created).time.archived == nil)
            print("History pagination, search, rename, archive and restore complete")
        } catch {
            chat.setVisible(false)
            for child in children.reversed() {
                try await removeTestSession(child, origin: created)
            }
            try await removeTestSession(created)
            throw error
        }
        try await removeTestSession(created)
    }

    @Test(.timeLimit(.minutes(2)))
    func translationInBothDirections() async throws {
        let suite = "LightAgent.Live.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let assistant = Assistant(defaults: store)
        assistant.translateSelection(#"The area of a circle is $A=\pi r^2$."#)
        #expect(assistant.selected == .luna)
        #expect(assistant.draft.isEmpty && Timeline(assistant).rows.map(\.role) == [.user])
        try await wait { !assistant.translation.running }
        let text = try #require(assistant.translation.result, "\(assistant.translation.error ?? "")")
        #expect(text.contains("面积") && text.contains(#"\pi"#))
        #expect(assistant.translation.detectedSource == .english)
        let first = Timeline(assistant)
        assistant.toggleTranslation()
        assistant.translateSelection(#"圆的面积为 $A=\pi r^2$。"#)
        try await wait { !assistant.translation.running }
        let english = try #require(assistant.translation.result, "\(assistant.translation.error ?? "")")
        let second = Timeline(assistant)
        #expect(assistant.translation.detectedSource == .chinese)
        #expect(assistant.draft.isEmpty && second.key == first.key)
        #expect(second.rows.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(second.rows.starts(with: first.rows) && second.rows.last?.text == english)
        #expect(english.localizedCaseInsensitiveContains("area") && english.contains(#"\pi"#))
        assistant.newConversation()
        #expect(assistant.isTranslation && assistant.translation.isEmpty)
        assistant.openTranslation(first.key)
        #expect(Timeline(assistant).rows == second.rows)
        #expect(assistant.chat.id == nil)
        print("Luna/none translation in both directions, TeX and translation history verified")
    }

    private func wait(until condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(55)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    private func removeTestSession(_ id: String, origin: String? = nil) async throws {
        let endpoint = try ServiceLocator().endpoint()
        let urlSession = URLSession(configuration: .ephemeral, delegate: LocalOnlyDelegate(), delegateQueue: nil)
        defer { urlSession.invalidateAndCancel() }
        var request = try endpoint.request(["session", id])
        let (data, _) = try await urlSession.data(for: request)
        let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let session = envelope?["data"] as? [String: Any]
        let metadata = session?["metadata"] as? [String: Any]
        try #require(session?["id"] as? String == id)
        let fork = session?["fork"] as? [String: Any]
        if let origin {
            try #require(fork?["sessionID"] as? String == origin && origin != id)
        } else {
            try #require(fork == nil && metadata?["client"] as? String == "LightAgent")
        }
        request.httpMethod = "DELETE"
        let (_, response) = try await urlSession.data(for: request)
        try #require((response as? HTTPURLResponse)?.statusCode == 204)
        print("Temporary chat removed")
    }
}

private actor EventCounter {
    var counts = [String: Int]()
    func record(_ type: String) { counts[type, default: 0] += 1 }
    func has(_ type: String) -> Bool { counts[type] != nil }
    func summary() -> String { counts.keys.sorted().map { "\($0): \(counts[$0] ?? 0)" }.joined(separator: ", ") }
}
