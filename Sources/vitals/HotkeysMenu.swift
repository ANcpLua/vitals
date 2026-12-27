import AppKit
import VitalsCore
import VitalsKernel

/// Where the chosen keys are kept, for the app and for `vitals hotkeys`.
enum WindowKeysStore {
    private static let key = "WindowKeys"
    private static let before = "WindowKeysBefore"
    /// Tells the running app that the CLI changed them.
    static let changed = Notification.Name("dev.ancplua.vitals.hotkeys")

    static func read(_ defaults: UserDefaults = MailQueueStore.appDefaults) -> WindowKeys {
        WindowKeys(kept: defaults.data(forKey: key))
    }

    static func write(_ keys: WindowKeys, to defaults: UserDefaults = MailQueueStore.appDefaults) {
        defaults.set(defaults.data(forKey: key) ?? Data(), forKey: before)
        defaults.set(keys.kept, forKey: key)
    }

    static func canUndo(_ defaults: UserDefaults) -> Bool { defaults.data(forKey: before) != nil }

    /// Takes the last change back, whoever made it. Once more brings it again.
    static func undo(_ defaults: UserDefaults = MailQueueStore.appDefaults) -> WindowKeys? {
        guard let last = defaults.data(forKey: before) else { return nil }
        let keys = WindowKeys(kept: last)
        write(keys, to: defaults)
        return keys
    }
}

/// The keys that open the windows, and the window **Hotkeys** where they are changed: press a row, then the new keys.
@MainActor
final class HotkeysMenu: NSObject {
    /// Tells the menu that the launcher button's state changed.
    var onStatusChange: (@MainActor () -> Void)?
    private(set) var keys: WindowKeys
    /// The feature whose row waits for its new keys.
    private(set) var waiting: String?
    /// Why the last keys were not taken, under the row they were meant for.
    private var refusal: (feature: String, reason: String)?
    private var registered: [String: HotKey] = [:]
    private var drawing: HotKey?
    private var pressed: (@MainActor (String) -> Void)?
    private var draw: (@MainActor () -> Void)?
    private var monitor: Any?
    private let defaults: UserDefaults
    private let window = WindowSlot()
    private(set) var menu: NSMenu?

