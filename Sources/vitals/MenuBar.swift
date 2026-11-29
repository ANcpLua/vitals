import AppKit
import VitalsCore
import VitalsKernel

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var menuIsOpen = false
    private let awake = AwakeMenu()
    private let processes = ProcessMenu()
    private let claude = ClaudeMonitor()
    private let agentMail = AgentMailModel()
    private let hostedAgents = HostedAgentsControl()
    private var mailPanel: AgentMailPanel?
    private var mcpDirectories: [String] = []
    private let mcp = MCPMenu()
    private let credentials = CredentialMenu()
    private let dotfiles = DotfilesMenu()
    private let heatingOil = HeatingOilMenu()
    private lazy var checklistPanel = ChecklistPanel()
    private let clipboard = ClipboardMonitor()
    private lazy var clipboardPanel = ClipboardPanel(monitor: clipboard)
    private lazy var placementPanel = PlacementPanel()
    private var clipboardHotKey: HotKey?

    private var previous: Frame?
    private var snapshot: Snapshot?
    private var sampleError: MetricsError?
    private var sampling = false
    private var alarmState = AlarmState()
    private let thresholds = Thresholds(diskAvailableBytes: 10_000_000_000, diskRecoverAvailableBytes: 12_000_000_000)

    private weak var dashboardView: VitalsDashboardView?
    private weak var claudeView: ClaudeSectionView?
    private weak var refreshItem: NSMenuItem?
    private weak var hostedAgentsItem: NSMenuItem?

    func start() {
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .regular)
        statusItem.button?.title = " Vitals"
        statusItem.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Vitals")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.imagePosition = .imageLeading
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.minimumWidth = processes.width
        menu.delegate = self
        statusItem.menu = menu
        menu.addItem(actionItem("Quit Vitals", #selector(quit), key: "q"))

        awake.apply(PowerSampler.context())
        clipboard.start()
        clipboardHotKey = HotKey(keyCode: HotKey.keyV, modifiers: [.control, .shift], id: 1) { [weak self] in
            self?.clipboardPanel.toggle()
        }
        processes.onRefresh = { [weak self] in
            guard let self else { return }
            if self.menu.minimumWidth != self.processes.width, self.menuIsOpen { self.render() }
            self.refresh()
        }
        mcp.onChange = { [weak self] in
            guard let self, self.menuIsOpen else { return }
            self.render()
        }
        claude.isVisible = { [weak self] in self?.menuIsOpen == true || self?.mailPanel?.isVisible == true }
        claude.onAuthentication = { [weak self] in self?.credentials.updateAuthentication($0) }
        claude.onChange = { [weak self] in
            guard let self else { return }
            agentMail.setRowStatuses(claude.statusByPeerName)
            guard menuIsOpen else { return }
            let directories = claude.sessionDirectories
            if directories != mcpDirectories {
                mcpDirectories = directories
                mcp.reload(sessionDirectories: directories)
                render()
            } else {
                updateClaudeView()
            }
        }
        agentMail.onRoster = { [weak self] peers in self?.claude.setRoster(peers) }
        hostedAgents.onChange = { [weak self] in self?.updateHostedAgentsItem() }
        hostedAgents.refresh()
        agentMail.questions.onPendingChange = { [weak self] in
            guard let self else { return }
            claude.setPendingQuestions(agentMail.questions.pendingAddresses)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(retryPollAdvice(_:)),
            name: PollRetryAdviceCommand.request, object: nil)
        Task {
            await agentMail.questions.recoverSavedVotes()
            agentMail.questions.scheduleHandoffs()
        }
        claude.start()
        refresh()
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self else { return }
                self.refresh()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !menuIsOpen else { return }
        hostedAgents.refresh()
        credentials.refresh()
        mcpDirectories = claude.sessionDirectories
        mcp.reload(sessionDirectories: mcpDirectories)
        render()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        agentMail.setMenuOpen(true)
        claude.refreshSessions()
        processes.refreshNetwork()
        Task { @MainActor [weak self] in
            guard let self, self.menuIsOpen else { return }
            self.dotfiles.refreshIfNeeded()
            self.heatingOil.refresh()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        heatingOil.closed()
        agentMail.setMenuOpen(false)
        processes.endNetworkSampling()
        // AppKit is still tracking the selected item until this delegate method returns.
        Task { @MainActor [weak self] in
            guard let self, !self.menuIsOpen else { return }
            self.clearMenu()
            self.menu.addItem(self.actionItem("Quit Vitals", #selector(self.quit), key: "q"))
        }
    }

    private func refresh() {
        guard !sampling else { return }
        sampling = true
        if menuIsOpen { processes.refreshNetwork() }
        let previous = previous
        Task { [weak self] in
            let (result, power) = await Task.detached(priority: .utility) {
                (SystemObservation.capture(previous: previous), PowerSampler.context())
            }.value
            guard let self else { return }
            self.sampling = false
            self.awake.apply(power)
            switch result {
            case let .success(sample):
                self.previous = sample.frame
                self.sampleError = nil
                let display = self.processes.record(sample.snapshot)
                self.snapshot = display
                self.claude.processes = display.processes
                self.statusItem.button?.updateTitle(display)
                if self.menuIsOpen {
                    if let dashboardView = self.dashboardView {
                        dashboardView.update(display)
                        self.processes.update(display)
                        self.updateClaudeView()
                    } else {
                        self.render()
                    }
                }
                let alarms = Derive.evaluateAlarms(snapshot: sample.snapshot, thresholds: self.thresholds, previous: self.alarmState)
                self.alarmState = alarms.state
                for kind in alarms.triggered { Notifier.deliver(kind, snapshot: sample.snapshot) }
            case let .failure(error):
                self.statusItem.button?.title = "err"
                let needsRender = self.sampleError != error
                self.sampleError = error
                self.snapshot = nil
                self.claude.processes = []
                if self.menuIsOpen, needsRender { self.render() }
            }
        }
    }

    private func clearMenu() {
        menu.removeAllItems()
        dashboardView = nil
        claudeView = nil
        refreshItem = nil
        hostedAgentsItem = nil
        processes.discardViews()
        mcp.discardViews()
    }

    private func render() {
        let sessionsExpanded = menuIsOpen && claudeView?.sessionsExpanded == true
        clearMenu()
        let width = processes.width
        menu.minimumWidth = width
        if let snapshot {
            let dashboard = VitalsDashboardView(snapshot: snapshot) { [weak self] in
                self?.menu.cancelTracking()
                self?.openPlacement()
            }
            dashboardView = dashboard
            menu.addItem(.wrapping(dashboard, width: width))
        } else if let sampleError {
            menu.addItem(.label(Printer.describe(sampleError), color: Palette.coral))
        } else {
            menu.addItem(.label("Reading system metrics…"))
        }
        menu.addItem(.separator())

        let view = ClaudeSectionView(model: claude.model(), width: width)
        claudeView = view
        view.add(to: menu, expanded: sessionsExpanded)
        let messages = actionItem("Message agents…", #selector(openMail))
        messages.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil)
        menu.addItem(messages)
        let hosted = actionItem(hostedAgents.title, #selector(toggleHostedAgents))
        hostedAgentsItem = hosted
        updateHostedAgentsItem()
        menu.addItem(hosted)
        let refresh = actionItem("Refresh Claude · \(claude.refreshHint)", #selector(refreshClaude))
        refreshItem = refresh
        menu.addItem(refresh)
        menu.addItem(.separator())
        mcp.addItems(to: menu, width: width)
        if let snapshot {
            processes.addItems(to: menu, snapshot: snapshot, limit: claude.hasTelemetry ? 8 : 12)
            menu.addItem(.separator())
        }
        menu.addItem(ChecklistPanel.menuItem(target: self, action: #selector(openChecklists)))
        menu.addItem(clipboardItem())
        let placement = actionItem("Placement · find the spot for a hotspot or modem", #selector(openPlacement))
        placement.toolTip = "Measures upload and ping as you move the device. Closing the panel stops the test."
        menu.addItem(placement)
        menu.addItem(credentials.item())
        menu.addItem(dotfiles.makeItem())
        if UserDefaults.standard.bool(forKey: HeatingOilMenu.preference) {
            menu.addItem(heatingOil.makeItem())
        }
        menu.addItem(processes.networkToggleItem())
        menu.addItem(awake.item())
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit Vitals", #selector(quit), key: "q"))
    }

    private func updateClaudeView() {
        guard menuIsOpen else { return }
        refreshItem?.setTitle("Refresh Claude · \(claude.refreshHint)")
        if claudeView?.update(claude.model()) != true { render() }
    }

    private func clipboardItem() -> NSMenuItem {
        let count = clipboard.history.entries.count
        let images = clipboard.history.imageDigests.count
        let hotkey = clipboardHotKey == nil ? "hotkey unavailable" : "⌃⇧V"
        let title = "Clipboard · \(count) \(count == 1 ? "entry" : "entries")"
            + (images > 0 ? " · \(images) \(images == 1 ? "image" : "images")" : "")
            + " · \(hotkey)" + (clipboard.lastError.map { " · \($0)" } ?? "")
        let item = actionItem(title, #selector(openClipboard), color: clipboard.lastError == nil ? Palette.primary : Palette.coral)
        item.toolTip = "Clipboard history, newest first. Secret and transient pasteboard writes are skipped."
        return item
    }

    private func actionItem(_ title: String, _ selector: Selector, key: String = "", color: NSColor = Palette.primary) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.setTitle(title, color: color)
        return item
    }

    private func updateHostedAgentsItem() {
        hostedAgentsItem?.setTitle(hostedAgents.title)
        hostedAgentsItem?.state = hostedAgents.enabled ? .on : .off
    }

    @objc private func toggleHostedAgents() {
        hostedAgents.toggle()
        updateHostedAgentsItem()
    }

    @objc private func refreshClaude() { claude.manualRefresh() }
    @objc private func openMail() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.mailPanel == nil { self.mailPanel = AgentMailPanel(model: self.agentMail) }
                self.mailPanel?.open()
                self.claude.refreshSessions()
            }
        }
    }
    @objc private func openChecklists() { checklistPanel.open() }
    @objc private func openClipboard() { clipboardPanel.toggle() }
    @objc private func openPlacement() { placementPanel.toggle() }

    @objc private func retryPollAdvice(_ note: Notification) {
        guard let token = note.object as? String, UUID(uuidString: token) != nil,
              let id = note.userInfo?["requestID"] as? String, !id.isEmpty, id.utf8.count <= 256 else { return }
        Task {
            let accepted = await agentMail.questions.retryAdvice(requestID: id)
            DistributedNotificationCenter.default().postNotificationName(PollRetryAdviceCommand.receipt, object: token,
                userInfo: ["accepted": accepted], deliverImmediately: true)
        }
    }

    @objc private func quit() {
        hostedAgents.stop()
        clipboard.poll()
        Task {
            await agentMail.questions.stopHandoffsForExit()
            await clipboard.flush()
            awake.release()
            NSApplication.shared.terminate(nil)
        }
    }
}
