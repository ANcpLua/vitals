import AppKit
import VitalsCore
import VitalsKernel

@MainActor
final class ProcessMenu: NSObject, NSMenuDelegate {
    var onRefresh: (() -> Void)?

    private static let networkDefaultsKey = "networkStatsEnabled"
    private static let defaultHome: String = {
        let home = NSHomeDirectory()
        guard let resolved = realpath(home, nil) else { return home }
        defer { free(resolved) }
        return String(cString: resolved)
    }()
    private(set) var networkEnabled = UserDefaults.standard.bool(forKey: ProcessMenu.networkDefaultsKey)
    /// The width a `MenuListPanel` has by default: a program, its folder and the count fit in a row.
    var width: CGFloat { networkEnabled ? 440 + ProcessRowView.networkWidth + 8 : 440 }
    /// The folder a process runs in. The checks and the preview put invented folders here.
    var folder: (Int32) -> String? = Sampler.workingDirectory
    /// Resolved home directory used to abbreviate folders to `~`.
    var home: String = ProcessMenu.defaultHome

    /// Raw per-process CPU for the sparklines and window-peak ranking.
    private var history = ProcessCPUHistory()
    private var smoother = ProcessCPUSmoother()
    private var networkTask: Task<Void, Never>?
    private var previousNetwork: NetworkFrame?
    private var networkRates: [Int32: NetworkRate] = [:]
    private var groupRows: [GroupRow] = []
    /// The lines of the process list that was opened last.
    private var memberRows: [(pid: Int32, name: String, item: NSMenuItem)] = []

    /// A row and the group it shows. It belongs to one terminal tab or app and stays in its place
    /// while what runs there changes, so everything but the view is read again with each sample.
    private struct GroupRow {
        let view: ProcessRowView
        /// What a click opens, filled at that moment: a Kill must hit what the row names then.
        let choices = NSMenu()
        var group: ProcessGroup?
        var title = ""
        var detail: String?
        /// Everything that ran here in the 60 s window, not only what runs now.
        var identities: [ProcessCPUHistory.Identity] = []
    }

    func record(_ snapshot: Snapshot) -> Snapshot {
        history.record(snapshot.processes)
        let processes = smoother.smooth(snapshot.processes)
        return Snapshot(
            cpuPercent: snapshot.cpuPercent,
            attributedCpuPercent: processes.reduce(0) { $0 + ($1.cpuPercent ?? 0) },
            cores: snapshot.cores,
            memory: snapshot.memory,
            disk: snapshot.disk,
            processes: processes
        )
    }

    func refreshNetwork() {
        guard networkEnabled, networkTask == nil else { return }
        networkTask = Task { [weak self] in
            defer { self?.networkTask = nil }
            guard !Task.isCancelled else { return }
            let network = await NetworkSampler.captureAsync().flatMap { try? $0.get() }
            guard !Task.isCancelled, let self, let network else { return }
            if let previousNetwork {
                networkRates = Network.rates(previous: previousNetwork, current: network)
            }
            previousNetwork = network
        }
    }

    func endNetworkSampling() {
        // Keep the task until nettop exits so reopening the menu cannot overlap captures.
        networkTask?.cancel()
        previousNetwork = nil
        networkRates = [:]
    }

    /// Process rows that are drawn and updated with each sample. None while the System window is closed.
    var rowCount: Int { groupRows.count + memberRows.count }

    func discardViews() {
        groupRows.removeAll()
        memberRows.removeAll()
    }

    func addItems(to menu: NSMenu, snapshot: Snapshot, limit: Int) {
        discardViews()
        menu.addItem(.wrapping(ProcessHeaderView(showsNetwork: networkEnabled), width: width))
        let groups = rankedGroups(snapshot)
        for group in groups.prefix(limit) {
            menu.addItem(groupItem(group))
        }
        for track in lingeringTracks(excluding: groups).prefix(2) {
            menu.addItem(exitedItem(track))
        }
    }

