import AppKit
import VitalsCore
import VitalsKernel

/// The menu-bar item and its menu. The menu is a launcher: a grid of buttons, the Claude block and
/// Quit. Each button belongs to a feature that owns its window and its files; this class composes
/// the features from the list in `slices` and keeps the readings, the alarms and the timers.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    static let launcherWidth: CGFloat = 352
    /// The narrowest the menu gets: the launcher, and beside it quotas that can still be read.
    static let menuWidth: CGFloat = 580

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var menuOpenedAt: ContinuousClock.Instant?
    private var menuIsOpen: Bool { menuOpenedAt != nil }
    private var readingPause: Duration { ScanPace.pause(menuOpenFor: menuOpenedAt.map { $0.duration(to: .now) }) }
    private let claude = ClaudeMonitor()
    private let agentMail = AgentMailModel(drafts: ComposeDraftStore())
    private let typing = TypingWatch()
    private var mailPanel: AgentMailPanel?
    private var agentsPanel: AgentsPanel?
    private var mcpDirectories: [String] = []

    // The features. Each brings its launcher button and its own window.
    private let hostedAgents = HostedAgentsMenu()
    private let system = SystemWindow()
    private lazy var placementPanel = PlacementPanel()
    private lazy var xClipsPanel = XClipsPanel()
    private lazy var sketchMode = SketchMode()
    private let canaries = CanariesFeature()
    /// The most important sentence, read from its file each time the menu opens.
    private var sentence: String?
    private let credentials = CredentialMenu()
    private let dotfiles = DotfilesMenu()
    private let awake = AwakeMenu()
    private let mcp = MCPMenu()
    private let transcripts = TranscriptsMenu()
    private let hotkeys = HotkeysMenu()
    private let adapters = AdapterSlices()
    private let mailQueue = MailQueueFeature()
    private let contacts = MailContactReader()
    private let clipboard: ClipboardMonitor = {
        let store = ClipboardMonitor.configuredStore()
        return ClipboardMonitor(url: store.url, isTestHistory: store.isTest)
    }()
    private lazy var clipboardPanel = ClipboardPanel(monitor: clipboard)
    private var checklistPanelLoaded = false
    private lazy var checklistPanel: ChecklistPanel = {
        checklistPanelLoaded = true
        let panel = ChecklistPanel(remembering: .standard)
        panel.updatePeers(agentMail.peers)
        panel.onVisibilityChange = { [weak self] open in
            guard let self else { return }
            agentMail.setChecklistOpen(open)
            if open { checklistPanel.updateTitles(claude.model().titlesByPeerName) }
        }
        panel.model.handOver = { [weak self] handover in self?.handOver(handover) }
        panel.model.getHelp = { [weak self] help in self?.getHelp(help) }
        return panel
    }()

    /// The launcher, left to right and top to bottom. Adding, removing or replacing a feature is
    /// one line here and the feature's own files. `LauncherPage` says which of them stand on the second page.
    private lazy var slices: [LauncherSlice] = [
        system.slice,
        ChecklistPanel.slice(openLists: { [weak self] in self?.openChecklists ?? 0 },
                             open: { [weak self] in self?.checklistPanel.toggle() }),
        ChecklistPanel.boardSlice(stuck: { [weak self] in self?.boardIsStuck ?? false },
                                  open: { [weak self] in self?.checklistPanel.toggleBoard() }),
        clipboard.slice(hotkey: { [weak self] in self?.hotkeys.key(of: "clipboard")?.sign },
                        open: { [weak self] in self?.clipboardPanel.toggle() }),
        transcripts.slice,
        XClipsPanel.slice(toggle: { [weak self] in self?.xClipsPanel.toggle() }),
        SketchMode.slice(state: { [weak self] in self?.sketchMode.state ?? .off },
                         press: { [weak self] in self?.sketchMode.togglePad() }),
        messagesSlice,
        canaries.slice,
        // The second page.
        hostedAgents.slice,
        PlacementPanel.slice(toggle: { [weak self] in self?.placementPanel.toggle() }),
        credentials.slice,
        dotfiles.slice,
        awake.slice,
        mcp.slice,
        hotkeys.slice
    ]

    /// The features above, then a button for each adapter (`adapters/README.md`).
    private var launcherEntries: [LauncherEntry] {
        (slices + adapters.slices).compactMap { slice in
            var entry = slice.entry()
            entry?.key = hotkeys.key(of: slice.id)
            return entry
        }
    }

    /// A window's key does what its button does, on whichever page that stands, also while the menu is open.
    private func windowKeyPressed(_ feature: String) {
        menu.cancelTracking()
        slices.first { $0.id == feature }?.entry()?.open()
    }

    /// Kept current by a watch on the checklist folder, for the launcher and the banner.
    private var openChecklists = 0
    private var boardIsStuck = false
    private let checklistStore = ChecklistStore()
    private var checklistWatch: DispatchSourceFileSystemObject?
    private var checklistReloadTask: Task<Void, Never>?
    private var checklistReloadDirty = false
    private var waitingWatch = WaitingWatch(
        known: UserDefaults.standard.stringArray(forKey: WaitingAlert.knownKey).map(Set.init))
    private let humanEventDispatcher = ChecklistHumanEventDispatcher()

    private var previous: Frame?
    private var sampling = false
    private var pendingOpenRefresh = false
    private var refreshSleepTask: Task<Void, Never>?
    private var alarmState = AlarmState()
    private let thresholds = Thresholds(diskFreeBytes: 10_000_000_000, diskRecoverFreeBytes: 12_000_000_000)

    private weak var launcherView: LauncherView?
    /// The page the open menu shows. Every opening begins on the first.
    private var launcherPage = LauncherPage.first
    private weak var usagePanelView: ClaudeUsagePanelView?
    private weak var claudeView: ClaudeSectionView?
    private var activeAgentViewOptions = AgentViewOptions()

    /// The menu refreshes faster while it or the System window shows live numbers.
    /// Every 2 s instead of 5. A menu that stays open gets there after a glance.
    private var showsLiveNumbers: Bool { system.isVisible || readingPause == ScanPace.menu }

    func start() {
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .regular)
        statusItem.button?.title = " Vitals"
        statusItem.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Vitals")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.imagePosition = .imageLeading
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.minimumWidth = Self.menuWidth
        menu.delegate = self
        statusItem.menu = menu
        menu.addItem(quitItem())

        awake.apply(PowerSampler.context())
        clipboard.start()
        if ChecklistPanel.wasLeftOpen(in: .standard) { checklistPanel.restoreIfLeftOpen() }
        AppNotifications.shared.onOpen = { [weak self] target in
            switch target {
            case .waiting: self?.checklistPanel.openBoard()
            case .menu: self?.statusItem.button?.performClick(nil)
            }
        }
        AppNotifications.shared.start()
        checklistWatch = try? checklistStore.observe(on: .main) { [weak self] in
            MainActor.assumeIsolated { self?.checklistsChanged() }
        }
        hotkeys.start(window: { [weak self] in self?.windowKeyPressed($0) }, drawing: { [weak self] in self?.sketchMode.toggle() })

        // A feature whose state changes while the menu is open redraws its button.
        let launcherChanged: @MainActor () -> Void = { [weak self] in self?.updateLauncher() }
        hostedAgents.onStatusChange = launcherChanged
        system.onStatusChange = launcherChanged
        credentials.onStatusChange = launcherChanged
        dotfiles.onStatusChange = launcherChanged
        awake.onStatusChange = launcherChanged
        mcp.onChange = launcherChanged
        hotkeys.onStatusChange = launcherChanged
        canaries.onStatusChange = launcherChanged
        adapters.start(onChange: launcherChanged)
        mailQueue.onStatusChange = launcherChanged
        sketchMode.onStatusChange = launcherChanged
        mailQueue.currentName = { [weak self] name in self?.agentMail.shownName(name) }
        mailQueue.write = { [weak self] peer, reference in
            guard let self else { return }
            mailWindow().open()
            agentMail.write(to: peer, beginning: reference)
        }
        mcp.sessionDirectories = { [weak self] in self?.claude.sessionDirectories ?? [] }
        transcripts.model = { [weak self] in self?.claude.model() }
        system.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            // The loop sleeps for the cadence of the state it went to sleep in.
            self.refreshSleepTask?.cancel()
            if visible { self.refresh(refreshPurgeableDisk: true) }
        }

        claude.isVisible = { [weak self] in
            self?.menuIsOpen == true || self?.mailPanel?.isInView == true || self?.agentsPanel?.isInView == true
        }
        claude.readingPause = { [weak self] in self?.readingPause ?? ScanPace.window }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let window = (notification.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let window,
                      window == self.agentsPanel.map(ObjectIdentifier.init) || window == self.mailPanel.map(ObjectIdentifier.init)
                else { return }
                self.agentMail.setAgentsOpen(self.agentsPanel?.isInView == true)
                self.agentMail.setPanelOpen(self.mailPanel?.isInView == true)
                self.claude.visibilityChanged()
            }
        }
        claude.onAuthentication = { [weak self] in self?.credentials.updateAuthentication($0) }
        claude.onChange = { [weak self] in
            guard let self else { return }
            let current = claude.model()
            agentMail.setSection(current)
            transcripts.refreshWindow()
            if checklistPanelLoaded, checklistPanel.isVisible { checklistPanel.updateTitles(current.titlesByPeerName) }
            if self.agentsPanel?.isInView == true {
                self.agentsPanel?.update(current)
            }
            guard menuIsOpen else { return }
            let directories = claude.sessionDirectories
            if directories != mcpDirectories {
                mcpDirectories = directories
                mcp.reload(sessionDirectories: directories)
            }
            updateLauncher()
            updateClaudeView(model: current)
        }
        agentMail.onRosterStale = { [weak self] in self?.claude.rosterIsStale() }
        agentMail.onRoster = { [weak self] peers in
            self?.claude.setRoster(peers)
            if self?.checklistPanelLoaded == true {
                self?.checklistPanel.updatePeers(peers)
            }
        }
        hostedAgents.control.refresh()
        agentMail.questions.onPendingChange = { [weak self] in
            guard let self else { return }
            claude.setPendingQuestions(agentMail.questions.pendingAddresses)
        }
        Task { await agentMail.questions.recoverSavedVotes() }
        claude.start()
        typing.start()
        // An update restarts Vitals, which closes every window. Message agents comes back where it was, with
        // what was begun in it.
        if AgentMailPanel.wasLeftOpen(in: .standard) {
            mailWindow().restoreIfLeftOpen(sinceLastKey: TypingWatch.secondsSinceKeyAnywhere())
        }
        refresh()
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // The alarms hang on these readings, so they are never further apart than 5 seconds.
                let live = self.showsLiveNumbers && !self.claude.isSlowed
                let interval: Duration = live ? .seconds(2) : .seconds(5)
                let tolerance: Duration = live ? .milliseconds(300) : .seconds(1)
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
        hostedAgents.control.refresh()
        credentials.refresh(opened: .menu, slowed: claude.isSlowed)
        mailQueue.refresh()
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
                    let open = lists.filter { $0.finishedAt == nil && !$0.allTicked }.count
                    let stuck = ChecklistBoard(lists).isStuck
                    if open != self.openChecklists || stuck != self.boardIsStuck {
                        self.openChecklists = open
                        self.boardIsStuck = stuck
                        self.updateLauncher()
                    }
                    if let notice = WaitingWatch.notice(for: new) {
                        WaitingAlert.announce(title: notice.title, message: notice.message, rings: notice.rings)
                    }
                    let told = await self.humanEventDispatcher.dispatch(lists: lists)
                    if !told.isEmpty, self.checklistPanelLoaded { self.checklistPanel.noteTold(told) }
                }
            } while self.checklistReloadDirty
            self.checklistReloadTask = nil
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        resetMenuFit()
        sentence = SentenceStore().current
        claudeView?.sentence = sentence
        menuOpenedAt = .now
        refreshSleepTask?.cancel()
        agentMail.setMenuOpen(true)
        claude.refreshSessions()
        refresh(refreshPurgeableDisk: true)
        Task { @MainActor [weak self] in
            guard let self, self.menuIsOpen else { return }
            self.dotfiles.refreshIfNeeded(.menu, slowed: self.claude.isSlowed)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        resetMenuFit()
        menuOpenedAt = nil
        launcherPage = .first
        activeAgentViewOptions = AgentViewOptions()
        refreshSleepTask?.cancel()
        agentMail.setMenuOpen(false)
        claude.scheduleCacheRelease()
        // AppKit is still tracking the selected item until this delegate method returns.
        Task { @MainActor [weak self] in
            guard let self, !self.menuIsOpen else { return }
            self.clearMenu()
            self.menu.addItem(self.quitItem())
        }
    }

    private func refresh(refreshPurgeableDisk: Bool = false) {
        guard !sampling else {
            if refreshPurgeableDisk { pendingOpenRefresh = true }
            return
        }
        sampling = true
        // Only the System window shows what a process holds in memory.
        let includeFootprint = system.isVisible
        let report = GuardReportFile.read()
        claude.isSlowed = report?.isSlowed == true
        system.show(report)
        if system.isVisible { system.processes.refreshNetwork() }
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
                let display = self.system.record(sample.snapshot)
                self.claude.processes = display.processes
                self.canaries.record(sample.snapshot)
                self.statusItem.button?.updateTitle(display)
                if self.menuIsOpen { self.updateClaudeView() }
                let alarms = Derive.evaluateAlarms(snapshot: sample.snapshot, thresholds: self.thresholds, previous: self.alarmState)
                self.alarmState = alarms.state
                for kind in alarms.triggered { Notifier.deliver(kind, snapshot: sample.snapshot) }
            case let .failure(error):
                self.statusItem.button?.title = "err"
                self.system.fail(error)
                self.claude.processes = []
            }
            if self.pendingOpenRefresh {
                self.pendingOpenRefresh = false
                if self.showsLiveNumbers { self.refresh(refreshPurgeableDisk: true) }
            }
        }
    }

    private func clearMenu() {
        menu.removeAllItems()
        launcherView = nil
        usagePanelView = nil
        claudeView = nil
    }

    private var maxMenuWidth: CGFloat {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        let onScreen = max(Self.menuWidth, (screen?.visibleFrame.width ?? 1_280) - 24)
        return min(onScreen, fitLimit ?? onScreen)
    }

    /// The width the open menu may have so that it ends before the screen does (`MenuFit`), once it was seen
    /// past the edge. Nil again when the menu closes.
    private var fitLimit: CGFloat?
    private var fitChecks = 0
    private var fitCheck: Timer?

    /// Looks where macOS put the open menu, a moment after it was drawn anew, and draws it narrower when it
    /// ends past the screen's right edge. Three times per opening at most.
    private func checkMenuFit() {
        guard menuIsOpen, fitCheck == nil, fitChecks < 3 else { return }
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fitCheck = nil
                guard self.menuIsOpen, let window = self.launcherView?.window ?? self.claudeView?.window,
                      let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
                      let limit = MenuFit.widthLimit(menuLeft: window.frame.minX, menuRight: window.frame.maxX,
                                                     screenRight: visible.maxX, least: Self.menuWidth) else { return }
                self.fitChecks += 1
                self.fitLimit = CGFloat(limit)
                self.render()
            }
        }
        fitCheck = timer
        // The menu tracks the mouse in a run loop mode of its own.
        RunLoop.main.add(timer, forMode: .common)
    }

    private func resetMenuFit() {
        fitCheck?.invalidate()
        fitCheck = nil
        fitLimit = nil
        fitChecks = 0
    }

    /// The menu holds three things: the launcher, the Claude + Agents block and Quit.
    /// The launcher stands beside the Claude and Gemini quotas, and the agents' columns fill the width below.
    private func render() {
        let options = menuIsOpen ? activeAgentViewOptions : AgentViewOptions()
        let model = claude.model()
        let targetWidth = model.menuWidth(for: options, maxWidth: maxMenuWidth)
        let scrolled = claudeView?.boardOffset ?? 0

        clearMenu()
        menu.minimumWidth = targetWidth
        let entries = launcherEntries
        let launcher = LauncherView(entries: entries, width: Self.launcherWidth, page: launcherPage,
                                    onPage: { [weak self] in self?.launcherPage = $0 }) { [weak self] in
            self?.menu.cancelTracking()
        }
        launcherView = launcher

        let usage = ClaudeUsagePanelView(model: model, width: targetWidth - Self.launcherWidth - 8)
        usage.onRefresh = { [weak self] in self?.claude.manualRefresh() }
        usage.setRefreshHint(Self.refreshCaption(claude.refreshHint))
        usagePanelView = usage
        let topRow = MenuTopRowView(launcher: launcher, usagePanel: usage, width: targetWidth)
        menu.addItem(.wrapping(topRow, width: targetWidth))
        menu.addItem(.separator())

        let view = ClaudeSectionView(model: model, width: targetWidth, options: options)
        view.onShadowChange = { [weak self] in self?.claude.shadowChanged() }
        view.onMessage = { [weak self] peer in
            self?.menu.cancelTracking()
            self?.keepWarm(peer)
        }
        view.onOptionsChange = { [weak self] updated in self?.activeAgentViewOptions = updated }
        view.onRequestRebuild = { [weak self] in self?.render() }
        view.sentence = sentence
        view.onOpenWindow = { [weak self] in
            guard let self else { return }
            let carryOptions = self.activeAgentViewOptions
            self.menu.cancelTracking()
            self.openAgentsWindow(options: carryOptions)
        }
        claudeView = view
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        view.boardLimit = MenuFit.boardLimit(screenHeight: Double(screen?.visibleFrame.height ?? 800),
                                             above: topRow.frame.height + view.frame.height)
        view.add(to: menu, options: options, scrolled: scrolled)
        menu.addItem(.separator())
        menu.addItem(quitItem())
        checkMenuFit()
    }

    static func refreshCaption(_ hint: String) -> String {
        hint.hasPrefix("Updated ") ? String(hint.dropFirst("Updated ".count)) : hint.lowercased()
    }

    private func updateLauncher() {
        guard menuIsOpen else { return }
        if launcherView?.update(launcherEntries) != true { render() }
    }

    private func updateClaudeView(model prebuilt: ClaudeSectionModel? = nil) {
        guard menuIsOpen else { return }
        let model = prebuilt ?? claude.model()
        let targetWidth = model.menuWidth(for: activeAgentViewOptions, maxWidth: maxMenuWidth)
        usagePanelView?.setRefreshHint(Self.refreshCaption(claude.refreshHint))
        guard usagePanelView?.update(model) == true,
              claudeView?.update(model, options: activeAgentViewOptions, targetWidth: targetWidth) == true else { return render() }
    }

    private func openAgentsWindow(options: AgentViewOptions) {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let snapshot = self.claude.model()
                if self.agentsPanel == nil {
                    let panel = AgentsPanel(initialModel: snapshot)
                    panel.store.onShadowChange = { [weak self] in self?.claude.shadowChanged() }
                    panel.store.onMessage = { [weak self] peer in self?.keepWarm(peer) }
                    panel.onVisibilityChange = { [weak self] visible in
                        guard let self else { return }
                        self.agentMail.setAgentsOpen(visible)
                        if visible {
                            self.claude.refreshSessions()
                        } else {
                            self.claude.scheduleCacheRelease()
                        }
                    }
                    self.agentsPanel = panel
                }
                self.agentsPanel?.update(snapshot)
                self.agentsPanel?.open(options: options)
                self.claude.refreshSessions()
            }
        }
    }

    private func quitItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Quit Vitals", action: #selector(quit), keyEquivalent: "q")
        item.target = self
        item.setTitle("Quit Vitals")
        return item
    }

    /// The window behind Messages is `AgentMailPanel`, which is built when it is first opened.
    private var messagesSlice: LauncherSlice {
        LauncherSlice(id: "messages") { [weak self] in
            LauncherEntry(id: "messages", name: "Message agents", caption: "Messages",
                          face: .symbol("bubble.left.and.bubble.right.fill"),
                          status: self?.mailQueue.status ?? .mailQueue(.empty)) { [weak self] in self?.openMail() }
        }
    }

    private func openMail() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let window = self.mailWindow()
                if window.isKeyWindow { return window.close() }
                window.open()
                self.claude.refreshSessions()
            }
        }
    }

    /// Message agents for one agent, with the text that keeps its cache warm. Only **Send** sends it.
    private func keepWarm(_ peer: AgentMailPeer) {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.mailWindow().open()
                self.agentMail.write(to: peer, beginning: AgentMailModel.keepWarm, whole: true, asksReply: false)
                self.claude.refreshSessions()
            }
        }
    }

    /// The open lists of one project, for a warm agent that knows them. No cold one is suggested.
    private func handOver(_ handover: ChecklistHandover) {
        Task { [weak self] in
            let found = try? await self?.contacts.all(where: handover.knows)
            guard let self else { return }
            mailWindow().open()
            agentMail.write(to: handover.agent(among: found ?? []), beginning: handover.message, whole: true,
                            nobody: "No warm agent knows these lists, so nobody is ticked. Tick one, or paste the text into a new session.")
        }
    }

    /// One item that waits for Alexander, for an agent that goes through it with them in its own chat.
    private func getHelp(_ help: ChecklistHelp) {
        Task { [weak self] in
            let found = try? await self?.contacts.all(where: help.knows)
            guard let self else { return }
            let helper = help.agent(among: found ?? [])
            let title = helper.flatMap { self.claude.model().titlesByPeerName[$0.name] }.map { " (\($0))" } ?? ""
            mailWindow().open()
            agentMail.write(to: helper, beginning: help.message, whole: true, asksReply: false,
                            nobody: "Whoever wrote this item is gone or cold, and no warm agent works in its folder. "
                                + "Tick any agent, or paste the text into a new session.",
                            note: helper.map { "After Send, go on in the chat of @\($0.messagingName)\(title)." })
        }
    }

    private func mailWindow() -> AgentMailPanel {
        if let mailPanel { return mailPanel }
        let panel = AgentMailPanel(model: agentMail, mail: mailQueue.makeModel(), remembering: .standard)
        panel.onClose = { [weak self] in self?.claude.scheduleCacheRelease() }
        mailPanel = panel
        return panel
    }

    @objc private func quit() {
        agentMail.keepDraft()
        hostedAgents.control.stop()
        clipboard.stop()
        clipboard.poll()
        Task {
            await clipboard.flush()
            awake.release()
            NSApplication.shared.terminate(nil)
        }
    }
}
