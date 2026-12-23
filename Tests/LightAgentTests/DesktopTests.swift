import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import Testing
import WebKit
@testable import LightAgent
import LightCore

/// Opt in on a logged-in Mac. Screenshots are limited to this test's own
/// window, and only taken if LIGHTAGENT_SCREENSHOTS specifies an output folder.
@Suite("Desktop", .serialized, .enabled(if: ProcessInfo.processInfo.environment["LIGHTAGENT_DESKTOP"] == "1"))
@MainActor
struct DesktopTests {
    @Test(.timeLimit(.minutes(1)))
    func settingsAndAppearance() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let panel = PanelController(assistant: assistant, defaults: fixture.defaults)
        let window = panel.window
        defer { panel.hide(restore: false) }
        panel.show()
        try await fixture.wait { !assistant.connecting }
        assistant.appearance = .light
        assistant.draft = "保留草稿"
        assistant.open(try #require(try await fixture.client.sessions().data.first))
        try await fixture.wait { !assistant.chat.loading }
        try await settle()
        let lightWeb: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(lightWeb, expected: 4)
        let query = "matchMedia('(prefers-color-scheme: dark)').matches"
        #expect(try await lightWeb.evaluateJavaScript(query) as? Bool == false)
        let shortcut = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: ",", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43))
        let existing = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        window.sendEvent(shortcut)
        try await settle()
        #expect(assistant.popover == .settings)
        let popover = try #require(
            NSApp.windows.first {
                $0.isVisible && !existing.contains($0.windowNumber) && $0.frame.width > 380
            })
        try await snapshot(popover, "settings-light")
        assistant.setDefault(.luna, for: .translation)
        assistant.setDefault(assistant.chat.model, for: .chat)
        assistant.favorites.insert(ModelRef.luna.key)
        assistant.appearance = .dark
        try await settle()
        let darkWeb: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(darkWeb, expected: 4)
        #expect(try await darkWeb.evaluateJavaScript(query) as? Bool == true)
        #expect(popover.isVisible && popover.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        try await snapshot(popover, "settings-dark")
        assistant.popover = nil
        try await settle()
        try await snapshot(window, "settings-chat")
        try await showPopover(.models, name: "favorites", assistant: assistant, parent: window)
        assistant.appearance = .system
        try await settle()
        #expect(NSApp.appearance == nil)
        assistant.newChat()
        #expect(assistant.draft == "保留草稿")
    }

    @Test(.timeLimit(.minutes(1)))
    func floatingPanelAndWebKit() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let assistant = Assistant(client: fixture.client, defaults: fixture.defaults)
        let panel = PanelController(assistant: assistant, defaults: fixture.defaults)
        let window = panel.window
        window.appearance = NSAppearance(named: .aqua)
        var translations = 0
        let keys = GlobalShortcuts { key in
            if key == .toggle { panel.toggle() }
            if key == .translate { translations += 1 }
        }
        defer { keys.stop(); panel.hide(restore: false) }
        // Keep one shortcut occupied, then release it and retry exactly as
        // the menu-bar action does. The other shortcut should still work.
        var occupied: EventHotKeyRef?
        let result = RegisterEventHotKey(
            UInt32(kVK_Space), UInt32(optionKey | shiftKey),
            EventHotKeyID(signature: 0x54455354, id: 1),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &occupied)
        try #require(result == noErr, "Quit LightAgent or release ⌥⇧Space before running the desktop suite.")
        keys.start()
        #expect(keys.failed == [.translate])
        if let occupied { UnregisterEventHotKey(occupied) }
        keys.start()
        #expect(keys.failed.isEmpty, "Hotkey conflict")
        try hotkey(.toggle)
        try await fixture.wait { !assistant.connecting }
        try await settle()
        try #require(assistant.connectionError == nil, "\(assistant.connectionError ?? "")")
        try #require(assistant.selected == .luna && assistant.selectedModel?.name == "GPT-6 Luna")
        #expect(window.isVisible)
        #expect(window.frame.size == NSSize(width: 588, height: 150))
        #expect(assistant.pinned && window.level == .floating)
        let glass: NSGlassEffectView = try #require(descendant(of: window.contentView))
        #expect(glass.cornerRadius == GlassSurface.panelRadius)
        #expect(window.contentView?.layer?.masksToBounds == true)
        try checkTitleBar(in: window)
        let field: PromptTextView = try #require(descendant(of: window.contentView))
        #expect(field.isEditable && field.window === window)
        #expect(field.showsPlaceholder && field.placeholder == "问点什么…")
        #expect(window.isKeyWindow && window.firstResponder === field)
        print("Compact panel: \(window.frame), key=\(window.isKeyWindow), focus=\(window.firstResponder === field)")
        try await snapshot(window, "compact")
        try await checkAttachments(in: window, field: field, assistant: assistant, fixture: fixture)
        let pin = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "P", charactersIgnoringModifiers: "P",
                isARepeat: false, keyCode: 35))
        window.sendEvent(pin)
        try await fixture.wait { window.level == .normal }
        #expect(!assistant.pinned)
        window.sendEvent(pin)
        try await fixture.wait { window.level == .floating }
        #expect(assistant.pinned)
        for (menu, name) in [(Assistant.Popover.models, "models"), (.effort, "effort"), (.history, "history")] {
            try await showPopover(menu, name: name, assistant: assistant, parent: window)
        }
        #expect(window.firstResponder === field)
        field.insertText("推导过程能写得再详细一些吗？", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle()
        #expect(assistant.draft.hasPrefix("推导过程"))
        #expect(assistant.canSubmit)
        field.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(await SelectionReader.localSelection(window) == "推导过程")
        try await checkSelectionButton(in: window, source: field, expected: "推导过程")
        try hotkey(.translate)
        #expect(translations == 1)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        let newline = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        field.keyDown(with: newline)
        try await settle()
        #expect(assistant.draft.hasSuffix("\n"))
        #expect(window.frame.height > 150)
        let session = try #require(try await fixture.client.sessions().data.first)
        assistant.open(session)
        try await fixture.wait { !assistant.chat.loading }
        try await settle()
        try #require(assistant.chat.error == nil, "\(assistant.chat.error ?? "")")
        #expect(assistant.selected == session.model && assistant.selected?.variant == "high")
        var web: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(web, expected: 4)
        #expect(!web.isOpaque)
        #expect(window.frame.height < 514 && window.frame.height > 304)
        try checkTitleBar(in: window)
        try await snapshot(window, "chat")
        try await checkComposition(in: window, assistant: assistant)
        try await checkMathSelection(in: web)
        window.appearance = NSAppearance(named: .darkAqua)
        try await settle()
        let darkWeb: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(darkWeb, expected: 4)
        #expect(window.level == .floating)
        try await snapshot(window, "dark")
        window.appearance = NSAppearance(named: .aqua)
        try await settle()
        web = try #require(descendant(of: window.contentView))
        try await waitForWeb(web, expected: 4)
        try await checkCopy(in: web, fixture: fixture, assistant: assistant)
        try await checkActions(in: web, fixture: fixture, assistant: assistant)
        try await checkIncrementalUpdates(in: web, timeline: Timeline(assistant))
        try await checkLongMath(in: web, window: window)
        assistant.translateSelection(
            #"For a circle with radius $r$, the area is $A=\pi r^2$. Doubling the radius quadruples the area."#)
        try await fixture.wait { !assistant.translation.running }
        try await settle()
        try #require(assistant.translation.result != nil, "\(assistant.translation.error ?? "")")
        #expect(assistant.selected == .luna)
        #expect(assistant.translation.languageLabel == "英文 → 中文")
        let translationWeb: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(translationWeb, expected: 4)
        #expect(window.frame.height <= 500 && window.frame.height > 220)
        try await checkTranslation(in: translationWeb, fixture: fixture, assistant: assistant)
        try await showPopover(.language, name: "language", assistant: assistant, parent: window)
        try await snapshot(window, "translate")
        let first = Timeline(assistant)
        assistant.toggleTranslation()
        try await settle()
        let restoredWeb: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(restoredWeb, expected: 4)
        #expect(assistant.chat.transcript.lines.count == 2)
        try hotkey(.toggle)
        #expect(!window.isVisible)
        try hotkey(.toggle)
        try await settle()
        #expect(window.isVisible && window.level == .floating)
        assistant.newChat()
        try await settle()
        #expect(assistant.selected == .luna)
        #expect(assistant.draft.hasPrefix("推导过程"))
        #expect(window.frame.height < 200)
        try await checkTranslationHistory(in: window, fixture: fixture, assistant: assistant, first: first)
    }

    private func checkTranslationHistory(
        in window: FloatingPanel, fixture: Fixture, assistant: Assistant, first: Timeline
    ) async throws {
        let route = "POST /api/experimental/generate/text"
        fixture.plan(
            route,
            [
                (200, #"{"data":{"text":"The circumference is $C=2\\pi r$."}}"#),
                (200, #"{"data":{"text":"这是一段很长的原文。"}}"#),
                (200, #"{"data":{"text":"下一个例子。"}}"#),
            ])
        assistant.translateSelection(#"周长是 $C=2\pi r$。"#)
        try await fixture.wait { !assistant.running }
        try await settle()
        let web: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(web, expected: 6)
        #expect(Timeline(assistant).key == first.key && Timeline(assistant).rows.starts(with: first.rows))
        #expect(assistant.translation.languageLabel == "中文 → 英文")
        try await snapshot(window, "continued-translation")
        let field: PromptTextView = try #require(descendant(of: window.contentView))
        let longSource = Array(repeating: "Long source paragraph.", count: 10).joined(separator: "\n")
        field.insertText(longSource, replacementRange: NSRange(location: NSNotFound, length: 0))
        let enter = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        field.keyDown(with: enter)
        try await fixture.wait { !assistant.running && field.showsPlaceholder }
        try await settle()
        let before = Timeline(assistant)
        #expect(before.key == first.key && before.rows.count == 6)
        try await checkTranslationRows(in: web, timeline: before)
        let expands =
            try await web.callAsyncJavaScript(
                """
                const users = document.querySelectorAll("article.user");
                const button = users[2].querySelector(".toggle-source");
                const content = users[2].firstChild;
                const before = content.clientHeight;
                if (!users[0].querySelector(".toggle-source").hidden) return false;
                if (button.hidden || content.scrollHeight <= before) return false;
                button.click();
                const taller = content.clientHeight > before;
                button.click();
                return taller && content.clientHeight === before && scrollY > 0;
                """, arguments: [:], in: nil, contentWorld: .page) as? Bool
        #expect(expands == true)
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 0)")
        try await settle()
        _ = try await web.evaluateJavaScript("document.querySelector('.user .edit-msg').click()")
        try await fixture.wait { assistant.editingID == first.rows.first?.id }
        #expect(assistant.draft == first.rows.first?.text)
        assistant.cancelEdit()
        assistant.translateSelection("Next example.")
        try await fixture.wait { !assistant.running }
        try await settle()
        let latest = Timeline(assistant)
        #expect(latest.rows.starts(with: before.rows) && latest.rows.count == 8)
        try await checkTranslationRows(in: web, timeline: latest)

        func command(_ key: String, _ code: UInt16) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        try command("n", UInt16(kVK_ANSI_N))
        try await settle()
        #expect(assistant.isTranslation && assistant.translation.isEmpty && assistant.translations.count == 2)
        #expect(window.frame.height == 150 && !assistant.expanded)
        try command("k", UInt16(kVK_ANSI_K))
        try await settle()
        #expect(assistant.popover == .history)
        let popover = try #require(NSApp.windows.first { $0.isVisible && $0 !== window && $0.frame.width > 200 })
        try await snapshot(popover, "translation-history")
        assistant.openTranslation(first.key)
        try await settle()
        #expect(!popover.isVisible && assistant.isTranslation && assistant.translations.count == 1)
        let restored: WKWebView = try #require(descendant(of: window.contentView))
        try await waitForWeb(restored, expected: 6)
        try await checkTranslationRows(in: restored, timeline: latest)
        #expect(assistant.chat.draft.hasPrefix("推导过程") && assistant.draft.isEmpty)
        try await checkDelayedTranslation(in: restored, fixture: fixture, assistant: assistant)
    }

    private func checkDelayedTranslation(in web: WKWebView, fixture: Fixture, assistant: Assistant) async throws {
        // Make the second, long passage arrive first. While reading halfway
        // through it, receiving the first reply should not move the text.
        let long = String(repeating: "这是一段很长的译文。", count: 100)
        let reply = #"{"data":{"text":"\#(long)"}}"#
        fixture.plan("POST /api/experimental/generate/text", [(200, reply), (200, reply)])
        let (stream, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let connection = Task { for await _ in stream {} }
        assistant.translation.run("Slow translation", after: connection)
        assistant.translateSelection("Long passage")
        try await fixture.wait { !assistant.translation.waiting }
        try await settle()
        let source = "document.querySelector('#messages').lastElementChild.previousElementSibling"
        let visible = try #require(try await web.evaluateJavaScript("\(source).getBoundingClientRect().top") as? Double)
        #expect(abs(visible - 8) < 2)
        let replyTop = "document.querySelector('#messages').lastElementChild.getBoundingClientRect().top"
        _ = try await web.evaluateJavaScript("window.scrollBy(0, \(replyTop) + 120)")
        try await settle()
        let before = try #require(try await web.evaluateJavaScript(replyTop) as? Double)
        #expect(abs(before + 120) < 2)
        gate.finish()
        try await fixture.wait { !assistant.running }
        try await settle()
        let after = try #require(try await web.evaluateJavaScript(replyTop) as? Double)
        #expect(abs(after - before) < 2)
    }

    private func checkTranslationRows(in web: WKWebView, timeline: Timeline) async throws {
        let ids = try await web.evaluateJavaScript(
            "Array.from(document.querySelectorAll('article'), n => n.dataset.id)")
        #expect(ids as? [String] == timeline.rows.map(\.id))
        let visible = try await web.evaluateJavaScript(
            """
            (() => {
              const reply = document.querySelector("#messages").lastElementChild;
              return scrollY > 0 && reply.previousElementSibling.getBoundingClientRect().top >= -1 &&
                reply.getBoundingClientRect().bottom <= innerHeight + 1;
            })()
            """)
        #expect(visible as? Bool == true)
    }

    private func checkCopy(in web: WKWebView, fixture: Fixture, assistant: Assistant) async throws {
        let window = try #require(web.window as? FloatingPanel)
        let bridge = try #require(web.navigationDelegate as? TranscriptView.Coordinator)
        let board = NSPasteboard.withUniqueName()
        bridge.pasteboard = board
        defer {
            bridge.pasteboard = .general
            board.releaseGlobally()
        }
        let field: PromptTextView = try #require(descendant(of: window.contentView))
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "c", charactersIgnoringModifiers: "c",
                isARepeat: false, keyCode: 8))
        try #require(window.makeFirstResponder(web))
        #expect(!field.performKeyEquivalent(with: event))
        let menuCopy =
            try await web.callAsyncJavaScript(
                """
                const text = document.querySelector(".assistant strong .md-text").firstChild;
                window.getSelection().setBaseAndExtent(text, 1, text, 5);
                const event = new Event("copy", {cancelable: true, bubbles: true});
                Object.defineProperty(event, "clipboardData", {value: new DataTransfer()});
                document.dispatchEvent(event);
                return event.defaultPrevented && event.clipboardData.getData("text/plain");
                """, arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(menuCopy == "**一维积分**")
        #expect(await SelectionReader.localSelection(window) == "一维积分")
        #expect(window.performKeyEquivalent(with: event))
        try await fixture.wait { board.string(forType: .string) == "**一维积分**" }

        let user = try #require(assistant.chat.transcript.lines.first?.text)
        let answer = try #require(assistant.chat.transcript.lines.last?.text)
        _ = try await web.evaluateJavaScript(
            """
            window.getSelection().selectAllChildren(document.querySelector(".user .content"))
            """)
        window.sendEvent(event)
        try await fixture.wait { board.string(forType: .string) == user }
        _ = try await web.evaluateJavaScript(
            """
            window.getSelection().selectAllChildren(document.querySelector("#messages"))
            """)
        window.sendEvent(event)
        try await fixture.wait { board.string(forType: .string) == user + "\n\n" + answer }
        _ = try await web.evaluateJavaScript(
            """
            window.getSelection().removeAllRanges();
            document.querySelector(".user .copy-msg").click()
            """)
        try await fixture.wait { board.string(forType: .string) == user }
        try #require(window.makeFirstResponder(field))
        #expect(!SelectionReader.copyTranscript(in: window))
    }

    private func checkAttachments(
        in window: NSWindow, field: PromptTextView, assistant: Assistant, fixture: Fixture
    ) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = fixture.root.appending(path: "截图.png")
        let text = fixture.root.appending(path: "说明.md")
        try Fixture.redImage().write(to: image)
        try Data("# 说明".utf8).write(to: text)
        board.writeObjects([image as NSURL, text as NSURL])
        try #require(field.attach?(board) == true)
        try await fixture.wait { !assistant.chat.importing }
        try await settle()
        #expect(assistant.chat.files.count == 2 && assistant.canSubmit)
        #expect(window.frame.height >= 196 && window.firstResponder === field)
        try await snapshot(window, "attachments")
        for file in assistant.chat.files { assistant.chat.removeFile(file.id) }
        try await settle()
        #expect(window.frame.height == 150 && !assistant.canSubmit)
    }

    private func checkActions(in web: WKWebView, fixture: Fixture, assistant: Assistant) async throws {
        let window = try #require(web.window as? FloatingPanel)
        let original = try #require(assistant.chat.transcript.lines.first)
        let count = try await web.evaluateJavaScript("document.querySelectorAll('.user .tools button:enabled').length")
        #expect(count as? Int == 3)
        assistant.draft = "未发送的草稿"
        _ = try await web.evaluateJavaScript("document.querySelector('.user .edit-msg').click()")
        try await fixture.wait { assistant.editingID == original.id }
        try await settle()
        let edit: PromptTextView = try #require(descendant(of: window.contentView))
        #expect(edit.string == original.text && edit.isEditable && window.firstResponder === edit)
        #expect(assistant.chat.id == "ses_offline" && !assistant.chat.canBranch)
        try await waitForWeb(web, expected: 4)
        let highlighted = try await web.evaluateJavaScript(
            """
            !!document.querySelector("article.user.editing .edit-msg:disabled") &&
            document.querySelector(".assistant .content").getBoundingClientRect().height > 50
            """)
        #expect(highlighted as? Bool == true)
        try await snapshot(window, "edit")
        let cancel = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53))
        window.sendEvent(cancel)
        try await settle()
        #expect(assistant.editingID == nil && assistant.draft == "未发送的草稿" && window.isVisible)
        _ = try await web.evaluateJavaScript("document.querySelector('.user .fork-msg').click()")
        try await fixture.wait { assistant.chat.id == "ses_child" && !assistant.chat.loading }
        try await waitForWeb(web, expected: 4)
        #expect(assistant.draft.isEmpty && assistant.chat.transcript.lines.first?.text == original.text)
        #expect(assistant.chat.error == nil)
    }

    private func checkTranslation(in web: WKWebView, fixture: Fixture, assistant: Assistant) async throws {
        let window = try #require(web.window)
        let field: PromptTextView = try #require(descendant(of: window.contentView))
        #expect(field.showsPlaceholder && field.string.isEmpty && !assistant.canSubmit)
        let roles = try await web.evaluateJavaScript(
            "Array.from(document.querySelectorAll('article'), n => n.className)")
        #expect(roles as? [String] == ["user", "assistant"])
        let source = try await web.evaluateJavaScript("document.querySelector('.user').source")
        #expect(source as? String == assistant.translation.source)
        #expect(try await web.evaluateJavaScript("document.querySelectorAll('.fork-msg').length") as? Int == 0)
        _ = try await web.evaluateJavaScript("document.querySelector('.edit-msg').click()")
        try await fixture.wait { assistant.editingID != nil }
        #expect(assistant.draft == assistant.translation.source)
        assistant.cancelEdit()
        #expect(assistant.draft.isEmpty)
    }

    private func checkComposition(in window: NSWindow, assistant: Assistant) async throws {
        let field: PromptTextView = try #require(descendant(of: window.contentView))
        try #require(window.makeFirstResponder(field))
        try #require(field.showsPlaceholder && field.placeholder == "继续提问…")
        let current = NSRange(location: NSNotFound, length: 0)
        func mark(_ input: String) {
            field.setMarkedText(
                input, selectedRange: NSRange(location: input.utf16.count, length: 0),
                replacementRange: current)
        }
        mark("n")
        #expect(field.hasMarkedText() && !field.showsPlaceholder)
        #expect(assistant.draft.isEmpty && !assistant.canSubmit)
        mark("ni")
        // A SwiftUI refresh while candidates are visible must not reset the input.
        assistant.focusID += 1
        try await settle()
        #expect(field.hasMarkedText() && field.string == "ni" && !field.showsPlaceholder)
        try await snapshot(window, "composing")
        mark("")
        field.unmarkText()
        #expect(!field.hasMarkedText() && field.showsPlaceholder && assistant.draft.isEmpty)
        mark("ni")
        field.insertText("你", replacementRange: current)
        #expect(!field.hasMarkedText() && !field.showsPlaceholder)
        #expect(assistant.draft == "你" && assistant.canSubmit)
        field.deleteBackward(nil)
        #expect(field.showsPlaceholder && assistant.draft.isEmpty)
        try await settle()
        #expect(field.showsPlaceholder && !assistant.canSubmit)
    }

    private func checkTitleBar(in window: NSWindow) throws {
        let root = try #require(window.contentView)
        func hit(x: CGFloat) -> NSView? {
            let point = NSPoint(x: x, y: window.frame.height - 26)
            return root.hitTest(root.superview?.convert(point, from: nil) ?? point)
        }
        // Check actual hit testing over the logo, title and empty header.
        for x: CGFloat in [29, 72, 265] {
            let target = hit(x: x)
            #expect(target is WindowHandle.Handle, "Expected a drag handle at \(x), got \(String(describing: target))")
        }
        // No drag overlay over history, new chat, settings, pin or close.
        for offset: CGFloat in [175, 142, 107, 61, 28] {
            let target = try #require(hit(x: window.frame.width - offset))
            #expect(!(target is WindowHandle.Handle), "Control obscured at \(offset)")
        }
    }

    private func checkMathSelection(in web: WKWebView) async throws {
        let selected =
            try await web.callAsyncJavaScript(
                """
                const selection = window.getSelection();
                const range = document.createRange();
                range.selectNodeContents(document.querySelector("article.user .content"));
                selection.removeAllRanges();
                selection.addRange(range);
                const text = window.selectionForTranslation();
                range.selectNodeContents(document.querySelector(".formula.display .katex-html"));
                selection.removeAllRanges();
                selection.addRange(range);
                const equation = window.selectionForTranslation();
                selection.removeAllRanges();
                return [text, equation, window.selectionForTranslation()];
                """, arguments: [:], in: nil, contentWorld: .page) as? [String]
        let values = try #require(selected)
        try #require(values.count == 3)
        #expect(values[0] == #"为什么高斯积分的结果里会出现 \(\pi\)？"#)
        #expect(values[1].hasPrefix(#"\[I^2=\iint"#) && values[1].hasSuffix(#"\pi.\]"#))
        #expect(values[2].isEmpty)
        let window = try #require(web.window as? FloatingPanel)
        try #require(window.makeFirstResponder(web))
        _ = try await web.evaluateJavaScript(
            """
            window.getSelection().selectAllChildren(document.querySelector("article.user .content"))
            """)
        try await checkSelectionButton(in: window, source: web, expected: values[0])
        _ = try await web.evaluateJavaScript("window.getSelection().removeAllRanges()")
    }

    private func checkSelectionButton(in window: FloatingPanel, source: NSView, expected: String) async throws {
        var clicks = 0
        let bubble = SelectionBubble { target in
            #expect(target == nil)
            clicks += 1
        }
        window.selectionBubble = bubble
        bubble.update(enabled: true)
        defer {
            bubble.update(enabled: false)
            window.selectionBubble = nil
        }
        let point = NSPoint(x: source.visibleRect.midX, y: source.visibleRect.midY)
        let location = source.convert(point, to: nil)
        let outside = NSPoint(x: window.frame.minX + 75, y: window.frame.maxY - 26)
        #expect(await !SelectionReader.hasLocalSelection(window, at: outside))
        #expect(await SelectionReader.hasLocalSelection(window, at: window.convertPoint(toScreen: location)))
        let mouseUp = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: location, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 0))
        window.sendEvent(mouseUp)
        try await settle()
        let panel = try #require(
            NSApp.windows.first { candidate in
                guard candidate.isVisible, candidate.level == .popUpMenu,
                    let button: NSButton = descendant(of: candidate.contentView)
                else { return false }
                return button.target === bubble
            })
        let button: NSButton = try #require(descendant(of: panel.contentView))
        #expect(button.title == "翻译" && clicks == 0)
        #expect(button.image == nil && button.alignment == .center)
        #expect(panel.frame.size == NSSize(width: 56, height: 32))
        #expect(window.isKeyWindow && !panel.isKeyWindow)
        #expect(panel.contentView?.layer?.masksToBounds == true)
        if source is PromptTextView { try await snapshot(panel, "selection") }
        button.performClick(nil)
        #expect(!panel.isVisible && window.isKeyWindow && clicks == 1)
        #expect(await SelectionReader.localSelection(window) == expected)
        bubble.update(enabled: false)
        bubble.offerLocal(in: window, at: window.convertPoint(toScreen: location))
        try await settle()
        #expect(!panel.isVisible && clicks == 1)
    }

    private func checkIncrementalUpdates(in web: WKWebView, timeline: Timeline) async throws {
        let file = try PromptFile(name: "sample.png", data: Fixture.redImage())
        let preview = try #require(file.preview).base64EncodedString()
        let rendered = try await web.callAsyncJavaScript(
            """
            const files = [{name: "截图.png", preview}, {name: "<b>说明</b>.md"}];
            window.updateTranscript({key, unchanged: 2, actionsEnabled: true,
              rows: [{id: "attachment", role: "user", text: "", files}], phase: ""});
            const row = document.querySelector("#messages").lastElementChild;
            const image = row.querySelector(".attachments img");
            await image.decode();
            return image.naturalWidth > 0 && row.querySelector(".content").hidden &&
              row.querySelector(".attachments span:last-child").textContent.includes("<b>说明</b>.md") &&
              row.querySelector(".copy-msg").disabled && !row.querySelector(".edit-msg").disabled;
            """, arguments: ["key": timeline.key, "preview": preview], in: nil, contentWorld: .page)
        #expect(rendered as? Bool == true)
        let result =
            try await web.callAsyncJavaScript(
                """
                const list = document.querySelector("#messages");
                const original = list.firstElementChild;
                const math = original.querySelector(".katex");
                const update = (unchanged, rows) => window.updateTranscript({key, unchanged, rows, phase: ""});
                const id = list.lastElementChild.dataset.id;
                update(1, [{id, role: "assistant", text: "正在计算 $x"}]);
                update(1, [{id, role: "assistant", text: "正在计算 $x+1$"}]);
                const second = list.lastElementChild;
                const parsed = second.querySelector(".formula")?.dataset.tex === "x+1";
                // Keep a backwards selection in the actively streaming response
                // through a text append, a new formula and a new paragraph.
                const partial = "正在**计算** $x+1$ 和结果";
                update(1, [{id, role: "assistant", text: partial}]);
                const start = second.querySelector("strong .md-text").firstChild;
                const end = second.querySelector("p > .md-text:last-child").firstChild;
                const selection = window.getSelection();
                selection.setBaseAndExtent(end, 4, start, 0);
                const final = partial + "是 $2$。\\n\\n完成。";
                update(1, [{id, role: "assistant", text: final}]);
                const copied = new Event("copy", {cancelable: true, bubbles: true});
                Object.defineProperty(copied, "clipboardData", {value: new DataTransfer()});
                document.dispatchEvent(copied);
                const complete = document.createElement("div");
                complete.innerHTML = window.chatMarkdown.render(final);
                const liveCopy = copied.clipboardData.getData("text/plain") === "**计算** $x+1$ 和结果" &&
                                 selection.anchorNode === end && selection.focusNode === start &&
                                 second.querySelector(".content").innerHTML === complete.innerHTML;
                selection.removeAllRanges();
                update(2, [{id: "followup", role: "user", text: "继续"}]);
                const appended = list.children.length === 3 && list.lastElementChild.source === "继续";
                update(2, []);
                const retained = list.firstElementChild === original && original.querySelector(".katex") === math &&
                                 list.children.length === 2 && list.lastElementChild === second;
                // A lost document must cause the native coordinator to resend the full timeline.
                list.replaceChildren();
                update(2, []);
                return parsed && liveCopy && appended && retained;
                """, arguments: ["key": timeline.key], in: nil, contentWorld: .page) as? Bool
        #expect(result == true)
        try await waitForWeb(web, expected: 4)
        let ids =
            try await web.evaluateJavaScript("Array.from(document.querySelectorAll('article'), n => n.dataset.id)")
            as? [String]
        #expect(ids == timeline.rows.map(\.id))
    }

    private func checkLongMath(in web: WKWebView, window: NSWindow) async throws {
        let numerator = (1...35).map { "x_{\($0)}" }.joined(separator: "+")
        let equation = #"\frac{\#(numerator)}{n}"#
        let example = """
            设样本均值为 $\\bar{x}$，其表达式为 $\(equation)$。

            \\[\\bar{x}=\(equation)\\]

            \\[\\begin{bmatrix}1&2\\\\3&4\\end{bmatrix}\\begin{bmatrix}x\\\\y\\end{bmatrix} =
            \\begin{bmatrix}x+2y\\\\3x+4y\\end{bmatrix}\\]
            """
        _ = try await web.callAsyncJavaScript(
            """
            window.updateTranscript({
              key: "wide", rows: [{ id: "1", role: "assistant", text: sample }], phase: ""
            });
            """, arguments: ["sample": example], in: nil, contentWorld: .page)
        try await waitForWeb(web, expected: 4)
        let good =
            try await web.callAsyncJavaScript(
                """
                const formulas = Array.from(document.querySelectorAll(".formula"));
                const wide = formulas.filter(f => f.scrollWidth > f.clientWidth + 50);
                return wide.length === 2 && wide.every(f => {
                  const left = f.querySelector(".katex-html").getBoundingClientRect().left;
                  f.scrollLeft = f.scrollWidth;
                  const right = f.querySelector(".katex-html").getBoundingClientRect().right;
                  f.scrollLeft = 0;
                  return left >= f.getBoundingClientRect().left - 1 &&
                         right <= f.getBoundingClientRect().right + 1;
                });
                """, arguments: [:], in: nil, contentWorld: .page) as? Bool
        #expect(good == true)
        try await snapshot(window, "wide")
    }

    // Dispatch real Carbon events inside this process. Posting system-wide
    // keystrokes would require Accessibility access and affect other apps.
    private func hotkey(_ shortcut: GlobalShortcuts.Shortcut) throws {
        var key = EventHotKeyID(signature: GlobalShortcuts.signature, id: shortcut.rawValue)
        for kind in [kEventHotKeyPressed, kEventHotKeyPressed, kEventHotKeyReleased] {
            var raw: EventRef?
            let result = CreateEvent(
                nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(),
                EventAttributes(kEventAttributeNone), &raw)
            try #require(result == noErr)
            let event = try #require(raw)
            defer { ReleaseEvent(event) }
            let status = SetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                MemoryLayout<EventHotKeyID>.size, &key)
            try #require(status == noErr)
            try #require(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
        }
    }

    private func showPopover(
        _ menu: Assistant.Popover, name: String, assistant: Assistant, parent: NSWindow
    ) async throws {
        let existing = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        assistant.popover = menu
        try await settle()
        let popover = try #require(
            NSApp.windows.first {
                $0.isVisible && $0 !== parent && !existing.contains($0.windowNumber) && $0.frame.width > 110
            }, "Expected a \(name) popover")
        try await snapshot(popover, name)
        assistant.popover = nil
        try await settle()
        #expect(!popover.isVisible && parent.isVisible)
    }

    private func descendant<V: NSView>(of view: NSView?) -> V? {
        if let match = view as? V { return match }
        for child in view?.subviews ?? [] {
            if let match: V = descendant(of: child) { return match }
        }
        return nil
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(380))
    }

    private func waitForWeb(_ web: WKWebView, expected count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        let check = "document.querySelectorAll('.katex').length"
        while ContinuousClock.now < deadline {
            if try await web.evaluateJavaScript(check) as? Int == count { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        let actual = try await web.evaluateJavaScript(check) as? Int
        let status =
            try await web.callAsyncJavaScript(
                """
                await document.fonts.ready;
                const faces = [...document.fonts].filter(f => f.family.includes("KaTeX"));
                const clean = !document.querySelector('.math-source, .katex-error, img');
                return JSON.stringify({
                  formulas: document.querySelectorAll('.katex').length,
                  loaded: faces.filter(f => f.status === "loaded").length,
                  missing: faces.filter(f => f.status === "error").length,
                  clean, width: document.documentElement.scrollWidth, viewport: innerWidth
                });
                """, arguments: [:], in: nil, contentWorld: .page) as? String
        print("WebKit: \(status ?? "unavailable")")
        try #require(actual == count)
        let report = try #require(
            try JSONSerialization.jsonObject(with: Data((status ?? "").utf8)) as? [String: NSNumber])
        #expect((report["loaded"]?.intValue ?? 0) > 0)
        #expect(report["clean"]?.boolValue == true && report["missing"]?.intValue == 0)
        #expect(report["width"] == report["viewport"])
        try await settle()
    }

    private func snapshot(_ window: NSWindow, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["LIGHTAGENT_SCREENSHOTS"] else { return }
        let directory = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let image: CGImage
        do {
            image = try await capture(window.windowNumber, size: window.frame.size)
        } catch let error as SCStreamError where error.code == .internalError {
            // A popover can be visible just before WindowServer finishes
            // publishing its capture surface. Refresh its filter once.
            try await settle()
            image = try await capture(window.windowNumber, size: window.frame.size)
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let bytes = try #require(bitmap.representation(using: .png, properties: [:]))
        try bytes.write(to: directory.appending(path: "\(name).png"))
        if window is FloatingPanel {
            let corners = [0, image.width - 1].flatMap { x in
                [0, image.height - 1].map { y in bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1 }
            }
            print("\(name) corner alpha: \(corners)")
            #expect(corners.allSatisfy { $0 == 0 })
        }
    }

    private nonisolated func capture(_ number: Int, size: CGSize) async throws -> CGImage {
        let content = try await SCShareableContent.currentProcess
        let own = try #require(
            content.windows.first {
                $0.windowID == number && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
            })
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let config = SCStreamConfiguration()
        config.width = Int(size.width * 2)
        config.height = Int(size.height * 2)
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.shouldBeOpaque = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
