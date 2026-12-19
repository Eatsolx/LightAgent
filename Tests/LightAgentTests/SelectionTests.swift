import AppKit
import ApplicationServices
import Testing
@testable import LightAgent

/// Never read or write the user's general pasteboard in these tests.
@Suite("Cross-app translation")
@MainActor
struct SelectionTests {
    @Test func resolveSelection() async throws {
        var copies = 0
        func resolve(_ state: AccessibleSelection) async -> String? {
            await SelectionReader.resolve(state) {
                copies += 1
                return "Copied"
            }
        }
        #expect(await resolve(.text("直接读取")) == "直接读取")
        #expect(await resolve(.blocked) == nil)
        #expect(await resolve(.empty) == nil)
        #expect(copies == 0)
        #expect(await resolve(.unknown) == "Copied")
        #expect(await resolve(.selected) == "Copied")
        #expect(copies == 2)
        #expect(AccessibleSelection.unknown.canOfferTranslation)
        #expect(AccessibleSelection.selected.canOfferTranslation)
        #expect(!AccessibleSelection.empty.canOfferTranslation)
        #expect(!AccessibleSelection.blocked.canOfferTranslation)
        let own = SelectionTarget(pid: ProcessInfo.processInfo.processIdentifier, point: .zero)
        #expect(await AccessibleSelection.inspect(own, for: .readText) == .blocked)
        #expect(await SelectionCopy.read(pid: own.pid) == nil)
    }

    @Test func finderOnlyOffersTranslationForSelectedTextInTheFocusedEditor() throws {
        var selection = CFRange(location: 0, length: 4)
        var caret = CFRange(location: 4, length: 0)
        let selected = try #require(AXValueCreate(.cfRange, &selection))
        let empty = try #require(AXValueCreate(.cfRange, &caret))
        func offers(_ role: String, focused: Bool = true, range: AXValue? = nil) -> Bool {
            var info: [String: AnyObject] = [kAXRoleAttribute: role as NSString]
            info[kAXSelectedTextRangeAttribute] = range
            return AccessibleSelection.finderSelection(atPointer: info, isFocused: focused).canOfferTranslation
        }

        // Navigation, file selection, and a file label under the pointer.
        #expect(!AccessibleSelection.finderSelection(atPointer: [:], isFocused: false).canOfferTranslation)
        #expect(!offers(kAXOutlineRole))
        #expect(!offers(kAXListRole, range: selected))
        #expect(!offers(kAXStaticTextRole, range: selected))
        #expect(!offers(kAXTextFieldRole, focused: false, range: selected))
        // Rename and search still support actual text selection.
        #expect(!offers(kAXTextFieldRole))
        #expect(!offers(kAXTextFieldRole, range: empty))
        #expect(offers(kAXTextFieldRole, range: selected))
        #expect(offers(kAXTextAreaRole, range: selected))
    }

