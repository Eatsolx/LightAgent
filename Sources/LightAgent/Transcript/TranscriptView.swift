import SwiftUI
import WebKit
import LightCore

enum MessageAction: String {
    case edit, fork
}

struct Timeline {
    let key: String
    let rows: [Line]
    let translation: Bool
    let hasEarlier: Bool
    let loadingEarlier: Bool
    let waiting: Bool
    let phase: String
    let actionsEnabled: Bool
    let editingID: String?

    @MainActor
    init(_ assistant: Assistant) {
        translation = assistant.isTranslation
        editingID = assistant.editingID
        if assistant.isTranslation {
            let translation = assistant.translation
            key = translation.id
            rows = translation.lines
            actionsEnabled = translation.canEdit
            hasEarlier = false
            loadingEarlier = false
            waiting = translation.waiting
            phase = "正在翻译"
        } else {
            let chat = assistant.chat
            key = chat.id ?? "new"
            rows = chat.transcript.lines
            actionsEnabled = chat.canBranch
            hasEarlier = chat.transcript.older != nil
            loadingEarlier = chat.loadingOlder
            waiting =
                chat.loading || (chat.running && !chat.activity.isEmpty && chat.form == nil && chat.permission == nil)
            phase = chat.loading ? "正在载入" : chat.activity
        }
    }
}

/// A single local document per open conversation view. Only structured values
/// go over the bridge; the source of the evaluated JavaScript is constant.
struct TranscriptView: NSViewRepresentable {
    let timeline: Timeline
    let earlier: () -> Void
    let action: (MessageAction, String, String) -> Void
    let measured: (CGFloat) -> Void

    static var document: URL {
        if let packaged = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web") {
            return packaged
        }
        return Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Web")!
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "lightAgent")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsLinkPreview = false
        web.allowsMagnification = false
        web.underPageBackgroundColor = .clear
        // underPageBackgroundColor only colors the rubber-band area. WebKit's
        // macOS KVC setter for the actual page can have an underscore prefix.
        if ["setDrawsBackground:", "_setDrawsBackground:"].contains(where: {
            web.responds(to: NSSelectorFromString($0))
        }) {
            web.setValue(false, forKey: "drawsBackground")
        }
        web.setContentHuggingPriority(.defaultLow, for: .vertical)
        context.coordinator.load(web)
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.earlier = earlier
        context.coordinator.action = action
        context.coordinator.measured = measured
        context.coordinator.present(timeline)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.cancel()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "lightAgent")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private weak var view: WKWebView?
        private var ready = false
        private var pending: Task<Void, Never>?
        private var current: Timeline?
        private var lastUser: String?
        private var lastSent: Timeline?
        var earlier: (() -> Void)?
        var action: ((MessageAction, String, String) -> Void)?
        var measured: ((CGFloat) -> Void)?
        var pasteboard = NSPasteboard.general

        func load(_ web: WKWebView) {
            view = web
            ready = false
            lastSent = nil
            web.loadFileURL(document, allowingReadAccessTo: document.deletingLastPathComponent())
        }

        func cancel() {
            pending?.cancel()
            pending = nil
            view = nil
            earlier = nil
            action = nil
            measured = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            flush()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load(webView) }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy
        {
            guard let url = action.request.url else { return .cancel }
            if url.isFileURL, url.standardizedFileURL.path == Self.localPath,
                action.navigationType == .other
            {
                return .allow
            }
            if action.navigationType == .linkActivated, let scheme = url.scheme?.lowercased(),
                ["https", "http", "mailto"].contains(scheme)
            {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }

        private static var localPath: String { TranscriptView.document.standardizedFileURL.path }

        func userContentController(
            _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
                let type = body["type"] as? String
            else { return }
            switch type {
            case "copy":
                guard let text = body["text"] as? String, !text.isEmpty else { return }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            case "edit", "fork":
                guard let command = MessageAction(rawValue: type), let key = body["key"] as? String,
                    let id = body["id"] as? String, let current, current.key == key, current.actionsEnabled,
                    let line = current.rows.first(where: { $0.id == id }), line.role == .user,
                    command == .edit ? !line.hasReferences : !current.translation
                else { return }
                action?(command, id, key)
            case "earlier": earlier?()
            case "resync":
                guard let key = body["key"] as? String, key == current?.key else { return }
                lastSent = nil
                flush()
            case "height":
                guard let key = body["key"] as? String, key == current?.key,
                    let height = body["height"] as? Double, height.isFinite, height > 0
                else { return }
                measured?(height)
            default: break
            }
        }

        func present(_ input: Timeline) {
            let change = input.key != current?.key || input.rows.count != current?.rows.count
            current = input
            guard ready else { return }
            if change || pending == nil && !input.waiting && input.rows.last?.role != .assistant {
                pending?.cancel()
                pending = nil
                flush()
            } else if pending == nil {
                pending = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(40))
                    guard !Task.isCancelled else { return }
                    self?.pending = nil
                    self?.flush()
                }
            }
        }

        private func flush() {
            guard let current, ready, let view else { return }
            // With a long session, sending every past answer over the WebKit
            // bridge for each token can dwarf the work of rendering the new one.
            var unchanged = 0
            if let lastSent, lastSent.key == current.key {
                let count = min(lastSent.rows.count, current.rows.count)
                while unchanged < count && lastSent.rows[unchanged] == current.rows[unchanged] {
                    unchanged += 1
                }
                if unchanged == current.rows.count, unchanged == lastSent.rows.count,
                    lastSent.waiting == current.waiting, lastSent.phase == current.phase,
                    lastSent.actionsEnabled == current.actionsEnabled, lastSent.editingID == current.editingID,
                    lastSent.hasEarlier == current.hasEarlier, lastSent.loadingEarlier == current.loadingEarlier
                {
                    return
                }
            }
            let user = current.rows.last(where: { $0.role == .user })?.id
            // A short translation may finish before SwiftUI presents the
            // source on its own. It is still a new turn to bring into view.
            let forceBottom = user != lastUser && (current.translation || current.rows.last?.role == .user)
            lastUser = user
            let rows: [[String: Any]] = current.rows.dropFirst(unchanged).map {
                [
                    "id": $0.id, "role": $0.role.rawValue, "text": $0.text, "hasReferences": $0.hasReferences,
                    "files": $0.files.map {
                        ["name": $0.name ?? "附件", "preview": $0.preview?.base64EncodedString() ?? ""]
                    },
                ]
            }
            let payload: [String: Any] = [
                "rows": rows, "unchanged": unchanged, "key": current.key,
                "translation": current.translation, "hasEarlier": current.hasEarlier,
                "loadingEarlier": current.loadingEarlier, "waiting": current.waiting,
                "phase": current.phase, "forceBottom": forceBottom,
                "actionsEnabled": current.actionsEnabled, "editingID": current.editingID ?? "",
            ]
            lastSent = current
            view.callAsyncJavaScript(
                "window.updateTranscript(input)", arguments: ["input": payload],
                in: nil, in: .page, completionHandler: nil)
        }
    }
}
