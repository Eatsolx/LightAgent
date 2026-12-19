import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// A selection belongs to the app that was in front *before* the floating
/// panel appeared. The point, if supplied, uses Quartz's global coordinates.
struct SelectionTarget: Sendable, Equatable {
    let pid: pid_t
    let point: CGPoint?
}

/// All AX messaging runs off the main thread. Drag detection asks for ranges
/// and roles only; selected text is requested only after a translation action.
enum AccessibleSelection: Equatable, Sendable {
    case blocked, empty, unknown, selected, text(String)

    enum Purpose: Equatable, Sendable {
        case offer(bundleIdentifier: String?)
        case readText
    }

    var canOfferTranslation: Bool {
        switch self {
        case .selected, .unknown, .text: true
        case .empty, .blocked: false
        }
    }

    // Finder exposes even unedited file names as AXTextField. Opening a folder
    // may also replace the entire view before our delayed hit test runs.
    static func finderSelection(atPointer info: [String: AnyObject], isFocused: Bool) -> Self {
        guard isFocused, let role = info[kAXRoleAttribute] as? String,
            role == kAXTextFieldRole || role == kAXTextAreaRole,
            let ranges = selectionRanges(in: info), !ranges.isEmpty
        else { return .empty }
        return .selected
    }

    @concurrent static func inspect(_ target: SelectionTarget, for purpose: Purpose) async -> Self {
        guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(), target.pid > 0,
            target.pid != ProcessInfo.processInfo.processIdentifier
        else { return .blocked }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let focus = element(value(kAXFocusedUIElementAttribute, of: app))
        var hit: AXUIElement?
        if let point = target.point {
            AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
        }
        var candidates: [(AXUIElement, [String: AnyObject])] = []
        var control = false
        // Web views, PDF readers and custom editors can expose a different
        // element at the pointer than the focused window or scroll area. Prefer
        // the actual drag target over a stale selection in a focused editor.
        for start in [hit, focus] {
            var current = start
            for _ in 0..<4 {
                if Task.isCancelled { return .blocked }
                guard let node = current, !candidates.contains(where: { CFEqual($0.0, node) }) else { break }
                AXUIElementSetMessagingTimeout(node, 0.20)
                let info = attributes(of: node)
                if info[kAXSubroleAttribute] as? String == kAXSecureTextFieldSubrole
                    || info["AXContainsProtectedContent"] as? Bool == true
                {
                    return .blocked
                }
                let role = info[kAXRoleAttribute] as? String
                if let hit, CFEqual(hit, node), let role {
                    control = [
                        kAXButtonRole, kAXSliderRole, kAXScrollBarRole, kAXSplitterRole, kAXToolbarRole,
                        kAXMenuItemRole, kAXMenuBarItemRole, kAXWindowRole, kAXCheckBoxRole,
                        kAXGrowAreaRole, kAXHandleRole,
                    ].contains(role)
                }
                candidates.append((node, info))
                if role == kAXWindowRole || role == kAXApplicationRole { break }
                current = element(info[kAXParentAttribute])
            }
        }
        if purpose == .offer(bundleIdentifier: "com.apple.finder") {
            guard let hit, let focus, let info = candidates.first?.1 else { return .empty }
            return finderSelection(atPointer: info, isFocused: CFEqual(hit, focus))
        }
        var knownEmpty = false
        var selected = false
        for (node, info) in candidates {
            if Task.isCancelled { return .blocked }
            let ranges = selectionRanges(in: info)
            if let ranges, ranges.isEmpty { knownEmpty = true }
            if let ranges, !ranges.isEmpty { selected = true }
            let marker = textMarker(info[kAXSelectedTextMarkerRangeAttribute])
            if let marker {
                if hasSelection(marker) { selected = true } else { knownEmpty = true }
            }
            if purpose == .readText {
                if let ranges, ranges.count > 1, let text = strings(for: ranges, in: node) { return .text(text) }
                if let text = SelectionReader.clean(value(kAXSelectedTextAttribute, of: node) as? String) {
                    return .text(text)
                }
                if let ranges, ranges.count == 1, let text = strings(for: ranges, in: node) { return .text(text) }
                if let marker, hasSelection(marker),
                    let text = SelectionReader.clean(string(for: marker, in: node, web: true))
                {
                    return .text(text)
                }
            } else if selected {
                return .selected
            }
        }
        if selected { return .selected }
        // Editors may copy the entire current line when the cursor is empty.
        // Do not send Copy when AX explicitly reports an insertion point.
        if knownEmpty || control { return .empty }
        // Some apps implement Copy without exposing any text attributes.
        return .unknown
    }

