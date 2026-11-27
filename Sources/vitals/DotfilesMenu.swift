import AppKit
import VitalsKernel

@MainActor
final class DotfilesMenu: NSObject, NSMenuDelegate {
    private weak var item: NSMenuItem?
    private var checking = false
    private var results = [DotfilesCheck]()
    private var checkedAt = Date.distantPast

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

    func refreshIfNeeded() {
        // Brew and Git run only when a menu opens. Reuse a recent result across visits.
        if Date().timeIntervalSince(checkedAt) >= 5 * 60 { check() }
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
            results = await Task.detached(priority: .utility) { DotfilesStatus.read() }.value
            checkedAt = Date()
            checking = false
            render()
        }
    }

    private func render() {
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
        let refresh = NSMenuItem(title: checking ? "Checking..." : "Check Again",
                                 action: #selector(check), keyEquivalent: "")
        refresh.target = self
        refresh.isEnabled = !checking
        menu.addItem(refresh)
    }
}
