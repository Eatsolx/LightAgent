import AppKit

@MainActor
final class AppUpdater {
    private let beforeRestart: () -> Void
    private let restartFailed: () -> Void
    private var task: Task<Void, Never>?
    private var progress: NSAlert?
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版" }
    var menuTitle: String { task == nil ? "检查更新…     \(version)" : "查看更新进度…" }

    init(beforeRestart: @escaping () -> Void, restartFailed: @escaping () -> Void) {
        self.beforeRestart = beforeRestart
        self.restartFailed = restartFailed
    }

    func check() {
        NSApp.activate()
        guard task == nil else {
            progress?.window.makeKeyAndOrderFront(nil)
            return
        }
        task = Task {
            defer {
                closeProgress()
                task = nil
            }
            do {
                let app = Bundle.main.bundleURL
                let current = try UpdatePackage.info(app).version
                showProgress("正在检查更新…")
                let available = try await UpdateRelease.check(current: current)
                try Task.checkCancellation()
                closeProgress()
                guard let available else {
                    alert("已是最新版本", message: "LightAgent \(current) · GitHub 上没有更新的正式版。")
                    return
                }
                guard
                    alert(
                        "发现 LightAgent \(available.version)", message: "当前版本 \(current)。下载并验证后，你可以选择何时重启。",
                        action: "下载更新")
                else { return }
                showProgress("正在下载并验证 \(available.version)…")
                let package = try await available.download()
                try Task.checkCancellation()
                let prepared = try await Task.detached {
                    try package.prepare(for: app, expected: available.version)
                }.value
                defer { prepared.cleanUp() }
                try Task.checkCancellation()
                closeProgress()
                guard
                    alert(
                        "更新已就绪", message: "重启后使用 LightAgent \(available.version)。OpenCode 对话会保留，未发送的草稿和翻译记录会清空。",
                        action: "安装并重启")
                else { return }
                try prepared.swap()
                beforeRestart()
                do {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.createsNewApplicationInstance = true
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
                } catch {
                    restartFailed()
                    try prepared.swap()
                    throw error
                }
                prepared.cleanUp()
                NSApp.terminate(nil)
            } catch {
                closeProgress()
                guard !Task.isCancelled else { return }
                alert(
                    "未能更新 LightAgent",
                    message: error is URLError ? UpdateFailure.network.localizedDescription : error.localizedDescription
                )
            }
        }
    }

    private func showProgress(_ title: String) {
        let alert = NSAlert()
        alert.messageText = title
        let bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 255, height: 12))
        bar.isIndeterminate = true
        bar.startAnimation(nil)
        alert.accessoryView = bar
        let cancel = alert.addButton(withTitle: "取消")
        cancel.target = self
        cancel.action = #selector(cancelUpdate)
        cancel.keyEquivalent = "\u{1b}"
        alert.layout()
        alert.window.level = .floating
        alert.window.center()
        alert.window.makeKeyAndOrderFront(nil)
        progress = alert
    }

    @objc private func cancelUpdate() {
        task?.cancel()
        closeProgress()
    }

    private func closeProgress() {
        progress?.window.orderOut(nil)
        progress = nil
    }

    @discardableResult
    private func alert(_ title: String, message: String, action: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action ?? "好")
        if action != nil { alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}" }
        alert.window.level = .floating
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Local development passes the exact same signed archive to the installed
/// app as a public update. Never execute an installer from the new package.
enum UpdateCommand {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.count == 3, ["--verify-update", "--install-update"].contains(args[1]) else { return false }
        do {
            let app = Bundle.main.bundleURL
            let update = try UpdatePackage.local(URL(filePath: args[2])).prepare(for: app, expected: nil)
            defer { update.cleanUp() }
            let info = try UpdatePackage.info(update.replacement)
            if args[1] == "--install-update" {
                try update.swap()
                print("Installed LightAgent \(info.version) (\(info.build))")
            } else {
                print("Verified LightAgent \(info.version) (\(info.build))")
            }
            return true
        } catch {
            FileHandle.standardError.write(Data("LightAgent: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}
