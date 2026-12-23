import SwiftUI
import LightCore

struct PanelLayout: Equatable {
    let inputHeight: CGFloat
    let accessoryHeight: CGFloat
    let expanded: Bool
    let translation: Bool
    let transcriptHeight: CGFloat

    var chrome: CGFloat { 52 + 11 + inputHeight + 5 + 32 + 9 + 11 + accessoryHeight }
    var minimum: CGFloat { chrome + (expanded ? (translation ? 75 : 124) : 0) }
    var preferred: CGFloat {
        if !expanded { return chrome }
        if translation { return chrome + min(max(transcriptHeight + 6, 97), 350) }
        return chrome + min(max(transcriptHeight + 12, 154), 364)
    }
}

struct PanelView: View {
    let assistant: Assistant
    let dismiss: () -> Void
    let resize: (PanelLayout) -> Void
    let pinChanged: (Bool) -> Void
    let chooseFiles: () -> Void
    let permission: () -> Void
    @State private var inputHeight = Composer.minHeight
    @State private var transcriptHeight: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var chat: Conversation { assistant.chat }
    private var translating: Bool { assistant.isTranslation }
    private var showFiles: Bool { !translating && (!chat.files.isEmpty || chat.importing) }
    private var hint: String? { translating ? assistant.selectionHint : nil }
    private var warning: String? {
        if let warning = assistant.fileWarning { return warning }
        if let error = assistant.error { return error }
        if let hint { return hint }
        if !assistant.connecting && assistant.selected != nil && assistant.selectedModel == nil
            && !assistant.catalog.isEmpty
        {
            return "当前模型不可用，请重新选择。"
        }
        return assistant.shortcutWarning
    }