    @Test func accessibilityRange() throws {
        func value(_ location: Int, _ length: Int) throws -> AXValue {
            var range = CFRange(location: location, length: length)
            return try #require(AXValueCreate(.cfRange, &range))
        }
        #expect(try AccessibleSelection.range(value(0, 5)) != nil)
        #expect(try AccessibleSelection.range(value(1, 0)) == nil)
        #expect(try AccessibleSelection.range(value(-1, 2)) == nil)
        #expect(AccessibleSelection.range("invalid" as CFString) == nil)
        var error = AXError.attributeUnsupported
        let unsupported = try #require(AXValueCreate(.axError, &error))
        let caret = try value(5, 0)
        let first = try value(2, 3)
        let second = try value(8, 2)
        #expect(AccessibleSelection.selectionRanges(in: [kAXSelectedTextRangeAttribute: unsupported]) == nil)
        #expect(AccessibleSelection.selectionRanges(in: [kAXSelectedTextRangeAttribute: caret])?.count == 0)
        #expect(
            AccessibleSelection.selectionRanges(in: [kAXSelectedTextRangesAttribute: [caret] as NSArray])?.count == 0)
        #expect(
            AccessibleSelection.selectionRanges(in: [kAXSelectedTextRangesAttribute: [first, caret, second] as NSArray]
            )?.count == 2)
    }

    @Test func browserSelectionMarkers() throws {
        func markers(_ start: UInt8, _ end: UInt8) -> AXTextMarkerRange {
            var first = start, last = end
            return AXTextMarkerRangeCreateWithBytes(nil, &first, 1, &last, 1)
        }
        #expect(AccessibleSelection.textMarker(nil) == nil)
        #expect(AccessibleSelection.textMarker(NSNull()) == nil)
        let range = try #require(AccessibleSelection.textMarker(markers(3, 17)))
        #expect(AccessibleSelection.hasSelection(range))
        #expect(!AccessibleSelection.hasSelection(markers(3, 3)))
    }

    @Test func copyReadsOnlyNewTextAndRestoresEveryRepresentation() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        let custom = NSPasteboard.PasteboardType("local.lightagent.tests.extra")
        let payload = Data([0, 1, 2, 3, 255])
        #expect(first.setString("first", forType: .string))
        #expect(first.setData(payload, forType: custom))
        #expect(second.setString("second", forType: .string))
        #expect(board.writeObjects([first, second]))
        let text = await SelectionCopy.capture(from: board, stillFocused: { true }) {
            board.clearContents()
            board.setString("  新选中的 $x^2$ 🙂\n", forType: .string)
        }
        #expect(text == "新选中的 $x^2$ 🙂")
        let restored = try #require(board.pasteboardItems)
        try #require(restored.count == 2)
        #expect(restored[0].string(forType: .string) == "first")
        #expect(restored[0].data(forType: custom) == payload)
        #expect(restored[1].string(forType: .string) == "second")
    }

    @Test func richTextAndEmptyClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = NSAttributedString(string: "  多语言公式 $y = πr²$ ")
        let rtf = try original.data(
            from: NSRange(location: 0, length: original.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let text = await SelectionCopy.capture(from: board, stillFocused: { true }) {
            board.clearContents()
            board.setData(rtf, forType: .rtf)
        }
        #expect(text == "多语言公式 $y = πr²$")
        #expect(board.pasteboardItems?.isEmpty == true)
    }

    @Test func staleContentAndConcurrentUserCopyAreNeverSent() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("old clipboard", forType: .string)
        let before = board.changeCount
        let noChange = await SelectionCopy.capture(from: board, timeout: .milliseconds(15), stillFocused: { true }) {}
        #expect(noChange == nil)
        #expect(board.changeCount == before)
        let concurrent = await SelectionCopy.capture(from: board, stillFocused: { true }) {
            for string in ["selection", "new user copy"] {
                board.clearContents()
                board.setString(string, forType: .string)
            }
        }
        #expect(concurrent == nil)
        #expect(board.string(forType: .string) == "new user copy")
    }

    @Test func protectSensitiveContentAndRejectFiles() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        board.setString("saved", forType: .string)
        for type in [concealed, NSPasteboard.PasteboardType.fileURL] {
            let text = await SelectionCopy.capture(from: board, stillFocused: { true }) {
                board.clearContents()
                board.setString("not for translation", forType: .string)
                board.setString("file:///test", forType: type)
            }
            #expect(text == nil)
            #expect(board.string(forType: .string) == "saved")
        }
        board.clearContents()
        board.setString("concealed", forType: concealed)
        let skipped = await SelectionCopy.capture(from: board, stillFocused: { true }) {
            Issue.record("Copy must not run over concealed data")
        }
        #expect(skipped == nil)
    }

    @Test func lostFocusAndCancellationStillRestoreClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("saved", forType: .string)
        let rejected = await SelectionCopy.capture(from: board, stillFocused: { false }) {
            Issue.record("Cannot copy from another app")
        }
        #expect(rejected == nil)
        var focused = true
        let lostFocus = await SelectionCopy.capture(from: board, stillFocused: { focused }) {
            board.clearContents()
            board.setString("new", forType: .string)
            focused = false
        }
        #expect(lostFocus == nil)
        #expect(board.string(forType: .string) == "saved")
        let cancelled = Task {
            await SelectionCopy.capture(from: board, stillFocused: { true }) {
                board.clearContents()
                board.setString("new", forType: .string)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        #expect(await cancelled.value == nil)
        #expect(board.string(forType: .string) == "saved")
    }
}
