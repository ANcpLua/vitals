import AppKit
import VitalsCore
import VitalsKernel

@MainActor
final class HeatingOilMenu: NSObject, NSMenuDelegate {
    static let preference = "HeatingOilMonitorEnabled"
    private weak var item: NSMenuItem?
    private var reading: HeatingOilReading?
    private var task: Task<Void, Never>?
    private var lastRead = Date.distantPast

    func makeItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Heizöl-Monitor", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: root.title)
        menu.autoenablesItems = false
        menu.delegate = self
        root.submenu = menu
        item = root
        Self.render(reading, in: menu)
        return root
    }

    @discardableResult
    func refresh() -> Task<Void, Never>? {
        guard item != nil, task == nil, Date().timeIntervalSince(lastRead) >= 10 else { return task }
        task = Task { [weak self] in
            let result = await HeatingOilClient().read()
            guard !Task.isCancelled, let self else { return }
            task = nil
            lastRead = Date()
            reading = result
            if let menu = item?.submenu { Self.render(result, in: menu) }
        }
        return task
    }

    func menuWillOpen(_ menu: NSMenu) {
        Task { @MainActor [weak self] in _ = self?.refresh() }
    }

    func closed() {
        task?.cancel()
        task = nil
        reading = nil
        lastRead = .distantPast
        item = nil
    }

    static func render(_ reading: HeatingOilReading?, in menu: NSMenu) {
        menu.removeAllItems()
        switch reading {
        case nil:
            menu.addItem(.label("Lokaler Dienst wird geprüft …"))
        case .unreachable:
            menu.addItem(.label("Dienst nicht erreichbar", color: Palette.coral))
        case .unavailable:
            menu.addItem(.label("Lokale API erreichbar · Monitorwerte nicht verfügbar", color: Palette.amber))
        case let .ready(data):
            menu.addItem(.label(data.schedulerRunning ? "Dienst läuft · Suche aktiv" : "Dienst läuft · Suche pausiert",
                                color: data.schedulerRunning ? Palette.mint : Palette.amber))
            let time = data.lastSuccessfulWillhabenCycleAt.map { date in
                let format = DateFormatter()
                format.locale = Locale(identifier: "de_AT")
                format.timeZone = TimeZone(identifier: "Europe/Vienna")
                format.dateFormat = "dd.MM.yyyy, HH:mm:ss"
                return format.string(from: date)
            } ?? "Noch kein erfolgreicher Lauf erfasst"
            menu.addItem(.label("Letzter erfolgreicher Willhaben-Lauf · \(time)"))
            menu.addItem(.label("Handyalarme heute · \(data.alertsSentToday)"))
            menu.addItem(.label("Heute erstmals reserviert gesehen · \(data.reservedSeenToday)"))
            menu.addItem(.separator())
            let heading = "Neu im Ablehnungsprotokoll · 24 Std. · \(data.rejectedLast24Hours.count)"
            guard !data.rejectedLast24Hours.isEmpty else {
                menu.addItem(.label(heading))
                return
            }
            let list = submenu(heading, in: menu)
            let groups = Dictionary(grouping: data.rejectedLast24Hours, by: \.reason)
            for reason in groups.keys.sorted() {
                guard let entries = groups[reason] else { continue }
                let titles = submenu("\(reason) · \(entries.count)", in: list)
                for entry in entries {
                    let text = (entry.title ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    let title = text.isEmpty ? "Titel fehlt im Suchergebnis" : text
                    let row = NSMenuItem.label(title.count > 90 ? String(title.prefix(89)) + "…" : title)
                    row.toolTip = title
                    row.setAccessibilityLabel("\(title). \(reason)")
                    titles.addItem(row)
                }
            }
        }
    }

    private static func submenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        child.autoenablesItems = false
        item.submenu = child
        parent.addItem(item)
        return child
    }
}