    private var layout: PanelLayout {
        var extra: CGFloat = warning == nil ? 0 : 49
        if assistant.editingID != nil { extra += 32 }
        if showFiles { extra += AttachmentStrip.height + 5 }
        if !translating {
            if chat.permission != nil { extra += 156 } else if chat.form != nil { extra += 222 }
        }
        return PanelLayout(
            inputHeight: inputHeight, accessoryHeight: extra, expanded: assistant.expanded,
            translation: translating, transcriptHeight: transcriptHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if assistant.expanded {
                TranscriptView(timeline: Timeline(assistant), earlier: chat.loadOlder, action: assistant.messageAction)
                { height in
                    transcriptHeight = min(height, 364)
                }
                // Reattach WebKit's transparent surface after an appearance change.
                // The old surface can go blank while its DOM is still live.
                .id(scheme)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !translating {
                if let request = chat.permission {
                    PermissionView(chat: chat, request: request)
                } else if let form = chat.form {
                    FormView(chat: chat, form: form).id(form.id)
                }
            }
            if let warning { notice(warning) }
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if solid {
                Color(nsColor: .windowBackgroundColor)
            } else if assistant.expanded {
                (scheme == .light ? Color.white : Color.black).opacity(scheme == .light ? 0.20 : 0.17)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: GlassSurface.panelRadius, style: .continuous))
        .tint(.blue)
        .onChange(of: layout, initial: true) { _, size in resize(size) }
        .onChange(of: assistant.pinned) { _, pinned in pinChanged(pinned) }
        .onChange(of: assistant.appearance) { _, appearance in NSApp.appearance = appearance.native }
        .onChange(of: assistant.popover) { before, after in
            if before != nil && after == nil { assistant.focusID += 1 }
        }
        .onChange(of: assistant.expanded) { if !assistant.expanded { transcriptHeight = 0 } }
    }

    private func showing(_ menu: Assistant.Popover) -> Binding<Bool> {
        Binding(
            get: { assistant.popover == menu },
            set: { visible in
                if visible { assistant.popover = menu } else if assistant.popover == menu { assistant.popover = nil }
            })
    }

    private var header: some View {
        HStack(spacing: 3) {
            if translating {
                SymbolButton("chevron.left", "返回对话  ⌘T", size: 14, action: assistant.toggleTranslation)
                Text("翻译").font(.system(size: 14, weight: .semibold)).padding(.leading, 2)
                    .overlay(WindowHandle())
                Divider().frame(height: 13).padding(.horizontal, 6)
                Button {
                    assistant.popover = .language
                } label: {
                    HStack(spacing: 6) {
                        Text(assistant.translation.languageLabel).font(.system(size: 13, weight: .medium))
                        chevron
                    }
                    .padding(.horizontal, 7).frame(height: 28)
                }
                .buttonStyle(QuietButton())
                .help("自动识别中英文，或手动选择目标语言")
                .popover(isPresented: showing(.language)) { LanguagePicker(assistant: assistant) }
                Spacer(minLength: 4)
            } else {
                HStack(spacing: 3) {
                    BrandMark().padding(.leading, 5).padding(.trailing, 4)
                    Text(chat.title ?? "LightAgent")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                }
                .frame(height: 52)
                .overlay(WindowHandle())
                .help(chat.directory.map { "\(chat.title ?? "LightAgent")\n\($0)" } ?? "LightAgent · OpenCode")
            }
            SymbolButton("clock.arrow.circlepath", translating ? "翻译历史  ⌘K" : "历史会话  ⌘K") {
                assistant.popover = .history
            }
            .disabled(!translating && chat.submitting)
            .popover(isPresented: showing(.history)) {
                if translating {
                    TranslationBrowser(assistant: assistant)
                } else {
                    SessionBrowser(assistant: assistant)
                }
            }
            SymbolButton(
                "square.and.pencil", translating ? "新翻译会话  ⌘N" : "新对话  ⌘N", action: assistant.newConversation
            )
            .disabled(!translating && chat.submitting)
            SymbolButton("gearshape", "设置  ⌘,") { assistant.popover = .settings }
                .popover(isPresented: showing(.settings)) { SettingsView(assistant: assistant) }
            Divider().frame(height: 15).padding(.horizontal, 5)
            SymbolButton(
                assistant.pinned ? "pin.fill" : "pin",
                assistant.pinned ? "取消置顶  ⌘⇧P" : "固定在最上层  ⌘⇧P",
                active: assistant.pinned, size: 14
            ) { assistant.pinned.toggle() }
            SymbolButton("xmark", "收起  ⌥空格", size: 13, action: dismiss)
        }
        .padding(.horizontal, 13)
        .frame(height: 52)
        .background(WindowHandle())
    }

    private func notice(_ message: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: hint != nil ? "info.circle" : "exclamationmark.triangle")
                .foregroundStyle(hint != nil ? Color.secondary : Color.orange)
            Text(message).lineLimit(2).font(.system(size: 12.5)).textSelection(.enabled).help(message)
            Spacer(minLength: 0)
            if !translating && chat.attachmentError != nil {
                SymbolButton("xmark", "忽略", size: 11) { chat.attachmentError = nil }
            } else if !translating && chat.pendingRevert {
                Button("刷新") { chat.reload() }
            } else if assistant.fileWarning != nil {
                Button("选择模型") { assistant.popover = .models }
            } else if assistant.error != nil {
                if assistant.canRetry { Button("重试", action: assistant.retry) }
            } else if hint != nil && assistant.needsPermission {
                Button("打开设置", action: permission)
            } else if hint == nil && message != assistant.shortcutWarning {
                Button("选择模型") { assistant.popover = .models }
            }
            if assistant.fileWarning == nil && message == assistant.shortcutWarning {
                SymbolButton("xmark", "知道了", size: 11) { assistant.shortcutWarning = nil }
            } else if assistant.fileWarning == nil,
                hint != nil || (translating ? assistant.translation.error != nil : chat.error != nil)
            {
                SymbolButton("xmark", "忽略", size: 11) {
                    assistant.selectionHint = nil
                    if translating { assistant.translation.error = nil } else { chat.dismissError() }
                }
            }
        }
        .padding(.horizontal, 17).frame(height: 49)
    }

    private var composer: some View {
        let placeholder =
            assistant.editingID != nil ? "修改消息…" : translating ? "输入或粘贴要翻译的文字…" : (chat.id == nil ? "问点什么…" : "继续提问…")
        let identity = (translating ? assistant.translation.id : chat.id ?? "compose") + (assistant.editingID ?? "")
        return VStack(spacing: 5) {
            if assistant.editingID != nil {
                HStack(spacing: 6) {
                    Image(systemName: "pencil")
                    Text(
                        translating
                            ? "编辑原文"
                            : chat.laterTurns > 0
                                ? "发送后替换本轮及后续 \(chat.laterTurns) 轮对话" : "发送后替换本轮对话"
                    )
                    .lineLimit(1)
                    Spacer()
                    Button("取消", action: assistant.cancelEdit)
                        .buttonStyle(.link)
                        .help("取消编辑  Esc")
                        .disabled(!translating && !chat.canAttach)
                }
                .foregroundStyle(.secondary)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 7)
                .frame(height: 27)
            }
            if showFiles { AttachmentStrip(chat: chat) }
            Composer(
                text: Binding(
                    get: { assistant.draft },
                    set: {
                        assistant.draft = $0
                        if translating && !$0.isEmpty { assistant.selectionHint = nil }
                    }), height: $inputHeight, identity: identity, focusID: assistant.focusID, placeholder: placeholder,
                editable: translating || !chat.submitting || chat.editingID == nil,
                attach: { board in assistant.acceptAttachments(board) }, submit: assistant.submit,
                dismiss: assistant.editingID == nil ? dismiss : assistant.cancelEdit
            )
            .frame(height: inputHeight)
            .padding(.horizontal, 5)
            toolbar
        }
        .padding(.horizontal, 11)
        .padding(.top, 11).padding(.bottom, 9)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            shape.fill(.white.opacity(scheme == .dark ? 0.085 : 0.53))
                .overlay { shape.strokeBorder(.primary.opacity(0.055), lineWidth: 0.75) }
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 11)
    }

    private var chevron: some View {
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.75)
    }

    private var toolbar: some View {
        HStack(spacing: 3) {
            if !translating {
                SymbolButton("paperclip", "添加文件或图片  ⌘O", size: 16, action: chooseFiles)
                    .disabled(!chat.canAttach)
            }
            Button {
                assistant.popover = .models
            } label: {
                HStack(spacing: 6) {
                    if assistant.connecting && assistant.catalog.isEmpty {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "cube").font(.system(size: 14))
                    }
                    Text(
                        assistant.selectedModel?.name ?? assistant.selected?.id
                            ?? (assistant.connecting ? "连接中…" : "选择模型")
                    )
                    .lineLimit(1).truncationMode(.middle)
                    chevron
                }
                .padding(.horizontal, 7).frame(height: 29)
            }
            .help(assistant.selected?.key ?? "选择 OpenCode 模型")
            .buttonStyle(QuietButton())
            .disabled(assistant.running)
            .popover(isPresented: showing(.models)) { ModelPicker(assistant: assistant) }
            if let model = assistant.selectedModel, !model.variants.isEmpty {
                Button {
                    assistant.popover = .effort
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "brain").font(.system(size: 14))
                        Text(Effort.title(assistant.selected?.variant))
                        chevron
                    }
                    .padding(.horizontal, 7).frame(height: 29)
                }
                .buttonStyle(QuietButton()).help("思考等级")
                .disabled(assistant.running)
                .popover(isPresented: showing(.effort)) { EffortPicker(assistant: assistant) }
                .fixedSize()
            }
            Spacer(minLength: 4)
            if !translating {
                Button(action: assistant.toggleTranslation) {
                    HStack(spacing: 4) {
                        Image(systemName: "translate").font(.system(size: 15))
                        Text("翻译")
                    }
                    .padding(.horizontal, 8).frame(height: 29)
                }
                .buttonStyle(QuietButton())
                .help("翻译  ⌘T · 全局划词翻译  ⌥⇧空格")
                .fixedSize()
            } else if assistant.running && assistant.canSubmit {
                SymbolButton("stop.fill", "停止当前会话中的翻译", size: 12, action: assistant.stop)
            }
            submitButton.padding(.leading, 6)
        }
        .font(.system(size: 12.5, weight: .medium))
        .frame(height: 32)
    }

    private var submitButton: some View {
        let canSubmit = assistant.canSubmit
        let showStop = assistant.running && !canSubmit
        let enabled = showStop ? translating || (!chat.submitting && !chat.stopping) : canSubmit
        let title = showStop ? (translating ? "停止当前会话中的翻译" : "停止") : (translating ? "翻译" : "发送")
        return Button {
            if showStop { assistant.stop() } else { assistant.submit() }
        } label: {
            Image(systemName: showStop ? "stop.fill" : "arrow.up")
                .font(.system(size: showStop ? 12 : 15, weight: .bold))
                .foregroundStyle(enabled ? .white : Color.primary.opacity(0.40))
                .frame(width: 32, height: 32)
                .background {
                    Circle().fill(enabled ? Color.blue : .primary.opacity(0.085))
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(showStop ? title : "\(title)  ↩ · 换行  ⇧↩")
        .disabled(!enabled)
        .animation(.easeOut(duration: 0.14), value: enabled)
    }
}

struct WindowHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
