import AppKit

@MainActor
extension NSMenu {
    func addItems<Entry>(_ entries: [Entry], visibleLimit: Int, noun: String,
                         makeItem: (Entry) -> NSMenuItem) {
        for entry in entries.prefix(visibleLimit) { addItem(makeItem(entry)) }

        let remaining = entries.dropFirst(visibleLimit)
        guard !remaining.isEmpty else { return }
        let title = "Show \(remaining.count) more \(noun)\(remaining.count == 1 ? "" : "s")"
        let submenu = NSMenu(title: title)
        submenu.appearance = appearance
        for entry in remaining { submenu.addItem(makeItem(entry)) }

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.setTitle(title, color: Palette.detail, size: 12)
        item.submenu = submenu
        addItem(item)
    }
}
