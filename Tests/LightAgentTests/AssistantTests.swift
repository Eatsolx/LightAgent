import AppKit
import Testing
import LightCore
@testable import LightAgent

@Suite("Floating assistant")
@MainActor
struct AssistantTests {
    @Test func modeAndPreferencesStaySeparate() throws {
        let name = "LightAgentTests." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let assistant = Assistant(defaults: store)
        #expect(assistant.pinned)
        #expect(assistant.selected == .luna)
        assistant.pinned = false
        #expect(assistant.chat.automaticToolAccess)
        assistant.chat.automaticToolAccess = false
        let chat = ModelRef(id: "example", providerID: "local", variant: "high")
        assistant.choose(chat)
        assistant.draft = "chat text"
        assistant.toggleTranslation()
        #expect(assistant.selected == .luna)
        assistant.draft = "待翻译"
        assistant.setTarget(.german)
        assistant.toggleTranslation()
        #expect(assistant.draft == "chat text")
        #expect(assistant.selected == chat)
        let restored = Assistant(defaults: store)
        #expect(!restored.chat.automaticToolAccess)
        #expect(!restored.pinned && restored.draft.isEmpty)
        #expect(restored.selected == chat)
        restored.toggleTranslation()
        #expect(restored.selected == .luna && restored.draft.isEmpty)
        #expect(restored.translation.target == .german)
    }

