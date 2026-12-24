import AppKit
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class ProcessMenu: NSObject {
    var onRefresh: (() -> Void)?

    private static let networkDefaultsKey = "networkStatsEnabled"
    private(set) var networkEnabled = UserDefaults.standard.bool(forKey: ProcessMenu.networkDefaultsKey)
    var width: CGFloat { networkEnabled ? 352 + ProcessRowView.networkWidth + 8 : 352 }

    /// Raw per-process CPU for the sparklines and window-peak ranking.
    private var history = ProcessCPUHistory()
    private var smoother = ProcessCPUSmoother()
    private var networkTask: Task<Void, Never>?
    private var previousNetwork: NetworkFrame?
    private var networkRates: [Int32: NetworkRate] = [:]
    private var groupRows: [(pid: Int32, name: String, identities: [ProcessCPUHistory.Identity], view: ProcessRowView)] = []
    private var memberRows: [(pid: Int32, name: String, item: NSMenuItem)] = []
    /// Read once for each opening, for what the rows offer. A click reads again.
    private var protectedPIDs: Set<Int32> = []
    private let readProtectedPIDs: () -> Set<Int32>
    private let send: (Int32, Int32) -> Void

    init(protectedPIDs: @escaping () -> Set<Int32> = { ProtectedSessionStore.shared.protectedPIDs() },
         send: @escaping (Int32, Int32) -> Void = { _ = Signals.send($0, to: $1) }) {
        readProtectedPIDs = protectedPIDs
        self.send = send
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
        protectedPIDs = readProtectedPIDs()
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
        for row in groupRows {
            let series = history.series(row.identities)
            let peak = series.compactMap { $0 }.max()
            if let group = groups[row.pid] {
                row.view.update(
                    cpu: group.cpuPercent, mem: group.footprintBytes, name: groupName(group),
                    exited: false, peak: peak, series: normalized(series),
                    net: Network.groupRate(pids: group.members.map(\.pid), in: networkRates)
                )
            } else {
                row.view.update(
                    cpu: nil, mem: nil, name: "\(row.name)  exited",
                    exited: true, peak: peak, series: normalized(series), net: nil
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
        groupRows.append((
            pid: track.last.pid, name: track.last.name,
            identities: [ProcessCPUHistory.Identity(track.last)], view: view
        ))
        let item = NSMenuItem.wrapping(view, width: width)
        item.isEnabled = false
        return item
    }

    /// Percent of one core to sparkline units (1.0 = one full core).
    private func normalized(_ series: [Double?]) -> [Double?] {
        series.map { $0.map { $0 / 100 } }
    }

    private func groupName(_ group: ProcessGroup) -> String {
        group.members.count > 1 ? "\(group.root.name)  ×\(group.members.count)" : group.root.name
    }

    private func memberName(_ process: ProcessView) -> String {
        "\(process.name)  [\(process.pid)]"
    }

    private func groupItem(_ group: ProcessGroup) -> NSMenuItem {
        let identities = group.members.map(ProcessCPUHistory.Identity.init)
        let series = history.series(identities)
        let view = ProcessRowView(showsNetwork: networkEnabled)
        view.update(
            cpu: group.cpuPercent, mem: group.footprintBytes, name: groupName(group),
            exited: false, peak: series.compactMap { $0 }.max(), series: normalized(series),
            net: Network.groupRate(pids: group.members.map(\.pid), in: networkRates)
        )
        groupRows.append((pid: group.root.pid, name: group.root.name, identities: identities, view: view))
        let item = NSMenuItem.wrapping(view, width: width)
        if group.members.count == 1 {
            item.submenu = actionMenu(for: group.root.pid)
        } else {
            let submenu = NSMenu()
            submenu.addItems(group.members, visibleLimit: 20, noun: "member", makeItem: memberItem)
            item.submenu = submenu
        }
        return item
    }

    private func memberItem(_ process: ProcessView) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        setRowText(item, cpu: process.cpuPercent, mem: process.footprintBytes, name: memberName(process))
        memberRows.append((pid: process.pid, name: process.name, item: item))
        item.submenu = actionMenu(for: process.pid)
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

    private func actionMenu(for pid: Int32) -> NSMenu {
        let submenu = NSMenu()
        submenu.appearance = NSAppearance(named: .darkAqua)
        guard !protectedPIDs.contains(pid) else {
            submenu.addItem(.label("A protected session runs here. Vitals does not stop or end it."))
            return submenu
        }
        submenu.addItem(action("Stop (freeze, keep RAM)", #selector(stop(_:)), pid, color: Palette.amber))
        submenu.addItem(action("Resume", #selector(resume(_:)), pid, color: Palette.mint))
        submenu.addItem(.separator())
        submenu.addItem(action("Interrupt (graceful)", #selector(interrupt(_:)), pid, color: Palette.blue))
        submenu.addItem(action("Kill (force)", #selector(force(_:)), pid, color: Palette.coral))
        return submenu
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
        guard let value = sender.representedObject as? NSNumber, !readProtectedPIDs().contains(value.int32Value) else { return }
        send(signal, value.int32Value)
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
        super.init(frame: NSRect(x: 0, y: 0, width: 352, height: 28))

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
