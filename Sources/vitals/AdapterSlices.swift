import AppKit
import VitalsCore
import VitalsKernel

/// The adapters (`adapters/README.md`) in the launcher: a button and a window for each, from what it
/// says about itself. A new adapter needs no line of Swift.
@MainActor
final class AdapterSlices {
    /// The agent list has its place in the menu already.
    static let withoutButton: Set<String> = ["agents"]

    let host: AdapterHost
    private var windows: [String: WindowSlot] = [:]

    /// `~/.local/bin/vitals` is a link into the app, and a process started through it has the link's folder as its bundle.
    private static var contents: URL {
        let binary = Bundle.main.executableURL ?? Bundle.main.bundleURL
        return binary.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    }
    static var program: URL { contents.appendingPathComponent("MacOS/vitals-host") }
    static var folder: URL { contents.appendingPathComponent("Resources/adapters", isDirectory: true) }

    init(host: AdapterHost? = nil) {
        self.host = host ?? AdapterHost(program: Self.program, folder: Self.folder)
    }

    private var shown: [AdapterHost.Adapter] { host.adapters.filter { !Self.withoutButton.contains($0.name) } }

    /// Nothing runs while no adapter has a button.
    func start(onChange: @escaping @MainActor () -> Void) {
        guard !shown.isEmpty else { return }
        host.onChange = onChange
        host.start()
    }

    var slices: [LauncherSlice] {
        shown.map { adapter in
            LauncherSlice(id: "adapter.\(adapter.name)") { [weak self] in
                guard let self else { return nil }
                return LauncherEntry(id: "adapter.\(adapter.name)", name: adapter.title, caption: adapter.title,
                                     face: .symbol(Self.symbol(adapter.symbol)),
                                     status: .adapter(self.host.board.entries[adapter.name])) { [weak self] in
                    self?.toggle(adapter)
                }
            }
        }
    }

    /// A name that is no SF Symbol would leave the button empty.
    static func symbol(_ name: String?) -> String {
        guard let name, NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil else { return "puzzlepiece.extension.fill" }
        return name
    }

    private func toggle(_ adapter: AdapterHost.Adapter) {
        let window = windows[adapter.name] ?? WindowSlot()
        windows[adapter.name] = window
        window.toggle {
            MenuListPanel(title: adapter.title, autosaveName: "VitalsAdapterPanel.\(adapter.name)", height: 240,
                          source: { [weak self] in self.map { Self.menu($0.host.board.entries[adapter.name]) } })
        }
    }

    /// The state in words, then what the adapter lists. What a row says in `detail` stands under it.
    static func menu(_ entry: AdapterBoard.Entry?) -> NSMenu {
        let menu = NSMenu()
        let status = LauncherStatus.adapter(entry)
        menu.addItem(.label(status.text, color: status.tone == .neutral ? Palette.primary : status.tone.color))
        guard let rows = entry?.answer?.rows, !rows.isEmpty else { return menu }
        menu.addItem(.separator())
        for row in rows {
            let item = NSMenuItem.label(row.text, color: Palette.primary)
            item.toolTip = row.detail
            menu.addItem(item)
        }
        return menu
    }
}
