import AppKit
import SwiftUI

/// NSTextView handles the input method, selection, undo, and multiline paste.
/// Do not intercept Return while a CJK candidate window is active.
final class PromptTextView: NSTextView {
    var attach: ((NSPasteboard) -> Bool)?
    var submit: (() -> Void)?
    var escape: (() -> Void)?
    var remeasure: (() -> Void)?
    var placeholder = "" {
        didSet {
            guard placeholder != oldValue else { return }
            setAccessibilityLabel(placeholder)
            needsDisplay = true
        }
    }

    // AppKit draws marked text before the input method commits a draft to
    // SwiftUI. Paint the hint in the same view, using that live editing state.
    var showsPlaceholder: Bool {
        !placeholder.isEmpty && !hasMarkedText() && textStorage?.length == 0
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder, let font else { return }
        placeholder.draw(
            at: textContainerOrigin,
            withAttributes: [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor,
            ])
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !hasMarkedText(), !mods.contains(.control) {
            if event.keyCode == 36 || event.keyCode == 76 {
                if mods.contains(.shift) || mods.contains(.option) {
                    insertNewlineIgnoringFieldEditor(nil)
                } else {
                    submit?()
                }
                return
            }
            if event.keyCode == 53 { escape?(); return }
        }
        super.keyDown(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let was = frame.width
        super.setFrameSize(newSize)
        if newSize.width != was { remeasure?() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { remeasure?() }
    }

    override func paste(_ sender: Any?) {
        if attach?(.general) != true { pasteAsPlainText(sender) }
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        AttachmentSource.types + super.acceptableDragTypes
    }

    override func dragOperation(
        for dragInfo: NSDraggingInfo, type: NSPasteboard.PasteboardType
    )
        -> NSDragOperation
    {
        if attach != nil, dragInfo.draggingPasteboard.availableType(from: AttachmentSource.types) != nil {
            return .copy
        }
        return super.dragOperation(for: dragInfo, type: type)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if attach?(sender.draggingPasteboard) == true {
            cleanUpAfterDragOperation()
            return true
        }
        return super.performDragOperation(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // AppKit also asks other views in the key window. Don't consume
        // commands intended for a selection in the transcript or search field.
        guard window?.firstResponder === self else { return false }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": selectAll(nil)
            case "x": cut(nil)
            case "c": copy(nil)
            case "v": paste(nil)
            case "z": undoManager?.undo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct Composer: NSViewRepresentable {
    static let font = NSFont.systemFont(ofSize: 16)
    static let minHeight: CGFloat = 30
    static let maxHeight: CGFloat = 122
    @Binding var text: String
    @Binding var height: CGFloat
    let identity: String
    let focusID: Int
    let placeholder: String
    let editable: Bool
    let attach: ((NSPasteboard) -> Bool)?
    let submit: () -> Void
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: .zero)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.hasHorizontalScroller = false
        let edit = PromptTextView(frame: NSRect(x: 0, y: 0, width: 480, height: Self.minHeight))
        edit.isRichText = false
        edit.importsGraphics = false
        edit.drawsBackground = false
        edit.isEditable = true
        edit.isSelectable = true
        edit.allowsUndo = true
        edit.usesFindPanel = false
        edit.isVerticallyResizable = true
        edit.isHorizontallyResizable = false
        edit.autoresizingMask = [.width]
        edit.minSize = .init(width: 0, height: Self.minHeight)
        edit.maxSize = .init(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        edit.textContainer?.containerSize = .init(width: 480, height: CGFloat.greatestFiniteMagnitude)
        edit.textContainer?.widthTracksTextView = true
        edit.textContainer?.lineFragmentPadding = 0
        edit.textContainerInset = .init(width: 0, height: 3)
        edit.font = Self.font
        edit.textColor = .labelColor
        edit.insertionPointColor = .systemBlue
        edit.isAutomaticDashSubstitutionEnabled = false
        edit.isAutomaticQuoteSubstitutionEnabled = false
        edit.isAutomaticSpellingCorrectionEnabled = false
        edit.isAutomaticTextReplacementEnabled = false
        edit.isAutomaticLinkDetectionEnabled = false
        edit.isContinuousSpellCheckingEnabled = false
        edit.isGrammarCheckingEnabled = false
        edit.delegate = context.coordinator
        edit.remeasure = { [weak delegate = context.coordinator] in delegate?.scheduleMeasurement() }
        context.coordinator.field = edit
        scroll.documentView = edit
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let edit = scroll.documentView as? PromptTextView else { return }
        let delegate = context.coordinator
        let changed = identity != delegate.parent.identity
        let focus = !delegate.didFocus || focusID != delegate.parent.focusID || changed
        delegate.parent = self
        edit.submit = submit
        edit.attach = attach
        edit.escape = dismiss
        edit.placeholder = placeholder
        edit.isEditable = editable
        if changed || (!edit.hasMarkedText() && edit.string != text) {
            edit.string = text
            edit.needsDisplay = true
            edit.undoManager?.removeAllActions()
            let end = (text as NSString).length
            edit.setSelectedRange(NSRange(location: end, length: 0))
            edit.scrollRangeToVisible(NSRange(location: end, length: 0))
            delegate.scheduleMeasurement()
        }
        if focus {
            delegate.didFocus = true
            DispatchQueue.main.async { [weak edit] in
                guard let edit, let window = edit.window, window.isKeyWindow else { return }
                window.makeFirstResponder(edit)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Composer
        weak var field: PromptTextView?
        var didFocus = false
        private var scheduled = false

        init(_ parent: Composer) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let field else { return }
            parent.text = field.string
            scheduleMeasurement()
        }

        func scheduleMeasurement() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                guard let field, field.bounds.width > 60,
                    let container = field.textContainer, let layout = field.layoutManager
                else { return }
                layout.ensureLayout(for: container)
                let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
                let value = min(Composer.maxHeight, max(Composer.minHeight, ceil(used) + 8))
                if parent.height != value { parent.height = value }
            }
        }
    }
}
