import AppKit
import VitalsCore
import VitalsKernel

/// The window **Guard**: whether the guard holds Vitals to its limit, and the button that takes it out. Nothing runs
/// while the window is closed, and nothing is removed without the password that macOS asks for.
@MainActor
final class GuardMenu: NSObject {
    /// Tells the menu that the launcher button's state changed.
    var onStatusChange: (@MainActor () -> Void)?
    private let read: @MainActor () -> GuardState
    private let remove: @MainActor () async -> GuardRemoval.Outcome
    private var removing = false
    private var outcome: GuardRemoval.Outcome?
    private let window = WindowSlot()

    /// The checks bring an invented guard.
    init(read: @escaping @MainActor () -> GuardState = { GuardRemover.state() },
         remove: @escaping @MainActor () async -> GuardRemoval.Outcome = { await GuardRemover.remove() }) {
        self.read = read
        self.remove = remove
        super.init()
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "guard") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "guard", name: "Guard", caption: "Guard", face: .symbol("shield.lefthalf.filled"),
                                 status: .guarding(self.read())) { [weak self] in self?.toggleWindow() }
        }
    }

    private func toggleWindow() { window.toggle(panel) }

    func panel() -> MenuListPanel {
        MenuListPanel(title: "Guard", autosaveName: "VitalsGuardPanel", width: 440, height: 220,
                      source: { [weak self] in self?.menu() },
                      visibilityChanged: { [weak self] visible in if !visible { self?.outcome = nil } })
    }

    func menu() -> NSMenu {
        let menu = NSMenu(title: "Guard"), state = read()
        menu.autoenablesItems = false
        let title = NSMenuItem.label(state.title, color: Palette.primary)
        title.toolTip = state.detail
        menu.addItem(title)
        if let text = outcome?.text { menu.addItem(.label(text, color: Palette.amber)) }
        guard state != .none else { return menu }
        menu.addItem(.separator())
        let button = NSMenuItem(title: removing ? "Removing…" : "Remove the guard…", action: #selector(removePressed(_:)), keyEquivalent: "")
        button.target = self
        button.isEnabled = !removing
        button.toolTip = removing ? "macOS waits for your password." : "macOS asks for your password. Then nothing limits Vitals from outside."
        menu.addItem(button)
        return menu
    }

    @objc func removePressed(_ sender: NSMenuItem) { Task { await removeGuard() } }

    func removeGuard() async {
        guard !removing else { return }
        removing = true
        outcome = nil
        window.reload()
        let result = await remove()
        removing = false
        outcome = result
        window.reload()
        onStatusChange?()
        // Nothing moves the VoiceOver cursor here, so what happened is said.
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: result.text ?? "The guard is removed.",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// `vitals guard`: what the window says. Removing stays with whoever has the password.
enum GuardCommand {
    static func run(_ arguments: [String]) throws {
        guard arguments.isEmpty else { throw CommandError.usage("guard") }
        let state = GuardRemover.state()
        Printer.out("\(state.title) \(state.detail)")
        if state != .none { Printer.out("Remove it: the button Guard on page 2 of the menu, or sudo core/install-guard.sh --remove") }
    }
}
