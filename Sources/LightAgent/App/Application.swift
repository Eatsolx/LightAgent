import AppKit
import ApplicationServices

@main
struct LightAgentApplication {
    @MainActor static func main() {
        if UpdateCommand.runIfRequested() { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let assistant = Assistant()
    private lazy var panel = PanelController(assistant: assistant, selectionBubble: bubble)
    private lazy var shortcuts = GlobalShortcuts { [weak self] shortcut in
        switch shortcut {
        case .toggle: self?.toggle()
        case .translate: self?.translateSelection()
        }
    }
    private lazy var bubble = SelectionBubble { [weak self] source in self?.readSelection(from: source) }
    private var status: NSStatusItem?
    private lazy var updates = AppUpdater(
        beforeRestart: { [weak self] in self?.shortcuts.stop() },
        restartFailed: { [weak self] in self?.registerShortcuts() })
    private var reading: Task<Void, Never>?
    private var bubbleEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "selectionBubble") }
        set {
            UserDefaults.standard.set(newValue, forKey: "selectionBubble")
            bubble.update(enabled: newValue)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = assistant.appearance.native
        UserDefaults.standard.register(defaults: ["selectionBubble": true])
        installEditMenu()
        NSApp.servicesProvider = self
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = BrandMark.template
        item.button?.toolTip = "LightAgent · ⌥ 空格"
        item.button?.setAccessibilityLabel("LightAgent")
        item.menu = NSMenu()
        item.menu?.delegate = self
        status = item
        registerShortcuts()
        bubble.update(enabled: bubbleEnabled)
        if !CommandLine.arguments.contains("--background") { panel.show() }
        if CommandLine.arguments.contains("--request-accessibility") { SelectionReader.requestAccessibility() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        reading?.cancel()
        bubble.update(enabled: false)
        shortcuts.stop()
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }

    private func installEditMenu() {
        // Keep normal copy/paste, search-field editing and WKWebView selection
        // available in a nonactivating window with no visible menu bar.
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 LightAgent", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "LightAgent", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu()
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector, checked: Bool = false, help: String? = nil) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.toolTip = help
            entry.state = checked ? .on : .off
        }
        item((panel.window.isVisible ? "收起" : "显示") + " LightAgent     ⌥ 空格", #selector(toggle))
        item(assistant.isTranslation ? "新翻译会话" : "新对话", #selector(newConversation))
        item(assistant.isTranslation ? "翻译历史" : "历史会话", #selector(history))
        item(
            "打开 lightagent 工作目录", #selector(revealWorkspace),
            help: assistant.client.workspace.directory.path)
        item("固定在最上层", #selector(pin), checked: assistant.pinned)
        menu.addItem(.separator())
        item("翻译选中文字     ⌥ ⇧ 空格", #selector(translateSelection))
        item("划词后显示翻译按钮", #selector(toggleBubble), checked: bubbleEnabled)
        if !AXIsProcessTrusted() {
            item("开启跨应用划词翻译…", #selector(openAccessibility))
        }
        menu.addItem(.separator())
        let state = assistant.connecting ? "连接中…" : assistant.connectionError == nil ? assistant.version : nil
        menu.addItem(withTitle: "OpenCode " + (state ?? "未连接"), action: nil, keyEquivalent: "")
        item(
            "允许 Agent 自动使用工具", #selector(toggleToolAccess), checked: assistant.chat.automaticToolAccess,
            help: "允许读写文件、执行命令等。仅对 LightAgent 创建的会话生效，下次发送消息时应用。")
        item("重新连接并刷新模型", #selector(reconnect))
        if !shortcuts.failed.isEmpty { item("重新注册快捷键", #selector(registerShortcuts)) }
        item("重置窗口位置和大小", #selector(resetPosition))
        menu.addItem(.separator())
        item("设置…     ⌘,", #selector(settings))
        item(updates.menuTitle, #selector(checkForUpdates), help: "从 GitHub Releases 检查 LightAgent 更新")
        item("退出 LightAgent", #selector(quit))
    }

    @objc private func registerShortcuts() {
        shortcuts.start()
        let failed = shortcuts.failed.map(\.label).joined(separator: "、")
        assistant.shortcutWarning = failed.isEmpty ? nil : "\(failed) 被占用。解除冲突后可从菜单栏重新注册快捷键。"
    }

    @objc private func toggle() {
        reading?.cancel()
        bubble.dismiss()
        panel.toggle()
    }

    @objc private func newConversation() { assistant.newConversation(); panel.show() }
    @objc private func revealWorkspace() {
        do {
            let directory = try assistant.client.workspace.prepare()
            NSWorkspace.shared.open(directory)
        } catch {
            assistant.connectionError = userMessage(error)
            panel.show()
        }
    }
    @objc private func history() {
        guard assistant.isTranslation || !assistant.chat.submitting else { return }
        panel.show()
        assistant.popover = .history
    }
    @objc private func pin() { assistant.pinned.toggle() }
    @objc private func settings() {
        panel.show()
        assistant.popover = .settings
    }
    @objc private func toggleToolAccess() { assistant.chat.automaticToolAccess.toggle() }
    @objc private func reconnect() { assistant.connect(); panel.show() }
    @objc private func resetPosition() { panel.resetPosition(); panel.show() }
    @objc private func checkForUpdates() { updates.check() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openAccessibility() { panel.hide(); SelectionReader.openSettings() }
    @objc private func toggleBubble() {
        bubbleEnabled.toggle()
        if bubbleEnabled && !AXIsProcessTrusted() { openAccessibility() }
    }

    @objc private func translateSelection() {
        let current = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let target = current.map { pid in
            bubble.target.flatMap { $0.pid == pid ? $0 : nil } ?? SelectionTarget(pid: pid, point: nil)
        }
        readSelection(from: panel.window.isKeyWindow ? nil : target)
    }

    private func readSelection(from target: SelectionTarget?) {
        let previous = reading
        reading?.cancel()
        bubble.dismiss()
        reading = Task {
            // Serialize any in-flight Copy and its restoration before starting another.
            await previous?.value
            guard !Task.isCancelled else { return }
            let text: String?
            if let target {
                text = await SelectionReader.read(target)
                guard SelectionReader.isFrontmost(target) else { return }
            } else if panel.window.isKeyWindow {
                text = await SelectionReader.localSelection(panel.window)
            } else {
                text = nil
            }
            guard !Task.isCancelled else { return }
            showTranslation(text, needsPermission: target != nil && !AXIsProcessTrusted())
        }
    }

    private func showTranslation(_ text: String?, needsPermission: Bool) {
        bubble.dismiss()
        if let text {
            assistant.translateSelection(text)
        } else {
            assistant.missingSelection(needsPermission: needsPermission)
        }
        panel.show()
    }

    /// The Services pasteboard belongs to this request. Never fall back to
    /// reading the user's general clipboard when no text has been selected.
    @objc func translateText(
        _ pasteboard: NSPasteboard, userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        reading?.cancel()
        let selection = SelectionReader.serviceText(pasteboard)
        showTranslation(selection, needsPermission: false)
    }
}
