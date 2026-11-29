import AppKit
import VitalsCore
import VitalsKernel

@MainActor
final class HeatingOilMenu: NSObject, NSMenuDelegate {
    static let preference = "HeatingOilMonitorEnabled"
    typealias Groups = [String: [String?]]
    private let readSummary: @MainActor () async -> HeatingOilReading<HeatingOilOverview>
    private let readGroups: @MainActor () async -> HeatingOilReading<Groups>
    private var root: NSMenuItem?
    private var list: NSMenuItem?
    private var summaryTask: Task<Void, Never>?
    private var listTask: Task<Void, Never>?
    private var lastSummary = Date.distantPast
    private var lastListAttempt = Date.distantPast
    private var listLoaded = false
    private var legacyRows: [HeatingOilOverview.Rejection]?
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_AT")
        formatter.timeZone = TimeZone(identifier: "Europe/Vienna")
        formatter.dateFormat = "dd.MM.yyyy, HH:mm:ss"
        return formatter
    }()

    init(readSummary: @escaping @MainActor () async -> HeatingOilReading<HeatingOilOverview> = {
        await HeatingOilClient.shared.summary()
    }, readGroups: @escaping @MainActor () async -> HeatingOilReading<Groups> = {
        await HeatingOilClient.shared.rejections()
    }) {
        self.readSummary = readSummary
        self.readGroups = readGroups
    }

    func makeItem() -> NSMenuItem {
        if let root { return root }
        let item = Self.submenu("Heizöl-Monitor", delegate: self, placeholder: "Lokaler Dienst wird geprüft …")
        let logItem = Self.submenu(Self.heading(), delegate: self, placeholder: "Ablehnungsgründe werden geladen …")
        item.submenu?.addItem(.separator())
        item.submenu?.addItem(logItem)
        root = item
        list = logItem
        return item
    }

    func menuWillOpen(_ menu: NSMenu) { _ = open(menu) }

    // Start reads only on an actual open. AppKit may ask for menu sizes during ordinary Vitals redraws.
    @discardableResult
    func open(_ menu: NSMenu) -> Task<Void, Never>? {
        if menu === root?.submenu {
            guard summaryTask == nil, Date().timeIntervalSince(lastSummary) >= 10 else { return summaryTask }
            if lastSummary != .distantPast, listTask == nil {
                resetListRead()
                list?.title = Self.heading()
                list?.isEnabled = true
                list?.submenu?.items = [.label("Ablehnungsgründe werden geladen …")]
            }
            summaryTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let reading = await readSummary()
                guard !Task.isCancelled, menu === root?.submenu else { return }
                summaryTask = nil
                lastSummary = Date()
                display(reading, in: menu)
            }
            return summaryTask
        }
        guard let item = list, menu === item.submenu else { return nil }
        guard !listLoaded, listTask == nil, Date().timeIntervalSince(lastListAttempt) >= 10 else { return listTask }
        listTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            var reading: HeatingOilReading<Groups> = .unavailable
            if legacyRows == nil {
                reading = await readGroups()
                if case .unavailable = reading, !Task.isCancelled {
                    // A legacy monitor can supply the titles through an overview still in flight.
                    await summaryTask?.value
                }
            }
            if case .unavailable = reading, let legacyRows {
                reading = .ready(Dictionary(grouping: legacyRows, by: \.reason).mapValues { $0.map(\.title) })
            }
            guard !Task.isCancelled, item === list else { return }
            listTask = nil
            lastListAttempt = Date()
            menu.removeAllItems()
            switch reading {
            case .unreachable:
                menu.addItem(.label("Dienst nicht erreichbar", color: Palette.coral))
            case .unavailable:
                menu.addItem(.label("Ablehnungsprotokoll derzeit nicht verfügbar", color: Palette.amber))
            case let .ready(groups):
                listLoaded = true
                legacyRows = nil
                let count = groups.values.reduce(0) { $0 + $1.count }
                item.title = Self.heading(count)
                if count == 0 { menu.addItem(.label("Keine Einträge in den letzten 24 Stunden")) }
                for reason in groups.keys.sorted() {
                    guard let titles = groups[reason], !titles.isEmpty else { continue }
                    let rows = RejectionTitles(reason: reason, titles: titles)
                    let group = Self.submenu("\(reason) · \(titles.count)", delegate: rows,
                                             placeholder: "Inseratstitel werden geladen …")
                    group.representedObject = rows // NSMenu keeps only a weak delegate.
                    menu.addItem(group)
                }
            }
        }
        return listTask
    }

    func closed() {
        summaryTask?.cancel()
        summaryTask = nil
        lastSummary = .distantPast
        resetListRead()
        list = nil
        root = nil
    }

    private func resetListRead() {
        listTask?.cancel()
        listTask = nil
        legacyRows = nil
        lastListAttempt = .distantPast
        listLoaded = false
    }

    private func display(_ reading: HeatingOilReading<HeatingOilOverview>, in menu: NSMenu) {
        let status: [NSMenuItem]
        switch reading {
        case .unreachable:
            status = [.label("Dienst nicht erreichbar", color: Palette.coral)]
        case .unavailable:
            status = [.label("Lokale API erreichbar · Monitorwerte nicht verfügbar", color: Palette.amber)]
        case let .ready(data):
            let time = data.lastSuccessfulWillhabenCycleAt.map(Self.clock.string(from:))
                ?? "Noch kein erfolgreicher Lauf erfasst"
            status = [
                .label(data.schedulerRunning ? "Dienst läuft · Suche aktiv" : "Dienst läuft · Suche pausiert",
                       color: data.schedulerRunning ? Palette.mint : Palette.amber),
                .label("Letzter erfolgreicher Willhaben-Lauf · \(time)"),
                .label("Handyalarme heute · \(data.alertsSentToday)"),
                .label("Heute erstmals reserviert gesehen · \(data.reservedSeenToday)"),
            ]
            if !listLoaded {
                list?.title = Self.heading(data.rejectionCount)
                list?.isEnabled = data.rejectionCount > 0 || listTask != nil
                legacyRows = data.rejectedLast24Hours
            }
        }
        // Preserve the separator and the rejection submenu even if it is already open.
        for _ in 0..<(menu.numberOfItems - 2) { menu.removeItem(at: 0) }
        for (index, row) in status.enumerated() { menu.insertItem(row, at: index) }
    }

    private static func heading(_ count: Int? = nil) -> String {
        let title = "Neu im Ablehnungsprotokoll · 24 Std."
        guard let count else { return title }
        return "\(title) · \(count)"
    }

    private static func submenu(_ title: String, delegate: NSMenuDelegate, placeholder: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        menu.addItem(.label(placeholder))
        menu.delegate = delegate
        item.submenu = menu
        return item
    }
}

@MainActor
private final class RejectionTitles: NSObject, NSMenuDelegate {
    private static let labelStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: Palette.secondary,
    ]
    let reason: String
    var titles: [String?]?

    init(reason: String, titles: [String?]) {
        self.reason = reason
        self.titles = titles
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let titles else { return }
        self.titles = nil
        menu.items = titles.map { entry in
            let text = (entry ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let title = text.isEmpty ? "Titel fehlt im Suchergebnis" : text
            let visible = title.utf8.count > 90 && title.count > 90 ? String(title.prefix(89)) + "…" : title
            let row = NSMenuItem(title: visible, action: nil, keyEquivalent: "")
            row.attributedTitle = NSAttributedString(string: visible, attributes: Self.labelStyle)
            row.isEnabled = false
            row.toolTip = title
            row.setAccessibilityLabel("\(title). \(reason)")
            return row
        }
    }
}