    @Test func newChatsPreferLunaWithoutOverridingExistingSessionsOrExplicitChoices() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        #expect(assistant.selected == .luna && assistant.selectedModel?.name == "GPT-6 Luna")
        let previous = try #require(try await fixture.client.sessions().data.first)
        assistant.open(previous)
        try await fixture.wait { !assistant.chat.loading }
        #expect(assistant.selected == previous.model && assistant.selected?.variant == "high")
        assistant.newChat()
        #expect(assistant.selected == .luna)
        let custom = try #require(assistant.catalog.first { $0.key == previous.model?.key }).reference(variant: "low")
        assistant.choose(custom)
        assistant.newChat()
        #expect(assistant.selected == custom)
        let restored = Assistant(client: fixture.client, defaults: fixture.defaults)
        restored.connect()
        try await fixture.wait { !restored.connecting }
        #expect(restored.selected == custom && restored.translation.model == .luna)
        restored.choose(ModelRef(id: "removed", providerID: "unavailable"))
        restored.newChat()
        #expect(restored.selected == .luna)
    }

    @Test func defaultsAreSeparateFromTheCurrentSessionAndLastChoice() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        let previous = try #require(try await fixture.client.sessions().data.first)
        let astra = try #require(assistant.models.first { $0.key == previous.model?.key })
        let low = astra.reference(variant: "low")
        assistant.open(previous)
        try await fixture.wait { !assistant.chat.loading }
        assistant.setDefault(low, for: .chat)
        #expect(assistant.chat.model == previous.model)
        assistant.newChat()
        #expect(assistant.chat.model == low)
        assistant.choose(.luna)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        #expect(assistant.chat.model == .luna)
        assistant.newChat()
        #expect(assistant.selected == low)
        assistant.setDefault(.luna, for: .translation)
        assistant.toggleTranslation()
        assistant.choose(low)
        assistant.draft = "保留在原会话的草稿"
        assistant.newTranslation()
        #expect(assistant.selected == .luna && assistant.translations.last?.draft == "保留在原会话的草稿")
        let restored = Assistant(client: fixture.client, defaults: fixture.defaults)
        #expect(restored.chat.model == low && restored.translation.model == .luna)
        restored.setDefault(nil, for: .chat)
        restored.setDefault(nil, for: .translation)
        let automatic = Assistant(client: fixture.client, defaults: fixture.defaults)
        #expect(automatic.fixedModels.isEmpty)
        #expect(automatic.chat.model == .luna && automatic.translation.model == low)
    }

    @Test func settingsPersistAndOnlyShowAvailableFavorites() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        #expect(assistant.appearance == .system && assistant.favorites.isEmpty)
        assistant.appearance = .dark
        assistant.favorites = [ModelRef.luna.key, "other/gpt-6-luna"]
        let restored = Assistant(client: fixture.client, defaults: fixture.defaults)
        restored.connect()
        try await fixture.wait { !restored.connecting }
        #expect(restored.appearance == .dark && restored.favorites == assistant.favorites)
        #expect(restored.favoriteModels.map(\.key) == [ModelRef.luna.key])
        #expect(restored.catalog.count == 2)
        restored.favorites.removeAll()
        restored.appearance = .light
        let reset = Assistant(client: fixture.client, defaults: fixture.defaults)
        #expect(reset.appearance == .light && reset.favorites.isEmpty)
    }

    @Test func fixedProviderIsNeverSilentlyReplaced() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let removed = ModelRef(id: ModelRef.luna.id, providerID: "removed")
        assistant.setDefault(removed, for: .chat)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        assistant.draft = "test"
        #expect(assistant.selected == removed && !assistant.canSubmit)
        assistant.setDefault(ModelRef(id: ModelRef.luna.id, providerID: "openai", variant: "invalid"), for: .chat)
        #expect(assistant.selected?.variant == nil && assistant.canSubmit)
        assistant.setDefault(nil, for: .chat)
        #expect(assistant.selected == .luna)
    }

    @Test func selectionUsesStoredTranslationDefaultOnColdStart() async throws {
        struct Request: Decodable { let model: ModelRef }
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let custom = ModelRef(id: "gpt-6.3-astra", providerID: "openai", variant: "low")
        assistant.setDefault(custom, for: .translation)
        let restored = Assistant(client: fixture.client, defaults: fixture.defaults)
        restored.translateSelection("Hello")
        restored.setDefault(.luna, for: .translation)
        try await fixture.wait { !restored.running }
        restored.translateSelection("Good morning")
        try await fixture.wait { !restored.running }
        let requests = fixture.requests.filter { $0.route == "POST /api/experimental/generate/text" }
        #expect(try requests.map { try $0.decode(Request.self).model } == [custom, .luna])
    }

    @Test func shortcutDoesNotRepeatWhileHeld() {
        var actions: [GlobalShortcuts.Shortcut] = []
        let shortcuts = GlobalShortcuts { actions.append($0) }
        shortcuts.handle(.toggle, pressed: true)
        shortcuts.handle(.toggle, pressed: true)
        shortcuts.handle(.toggle, pressed: false)
        shortcuts.handle(.toggle, pressed: true)
        shortcuts.handle(.translate, pressed: true)
        shortcuts.handle(.translate, pressed: false)
        shortcuts.stop()
        shortcuts.handle(.toggle, pressed: true)
        #expect(actions == [.toggle, .toggle, .translate, .toggle])
    }

    @Test func emptySelectionsAndPanelSizing() {
        #expect(SelectionReader.clean(nil) == nil)
        #expect(SelectionReader.clean("\n  \t ") == nil)
        #expect(SelectionReader.clean(" 你好\nworld  ") == "你好\nworld")
        let compact = PanelLayout(
            inputHeight: 30, accessoryHeight: 0, expanded: false,
            translation: false, transcriptHeight: 0)
        let chat = PanelLayout(
            inputHeight: 30, accessoryHeight: 0, expanded: true,
            translation: false, transcriptHeight: 1_000)
        let short = PanelLayout(
            inputHeight: 30, accessoryHeight: 0, expanded: true,
            translation: false, transcriptHeight: 100)
        let translation = PanelLayout(
            inputHeight: 30, accessoryHeight: 0, expanded: true,
            translation: true, transcriptHeight: 1_000)
        #expect(compact.preferred == 150 && compact.minimum == 150)
        #expect(chat.preferred == 514 && chat.minimum == 274)
        #expect(short.preferred == 304)
        #expect(translation.preferred == 500 && translation.minimum == 225)
    }

    @Test func translationServiceReadsOnlyTheProvidedPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(SelectionReader.serviceText(pasteboard) == nil)
        let source = "  圆的面积 $A=πr²$。🙂\n"
        for type in [NSPasteboard.PasteboardType.string, .init("public.plain-text"), .init("NSStringPboardType")] {
            pasteboard.clearContents()
            #expect(pasteboard.setString(source, forType: type))
            #expect(SelectionReader.serviceText(pasteboard) == "圆的面积 $A=πr²$。🙂")
        }
        // setString always writes UTF-8 bytes, even with a UTF-16 type.
        // Use the actual native, BOM-prefixed and external byte orders.
        for (uti, encoding) in [
            ("public.utf16-plain-text", String.Encoding.utf16LittleEndian),
            ("public.utf16-external-plain-text", .utf16),
            ("public.utf16-external-plain-text", .utf16BigEndian),
        ] {
            pasteboard.clearContents()
            #expect(pasteboard.setData(source.data(using: encoding), forType: .init(uti)))
            #expect(SelectionReader.serviceText(pasteboard) == "圆的面积 $A=πr²$。🙂")
        }
    }

    @Test func firstSelectionStartsConnectionAndPreservesChat() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.draft = "原来的草稿"
        assistant.translateSelection("First selection")
        let first = Timeline(assistant)
        assistant.translateSelection("A circle with radius $r$.")
        #expect(assistant.draft.isEmpty && !assistant.canSubmit)
        let pending = Timeline(assistant)
        #expect(first.key == pending.key && pending.waiting)
        let sources = pending.rows.filter { $0.role == .user }.map(\.text)
        #expect(sources == ["First selection", "A circle with radius $r$."])
        try await fixture.wait { !assistant.translation.running }
        #expect(assistant.version == "2.6.3")
        #expect(assistant.translation.error == nil && assistant.translation.result?.contains("面积") == true)
        #expect(assistant.translation.source == "A circle with radius $r$.")
        #expect(assistant.draft.isEmpty)
        #expect(Timeline(assistant).rows.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(Timeline(assistant).rows.first == first.rows.first)
        #expect(assistant.selected == .luna)
        assistant.toggleTranslation()
        #expect(assistant.draft == "原来的草稿")
        #expect(assistant.chat.id == nil && assistant.selectedModel?.name == "GPT-6 Luna")
    }

    @Test func sentTranslationAndNextDraftHaveIndependentLifetimes() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        assistant.toggleTranslation()
        assistant.draft = "Translate this"
        assistant.submit()
        let first = Timeline(assistant)
        #expect(first.waiting && assistant.draft.isEmpty)
        #expect(first.rows.map(\.text) == ["Translate this"])
        assistant.stop()
        #expect(Timeline(assistant).rows.map(\.role) == [.user, .notice])
        #expect(assistant.draft.isEmpty && !assistant.running)
        assistant.draft = "Next source"
        assistant.submit()
        let second = Timeline(assistant)
        #expect(second.key == first.key && assistant.draft.isEmpty)
        #expect(second.rows.map(\.role) == [.user, .notice, .user])
        assistant.draft = "Keep me"
        try await fixture.wait { !assistant.running }
        #expect(assistant.draft == "Keep me" && assistant.translation.source == "Next source")
        assistant.messageAction(.edit, id: first.rows[0].id, key: "other-thread")
        #expect(assistant.editingID == nil)
        let id = try #require(second.rows.last?.id)
        assistant.messageAction(.fork, id: id, key: second.key)
        #expect(assistant.chat.id == nil && assistant.editingID == nil)
        assistant.messageAction(.edit, id: id, key: second.key)
        #expect(assistant.draft == "Next source" && assistant.editingID == id)
        assistant.draft = "Edited source"
        assistant.submit()
        #expect(assistant.draft == "Keep me" && assistant.editingID == nil)
        try await fixture.wait { !assistant.running }
        #expect(assistant.translation.source == "Edited source" && assistant.translation.result != nil)
        #expect(assistant.draft == "Keep me")
        #expect(Timeline(assistant).rows.map(\.role) == [.user, .notice, .user, .assistant])
        #expect(Timeline(assistant).rows.first == first.rows.first)
    }

    @Test func editingCanBeCancelledAfterSwitchingSessionsWithoutCreatingAFork() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let session = try #require(try await fixture.client.sessions().data.first)
        assistant.draft = "new chat"
        assistant.open(session)
        try await fixture.wait { !assistant.chat.loading }
        let first = try #require(assistant.chat.transcript.lines.first)
        let last = try #require(assistant.chat.transcript.lines.last)
        assistant.draft = "draft"
        assistant.messageAction(.edit, id: first.id, key: "old-window")
        assistant.messageAction(.edit, id: last.id, key: session.id)
        #expect(assistant.draft == "draft" && assistant.editingID == nil)
        assistant.messageAction(.edit, id: first.id, key: session.id)
        #expect(assistant.editingID == first.id && assistant.draft == first.text)
        assistant.draft = "in progress"
        assistant.messageAction(.fork, id: first.id, key: session.id)
        #expect(!assistant.running && !assistant.chat.canBranch)
        assistant.newChat()
        #expect(assistant.draft == "new chat" && assistant.editingID == nil)
        assistant.open(session)
        try await fixture.wait { !assistant.chat.loading }
        #expect(assistant.draft == "in progress" && assistant.editingID == first.id)
        assistant.cancelEdit()
        #expect(assistant.draft == "draft" && assistant.chat.id == session.id && assistant.chat.canBranch)
        #expect(assistant.chat.transcript.lines == [first, last])
    }

    @Test func eachSelectionRedetectsDirectionAfterManualOverride() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.defaults.set(TranslationTarget.german.rawValue, forKey: "target")
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let translation = assistant.translation
        #expect(translation.target == .german)
        assistant.translateSelection("Good morning.")
        try await fixture.wait { !translation.running }
        #expect(translation.target == .automatic && translation.detectedSource == .english)
        #expect(translation.languageLabel == "英文 → 中文")
        assistant.setTarget(.french)
        try await fixture.wait { !translation.running }
        #expect(translation.languageLabel == "法语" && translation.detectedSource == nil)
        assistant.translateSelection("圆的面积为 $A=\\pi r^2$。")
        try await fixture.wait { !translation.running }
        #expect(translation.target == .automatic && translation.detectedSource == .chinese)
        #expect(translation.languageLabel == "中文 → 英文")
        assistant.setTarget(.automatic)
        let restored = Assistant(client: fixture.client, defaults: fixture.defaults)
        #expect(!translation.running && restored.translation.target == .automatic)
        assistant.draft = "Good morning."
        #expect(translation.languageLabel == "自动识别")
        assistant.submit()
        try await fixture.wait { !translation.running }
        #expect(translation.languageLabel == "英文 → 中文")
        translation.clear()
        #expect(translation.languageLabel == "自动识别" && translation.detectedSource == nil)
    }

    @Test func failedSubmissionRestoresUnsentMessage() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        assistant.draft = "无法发出的文字"
        assistant.submit()  // This fixture deliberately rejects session creation.
        #expect(assistant.running && assistant.draft.isEmpty)
        assistant.draft = "新输入"
        try await fixture.wait { !assistant.running }
        #expect(assistant.chat.error != nil && assistant.chat.transcript.lines.isEmpty)
        #expect(assistant.draft == "无法发出的文字\n新输入")
        #expect(!assistant.canRetry)
        assistant.retry()
        #expect(!assistant.running && assistant.draft == "无法发出的文字\n新输入")
        assistant.draft = "无法发出的文字"
        #expect(assistant.canRetry)
        assistant.retry()
        #expect(assistant.running && assistant.draft.isEmpty)
        try await fixture.wait { !assistant.running }
        #expect(assistant.draft == "无法发出的文字")
        assistant.chat.dismissError()
        #expect(!assistant.canRetry && assistant.error == nil)
    }

    @Test func retryNeverSubmitsAnUnrelatedDraft() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        assistant.connect()
        try await fixture.wait { !assistant.connecting }
        assistant.draft = "尚未准备发送"
        assistant.retry()
        #expect(!assistant.running && assistant.draft == "尚未准备发送")
        assistant.translateSelection("Initial selection")
        try await fixture.wait { !assistant.translation.running }
        assistant.translation.error = "模拟错误"
        #expect(assistant.canRetry)
        assistant.draft = "Unsaved edit"
        #expect(!assistant.canRetry)
        assistant.retry()
        #expect(!assistant.running && assistant.translation.source == "Initial selection")
    }
}
