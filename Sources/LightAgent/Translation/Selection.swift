import AppKit
import ApplicationServices
import WebKit

enum SelectionReader {
    static func clean(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    @MainActor static func serviceText(_ pasteboard: NSPasteboard) -> String? {
        for type in [
            NSPasteboard.PasteboardType.string, .init("public.plain-text"), .init("NSStringPboardType"),
            .init("public.utf16-plain-text"), .init("public.utf16-external-plain-text"),
        ] {
            if let text = clean(pasteboard.string(forType: type)) { return text }
        }
        if let rtf = pasteboard.data(forType: .rtf),
            let richText = NSAttributedString(rtf: rtf, documentAttributes: nil)
        {
            return clean(richText.string)
        }
        return nil
    }

    /// Always ask from the installed app so macOS registers the right bundle.
    @MainActor static func requestAccessibility() {
        if !AXIsProcessTrusted() {
            // ApplicationServices declares its constant as a mutable C global.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    @MainActor static func openSettings() {
        requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor static func isFrontmost(_ target: SelectionTarget) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
    }

    @MainActor static func read(_ target: SelectionTarget) async -> String? {
        guard !Task.isCancelled, isFrontmost(target) else { return nil }
        let selection = await AccessibleSelection.inspect(target, for: .readText)
        guard !Task.isCancelled, isFrontmost(target) else { return nil }
        return await resolve(selection) { await SelectionCopy.read(pid: target.pid) }
    }

    @MainActor static func resolve(_ selection: AccessibleSelection, copy: () async -> String?) async -> String? {
        switch selection {
        case let .text(text): text
        case .blocked, .empty: nil
        case .selected, .unknown: await copy()
        }
    }

    @MainActor private static func localSource(_ window: NSWindow) -> NSView? {
        if let text = window.firstResponder as? NSTextView {
            guard !(text.delegate is NSSecureTextField), !text.hasMarkedText() else { return nil }
            return text
        }
        var view = window.firstResponder as? NSView
        while let current = view {
            if current is WKWebView { return current }
            view = current.superview
        }
        return nil
    }

    @MainActor static func hasLocalSelection(_ window: NSWindow, at point: NSPoint) async -> Bool {
        let location = window.convertPoint(fromScreen: point)
        guard let source = localSource(window), let root = window.contentView,
            let hit = root.hitTest(root.superview?.convert(location, from: nil) ?? location),
            hit === source || hit.isDescendant(of: source)
        else { return false }
        if let text = source as? NSTextView { return text.selectedRange().length > 0 }
        guard let web = source as? WKWebView else { return false }
        return (try? await web.evaluateJavaScript("!window.getSelection().isCollapsed") as? Bool) == true
    }

    @MainActor static func localSelection(_ window: NSWindow) async -> String? {
        let source = localSource(window)
        if let text = source as? NSTextView {
            let range = text.selectedRange()
            guard range.length > 0 else { return nil }
            return clean((text.string as NSString).substring(with: range))
        }
        guard let web = source as? WKWebView else { return nil }
        let text = try? await web.evaluateJavaScript("window.selectionForTranslation()")
        return clean(text as? String)
    }

    @MainActor static func copyTranscript(in window: NSWindow) -> Bool {
        guard let web = localSource(window) as? WKWebView else { return false }
        web.evaluateJavaScript("window.copyMarkdownSelection()", completionHandler: nil)
        return true
    }
}

/// Show a non-activating button for a text selection, including in apps that
/// support Copy but do not expose a range. A gesture never reads text or copies.
@MainActor
final class SelectionBubble {
    private var monitor: Any?
    private var start: CGPoint?
    private var pending: Task<Void, Never>?
    private var bubble: NSPanel?
    private weak var localWindow: NSWindow?
    private(set) var target: SelectionTarget?
    private let translate: (SelectionTarget?) -> Void

    init(translate: @escaping (SelectionTarget?) -> Void) { self.translate = translate }

    func update(enabled: Bool) {
        dismiss()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard enabled else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel,
        ]) {
            [weak self] event in self?.mouse(event)
        }
    }

    func dismiss() {
        pending?.cancel()
        pending = nil
        target = nil
        localWindow = nil
        bubble?.orderOut(nil)
    }

    func offerLocal(in window: NSWindow, at point: NSPoint) {
        guard monitor != nil, window.isKeyWindow else { return }
        dismiss()
        pending = Task { [weak window] in
            try? await Task.sleep(for: .milliseconds(135))
            guard !Task.isCancelled, let window, window.isKeyWindow,
                await SelectionReader.hasLocalSelection(window, at: point),
                !Task.isCancelled, window.isKeyWindow
            else { return }
            localWindow = window
            await present(at: point)
        }
    }

    private func mouse(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        if event.type == .leftMouseDown { dismiss(); start = point; return }
        guard event.type == .leftMouseUp else { start = nil; dismiss(); return }
        defer { start = nil }
        guard let start,
            (hypot(point.x - start.x, point.y - start.y) > 4 || event.clickCount >= 2
                || event.modifierFlags.contains(.shift)),
            AXIsProcessTrusted(),
            let app = NSWorkspace.shared.frontmostApplication
        else { return }
        let source = SelectionTarget(pid: app.processIdentifier, point: event.cgEvent?.location)
        let purpose = AccessibleSelection.Purpose.offer(bundleIdentifier: app.bundleIdentifier)
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(135))
            guard !Task.isCancelled, SelectionReader.isFrontmost(source) else { return }
            let result = await AccessibleSelection.inspect(source, for: purpose)
            guard result.canOfferTranslation, !Task.isCancelled, SelectionReader.isFrontmost(source) else { return }
            target = source
            await present(at: point)
        }
    }

    private func present(at point: CGPoint) async {
        guard let frame = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame else { return }
        let size = NSSize(width: 56, height: 32)
        if bubble == nil {
            let panel = NSPanel(
                contentRect: .init(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .popUpMenu
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.collectionBehavior = [
                .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle,
            ]
            let button = TranslationButton(title: "翻译", target: self, action: #selector(clicked))
            button.refusesFirstResponder = true
            button.isBordered = false
            button.alignment = .center
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.contentTintColor = .labelColor
            panel.contentView = GlassSurface.make(
                frame: panel.contentLayoutRect, radius: size.height / 2, content: button)
            panel.hasShadow = true
            bubble = panel
        }
        let x = min(max(frame.minX + 6, point.x + 7), frame.maxX - size.width - 6)
        let y = point.y + size.height + 15 < frame.maxY ? point.y + 10 : point.y - size.height - 11
        bubble?.setFrameOrigin(.init(x: x, y: y))
        bubble?.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(6))
        if !Task.isCancelled { dismiss() }
    }

    @objc private func clicked() {
        let source = target
        let local = localWindow
        dismiss()
        if let source {
            guard SelectionReader.isFrontmost(source) else { return }
        } else {
            guard local?.isKeyWindow == true else { return }
        }
        translate(source)
    }
}

private final class TranslationButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
