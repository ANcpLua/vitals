import AppKit
import VitalsCore

/// The System window behind the memory pressure pill: CPU, memory and disk in detail, the top
/// processes with their 60 s history, and the switch for the network column.
///
/// The menu shows none of this any more, so the per-process rows are drawn and updated only
/// while this window is open. Stop and Kill open on a click on a process, not under the pointer.
@MainActor
final class SystemWindow {
    let processes = ProcessMenu()
    /// True while the window is open: the menu samples per-process detail and refreshes faster then.
    var onVisibilityChange: (@MainActor (Bool) -> Void)?
    var onStatusChange: (@MainActor () -> Void)?

    private let menu = NSMenu()
    private let header = SystemHeaderView()
    private let window = WindowSlot()
    private(set) var snapshot: Snapshot?
    private(set) var error: MetricsError?

    /// Set before the window is on screen, so that the first sample for it already carries
    /// what a process holds in memory.
    private(set) var isVisible = false
    /// What Vitals itself costs. No row while no guard runs, because then nobody measures it.
    private var guardReport: GuardReport?
    private let guardItem = NSMenuItem.label("")

    init() {
        // The network switch changes the table's width, so the window is built again.
        processes.onRefresh = { [weak self] in
            guard let self else { return }
            self.window.rebuild(self.makePanel)
            self.onStatusChange?()
        }
    }

    var status: LauncherStatus {
        if let error { return LauncherStatus(.bad, Printer.describe(error)) }
        guard let snapshot else { return LauncherStatus(.neutral, "reading system metrics") }
        return .system(pressure: snapshot.memory.pressure, networkPerProcess: processes.networkEnabled)
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "system") { [weak self] in
            guard let self else { return nil }
            let word = self.snapshot?.memory.pressure.rawValue.uppercased() ?? (self.error == nil ? "…" : "ERR")
            return LauncherEntry(id: "system", name: "System", caption: "System", face: .pill(word),
                                 status: self.status) { [weak self] in self?.toggle() }
        }
    }

    /// Each sample passes through here, window open or not: the history feeds the sparklines.
    func record(_ sample: Snapshot) -> Snapshot {
        let display = processes.record(sample)
        let pressureChanged = snapshot?.memory.pressure != display.memory.pressure || error != nil
        snapshot = display
        error = nil
        if isVisible {
            header.update(display)
            processes.update(display)
        }
        if pressureChanged { onStatusChange?() }
        return display
    }

    func show(_ report: GuardReport?) {
        guard isVisible, report != guardReport else { return }
        guardReport = report
        updateGuardItem()
    }

    private func updateGuardItem() {
        guardItem.isHidden = guardReport == nil
        guard let guardReport else { return }
        guardItem.setTitle(guardReport.text, color: guardReport.isSlowed ? Palette.amber : Palette.secondary, size: 12)
    }

    func fail(_ error: MetricsError) {
        let changed = self.error != error
        self.error = error
        snapshot = nil
        if changed { onStatusChange?() }
    }

    func toggle() {
        window.toggle(makePanel)
    }

    /// The window with synthetic numbers, drawn without showing it.
    func previewImage(_ snapshot: Snapshot, folder: @escaping (Int32) -> String?, home: String? = nil) -> NSBitmapImageRep? {
        processes.folder = folder
        if let home { processes.home = home }
        _ = record(snapshot)
        fill()
        return window.preview(makePanel)
    }

    private func makePanel() -> MenuListPanel {
        MenuListPanel(
            title: "System", autosaveName: "VitalsSystemPanel", width: processes.width, height: 560, header: [header],
            source: { [weak self] in self?.menu },
            visibilityChanged: { [weak self] visible in
                guard let self else { return }
                self.isVisible = visible
                if visible {
                    self.fill()
                    self.processes.refreshNetwork()
                } else {
                    self.menu.removeAllItems()
                    self.processes.discardViews()
                    self.processes.endNetworkSampling()
                }
                self.onVisibilityChange?(visible)
            })
    }

    /// The rows are ranked when the window opens and then updated in place, so that a row stays
    /// where the eye left it.
    private func fill() {
        menu.removeAllItems()
        if let snapshot {
            header.update(snapshot)
            processes.addItems(to: menu, snapshot: snapshot, limit: 12)
        } else {
            menu.addItem(.label(error.map(Printer.describe) ?? "Reading system metrics…", color: error == nil ? Palette.secondary : Palette.coral))
        }
        menu.addItem(.separator())
        menu.addItem(processes.networkToggleItem())
        updateGuardItem()
        menu.addItem(guardItem)
    }
}

/// CPU, memory and disk as bars with their numbers, as the top of the menu showed them until 2026-12-10.
@MainActor
private final class SystemHeaderView: NSView {
    private let rows = [MetricBarView(), MetricBarView(), MetricBarView()]

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 140))
        rows.forEach(addSubview)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 140) }

    func update(_ snapshot: Snapshot) {
        let cpu = snapshot.cpuFraction
        let memory = fraction(snapshot.memory.used, of: snapshot.memory.total)
        let disk = snapshot.disk.usedFraction
        rows[0].update(title: "CPU", detail: String(format: "%.0f%% · %.0f%% aggregate", cpu * 100, snapshot.cpuPercent ?? 0),
                       fraction: cpu, color: Palette.usage(cpu))
        rows[1].update(title: "Memory",
                       detail: "pressure \(snapshot.memory.pressure.rawValue) · \(compactBytes(snapshot.memory.used)) used · \(compactBytes(snapshot.memory.available)) available",
                       fraction: memory, color: Palette.pressure(snapshot.memory.pressure))
        rows[2].update(title: "Disk",
                       detail: diskDetail(snapshot.disk),
                       fraction: disk, color: Palette.usage(disk))
    }

    override func layout() {
        super.layout()
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 16, y: bounds.height - 8 - CGFloat(index + 1) * 44, width: bounds.width - 32, height: 42)
        }
    }

    private func fraction(_ numerator: UInt64, of denominator: UInt64) -> Double {
        denominator > 0 ? clamped(Double(numerator) / Double(denominator)) : 0
    }
}
