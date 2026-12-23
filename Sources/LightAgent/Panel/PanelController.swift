import AppKit
import SwiftUI

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var command: ((String) -> Void)?
    weak var selectionBubble: SelectionBubble?

    override func resignKey() {
        selectionBubble?.dismiss()
        super.resignKey()
    }

    // Nonactivating panels can get key equivalents without an active Edit
    // menu. Only route Copy here when the transcript has keyboard focus.
    private func copyTranscript(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "c"
        else { return false }
        return SelectionReader.copyTranscript(in: self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        copyTranscript(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown: selectionBubble?.dismiss()
        default: break
        }
        if event.type == .keyDown {
            if copyTranscript(event) { return }
            if event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
                command?("escape")
                return
            }
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if let key = event.charactersIgnoringModifiers?.lowercased() {
                if mods == .command && ["w", "n", "k", "t", "q", "o", ","].contains(key) {
                    command?(key)
                    return
                }
                if mods == [.command, .shift] && key == "p" { command?("pin"); return }
            }
        }
        super.sendEvent(event)
        // NSTextView can consume mouseUp during its own mouseDown tracking
        // loop. WebKit normally delivers mouseUp to the window separately.
        if event.type == .leftMouseUp {
            selectionBubble?.offerLocal(in: self, at: convertPoint(toScreen: event.locationInWindow))
        } else if event.type == .leftMouseDown, NSEvent.pressedMouseButtons & 1 == 0 {
            selectionBubble?.offerLocal(in: self, at: NSEvent.mouseLocation)
        }
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    let assistant: Assistant
    let window: FloatingPanel
    private let defaults: UserDefaults
    private var layout: PanelLayout?
    private var topLeft: NSPoint?
    private var width: CGFloat
    private var chatHeight: CGFloat?
    private var dragging = false
    private var settingFrame = false
    private var clickMonitor: Any?
    private var previousFocus: NSRunningApplication?

    init(assistant: Assistant, defaults: UserDefaults = .standard, selectionBubble: SelectionBubble? = nil) {
        self.assistant = assistant
        self.defaults = defaults
        let stored = defaults.double(forKey: "panelWidth")
        width = stored == 0 ? 588 : min(960, max(430, stored))
        let saved = defaults.double(forKey: "chatHeight")
        if saved > 0 { chatHeight = saved }
        if let point = defaults.string(forKey: "panelPosition") { topLeft = NSPointFromString(point) }
        window = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 150),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.selectionBubble = selectionBubble
        window.title = "LightAgent"
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .utilityWindow
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [
            .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle,
        ]
        window.tabbingMode = .disallowed
        window.command = { [weak self] in self?.command($0) }
        updateLevel(assistant.pinned)
        let root = PanelView(
            assistant: assistant,
            dismiss: { [weak self] in self?.hide() },
            resize: { [weak self] size in
                DispatchQueue.main.async { self?.resize(size) }
            },
            pinChanged: { [weak self] in self?.updateLevel($0) },
            chooseFiles: { [weak self] in self?.chooseFiles() },
            permission: { [weak self] in
                self?.hide()
                SelectionReader.openSettings()
            })
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        let drop = AttachmentDropView(frame: window.contentLayoutRect)
        drop.assistant = assistant
        drop.registerForDraggedTypes(AttachmentSource.types)
        window.contentView = GlassSurface.make(
            frame: window.contentLayoutRect, radius: GlassSurface.panelRadius, content: hosting, container: drop)
    }

    private func chooseFiles() {
        guard !assistant.isTranslation, assistant.chat.canAttach, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.prompt = "添加"
        picker.message = "选择图片、PDF、文本或代码文件，合计最多 20 MB"
        let id = assistant.chat.id
        let edit = assistant.editingID
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await picker.beginSheetModal(for: window)
            assistant.focusID += 1
            guard result == .OK, !assistant.isTranslation, assistant.chat.id == id, assistant.editingID == edit else {
                return
            }
            assistant.chat.attach(picker.urls.map(AttachmentSource.file))
        }
    }

    private func command(_ name: String) {
        switch name {
        case "escape":
            if assistant.popover != nil {
                assistant.popover = nil
            } else if assistant.editingID != nil {
                assistant.cancelEdit()
            } else {
                hide()
            }
        case "w": hide()
        case "q": NSApp.terminate(nil)
        case "n": assistant.newConversation()
        case "o": chooseFiles()
        case ",": assistant.popover = .settings
        case "k":
            guard assistant.isTranslation || !assistant.chat.submitting else { return }
            assistant.popover = assistant.popover == .history ? nil : .history
        case "t": assistant.toggleTranslation()
        case "pin": assistant.pinned.toggle()
        default: break
        }
    }

    func toggle() {
        if window.isVisible { hide() } else { show() }
    }

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if !window.isVisible, front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFocus = front
        }
        if assistant.version == nil && !assistant.connecting { assistant.connect() }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if !window.isVisible, let screen { place(on: screen) }
        updateLevel(assistant.pinned)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        assistant.focusID += 1
        assistant.chat.setVisible(true)
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
                .leftMouseDown, .rightMouseDown, .otherMouseDown,
            ]) { [weak self] _ in
                guard let self, !self.assistant.pinned, self.window.isVisible, self.window.attachedSheet == nil else {
                    return
                }
                self.hide(restore: false)
            }
        }
    }

    func hide(restore: Bool = true) {
        if let picker = window.attachedSheet as? NSOpenPanel { picker.cancel(nil) }
        assistant.popover = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        assistant.chat.setVisible(false)
        window.orderOut(nil)
        if restore, NSApp.isActive, let previousFocus, !previousFocus.isTerminated {
            previousFocus.activate(options: [])
        }
        previousFocus = nil
    }

    private func updateLevel(_ pinned: Bool) {
        window.level = pinned ? .floating : .normal
    }

    private func resize(_ next: PanelLayout) {
        guard next != layout else { return }
        layout = next
        guard let screen = window.screen ?? NSScreen.main else { return }
        place(on: screen, keepPosition: window.isVisible)
    }

    private func place(on screen: NSScreen, keepPosition: Bool = false) {
        guard !window.inLiveResize else { return }
        let safe = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let minH = min(safe.height, layout?.minimum ?? 150)
        let maxH = layout?.expanded == true ? safe.height : minH
        let preferred = layout?.expanded == true && layout?.translation == false ? chatHeight : nil
        let height = min(maxH, max(minH, preferred ?? layout?.preferred ?? 150))
        let w = min(width, safe.width)
        let saved = topLeft.flatMap { screen.frame.contains($0) ? $0 : nil }
        let anchor = keepPosition ? NSPoint(x: window.frame.minX, y: window.frame.maxY) : saved
        let left = anchor?.x ?? safe.midX - w / 2
        let top = anchor?.y ?? safe.maxY - safe.height * 0.265
        let frame = NSRect(
            x: min(max(left, safe.minX), safe.maxX - w).rounded(),
            y: min(max(top - height, safe.minY), safe.maxY - height).rounded(),
            width: w, height: height)
        settingFrame = true
        defer { settingFrame = false }
        window.maxSize = NSSize(width: 960, height: safe.height)
        window.minSize = NSSize(width: min(430, safe.width), height: minH)
        window.maxSize = NSSize(width: min(960, safe.width), height: maxH)
        if window.frame != frame {
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }
    }

    func windowWillMove(_ notification: Notification) { dragging = true }

    func windowDidMove(_ notification: Notification) {
        guard dragging, !settingFrame, window.isVisible else { return }
        savePosition()
        if !NSEvent.pressedMouseButtons.isMultiple(of: 2) { return }
        dragging = false
    }

    private func savePosition() {
        let point = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        topLeft = point
        defaults.set(NSStringFromPoint(point), forKey: "panelPosition")
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        width = window.frame.width
        defaults.set(width, forKey: "panelWidth")
        if layout?.expanded == true && layout?.translation == false {
            chatHeight = window.frame.height
            defaults.set(chatHeight, forKey: "chatHeight")
        }
        savePosition()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if window.isVisible && !settingFrame && !dragging, let screen = window.screen {
            place(on: screen, keepPosition: true)
        }
    }

    func resetPosition() {
        topLeft = nil
        width = 588
        chatHeight = nil
        for key in ["panelPosition", "panelWidth", "chatHeight"] { defaults.removeObject(forKey: key) }
        if window.isVisible, let screen = window.screen ?? NSScreen.main { place(on: screen) }
    }
}