    func update(_ snapshot: Snapshot) {
        let groups = Dictionary(
            Derive.groups(snapshot.processes).map { ($0.root.pid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for index in groupRows.indices {
            if let group = current(groupRows[index], in: groups) {
                show(group, in: &groupRows[index])
            } else {
                groupRows[index].group = nil
                let row = groupRows[index]
                let series = history.series(row.identities)
                row.view.update(
                    cpu: nil, mem: nil, name: "\(row.title)  exited",
                    exited: true, peak: series.compactMap { $0 }.max(), series: normalized(series), net: nil,
                    detail: row.detail
                )
            }
        }
        let views = Dictionary(
            snapshot.processes.map { ($0.pid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for row in memberRows {
            if let view = views[row.pid] {
                setRowText(row.item, cpu: view.cpuPercent, mem: view.footprintBytes, name: memberName(view))
            } else {
                setRowText(row.item, cpu: nil, mem: nil, name: "\(row.name)  [\(row.pid)]  exited")
            }
        }
    }

    func networkToggleItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Network per process", action: #selector(toggleNetwork), keyEquivalent: "")
        item.target = self
        item.state = networkEnabled ? .on : .off
        item.toolTip = "Runs nettop every 2 s while this window is open. Costs CPU, off by default."
        item.setTitle("Network per process")
        return item
    }

    @objc private func toggleNetwork() {
        networkEnabled.toggle()
        UserDefaults.standard.set(networkEnabled, forKey: Self.networkDefaultsKey)
        endNetworkSampling()
        onRefresh?()
    }

    /// Groups ordered by their 60 s window peak, so a process that spiked ten
    /// samples ago stays where the eye left it instead of dropping to the
    /// bottom the moment it goes quiet.
    private func rankedGroups(_ snapshot: Snapshot) -> [ProcessGroup] {
        Derive.groups(snapshot.processes)
            .map { group in (group, history.peak(group.members.map(ProcessCPUHistory.Identity.init))) }
            .sorted { lhs, rhs in
                guard lhs.1 == rhs.1 else { return lhs.1 > rhs.1 }
                return (lhs.0.cpuPercent ?? -1) > (rhs.0.cpuPercent ?? -1)
            }
            .map(\.0)
    }

    /// Exited processes still inside their grace window, most notable first.
    /// Only ones that did something (peak >= 5%) earn a lingering row.
    private func lingeringTracks(excluding groups: [ProcessGroup]) -> [ProcessCPUHistory.Track] {
        let live = Set(groups.flatMap { $0.members.map(\.pid) })
        return history.tracks().filter { !$0.isAlive && $0.peak >= 5 && !live.contains($0.last.pid) }
    }

    private func exitedItem(_ track: ProcessCPUHistory.Track) -> NSMenuItem {
        let view = ProcessRowView(showsNetwork: networkEnabled)
        view.update(
            cpu: nil, mem: nil, name: "\(track.last.name)  exited",
            exited: true, peak: track.peak, series: normalized(track.samples), net: nil
        )
        groupRows.append(GroupRow(view: view, title: track.last.name, identities: [ProcessCPUHistory.Identity(track.last)]))
        let item = NSMenuItem.wrapping(view, width: width)
        item.isEnabled = false
        return item
    }

    /// Percent of one core to sparkline units (1.0 = one full core).
    private func normalized(_ series: [Double?]) -> [Double?] {
        series.map { $0.map { $0 / 100 } }
    }

    private func memberName(_ process: ProcessView) -> String {
        "\(process.name)  [\(process.pid)]"
    }

    /// The group a row goes on with: the one of its shell or app, or, when an outer shell ended
    /// first, the one of the inner shell or program that outlived it.
    private func current(_ row: GroupRow, in groups: [Int32: ProcessGroup]) -> ProcessGroup? {
        guard let last = row.group else { return nil }
        if let group = groups[last.root.pid] { return group }
        for step in last.hostChain.dropFirst() {
            if let group = groups[step.pid], group.root.name == step.name { return group }
        }
        return nil
    }

    private func show(_ group: ProcessGroup, in row: inout GroupRow) {
        row.group = group
        let rawFolder = group.folderProcess.flatMap { folder($0.pid) }
        row.title = group.title(folder: rawFolder, home: home)
        row.detail = rawFolder.flatMap { ProcessGroup.displayPath($0, home: home) }
        let members = group.members.map(ProcessCPUHistory.Identity.init)
        let known = Set(members)
        row.identities = members + row.identities.filter { !known.contains($0) && history.contains($0) }
        let series = history.series(row.identities)
        row.view.update(
            cpu: group.cpuPercent, mem: group.footprintBytes,
            name: group.members.count > 1 ? "\(row.title)  ×\(group.members.count)" : row.title,
            exited: false, peak: series.compactMap { $0 }.max(), series: normalized(series),
            net: Network.groupRate(pids: group.members.map(\.pid), in: networkRates),
            detail: row.detail
        )
    }

    private func groupItem(_ group: ProcessGroup) -> NSMenuItem {
        var row = GroupRow(view: ProcessRowView(showsNetwork: networkEnabled))
        show(group, in: &row)
        row.choices.appearance = NSAppearance(named: .darkAqua)
        row.choices.delegate = self
        groupRows.append(row)
        let item = NSMenuItem.wrapping(row.view, width: width)
        item.submenu = row.choices
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let row = groupRows.first(where: { $0.choices === menu }) else { return }
        menu.removeAllItems()
        memberRows.removeAll()
        guard let group = row.group else {
            menu.addItem(.label("No longer running"))
            return
        }
        if group.members.count == 1 {
            addActions(to: menu, for: group.root.pid)
        } else {
            menu.addItems(group.members, visibleLimit: 20, noun: "member", makeItem: memberItem)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard groupRows.contains(where: { $0.choices === menu }) else { return }
        memberRows.removeAll()
    }

    private func memberItem(_ process: ProcessView) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        setRowText(item, cpu: process.cpuPercent, mem: process.footprintBytes, name: memberName(process))
        memberRows.append((pid: process.pid, name: process.name, item: item))
        let actions = NSMenu()
        actions.appearance = NSAppearance(named: .darkAqua)
        addActions(to: actions, for: process.pid)
        item.submenu = actions
        return item
    }

    // Looked up once: the font lookup was the largest part of updating a row (profiled 2026-12-10).
    private static let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let exitedFont = NSFontManager.shared.convert(nameFont, toHaveTrait: .italicFontMask)

    private func setRowText(_ item: NSMenuItem, cpu: Double?, mem: UInt64?, name: String) {
        let exited = name.hasSuffix("exited")
        let cpuText = cpu.map { String(format: "%.0f%%", $0) } ?? "--"
        let memText = mem.map(compactBytes) ?? "--"
        let title = "\(pad(cpuText, 5))  \(pad(memText, 6))  \(name)"
        let font = Self.digitFont
        let attributed = NSMutableAttributedString(
            string: pad(cpuText, 5),
            attributes: [
                .font: font,
                .foregroundColor: cpu.map(Palette.processCPU) ?? Palette.secondary
            ]
        )
        attributed.append(NSAttributedString(
            string: "  \(pad(memText, 6))  ",
            attributes: [.font: font, .foregroundColor: mem == nil ? Palette.secondary : Palette.mint]
        ))
        attributed.append(NSAttributedString(
            string: name,
            attributes: [
                .font: exited ? Self.exitedFont : Self.nameFont,
                .foregroundColor: exited ? Palette.coral.withAlphaComponent(0.7) : Palette.primary
            ]
        ))
        item.title = title
        item.attributedTitle = attributed
    }

    private func addActions(to submenu: NSMenu, for pid: Int32) {
        submenu.addItem(action("Stop (freeze, keep RAM)", #selector(stop(_:)), pid, color: Palette.amber))
        submenu.addItem(action("Resume", #selector(resume(_:)), pid, color: Palette.mint))
        submenu.addItem(.separator())
        submenu.addItem(action("Interrupt (graceful)", #selector(interrupt(_:)), pid, color: Palette.blue))
        submenu.addItem(action("Kill (force)", #selector(force(_:)), pid, color: Palette.coral))
    }

    private func action(_ title: String, _ selector: Selector, _ pid: Int32, color: NSColor) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.representedObject = NSNumber(value: pid)
        item.setTitle(title, color: color)
        return item
    }

    private func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    @objc private func stop(_ sender: NSMenuItem) { fire(Signals.stop, sender) }
    @objc private func resume(_ sender: NSMenuItem) { fire(Signals.resume, sender) }
    @objc private func interrupt(_ sender: NSMenuItem) { fire(Signals.interrupt, sender) }
    @objc private func force(_ sender: NSMenuItem) { fire(Signals.force, sender) }

    private func fire(_ signal: Int32, _ sender: NSMenuItem) {
        guard let value = sender.representedObject as? NSNumber else { return }
        _ = Signals.send(signal, to: value.int32Value)
        onRefresh?()
    }
}

@MainActor
private final class ProcessHeaderView: NSView {
    private let cpuLabel = NSTextField(labelWithString: "CPU")
    private let memoryLabel = NSTextField(labelWithString: "MEMORY")
    private let processLabel = NSTextField(labelWithString: "TOP PROCESSES")
    private let windowLabel = NSTextField(labelWithString: "60S")
    private let networkLabel = NSTextField(labelWithString: "NET ↓↑ /S")
    private let showsNetwork: Bool

    init(showsNetwork: Bool) {
        self.showsNetwork = showsNetwork
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 28))

        cpuLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        memoryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        processLabel.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        cpuLabel.textColor = Palette.secondary
        memoryLabel.textColor = Palette.secondary
        processLabel.textColor = Palette.secondary
        cpuLabel.alignment = .right
        memoryLabel.alignment = .right

        windowLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        windowLabel.textColor = Palette.secondary
        windowLabel.alignment = .right
        networkLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        networkLabel.textColor = Palette.secondary
        networkLabel.alignment = .right
        networkLabel.isHidden = !showsNetwork
        addSubview(networkLabel)

        addSubview(cpuLabel)
        addSubview(memoryLabel)
        addSubview(processLabel)
        addSubview(windowLabel)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        cpuLabel.frame = NSRect(x: 16, y: 6, width: 36, height: 14)
        memoryLabel.frame = NSRect(x: 60, y: 6, width: 52, height: 14)
        let sparkX = bounds.width - 16 - ProcessRowView.sparklineWidth
        let netX = sparkX - 8 - ProcessRowView.networkWidth
        let nameEnd = showsNetwork ? netX : sparkX
        processLabel.frame = NSRect(x: 124, y: 6, width: max(0, nameEnd - 124 - 10), height: 14)
        networkLabel.frame = NSRect(x: netX, y: 6, width: ProcessRowView.networkWidth, height: 14)
        windowLabel.frame = NSRect(x: sparkX, y: 6, width: ProcessRowView.sparklineWidth, height: 14)
    }
}