    init(defaults: UserDefaults = MailQueueStore.appDefaults) {
        self.defaults = defaults
        keys = WindowKeysStore.read(defaults)
        super.init()
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "hotkeys") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "hotkeys", name: "Hotkeys", caption: "Hotkeys", face: .symbol("command"),
                                 status: self.status) { [weak self] in self?.toggleWindow() }
        }
    }

    private var status: LauncherStatus {
        // While a row waits, no key is registered, and none was refused.
        .hotkeys(keys, refused: waiting != nil ? [] : keys.all.filter { registered[$0.feature] == nil }.map(\.name))
    }

    /// The key of a feature's window, or nil when it has none or macOS refused it.
    func key(of feature: String) -> WindowKey? {
        registered[feature] == nil && waiting == nil ? nil : keys.of(feature)
    }

    func start(window pressed: @escaping @MainActor (String) -> Void, drawing draw: @escaping @MainActor () -> Void) {
        self.pressed = pressed
        self.draw = draw
        register()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(changedByCommand(_:)),
                                                            name: WindowKeysStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardLeft(_:)),
                                               name: NSWindow.didResignKeyNotification, object: nil)
    }

    private func register() {
        unregister()
        guard let pressed, let draw else { return }
        for (index, key) in keys.all.enumerated() {
            registered[key.feature] = HotKey(keyCode: key.keys.code, modifiers: .init(key.keys.modifiers), id: UInt32(100 + index)) {
                pressed(key.feature)
            }
        }
        drawing = HotKey(keyCode: HotKey.keyH, modifiers: [.control, .option], id: 2, handler: draw)
    }

    private func unregister() {
        for key in registered.values { key.remove() }
        registered = [:]
        drawing?.remove()
        drawing = nil
    }

    @objc private func changedByCommand(_ note: Notification) { readAgain() }

    private func readAgain() {
        stopWaiting()
        refusal = nil
        keys = WindowKeysStore.read(defaults)
        register()
        render()
    }

    // MARK: The window

    private func toggleWindow() {
        window.toggle {
            MenuListPanel(title: "Hotkeys", autosaveName: "VitalsHotkeysPanel", width: 440, height: 560,
                          source: { [weak self] in self?.menu },
                          visibilityChanged: { [weak self] in self?.show($0) })
        }
    }

    func show(_ visible: Bool) {
        if visible {
            menu = NSMenu(title: "Hotkeys")
            menu?.autoenablesItems = false
        } else {
            stopWaiting()
            refusal = nil
            menu = nil
        }
        render()
    }

    private func render() {
        onStatusChange?()
        guard let menu else { return }
        menu.removeAllItems()
        menu.addItem(.label("Click a window, then press its new keys."))
        for key in keys.all {
            let waits = key.feature == waiting
            let item = NSMenuItem(title: "", action: #selector(rowPressed(_:)), keyEquivalent: "")
            item.setTitle(waits ? "\(key.name) · press the new keys" : "\(key.name) · \(key.sign)", color: waits ? Palette.amber : Palette.primary)
            item.target = self
            item.representedObject = key.feature
            let standard = WindowKey.of(key.feature)?.sign ?? ""
            if waits {
                item.toolTip = "Escape keeps \(key.sign). Delete goes back to \(standard)."
            } else if let refusal, refusal.feature == key.feature {
                item.toolTip = "\(refusal.reason) \(key.sign) stays."
            } else if keys.chosen[key.feature] != nil {
                item.toolTip = "Changed. The standard is \(standard)."
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let undo = NSMenuItem(title: "Undo", action: #selector(undoPressed(_:)), keyEquivalent: "")
        undo.target = self
        undo.toolTip = "Takes the last change back."
        undo.isEnabled = WindowKeysStore.canUndo(defaults)
        menu.addItem(undo)
        let back = NSMenuItem(title: "Reset all hotkeys", action: #selector(resetAll(_:)), keyEquivalent: "")
        back.target = self
        back.isEnabled = !keys.chosen.isEmpty
        menu.addItem(back)
        window.reload()
    }

    @objc func rowPressed(_ sender: NSMenuItem) {
        guard let feature = sender.representedObject as? String else { return }
        let again = waiting == feature
        stopWaiting()
        refusal = nil
        if !again {
            waiting = feature
            // A key that opens a window would do that and not reach the row, so all of them rest meanwhile.
            unregister()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) == true } ? nil : event
            }
            say("Press the new keys. Escape keeps the old ones.")
        }
        render()
    }

    private func stopWaiting() {
        guard waiting != nil else { return }
        waiting = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        register()
    }

    /// Without the keyboard nothing arrives here, and the keys must work in the app that has it.
    @objc private func keyboardLeft(_ note: Notification) {
        guard waiting != nil else { return }
        stopWaiting()
        render()
    }

    /// The keys for the row that waits. True when it was meant for it, so that nothing else acts on it.
    func take(_ event: NSEvent) -> Bool {
        guard let feature = waiting else { return false }
        if event.isARepeat { return true }
        let modifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
        if event.keyCode == 53, modifiers.isEmpty {
            stopWaiting()
        } else if event.keyCode == 51, modifiers.isEmpty {
            choose(nil, for: feature)
        } else if let combination = Self.combination(event) {
            choose(combination, for: feature)
        } else {
            refuse("That is no letter or digit.", for: feature)
        }
        render()
        return true
    }

    private func choose(_ combination: KeyCombination?, for feature: String) {
        if let reason = keys.choose(combination, for: feature, systemUses: HotKey.systemUses) { return refuse(reason, for: feature) }
        WindowKeysStore.write(keys, to: defaults)
        stopWaiting()
        if let key = keys.of(feature) { say("\(key.name): \(key.keys.spoken)") }
    }

    private func refuse(_ reason: String, for feature: String) {
        refusal = (feature, reason)
        stopWaiting()
        say(reason)
    }

    @objc func resetAll(_ sender: NSMenuItem) {
        WindowKeysStore.write(WindowKeys(), to: defaults)
        readAgain()
    }

    @objc func undoPressed(_ sender: NSMenuItem) {
        _ = WindowKeysStore.undo(defaults)
        readAgain()
    }

    private static func combination(_ event: NSEvent) -> KeyCombination? {
        guard let letter = event.characters(byApplyingModifiers: [])?.uppercased(), letter.count == 1,
              let character = letter.first, character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol
        else { return nil }
        let flags = event.modifierFlags
        var modifiers: Set<KeyCombination.Modifier> = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return KeyCombination(modifiers, letter: letter, code: UInt32(event.keyCode))
    }

    /// Nothing moves the VoiceOver cursor here, so what changed is said.
    private func say(_ text: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// `vitals hotkeys`: prints the keys and changes them the way the window does.
enum HotkeysCommand {
    private static let help = """
    Usage: vitals hotkeys                    each window with its keys, and the name `set` takes
           vitals hotkeys free               keys that Vitals and macOS leave free
           vitals hotkeys set WINDOW KEYS    as in: vitals hotkeys set messages ctrl+shift+m
           vitals hotkeys reset WINDOW|all   back to the standard
           vitals hotkeys undo               takes the last change back

    The running Vitals follows at once. For agents: these keys are in Alexander's fingers. Suggest a change
    and set it once they agreed.
    """

    static func run(_ arguments: [String]) throws {
        var keys = WindowKeysStore.read()
        switch (arguments.first, arguments.count) {
        case (nil, _):
            Printer.out((keys.all.map(\.line) + ["⌃⌥H  Control Option H                   Draw on screen"]).joined(separator: "\n"))
            return
        case ("--help", _), ("-h", _), ("help", _):
            return Printer.out(help)
        case ("free", 1):
            let free = MainActor.assumeIsolated { keys.free(systemUses: HotKey.systemUses) }
            return Printer.out(free.map { "\($0.sign)  \($0.spoken)" }.joined(separator: "\n"))
        case ("undo", 1):
            guard WindowKeysStore.undo() != nil else { throw CommandError.failure("No hotkey was changed yet.") }
            announce()
            return Printer.out(WindowKeysStore.read().all.map(\.line).joined(separator: "\n"))
        case ("set", 3):
            guard let wanted = KeyCombination(typed: arguments[2]) else {
                throw CommandError.failure("\(arguments[2]) is no key. Write it as ctrl+shift+m, with a letter from A to X or a digit. Y and Z are chosen in the window Hotkeys.")
            }
            try change(&keys, to: wanted, for: arguments[1])
        case ("reset", 2) where arguments[1] == "all":
            keys = WindowKeys()
        case ("reset", 2):
            try change(&keys, to: nil, for: arguments[1])
        default:
            throw CommandError.failure(help)
        }
        WindowKeysStore.write(keys)
        announce()
        Printer.out(arguments[1] == "all" ? "All windows have their standard keys." : keys.of(arguments[1])?.line ?? "")
    }

    private static func announce() {
        DistributedNotificationCenter.default().postNotificationName(WindowKeysStore.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private static func change(_ keys: inout WindowKeys, to combination: KeyCombination?, for feature: String) throws {
        let reason = MainActor.assumeIsolated { keys.choose(combination, for: feature, systemUses: HotKey.systemUses) }
        if let reason { throw CommandError.failure(reason) }
    }
}
