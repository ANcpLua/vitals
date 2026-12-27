import AppKit
import Carbon
import VitalsCore

/// Global hotkey through Carbon's RegisterEventHotKey. Unlike an NSEvent
/// global monitor it needs neither Accessibility nor Input Monitoring, and
/// it still works on macOS 26.
@MainActor
final class HotKey {
    struct Modifiers: OptionSet {
        let rawValue: UInt32
        static let control = Modifiers(rawValue: UInt32(controlKey))
        static let shift = Modifiers(rawValue: UInt32(shiftKey))
        static let option = Modifiers(rawValue: UInt32(optionKey))
        static let command = Modifiers(rawValue: UInt32(cmdKey))

        init(rawValue: UInt32) { self.rawValue = rawValue }
        init(_ modifiers: [KeyCombination.Modifier]) {
            self = modifiers.reduce(into: []) { all, one in
                switch one {
                case .control: all.insert(.control)
                case .option: all.insert(.option)
                case .shift: all.insert(.shift)
                case .command: all.insert(.command)
                }
            }
        }
    }

    static let keyH = UInt32(kVK_ANSI_H)

    private static var handlers: [UInt32: @MainActor () -> Void] = [:]
    private static var installed = false
    private static var menuTimer: (any DispatchSourceTimer)?
    private var reference: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: UInt32, modifiers: Modifiers, id: UInt32, handler: @escaping @MainActor () -> Void) {
        self.id = id
        Self.installHandlerIfNeeded()
        let hotKeyID = EventHotKeyID(signature: 0x5654_4C53, id: id) // 'VTLS'
        var reference: EventHotKeyRef?
        guard RegisterEventHotKey(keyCode, modifiers.rawValue, hotKeyID, GetApplicationEventTarget(), 0, &reference) == noErr,
              let reference
        else { return nil }
        self.reference = reference
        Self.handlers[id] = handler
    }

    /// Whether an enabled shortcut in System Settings > Keyboard stands on these keys. It only reads.
    static func systemUses(_ keys: KeyCombination) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let shortcuts = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return shortcuts.contains { shortcut in
            shortcut[kHISymbolicHotKeyEnabled as String] as? Bool == true
                && (shortcut[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value == keys.code
                && (shortcut[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value == Modifiers(keys.modifiers).rawValue
        }
    }

    func remove() {
        guard let reference else { return }
        UnregisterEventHotKey(reference)
        self.reference = nil
        Self.handlers[id] = nil
    }

    /// Hands over the hot keys that wait in the event queue. An open menu takes its events from the queue by
    /// itself and leaves these there until it closes, so they are fetched while one is open.
    private static func deliverPending() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var event: EventRef?
        while ReceiveNextEvent(1, &spec, 0, true, &event) == noErr, let pending = event {
            SendEventToEventTarget(pending, GetApplicationEventTarget())
            ReleaseEvent(pending)
            event = nil
        }
    }

    private static func menuTracks(_ open: Bool) {
        menuTimer?.cancel()
        menuTimer = nil
        guard open else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { MainActor.assumeIsolated { deliverPending() } }
        menuTimer = timer
        timer.activate()
    }

    private static func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { menuTracks(open) }
            }
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { HotKey.handlers[hotKeyID.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
