import SwiftUI
import LightCore

struct SessionBrowser: View {
    let assistant: Assistant
    @State private var query = ""
    @State private var archived = false
    @State private var scope: Workspace.Scope = .lightAgent
    @State private var sessions: [Session] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?
    @State private var renaming: String?
    @State private var name = ""
    @State private var request = UUID()
    @State private var changing: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    Picker("项目", selection: $scope) {
                        Text("lightagent").tag(Workspace.Scope.lightAgent)
                        Text("全部项目").tag(Workspace.Scope.all)
                    }
                } label: {
                    Label(scope == .lightAgent ? "lightagent" : "全部项目", systemImage: "folder")
                        .font(.headline)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(scope == .lightAgent ? assistant.client.workspace.directory.path : "查看 OpenCode 的所有项目")
                Spacer()
                Picker("会话范围", selection: $archived) {
                    Text("最近").tag(false)
                    Text("已归档").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 132)
            }
            .padding(.horizontal, 3)
            SearchBox(placeholder: "搜索会话标题", value: $query)
            if let error {
                EmptyMessage(title: error) { request = UUID() }
            } else if sessions.isEmpty {
                if loading {
                    ProgressView().frame(maxHeight: .infinity)
                } else {
                    EmptyMessage(title: query.isEmpty ? "暂无会话" : "没有找到匹配的会话")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sessions) { session in
                            if renaming == session.id {
                                HStack {
                                    TextField("会话标题", text: $name)
                                        .onSubmit { rename(session) }
                                        .onExitCommand { renaming = nil }
                                    SymbolButton("checkmark", "保存标题", size: 13) { rename(session) }
                                    SymbolButton("xmark", "取消重命名", size: 12) { renaming = nil }
                                }
                                .padding(.horizontal, 8).frame(height: 51)
                            } else {
                                SessionRow(
                                    session: session, selected: assistant.chat.id == session.id,
                                    archived: archived,
                                    open: {
                                        if archived {
                                            changeArchive(session, open: true)
                                        } else {
                                            assistant.open(session)
                                        }
                                    },
                                    rename: {
                                        name = session.displayTitle
                                        renaming = session.id
                                    }, archive: { changeArchive(session) }
                                )
                                .disabled(changing != nil)
                            }
                        }
                        if cursor != nil {
                            Button(loading ? "载入中…" : "载入更多") {
                                Task { await fetch(more: true) }
                            }
                            .frame(maxWidth: .infinity).padding(8)
                            .buttonStyle(.link).disabled(loading)
                        }
                    }
                    .padding(.trailing, 6)
                }
            }
        }
        .frame(width: 350, height: 372)
        .padding(13)
        .task(id: request) { await fetch() }
        .onChange(of: query) { request = UUID() }
        .onChange(of: archived) { request = UUID() }
        .onChange(of: scope) { request = UUID() }
    }

    private func fetch(more: Bool = false) async {
        let taskID = request
        loading = true
        error = nil
        if !more {
            sessions = []
            cursor = nil
            renaming = nil
        }
        defer { if request == taskID { loading = false } }
        do {
            if !more && !query.isEmpty { try await Task.sleep(for: .milliseconds(220)) }
            let page = try await assistant.client.sessions(
                search: query.trimmingCharacters(in: .whitespacesAndNewlines),
                archived: archived, cursor: cursor, scope: scope)
            guard !Task.isCancelled, taskID == request else { return }
            let known = Set(sessions.map(\.id))
            sessions.append(contentsOf: page.data.filter { !known.contains($0.id) })
            cursor = page.data.isEmpty || page.cursor.next == cursor ? nil : page.cursor.next
        } catch {
            if !Task.isCancelled, taskID == request { self.error = userMessage(error) }
        }
    }

    private func rename(_ session: Session) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard changing == nil, !trimmed.isEmpty else { return }
        changing = session.id
        Task {
            defer { changing = nil }
            do {
                try await assistant.client.rename(session.id, title: trimmed)
                if assistant.chat.id == session.id { assistant.chat.updateTitle(trimmed) }
                request = UUID()
            } catch { self.error = userMessage(error) }
        }
    }

    private func changeArchive(_ session: Session, open: Bool = false) {
        guard changing == nil else { return }
        let archive = !archived
        changing = session.id
        Task {
            defer { changing = nil }
            do {
                try await assistant.client.archive(session.id, archived: archive)
                if archive && assistant.chat.id == session.id { assistant.newChat() }
                if open { assistant.open(session) } else { request = UUID() }
            } catch { self.error = userMessage(error) }
        }
    }
}

private struct SessionRow: View {
    let session: Session
    let selected: Bool
    let archived: Bool
    let open: () -> Void
    let rename: () -> Void
    let archive: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if session.isBusy { Circle().fill(Color.blue).frame(width: 6, height: 6) }
                        if session.originID != nil {
                            Image(systemName: "arrow.triangle.branch").font(.system(size: 11)).help("会话分支")
                        }
                        Text(session.displayTitle)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(URL(fileURLWithPath: session.location.directory).lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                        Text("·")
                        Text(
                            session.updated.formatted(
                                .relative(presentation: .named)
                                    .locale(Locale(identifier: "zh-Hans")))
                        ).lineLimit(1)
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, minHeight: 51, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help((archived ? "恢复并打开\n" : "") + session.displayTitle + "\n" + session.location.directory)
            if hovered || archived {
                SymbolButton("pencil", "重命名", size: 13, action: rename)
                SymbolButton(
                    archived ? "arrow.uturn.backward" : "archivebox", archived ? "恢复" : "归档",
                    size: 13, action: archive
                )
                .disabled(session.isBusy)
            }
        }
        .padding(.trailing, 4)
        .background(
            (selected ? Color.blue : .primary).opacity(selected ? 0.12 : hovered ? 0.06 : 0),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu {
            Button("重命名", action: rename)
            Button(archived ? "恢复" : "归档", action: archive).disabled(session.isBusy)
        }
    }
}
