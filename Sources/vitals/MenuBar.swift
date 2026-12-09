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
    private let transcriptsMenu = TranscriptsMenu()
    private let agentMail = AgentMailModel()
    private let hostedAgents = HostedAgentsControl()
    private var mailPanel: AgentMailPanel?
    private var mcpDirectories: [String] = []
    private let mcp = MCPMenu()
    private let credentials = CredentialMenu()
    private let dotfiles = DotfilesMenu()
    private let heatingOil = HeatingOilMenu()
    private var checklistPanelLoaded = false
    private lazy var checklistPanel: ChecklistPanel = {
        checklistPanelLoaded = true
        let panel = ChecklistPanel(remembering: .standard)
        panel.updatePeers(agentMail.peers)
        return panel
    }()
    /// Kept current by a watch on the checklist folder, for the menu bar, the menu line and the banner.
    private var checklistsWaiting = 0
    private let checklistStore = ChecklistStore()
    private var checklistWatch: DispatchSourceFileSystemObject?
    private var checklistReloadTask: Task<Void, Never>?
    private var checklistReloadDirty = false
    private var waitingClickMonitor: Any?
    private var waitingWatch = WaitingWatch(
        known: UserDefaults.standard.stringArray(forKey: WaitingAlert.knownKey).map(Set.init))
    private let clipboard: ClipboardMonitor = {
        let store = ClipboardMonitor.configuredStore()
        return ClipboardMonitor(url: store.url, isTestHistory: store.isTest)
    }()
    private lazy var clipboardPanel = ClipboardPanel(monitor: clipboard)
    private lazy var placementPanel = PlacementPanel()
    private var clipboardHotKey: HotKey?

    private var previous: Frame?
    private var snapshot: Snapshot?
    private var sampleError: MetricsError?
    private var sampling = false
    private var pendingOpenRefresh = false
    private var refreshSleepTask: Task<Void, Never>?
    private var alarmState = AlarmState()
    private let thresholds = Thresholds(diskAvailableBytes: 10_000_000_000, diskRecoverAvailableBytes: 12_000_000_000)

    private weak var dashboardView: VitalsDashboardView?
    private weak var claudeView: ClaudeSectionView?
    private weak var refreshItem: NSMenuItem?
    private weak var hostedAgentsItem: NSMenuItem?
    private weak var hostedAgentsToggle: NSMenuItem?
    private weak var passphraseItem: NSMenuItem?
    private var passphraseNote: String?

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
        if ChecklistPanel.wasLeftOpen(in: .standard) { checklistPanel.restoreIfLeftOpen() }
        // A click on the count opens the person's items. Every other click still reaches the
        // status item, which opens the menu as before.
        waitingClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let onCount = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.checklistsWaiting > 0, !self.menuIsOpen,
                      let button = self.statusItem.button, event.window === button.window,
                      button.hitsWaiting(button.convert(event.locationInWindow, from: nil)) else { return false }
                self.checklistPanel.openForYou()
                return true
            }
            return onCount ? nil : event
        }
        AppNotifications.shared.onOpen = { [weak self] target in
            switch target {
            case .waiting: self?.checklistPanel.openForYou()
            case .menu: self?.statusItem.button?.performClick(nil)
            }
        }
        AppNotifications.shared.start()
        checklistWatch = try? checklistStore.observe(on: .main) { [weak self] in
            MainActor.assumeIsolated { self?.checklistsChanged() }
        }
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
            agentMail.setActivity(claude.mailActivity)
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
        agentMail.onRoster = { [weak self] peers in
            self?.claude.setRoster(peers)
            if self?.checklistPanelLoaded == true {
                self?.checklistPanel.updatePeers(peers)
            }
        }
        hostedAgents.onChange = { [weak self] in self?.updateHostedAgentsItem() }
        hostedAgents.refresh()
        agentMail.questions.onPendingChange = { [weak self] in
            guard let self else { return }
            claude.setPendingQuestions(agentMail.questions.pendingAddresses)
        }
        Task { await agentMail.questions.recoverSavedVotes() }
        claude.start()
        refresh()
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval: Duration = self.menuIsOpen ? .seconds(2) : .seconds(5)
                let tolerance: Duration = self.menuIsOpen ? .milliseconds(300) : .seconds(1)
                let sleepTask = Task<Void, Never> {
                    try? await Task.sleep(for: interval, tolerance: tolerance)
                }
                self.refreshSleepTask = sleepTask
                await sleepTask.value
                self.refreshSleepTask = nil
                guard !Task.isCancelled else { return }
                if !sleepTask.isCancelled {
                    self.refresh()
                }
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

    private func checklistsChanged() {
        checklistReloadDirty = true
        guard checklistReloadTask == nil else { return }
        let store = checklistStore
        checklistReloadTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.checklistReloadDirty = false
                let lists = await Task.detached(priority: .utility) { try? store.lists() }.value
                guard !Task.isCancelled else { return }
                if let lists {
                    let previousKnown = self.waitingWatch.known
                    let new = self.waitingWatch.update(lists)
                    if self.waitingWatch.known != previousKnown {
                        UserDefaults.standard.set(self.waitingWatch.known.map(Array.init), forKey: WaitingAlert.knownKey)
                    }
                    let waiting = lists.reduce(0) { $0 + $1.waitingForHuman.count }
                    if waiting != self.checklistsWaiting {
                        self.checklistsWaiting = waiting
                        if let snapshot = self.snapshot {
                            self.statusItem.button?.updateTitle(snapshot, waiting: waiting)
                        }
                        if self.menuIsOpen { self.render() }
                    }
                    if let notice = WaitingWatch.notice(for: new) {
                        WaitingAlert.announce(title: notice.title, message: notice.message)
                    }
                }
            } while self.checklistReloadDirty
            self.checklistReloadTask = nil
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        refreshSleepTask?.cancel()
        agentMail.setMenuOpen(true)
        claude.refreshSessions()
        processes.refreshNetwork()
        refresh(refreshPurgeableDisk: true)
        Task { @MainActor [weak self] in
            guard let self, self.menuIsOpen else { return }
            self.dotfiles.refreshIfNeeded()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        refreshSleepTask?.cancel()
        heatingOil.closed()
        agentMail.setMenuOpen(false)
        processes.endNetworkSampling()
        claude.scheduleCacheRelease()
        // AppKit is still tracking the selected item until this delegate method returns.
        Task { @MainActor [weak self] in
            guard let self, !self.menuIsOpen else { return }
            self.clearMenu()
            self.menu.addItem(self.actionItem("Quit Vitals", #selector(self.quit), key: "q"))
        }
    }

    private func refresh(refreshPurgeableDisk: Bool = false) {
        guard !sampling else {
            if refreshPurgeableDisk { pendingOpenRefresh = true }
            return
        }
        sampling = true
        let includeFootprint = menuIsOpen || refreshPurgeableDisk
        if menuIsOpen { processes.refreshNetwork() }
        let previous = previous
        Task { [weak self] in
            let (result, power) = await Task.detached(priority: .utility) {
                (
                    SystemObservation.capture(
                        previous: previous,
                        refreshPurgeableDisk: refreshPurgeableDisk,
                        includeProcessFootprint: includeFootprint
                    ),
                    PowerSampler.context()
                )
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
                self.statusItem.button?.updateTitle(display, waiting: self.checklistsWaiting)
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
            if self.pendingOpenRefresh {
                self.pendingOpenRefresh = false
                if self.menuIsOpen { self.refresh(refreshPurgeableDisk: true) }
            }
        }
    }

    private func clearMenu() {
        menu.removeAllItems()
        dashboardView = nil
        claudeView = nil
        refreshItem = nil
        hostedAgentsItem = nil
        hostedAgentsToggle = nil
        passphraseItem = nil
        processes.discardViews()
        mcp.discardViews()
        transcriptsMenu.discard()
    }

    private func render() {
        let sessionsExpanded = menuIsOpen && claudeView?.sessionsExpanded == true
        clearMenu()
        let width = processes.width
        menu.minimumWidth = width
        if let snapshot {
            let dashboard = VitalsDashboardView(snapshot: snapshot, onRelay: { [weak self] in
                self?.toggleHostedAgents()
            }) { [weak self] in
                self?.menu.cancelTracking()
                self?.openPlacement()
            }
            dashboard.updateRelay(hostedAgents.state, title: hostedAgents.title)
            dashboardView = dashboard
            menu.addItem(.wrapping(dashboard, width: width))
        } else if let sampleError {
            menu.addItem(.label(Printer.describe(sampleError), color: Palette.coral))
        } else {
            menu.addItem(.label("Reading system metrics…"))
        }
        menu.addItem(.separator())

        let claudeModel = claude.model()
        let view = ClaudeSectionView(model: claudeModel, width: width)
        claudeView = view
        view.add(to: menu, expanded: sessionsExpanded)
        if let transcriptsItem = transcriptsMenu.makeItem(model: claudeModel) {
            menu.addItem(transcriptsItem)
        }
        let messages = actionItem("Message agents…", #selector(openMail))
        messages.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil)
        menu.addItem(messages)
        let hosted = NSMenuItem()
        hosted.submenu = hostedAgentsMenu()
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
        menu.addItem(ChecklistPanel.menuItem(target: self, action: #selector(openChecklists),
                                             waiting: checklistsWaiting))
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
        let model = claude.model()
        if claudeView?.update(model) != true || !transcriptsMenu.update(model: model) { render() }
    }

    private func clipboardItem() -> NSMenuItem {
        let access = clipboard.access
        let title = clipboard.summary.menuTitle(hotkey: clipboardHotKey == nil ? nil : "⌃⇧V", access: access,
                                                error: clipboard.lastError, testHistory: clipboard.isTestHistory)
        let color = clipboard.lastError != nil || access.stopsHistory ? Palette.coral
            : (access.isAllowed ? Palette.primary : Palette.amber)
        let item = actionItem(title, #selector(openClipboard), color: color)
        item.toolTip = "Clipboard history, newest first. Secret and transient pasteboard writes are skipped."
        return item
    }

    private func actionItem(_ title: String, _ selector: Selector, key: String = "", color: NSColor = Palette.primary) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.setTitle(title, color: color)
        return item
    }

    private func hostedAgentsMenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.appearance = NSAppearance(named: .darkAqua)
        let toggle = NSMenuItem(title: "", action: #selector(toggleHostedAgents), keyEquivalent: "")
        toggle.target = self
        hostedAgentsToggle = toggle
        submenu.addItem(toggle)
        let copy = NSMenuItem(title: "", action: #selector(copyRelayPassphrase), keyEquivalent: "")
        copy.target = self
        copy.toolTip = "For the relay's login page when you connect a claude.ai connector."
        passphraseItem = copy
        submenu.addItem(copy)
        submenu.addItem(.separator())
        submenu.addItem(.label("The copy skips clipboard history and other devices, and clears after two minutes."))
        submenu.addItem(.label("Agents running as you can read the passphrase file too. Turn off keeps the relay away."))
        submenu.addItem(.separator())
        submenu.addItem(.label("While on, hosted chats read ~/.claude/CLAUDE.md and ~/.gemini/GEMINI.md from the relay."))
        for problem in HostedRules.read().problems {
            submenu.addItem(.label("Not sent to the relay: \(problem). Hosted chats keep the last copy.", color: Palette.coral))
        }
        return submenu
    }

    private func updateHostedAgentsItem() {
        dashboardView?.updateRelay(hostedAgents.state, title: hostedAgents.title)
        hostedAgentsItem?.setTitle(hostedAgents.title)
        hostedAgentsItem?.state = hostedAgents.enabled ? .on : .off
        hostedAgentsToggle?.setTitle(hostedAgents.enabled ? "Turn off" : "Turn on", size: 12.5)
        passphraseItem?.setTitle("Copy relay passphrase" + (passphraseNote.map { " · \($0)" } ?? ""), size: 12.5)
    }

    /// Concealed and current-host-only, so neither clipboard histories nor Universal Clipboard keep it.
    @objc private func copyRelayPassphrase() {
        guard let passphrase = HostedAgentsConfiguration.ownerPassphrase() else {
            passphraseNote = "not found in the key registry"
            NSSound.beep()
            return
        }
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(passphrase, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.writeObjects([item])
        let written = board.changeCount
        let clears = Date().addingTimeInterval(120)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        passphraseNote = "copied, clears at \(formatter.string(from: clears))"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            let board = NSPasteboard.general
            if board.changeCount == written { board.clearContents() }
            self?.passphraseNote = nil
        }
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
                if self.mailPanel == nil {
                    let panel = AgentMailPanel(model: self.agentMail)
                    panel.onClose = { [weak self] in self?.claude.scheduleCacheRelease() }
                    self.mailPanel = panel
                }
                self.mailPanel?.open()
                self.claude.refreshSessions()
            }
        }
    }
    @objc private func openChecklists() { checklistPanel.open() }
    @objc private func openClipboard() { clipboardPanel.toggle() }
    @objc private func openPlacement() { placementPanel.toggle() }

    @objc private func quit() {
        hostedAgents.stop()
        clipboard.stop()
        clipboard.poll()
        Task {
            await clipboard.flush()
            awake.release()
            NSApplication.shared.terminate(nil)
        }
    }
}