    private static func value(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    /// One cross-process message per node during a drag. Never request the
    /// selected string, document value or a field's contents in this pass.
    private static func attributes(of node: AXUIElement) -> [String: AnyObject] {
        let names = [
            kAXRoleAttribute, kAXSubroleAttribute, "AXContainsProtectedContent", kAXParentAttribute,
            kAXSelectedTextRangesAttribute, kAXSelectedTextRangeAttribute, kAXSelectedTextMarkerRangeAttribute,
        ]
        var results: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &results)
        if status == .success, let values = results as? [AnyObject], values.count == names.count {
            return Dictionary(uniqueKeysWithValues: zip(names, values))
        }
        if status == .cannotComplete || status == .invalidUIElement { return [:] }
        // Some custom providers support only individual attribute queries.
        var values: [String: AnyObject] = [:]
        for name in names where !Task.isCancelled { values[name] = value(name, of: node) }
        return values
    }

    private static func element(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    /// nil = unsupported, [] = known insertion point, nonempty = selection.
    static func selectionRanges(in info: [String: AnyObject]) -> [AXValue]? {
        let multiple = info[kAXSelectedTextRangesAttribute] as? [AnyObject] ?? []
        let ranges = multiple.compactMap { range($0) }
        if !ranges.isEmpty { return ranges }
        // A failed attribute in a batch can itself be an AXValue (.axError).
        if let ref = info[kAXSelectedTextRangeAttribute], isRange(ref) {
            return range(ref).map { [$0] } ?? []
        }
        return multiple.contains(where: isRange) ? [] : nil
    }

    // Safari and other web views may expose only opaque text markers.
    static func textMarker(_ ref: CFTypeRef?) -> AXTextMarkerRange? {
        guard let ref, CFGetTypeID(ref) == AXTextMarkerRangeGetTypeID() else { return nil }
        return (ref as! AXTextMarkerRange)
    }

    static func hasSelection(_ range: AXTextMarkerRange) -> Bool {
        !CFEqual(AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range))
    }

    private static func isRange(_ ref: CFTypeRef) -> Bool {
        CFGetTypeID(ref) == AXValueGetTypeID() && AXValueGetType(ref as! AXValue) == .cfRange
    }

    static func range(_ ref: CFTypeRef) -> AXValue? {
        guard isRange(ref) else { return nil }
        let selection = ref as! AXValue
        var bounds = CFRange()
        guard AXValueGetValue(selection, .cfRange, &bounds), bounds.location >= 0, bounds.length > 0 else { return nil }
        return selection
    }

    private static func strings(for ranges: [AXValue], in node: AXUIElement) -> String? {
        var strings: [String] = []
        for range in ranges {
            guard !Task.isCancelled, let text = string(for: range, in: node, web: false) else { return nil }
            strings.append(text)
        }
        return SelectionReader.clean(strings.joined(separator: "\n"))
    }

    private static func string(for range: CFTypeRef, in node: AXUIElement, web: Bool) -> String? {
        let plain = web ? kAXStringForTextMarkerRangeParameterizedAttribute : kAXStringForRangeParameterizedAttribute
        let rich =
            web
            ? kAXAttributedStringForTextMarkerRangeParameterizedAttribute
            : kAXAttributedStringForRangeParameterizedAttribute
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(node, plain as CFString, range, &result) == .success,
            let text = result as? String
        {
            return text
        }
        if AXUIElementCopyParameterizedAttributeValue(node, rich as CFString, range, &result) == .success,
            let text = result as? NSAttributedString
        {
            return text.string
        }
        return nil
    }
}
