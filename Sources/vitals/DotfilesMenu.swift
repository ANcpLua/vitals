import AppKit
import VitalsKernel

@MainActor
final class DotfilesMenu: NSObject, NSMenuDelegate {
    private weak var submenu: NSMenu?
    private var checking = false
    private var results = [DotfilesCheck]()

    func makeItem() -> NSMenuItem {
        let item = NSMenuItem()
        item.setTitle("Dotfiles")
        item.representedObject = self
        let menu = NSMenu(title: "Dotfiles")
        menu.autoenablesItems = false
        menu.delegate = self
        item.submenu = menu
        submenu = menu
        render(menu)
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        // AppKit reserves menuWillOpen for notification and is still tracking its items.
        Task { @MainActor in check() }
    }

    @objc private func check() {
        guard !checking else { return }
        checking = true
        if let submenu { render(submenu) }
        Task {
            results = await Task.detached(priority: .utility) { DotfilesStatus.read() }.value
            checking = false
            if let submenu { render(submenu) }
        }
    }

    private func render(_ menu: NSMenu) {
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
