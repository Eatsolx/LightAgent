import AppKit
import LightCore
import Observation

func userMessage(_ error: Error) -> String {
    if let urlError = error as? URLError {
        if urlError.code == .timedOut { return "请求超时，请重试。" }
        return OpenCodeError.disconnected.localizedDescription
    }
    return error.localizedDescription
}

@MainActor @Observable
final class Assistant {
    enum Mode { case chat, translation }
    enum Popover { case history, models, effort, language, settings }
    let client: OpenCodeClient
    let chat: Conversation
    // The front thread is active. Keep its draft and in-flight requests when
    // switching back to chat or opening another translation.
    private(set) var translations: [Translation]
    var translation: Translation { translations[0] }
    var mode: Mode = .chat
    var popover: Popover?
    var selectionHint: String?
    var needsPermission = false
    var pinned: Bool { didSet { defaults.set(pinned, forKey: "pinned") } }
    var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance") }
    }
    var favorites: Set<String> {
        didSet { defaults.set(favorites.sorted(), forKey: "favoriteModels") }
    }
    private(set) var fixedModels: [Mode: ModelRef] = [:]
    var focusID = 0
    var connectionError: String?
    var shortcutWarning: String?
    var connecting = false
    var version: String?
    var models: [ChatModel] = []
    private var projectModels: [ChatModel]?
    private var defaultModel: ModelRef?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var projectTask: Task<Void, Never>?

    init(client: OpenCodeClient = OpenCodeClient(), defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
        self.pinned = defaults.object(forKey: "pinned") as? Bool ?? true
        self.appearance = AppAppearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        self.favorites = Set(defaults.stringArray(forKey: "favoriteModels") ?? [])
        self.chat = Conversation(client: client, defaults: defaults)
        self.translations = [Translation(client: client)]
        fixedModels[.chat] = storedModel("defaultChatModel")
        fixedModels[.translation] = storedModel("defaultTranslationModel")
        chat.model = preferredChatModel()
        translation.model = preferredTranslationModel()
        translation.target = TranslationTarget(rawValue: defaults.string(forKey: "target") ?? "") ?? .automatic
    }

    private func storedModel(_ key: String) -> ModelRef? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ModelRef.self, from: $0) }
    }

    var isTranslation: Bool { mode == .translation }
    var catalog: [ChatModel] { isTranslation || chat.directory == nil ? models : projectModels ?? models }
    var favoriteModels: [ChatModel] { catalog.filter { favorites.contains($0.key) } }
    var selected: ModelRef? { isTranslation ? translation.model : chat.model }
    var selectedModel: ChatModel? { catalog.first { $0.key == selected?.key } }
    var running: Bool { isTranslation ? translation.running : chat.running }
    var expanded: Bool { isTranslation ? translation.hasTimeline : chat.hasTimeline }
    var editingID: String? { isTranslation ? translation.composer.editingID : chat.editingID }
    var draft: String {
        get { isTranslation ? translation.draft : chat.draft }
        set {
            if isTranslation { translation.draft = newValue } else { chat.draft = newValue }
        }
    }
    var error: String? { (isTranslation ? translation.error : chat.error) ?? connectionError }
    var fileWarning: String? {
        guard !isTranslation else { return nil }
        if let error = chat.attachmentError { return error }
        if chat.pendingRevert { return "当前会话有未完成的撤回，请先在 OpenCode 中处理，再刷新会话。" }
        guard let inputs = selectedModel?.inputs else { return nil }
        if chat.files.contains(where: { $0.mime.hasPrefix("image/") }), !inputs.contains("image") {
            return "当前模型不支持图片，请切换模型或移除图片。"
        }
        if chat.files.contains(where: { $0.mime == "application/pdf" }), !inputs.contains("pdf") {
            return "当前模型不支持 PDF，请切换模型或移除 PDF。"
        }
        return nil
    }

    func acceptAttachments(_ board: NSPasteboard) -> Bool {
        guard !isTranslation, chat.canAttach else { return false }
        let sources = AttachmentSource.read(board)
        guard !sources.isEmpty else { return false }
        chat.attach(sources)
        focusID += 1
        return true
    }

    var canSubmit: Bool {
        guard selectedModel != nil else { return false }
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isTranslation { return hasText }
        return !chat.running && !chat.loading && !chat.loadFailed && !chat.importing && fileWarning == nil
            && (hasText || !chat.files.isEmpty)
    }

    func connect() {
        guard !connecting else { return }
        connecting = true
        connectionError = nil
        reloadTask = Task {
            defer { connecting = false }
            do {
                version = try await client.connect()
                let available = try await client.models()
                let fallback: ModelRef?
                if let luna = available.first(where: { $0.key == ModelRef.luna.key }) {
                    fallback = luna.reference(variant: ModelRef.luna.variant)
                } else {
                    let preferred = try? await client.defaultModel()
                    fallback = (available.first { $0.key == preferred?.key } ?? available.first)?.reference()
                }
                let wasDefault = chat.model == preferredChatModel()
                let wasTranslationDefault = translation.model == preferredTranslationModel()
                defaultModel = fallback
                models = available
                if chat.id == nil && !chat.submitting {
                    let choice = chat.model.flatMap(availableModel)
                    chat.model = wasDefault ? preferredChatModel() : choice ?? preferredChatModel()
                }
                if wasTranslationDefault { translation.model = preferredTranslationModel() }
                if let directory = chat.directory { loadProjectModels(directory) }
                if chat.id != nil { chat.reload() }
            } catch {
                connectionError = userMessage(error)
            }
        }
    }

    private func availableModel(_ ref: ModelRef) -> ModelRef? {
        models.first { $0.key == ref.key }?.reference(variant: ref.variant)
    }

    private func preferredChatModel() -> ModelRef? {
        // Keep an unavailable explicit default visible so we don't silently
        // send a message to a different provider.
        if let fixed = fixedModels[.chat] { return availableModel(fixed) ?? fixed }
        let stored = storedModel("chatModel")
        if models.isEmpty { return stored ?? .luna }
        return stored.flatMap(availableModel) ?? defaultModel
    }

    private func preferredTranslationModel() -> ModelRef {
        let ref = fixedModels[.translation] ?? storedModel("translationModel") ?? .luna
        return availableModel(ref) ?? ref
    }

    func setDefault(_ model: ModelRef?, for mode: Mode) {
        fixedModels[mode] = model
        let key = mode == .translation ? "defaultTranslationModel" : "defaultChatModel"
        defaults.set(model.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
        switch mode {
        case .chat:
            if chat.id == nil && !chat.submitting { chat.model = preferredChatModel() }
        case .translation:
            // Running requests have already captured their model.
            translation.model = preferredTranslationModel()
        }
    }

    private func loadProjectModels(_ directory: String) {
        projectTask?.cancel()
        projectModels = nil
        projectTask = Task {
            if let catalog = try? await client.models(directory: directory), !Task.isCancelled {
                projectModels = catalog
            }
        }
    }

    func choose(_ model: ModelRef) {
        if isTranslation { translation.model = model } else { chat.model = model }
        popover = nil
        focusID += 1
        if let data = try? JSONEncoder().encode(model) {
            defaults.set(data, forKey: isTranslation ? "translationModel" : "chatModel")
        }
    }

    func setTarget(_ target: TranslationTarget) {
        popover = nil
        defaults.set(target.rawValue, forKey: "target")
        guard target != translation.target else { return }
        translation.target = target
        if let id = translation.sourceID, translation.composer.editingID == nil, translation.draft.isEmpty {
            translate(translation.source, replacing: id)
        }
    }

    func submit() {
        guard canSubmit else { return }
        selectionHint = nil
        popover = nil
        if isTranslation {
            let text = translation.draft
            let edited = translation.composer.editingID
            translation.composer.consume()
            translate(text, replacing: edited)
        } else {
            chat.send()
        }
        focusID += 1
    }

    func stop() {
        if isTranslation { translation.stop() } else { chat.stop() }
    }

    func messageAction(_ action: MessageAction, id: String, key: String) {
        if isTranslation {
            guard action == .edit, key == translation.id, translation.canEdit else { return }
            translation.edit(id)
        } else {
            guard key == chat.id, chat.canBranch else { return }
            switch action {
            case .edit: chat.edit(id)
            case .fork: chat.fork(id)
            }
        }
        popover = nil
        focusID += 1
    }

    func cancelEdit() {
        if isTranslation { translation.composer.cancelEdit() } else { chat.cancelEdit() }
        focusID += 1
    }

    func newConversation() {
        if isTranslation { newTranslation() } else { newChat() }
    }

    func newChat() {
        guard !chat.submitting else { return }
        popover = nil
        mode = .chat
        projectTask?.cancel()
        projectModels = nil
        chat.reset()
        chat.model = preferredChatModel()
        focusID += 1
    }

    func open(_ session: Session) {
        guard !chat.submitting else { return }
        popover = nil
        mode = .chat
        if session.id != chat.id {
            chat.open(session, fallbackModel: preferredChatModel())
            loadProjectModels(session.location.directory)
        } else {
            chat.reload()
        }
        focusID += 1
    }

    func toggleTranslation() {
        popover = nil
        mode = isTranslation ? .chat : .translation
        focusID += 1
    }

    func newTranslation() {
        if !translation.isEmpty {
            let next = Translation(client: client)
            next.target = translation.target
            translations.insert(next, at: 0)
        }
        translation.model = preferredTranslationModel()
        focusTranslation()
    }

    func openTranslation(_ id: String) {
        guard let index = translations.firstIndex(where: { $0.id == id }) else { return }
        if index != 0 {
            let previous = translations.remove(at: index)
            // An untouched new thread has no history to return to.
            if translation.isEmpty {
                translations[0] = previous
            } else {
                translations.insert(previous, at: 0)
            }
        }
        focusTranslation()
    }

    func clearTranslation() {
        translation.clear()
        focusTranslation()
    }

    private func focusTranslation() {
        mode = .translation
        popover = nil
        selectionHint = nil
        focusID += 1
    }

    func translateSelection(_ selection: String) {
        focusTranslation()
        // A manual override for the previous text shouldn't reverse the
        // direction of a new selection, even in the same window.
        translation.target = .automatic
        translation.composer.cancelEdit()
        if translation.draft == selection { translation.draft = "" }
        translate(selection)
    }

    private func translate(_ text: String, replacing id: String? = nil) {
        // Services can launch the app with a selection before the panel has
        // ever been shown. Wait for OpenCode's registration on that first use.
        if version == nil || connectionError != nil { connect() }
        translation.run(text, replacing: id, after: connecting ? reloadTask : nil)
    }

    func missingSelection(needsPermission: Bool) {
        popover = nil
        self.needsPermission = needsPermission
        selectionHint =
            needsPermission
            ? "划词翻译需要“辅助功能”权限。也可以直接粘贴原文。"
            : "未读取到选中文字，请重新划选或粘贴原文。"
        mode = .translation
        focusID += 1
    }

    var canRetry: Bool {
        if isTranslation, translation.error != nil {
            return translation.canEdit && translation.draft.isEmpty
        }
        if !isTranslation, chat.error != nil { return chat.canRetry && fileWarning == nil }
        return connectionError != nil && !connecting
    }

    func retry() {
        guard canRetry else { return }
        if isTranslation && translation.error != nil, let id = translation.sourceID {
            translate(translation.source, replacing: id)
        } else if !isTranslation && chat.error != nil {
            chat.retry()
        } else {
            connect()
        }
    }
}
