import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Fallback for apps that support Copy but do not expose the selected string
/// through accessibility. Called only by an explicit translation action.
@MainActor
enum SelectionCopy {
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    static func read(pid: pid_t) async -> String? {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
            pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
            let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
        else { return nil }
        return await capture(
            from: .general,
            stillFocused: {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !IsSecureEventInputEnabled()
            }
        ) {
            // Post only to the original app, without any physical hotkey modifiers.
            for event in [down, up] {
                event.flags = .maskCommand
                event.postToPid(pid)
            }
        }
    }

    static func capture(
        from board: NSPasteboard, timeout: Duration = .milliseconds(650),
        stillFocused: () -> Bool, copy: () -> Void
    ) async -> String? {
        guard !Task.isCancelled, stillFocused(), board.accessBehavior != .alwaysDeny else { return nil }
        let before = board.changeCount
        guard let saved = snapshot(board), before == board.changeCount, !Task.isCancelled, stillFocused() else {
            return nil
        }
        copy()
        // Once Copy was sent, finish the restoration even on cancellation.
        let deadline = ContinuousClock.now + timeout
        while board.changeCount == before && ContinuousClock.now < deadline {
            try? await Task.detached { try await Task.sleep(for: .milliseconds(15)) }.value
        }
        let copied = board.changeCount
        // No write = no selection. Multiple writes may mean the user has
        // already copied something else; leave that newer clipboard alone.
        guard copied == before + 1 else { return nil }
        try? await Task.detached { try await Task.sleep(for: .milliseconds(35)) }.value
        guard board.changeCount == copied else { return nil }
        let types = board.types ?? []
        let text = types.contains(concealed) || types.contains(.fileURL) ? nil : SelectionReader.serviceText(board)
        guard board.changeCount == copied else { return nil }
        board.prepareForNewContents(with: .currentHostOnly)
        if !saved.isEmpty { board.writeObjects(saved) }
        guard !Task.isCancelled, stillFocused() else { return nil }
        return text
    }

    /// Take an independent copy of every representation, including rich text
    /// and multiple items. Skip fallback if we cannot restore the original.
    private static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem]? {
        guard let items = board.pasteboardItems, !items.contains(where: { $0.types.contains(concealed) }) else {
            return nil
        }
        var saved: [NSPasteboardItem] = []
        var budget = 32 * 1_024 * 1_024
        for item in items {
            let duplicate = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), data.count <= budget, duplicate.setData(data, forType: type)
                else { return nil }
                budget -= data.count
            }
            saved.append(duplicate)
        }
        return saved
    }
}
