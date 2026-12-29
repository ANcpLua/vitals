import AppKit
import VitalsCore
import VitalsKernel

@MainActor
final class DotfilesMenu: NSObject, NSMenuDelegate {
    private weak var item: NSMenuItem?
    private var checking = false
    private var results = [DotfilesCheck]()
    private var checkedAt: Date?
    /// Tells the menu that the launcher button's state changed.
    var onStatusChange: (@MainActor () -> Void)?
    private var windowRoot: NSMenuItem?
    private let window = WindowSlot()

    var status: LauncherStatus {
        .dotfiles(checks: results.count, failed: results.filter { !$0.passed }.count, checking: checking)
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "dotfiles") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "dotfiles", name: "Dotfiles", caption: "Dotfiles", face: .symbol("arrow.triangle.2.circlepath"),
                                 status: self.status) { [weak self] in
                self?.window.toggle {
                    MenuListPanel(title: "Dotfiles", autosaveName: "VitalsDotfilesPanel", width: 560, height: 320,
                                  source: { [weak self] in self?.windowRoot?.submenu },
                                  visibilityChanged: { [weak self] visible in
                                      guard let self else { return }
                                      self.windowRoot = visible ? self.makeItem() : nil
                                      if visible { self.refreshIfNeeded() }
                                  })
                }
            }
        }
    }

    func makeItem() -> NSMenuItem {
        let item = NSMenuItem()
        item.representedObject = self
        let menu = NSMenu(title: "Dotfiles")
        menu.autoenablesItems = false
        menu.delegate = self
        item.submenu = menu
        self.item = item
        render()
        return item
    }

    /// Brew and Git run when the menu or the window opens, as `ButtonCheckPace` says.
    func refreshIfNeeded(_ opened: ButtonCheckPace.Opened = .window(reuse: .seconds(5 * 60)), slowed: Bool = false) {
        let since = checkedAt.map { Duration.seconds(Date().timeIntervalSince($0)) }
        if ButtonCheckPace.isDue(opened, sinceLast: since, slowed: slowed) { check() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        // AppKit reserves menuWillOpen for notification and is still tracking its items.
        Task { @MainActor in refreshIfNeeded() }
    }

    @objc private func check() {
        guard !checking else { return }
        checking = true
        render()
        Task {
            results = await OneAtATime.largePrograms.run { DotfilesStatus.read() }
            checkedAt = Date()
            checking = false
            render()
        }
    }

    private func render() {
        onStatusChange?()
        guard let item, let menu = item.submenu else { return }
        if results.isEmpty {
            item.setTitle(checking ? "Dotfiles · Checking" : "Dotfiles · Not checked")
        } else {
            let inSync = results.allSatisfy(\.passed)
            item.setTitle(inSync ? "Dotfiles · In sync" : "Dotfiles · Needs attention",
                          color: inSync ? Palette.mint : Palette.amber)
            item.toolTip = results.map(\.line).joined(separator: "\n")
        }
        menu.removeAllItems()
        for result in results {
            menu.addItem(.label(result.line, color: result.passed ? Palette.mint : Palette.amber))
        }
        if !results.isEmpty { menu.addItem(.separator()) }
        let refresh = NSMenuItem(title: checking ? "Checking…" : "Check again",
                                 action: #selector(check), keyEquivalent: "")
        refresh.target = self
        refresh.isEnabled = !checking
        menu.addItem(refresh)
    }
}
