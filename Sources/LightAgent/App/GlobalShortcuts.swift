import Carbon.HIToolbox
import Foundation

/// Register exactly two system hotkeys. No keyboard event tap or Input Monitoring.
@MainActor
final class GlobalShortcuts {
    nonisolated static let signature: OSType = 0x4c474e54  // LGNT

    enum Shortcut: UInt32, CaseIterable {
        case toggle = 1, translate = 2

        var label: String { self == .toggle ? "⌥ 空格" : "⌥ ⇧ 空格" }
        var modifiers: UInt32 { UInt32(optionKey | (self == .translate ? shiftKey : 0)) }
    }

    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef] = []
    private var held: Set<Shortcut> = []
    private(set) var failed: [Shortcut] = []
    private let perform: (Shortcut) -> Void

    init(perform: @escaping (Shortcut) -> Void) {
        self.perform = perform
    }

    func start() {
        stop()
        failed.removeAll()
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                guard
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                    key.signature == GlobalShortcuts.signature, let shortcut = Shortcut(rawValue: key.id)
                else {
                    return OSStatus(eventNotHandledErr)
                }
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let owner = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { owner.handle(shortcut, pressed: pressed) }
                return noErr
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { failed = Shortcut.allCases; return }
        for shortcut in Shortcut.allCases {
            var hotKey: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: shortcut.rawValue)
            // A shared registration succeeds even if another app owns an
            // exclusive shortcut. Ask for exclusivity so we can report that
            // conflict, and a selection is never sent to two assistants.
            let result = RegisterEventHotKey(
                UInt32(kVK_Space), shortcut.modifiers, id,
                GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotKey)
            if result == noErr, let hotKey { refs.append(hotKey) } else { failed.append(shortcut) }
        }
    }

    func handle(_ shortcut: Shortcut, pressed: Bool) {
        if !pressed { held.remove(shortcut) } else if held.insert(shortcut).inserted { perform(shortcut) }
    }

    func stop() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        held.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
