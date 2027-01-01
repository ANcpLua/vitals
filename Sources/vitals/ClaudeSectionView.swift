import AppKit
import VitalsClaude
import VitalsCore
import VitalsKernel

/// The Claude and Gemini quotas beside the launcher, and at the menu's top right its lock.
@MainActor
final class ClaudeUsagePanelView: NSView {
    private static let horizontalInset: CGFloat = 14
    private let sectionLabel = NSTextField(labelWithString: "Claude")
    private let statusBadge = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let refreshLabel = FlashLabel(text: "Refresh")
    let lockButton: LockButton
    private var usageRows: [MetricBarView] = []
    private var model: ClaudeSectionModel

    var onRefresh: (@MainActor () -> Void)?

    init(model: ClaudeSectionModel, width: CGFloat, lock: MenuLock = MenuLock(isLocked: false)) {
        self.model = model
        lockButton = LockButton(lock: lock)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: model.quotaHeight))

        sectionLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        sectionLabel.textColor = Palette.primary

        statusBadge.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        statusBadge.alignment = .center
        statusBadge.drawsBackground = true
        statusBadge.wantsLayer = true
        statusBadge.layer?.cornerRadius = 8
        statusBadge.layer?.masksToBounds = true

        messageLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        messageLabel.lineBreakMode = .byTruncatingTail

        refreshLabel.setAccessibilityLabel("Refresh usage")
        refreshLabel.onClick = { [weak self] in self?.onRefresh?() }

        addSubview(sectionLabel)
        addSubview(statusBadge)
        addSubview(refreshLabel)
        addSubview(lockButton)
        addSubview(messageLabel)

        rebuildUsageRows()
        apply()
    }

    required init?(coder: NSCoder) { nil }

    func setRefreshHint(_ hint: String) {
        refreshLabel.setText("Refresh · \(hint)")
        refreshLabel.setAccessibilityValue(hint)
        needsLayout = true
    }

    @discardableResult
    func update(_ model: ClaudeSectionModel) -> Bool {
        guard model.usageBars.count == usageRows.count,
              model.quotaHeight == frame.height else { return false }
        self.model = model
        apply()
        return true
    }

    private func rebuildUsageRows() {
        usageRows.forEach { $0.removeFromSuperview() }
        usageRows = model.usageBars.map { _ in MetricBarView() }
        usageRows.forEach(addSubview)
    }

    private func apply() {
        let health = model.telemetry.health
        let color: NSColor = switch health.level {
        case .operational: Palette.mint
        case .degraded: Palette.amber
        case .outage: Palette.coral
        case .unavailable: Palette.secondary
        }
        statusBadge.stringValue = health.label
        statusBadge.textColor = color
        statusBadge.backgroundColor = color.withAlphaComponent(0.13)
        statusBadge.toolTip = health.hoverText
        statusBadge.setAccessibilityLabel("Claude service status")
        statusBadge.setAccessibilityValue(health.label)
        statusBadge.setAccessibilityHelp(health.hoverText)

        for (view, row) in zip(usageRows, model.usageBars) {
            view.update(
                title: row.label,
                detail: row.detail,
                fraction: row.fraction,
                color: Palette.usage(row.fraction)
            )
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.progressIndicator)
            view.setAccessibilityLabel(row.label)
            view.setAccessibilityMinValue(0)
            view.setAccessibilityMaxValue(1)
            view.setAccessibilityValue(row.fraction)
            view.setAccessibilityValueDescription(row.detail)
            view.setAccessibilityChildren([])
        }
        if let unavailable = model.telemetry.usage.unavailableMessage {
            messageLabel.stringValue = unavailable
            messageLabel.textColor = Palette.detail
            messageLabel.isHidden = false
            messageLabel.toolTip = unavailable
        } else {
            messageLabel.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inset = Self.horizontalInset
        let contentWidth = width - inset * 2
        var y = bounds.height - ClaudeSectionModel.headerHeight

        let title = ceil(sectionLabel.intrinsicContentSize.width)
        sectionLabel.frame = NSRect(x: inset, y: y + 5, width: title, height: 20)
        lockButton.frame = NSRect(origin: NSPoint(x: width - 8 - LockButton.size.width, y: y + 3), size: LockButton.size)
        let statusWidth = statusBadge.intrinsicContentSize.width + 14
        statusBadge.frame = NSRect(x: lockButton.frame.minX - 4 - statusWidth, y: y + 6, width: statusWidth, height: 16)
        let refreshWidth = min(refreshLabel.fittingWidth, max(0, statusBadge.frame.minX - 6 - sectionLabel.frame.maxX - 6))
        refreshLabel.frame = NSRect(x: statusBadge.frame.minX - 6 - refreshWidth, y: y + 5, width: refreshWidth, height: 18)

        if !messageLabel.isHidden {
            y -= ClaudeSectionModel.messageHeight
            messageLabel.frame = NSRect(x: inset, y: y + 5, width: contentWidth, height: 16)
        }
        for row in usageRows {
            y -= ClaudeSectionModel.usageRowHeight
            row.frame = NSRect(x: inset, y: y, width: contentWidth, height: ClaudeSectionModel.usageRowHeight)
        }
    }
}

/// The menu's top row: `LauncherView` (352pt) on the left and Claude + Gemini quotas on the right.
@MainActor
final class MenuTopRowView: NSView {
    let launcher: LauncherView
    let usagePanel: ClaudeUsagePanelView
    private let divider = NSView()

    init(launcher: LauncherView, usagePanel: ClaudeUsagePanelView, width: CGFloat) {
        self.launcher = launcher
        self.usagePanel = usagePanel
        let height = max(launcher.frame.height, usagePanel.frame.height)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor

        addSubview(launcher)
        addSubview(divider)
        addSubview(usagePanel)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let launcherW = launcher.frame.width
        let launcherY = bounds.height - launcher.frame.height
        launcher.frame = NSRect(x: 0, y: launcherY, width: launcherW, height: launcher.frame.height)
        divider.frame = NSRect(x: launcherW + 4, y: 10, width: 1, height: max(0, bounds.height - 20))
        let usageX = launcherW + 8
        let usageW = max(120, bounds.width - usageX)
        let usageY = bounds.height - usagePanel.frame.height
        usagePanel.frame = NSRect(x: usageX, y: usageY, width: usageW, height: usagePanel.frame.height)
    }
}

/// The Agents header with its filter bar, and below it the platform columns (`AgentsBoardView`), the one layout
/// there is.
@MainActor
final class ClaudeSectionView: NSView {
    private static let horizontalInset: CGFloat = 14
    private let sessionsLabel = NSTextField(labelWithString: "Agents")
    private let sessionsDetail = NSTextField(labelWithString: "")
    private let addButton = PillButton(symbol: "plus", title: "", accessibility: "Add web chat from clipboard")
    private let copyAllButton = PillButton(symbol: "doc.on.doc", title: "Copy all", accessibility: "Copy all agents")
    private let popOutButton = PillButton(symbol: "arrow.up.right.square", title: "", accessibility: "Open Agents window")
    let sentenceLine = SentenceLine()
    /// The most important sentence, shown in whole between the title and the buttons. Without one the place stays empty.
    var sentence: String? {
        didSet {
            sentenceLine.sentence = sentence
            needsLayout = true
        }
    }

    private let scopeTrack = NSView()
    private let cleanScopeButton = PillButton(symbol: nil, title: "Clean", accessibility: "Show clean agent list")
    private let allScopeButton = PillButton(symbol: nil, title: "All", accessibility: "Show all agents")
    private let coldFilterButton = PillButton(symbol: nil, title: "", accessibility: "Toggle cold sessions")
    private let closeColdButton = PillButton(symbol: nil, title: "", accessibility: "Close cold sessions")
    private let closeAgyButton = PillButton(symbol: nil, title: "", accessibility: "Close all agy chats")
    private let densityButton = PillButton(symbol: "rectangle.expand.vertical", title: "Details", accessibility: "Details of every agent")
    /// Red, because it reaches every column at once.
    let messageEveryoneButton = PillButton(symbol: "bubble.left.and.bubble.right", title: "Message everyone", accessibility: "Message everyone")

    /// Draws the block again after **+** or **Hide**, without asking for usage numbers.
    var onShadowChange: (@MainActor () -> Void)?
    /// Closes the menu and opens Message agents for the agent of a card.
    var onMessage: (@MainActor (AgentMailPeer) -> Void)?
    /// The same for the agents of a column, or of all of them.
    var onMessageAll: (@MainActor ([AgentMailPeer]) -> Void)?
    /// What **Read** on a card shows. Replaced by interaction checks, which must not read real mail.
    var readTexts: @Sendable (_ inbox: String?, _ questionLog: String?) -> AgentReading = { AgentReading.read(inbox: $0, questionLog: $1) }
    /// Closes the menu and opens the standalone SwiftUI Agents window.
    var onOpenWindow: (@MainActor () -> Void)?
    /// Called whenever the user toggles filter/density/expanded state so the menu controller remembers it while open.
    var onOptionsChange: (@MainActor (AgentViewOptions) -> Void)?
    /// Asked when a filter change alters the required menu width so the menu controller can rebuild cleanly in place.
    var onRequestRebuild: (@MainActor () -> Void)?
    /// Writes what **+** and **Hide** change. Replaced by interaction checks, which must not write `/tmp`.
    var updateShadow: @MainActor (@escaping (inout WebChatShadow) -> Void) -> Void = { change in
        _ = try? WebChatShadowStore().update(change)
    }
    /// What **+** reads. Replaced by interaction checks, which must not read the clipboard.
    var readClipboard: @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) }
    private var addAttempt = 0
    private var closeArmedUntil: Date?
    private var closingCold = false
    private var closeAgyArmedUntil: Date?
    private var closingAgy = false
    static var closedAgyNote: (text: String, complete: Bool, until: Date)?
    static var closedNote: (text: String, until: Date)?
    var endSessions: @MainActor ([ClaudeSession], @escaping @MainActor @Sendable ([ClaudeSession]) -> Void) -> Void = { sessions, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let ended = sessions.filter { ClaudeSessionExit.end($0) != .stillRunning }
            DispatchQueue.main.async { finished(ended) }
        }
    }
    var endAgySession: @MainActor (GeminiSession, @escaping @MainActor @Sendable (AgySessionExit.Outcome) -> Void) -> Void = { session, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = AgySessionExit.end(session)
            DispatchQueue.main.async { finished(outcome) }
        }
    }
    /// Ends every `agy` chat and the shared server. Replaced by interaction checks.
    var endAllAgy: @MainActor ([GeminiSession], @escaping @MainActor @Sendable (AgySessionExit.AllOutcome) -> Void) -> Void = { sessions, finished in
        Task { finished(await OneAtATime.largePrograms.run { AgySessionExit.endAll(sessions) }) }
    }
    var copyText: @MainActor (String) -> Void = Clipboard.copy

    private weak var sectionItem: NSMenuItem?
    private var contentItem: NSMenuItem?
    private(set) var viewOptions: AgentViewOptions
    private var model: ClaudeSectionModel
    /// How high the columns may be (`MenuFit.boardLimit`). Higher ones scroll in their own place.
    var boardLimit: CGFloat = .greatestFiniteMagnitude
    /// How far the columns are scrolled down, kept when they are built anew.
    var boardOffset: CGFloat { (contentItem?.view as? AgentsBoardScrollView)?.offset ?? 0 }

    init(
        model: ClaudeSectionModel,
        width: CGFloat = MenuBarController.menuWidth,
        options: AgentViewOptions = AgentViewOptions()
    ) {
        self.model = model
        self.viewOptions = options
        let height = model.headerBlockHeight(showsFilterBar: !model.rows.isEmpty)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        sessionsLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        sessionsLabel.textColor = Palette.primary
        sessionsDetail.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        sessionsDetail.lineBreakMode = .byTruncatingTail

        scopeTrack.wantsLayer = true
        scopeTrack.layer?.cornerRadius = 7
        scopeTrack.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        scopeTrack.layer?.borderWidth = 1
        scopeTrack.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor

        cleanScopeButton.usesSegmentStyle = true
        allScopeButton.usesSegmentStyle = true
        cleanScopeButton.onClick = { [weak self] in self?.setScope(.clean) }
        allScopeButton.onClick = { [weak self] in self?.setScope(.all) }
        cleanScopeButton.toolTip = "Every agent but the cold Claude Code sessions"
        allScopeButton.toolTip = "Every agent, cold sessions too"

        coldFilterButton.onClick = { [weak self] in
            guard let self else { return }
            self.viewOptions.includeCold.toggle()
            self.optionsChanged(mayChangeWidth: true)
        }
        coldFilterButton.toolTip = "Toggle cold Claude Code sessions"

        closeColdButton.onClick = { [weak self] in self?.closeColdClicked() }
        closeColdButton.toolTip = "Click twice: ends cold Claude sessions and copies a handoff prompt"

        closeAgyButton.onClick = { [weak self] in self?.closeAllAgyClicked() }
        closeAgyButton.toolTip = "Click twice: closes every agy chat, stops the agy server and copies the commands that reopen the chats"

        densityButton.onClick = { [weak self] in
            guard let self else { return }
            self.viewOptions.showAllDetails.toggle()
            self.optionsChanged(mayChangeWidth: false)
        }
        densityButton.toolTip = "Show or hide the details of every agent"

        messageEveryoneButton.accentTone = .coral
        messageEveryoneButton.isActive = true
        messageEveryoneButton.toolTip = "Write to every agent with a card here, in all columns, and to every chat you named. No subagent gets it"
        messageEveryoneButton.onClick = { [weak self] in
            guard let self else { return }
            self.onMessageAll?(self.model.messagePeers(in: self.model.displayedRows(for: self.viewOptions)))
        }

        addButton.toolTip = "Copy a claude.ai or gemini.google.com chat address, then click + to list that chat"
        addButton.onClick = { [weak self] in self?.addWebChat() }

        copyAllButton.toolTip = "Copy every agent, cold ones too, each with the log of their chat"
        copyAllButton.onClick = { [weak self] in
            guard let model = self?.model else { return }
            Clipboard.read({ model.copyAllText() }) { text in
                self?.copyText(text)
                self?.copyAllButton.flashSuccess("Copied \(model.rows.count)")
            }
        }

        popOutButton.toolTip = "Open Agents in a resizable window with search"
        popOutButton.onClick = { [weak self] in self?.onOpenWindow?() }

        addSubview(sessionsLabel)
        addSubview(sessionsDetail)
        addSubview(addButton)
        addSubview(copyAllButton)
        addSubview(popOutButton)
        addSubview(sentenceLine)
        scopeTrack.addSubview(cleanScopeButton)
        scopeTrack.addSubview(allScopeButton)
        addSubview(scopeTrack)
        addSubview(coldFilterButton)
        addSubview(closeColdButton)
        addSubview(closeAgyButton)
        addSubview(densityButton)
        addSubview(messageEveryoneButton)

        apply()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func add(to menu: NSMenu, options: AgentViewOptions? = nil, scrolled: CGFloat = 0) {
        if let options { viewOptions = options }
        let item = NSMenuItem.wrapping(self, width: frame.width)
        menu.addItem(item)
        sectionItem = item
        apply()
        reconcileContent()
        (contentItem?.view as? AgentsBoardScrollView)?.offset = scrolled
    }

    /// What stands below the header: the columns, or a line when the filter hides every agent.
    func buildContentView() -> NSView? {
        guard !model.rows.isEmpty else { return nil }
        let lanes = model.displayedLanes(for: viewOptions)
        guard !lanes.isEmpty else { return makeEmptyStateView() }
        let board = makeBoardView(lanes: lanes, width: frame.width)
        guard board.frame.height > boardLimit else { return board }
        let narrower = makeBoardView(lanes: lanes, width: frame.width - AgentsBoardScrollView.scrollerWidth)
        return AgentsBoardScrollView(board: narrower, width: frame.width, height: boardLimit)
    }

    /// Updates in place while header height and width stay unchanged; returns false if menu should rebuild.
    @discardableResult
    func update(_ model: ClaudeSectionModel, options: AgentViewOptions? = nil, targetWidth: CGFloat? = nil) -> Bool {
        let nextOptions = options ?? viewOptions
        if let targetWidth, targetWidth != frame.width { return false }
        let newHeight = model.headerBlockHeight(showsFilterBar: !model.rows.isEmpty)
        guard newHeight == frame.height else { return false }
        viewOptions = nextOptions
        self.model = model
        apply()
        reconcileContent()
        return true
    }

    private func setScope(_ scope: AgentViewOptions.Scope) {
        guard viewOptions.scope != scope else { return }
        viewOptions.scope = scope
        optionsChanged(mayChangeWidth: true)
    }

    private func optionsChanged(mayChangeWidth: Bool) {
        onOptionsChange?(viewOptions)
        if mayChangeWidth, let onRequestRebuild {
            onRequestRebuild()
            return
        }
        applyFilterBar()
        reconcileContent()
        needsLayout = true
    }

    private func addWebChat() {
        addAttempt += 1
        guard let url = readClipboard().flatMap(WebChatLink.canonical) else {
            let attempt = addAttempt
            addButton.setContent(symbol: nil, title: "no chat URL")
            addButton.setAccessibilityValue("No chat address on the clipboard")
            needsLayout = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.addAttempt == attempt else { return }
                self.addButton.setContent(symbol: "plus", title: "")
                self.addButton.setAccessibilityValue(nil)
                self.needsLayout = true
            }
            return
        }
        addButton.setContent(symbol: "plus", title: "")
        addButton.setAccessibilityValue(nil)
        needsLayout = true
        updateShadow { $0.add(url, now: .now) }
        onShadowChange?()
    }

    private func hideRow(_ key: String) {
        updateShadow { $0.hide(key, now: .now) }
        onShadowChange?()
    }

    private func closeColdClicked() {
        let cold = model.coldRows.compactMap(\.session)
        guard !cold.isEmpty, !closingCold else { return }
        guard let until = closeArmedUntil, until > Date() else {
            closeArmedUntil = Date().addingTimeInterval(5)
            Self.closedNote = nil
            applyFilterBar()
            needsLayout = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in
                self?.applyFilterBar()
                self?.needsLayout = true
            }
            return
        }
        closeArmedUntil = nil
        closingCold = true
        applyFilterBar()
        needsLayout = true
        let snapshot = model
        endSessions(cold) { [weak self] ended in
            let note: String
            if let prompt = snapshot.handoff(for: ended) {
                self?.copyText(prompt)
                note = "closed \(ended.count) · copied"
            } else {
                note = "still running"
            }
            ClaudeSectionView.closedNote = (note, Date().addingTimeInterval(60))
            self?.closingCold = false
            self?.applyFilterBar()
            self?.needsLayout = true
        }
    }

    private func closeAllAgyClicked() {
        let all = model.agySessions
        guard !all.isEmpty, !closingAgy else { return }
        guard let until = closeAgyArmedUntil, until > Date() else {
            closeAgyArmedUntil = Date().addingTimeInterval(5)
            Self.closedAgyNote = nil
            applyFilterBar()
            needsLayout = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in
                self?.applyFilterBar()
                self?.needsLayout = true
            }
            return
        }
        closeAgyArmedUntil = nil
        closingAgy = true
        applyFilterBar()
        needsLayout = true
        copyText(model.agyResumeCommands)
        endAllAgy(all) { [weak self] outcome in
            ClaudeSectionView.closedAgyNote = (outcome.title, outcome.isComplete, Date().addingTimeInterval(60))
            self?.closingAgy = false
            self?.apply()
            self?.needsLayout = true
        }
    }

    private func apply() {
        let turns = model.rows.map { model.status($0) }.filter { !$0.turnText.isEmpty && !$0.isHosted }.map(\.turn)
        sessionsDetail.stringValue = model.rows.isEmpty ? activeAgyNote ?? "none running" : ClaudeSessionsSnapshot.turnSummary(turns)
        sessionsDetail.toolTip = sessionsDetail.stringValue
        sessionsDetail.textColor = turns.contains(where: \.needsUser) ? Palette.amber
            : turns.contains(.working) ? Palette.blue : Palette.detail

        copyAllButton.isHidden = model.rows.isEmpty
        copyAllButton.toolTip = "Copy all \(model.rows.count) agents, cold ones too, each with the log of their chat"
        applyFilterBar()
        needsLayout = true
    }

    /// What Close all agy did, for a minute. With no agent left there is no filter bar, and the line above it says it.
    private var activeAgyNote: String? {
        Self.closedAgyNote.flatMap { $0.until > Date() ? $0.text : nil }
    }

    private func applyFilterBar() {
        let hasRows = !model.rows.isEmpty
        scopeTrack.isHidden = !hasRows
        densityButton.isHidden = !hasRows
        messageEveryoneButton.isHidden = model.messagePeers(in: model.displayedRows(for: viewOptions)).isEmpty

        cleanScopeButton.isActive = viewOptions.scope == .clean
        allScopeButton.setContent(symbol: nil, title: "All \(model.rows.count)")
        allScopeButton.isActive = viewOptions.scope == .all

        let cold = model.coldRows.count
        let inClean = viewOptions.scope == .clean

        let tucked = model.tuckedRows.count
        coldFilterButton.isHidden = !hasRows || !inClean || tucked == 0
        coldFilterButton.setContent(symbol: nil, title: "+\(tucked) cold")
        coldFilterButton.isActive = viewOptions.includeCold
        coldFilterButton.accentTone = .amber

        let asking = (closeArmedUntil ?? .distantPast) > Date()
        let activeNote = (Self.closedNote?.until ?? .distantPast) > Date() ? Self.closedNote?.text : nil
        if closingCold {
            closeColdButton.setContent(symbol: nil, title: "Closing…")
            closeColdButton.accentTone = .neutral
            closeColdButton.isActive = false
            closeColdButton.isEnabled = false
            closeColdButton.isHidden = !hasRows
        } else if asking {
            closeColdButton.setContent(symbol: nil, title: "Close \(cold) cold?")
            closeColdButton.accentTone = .amber
            closeColdButton.isActive = true
            closeColdButton.isEnabled = true
            closeColdButton.isHidden = !hasRows || cold == 0
        } else if let activeNote {
            closeColdButton.setContent(symbol: nil, title: activeNote)
            closeColdButton.accentTone = .mint
            closeColdButton.isActive = true
            closeColdButton.isEnabled = false
            closeColdButton.isHidden = !hasRows
        } else {
            closeColdButton.setContent(symbol: nil, title: "Close \(cold) cold")
            closeColdButton.accentTone = .neutral
            closeColdButton.isActive = false
            closeColdButton.isEnabled = cold > 0
            closeColdButton.isHidden = !hasRows || cold == 0
        }
        closeColdButton.setAccessibilityValue(closeColdButton.currentTitle)

        let askingAgy = (closeAgyArmedUntil ?? .distantPast) > Date()
        let agyNote = activeAgyNote
        let agyTitle = closingAgy ? "Closing…" : agyNote ?? model.closeAllAgyTitle(asking: askingAgy)
        closeAgyButton.setContent(symbol: nil, title: agyTitle)
        closeAgyButton.accentTone = askingAgy ? .amber : agyNote == nil ? .neutral : Self.closedAgyNote?.complete == true ? .mint : .amber
        closeAgyButton.isActive = askingAgy || agyNote != nil
        closeAgyButton.isEnabled = !closingAgy && agyNote == nil
        closeAgyButton.isHidden = !hasRows || (model.agySessions.isEmpty && agyNote == nil && !closingAgy)
        closeAgyButton.setAccessibilityValue(agyTitle)

        // One word, on or off: a second one for the way back read like compacting.
        densityButton.setContent(symbol: viewOptions.showAllDetails ? "checkmark" : "rectangle.expand.vertical", title: "Details")
        densityButton.setAccessibilityValue(viewOptions.showAllDetails ? "on" : "off")
        densityButton.isActive = viewOptions.showAllDetails
        densityButton.accentTone = .blue
    }

    private func reconcileContent() {
        guard let sectionItem, let menu = sectionItem.menu else { return }
        let scrolling = contentItem?.view as? AgentsBoardScrollView
        if let board = scrolling?.board ?? contentItem?.view as? AgentsBoardView,
           board.update(lanes: model.displayedLanes(for: viewOptions), model: model, options: viewOptions) {
            return
        }
        let scrolled = boardOffset
        if let contentItem { menu.removeItem(contentItem) }
        contentItem = buildContentView().map { NSMenuItem.wrapping($0, width: frame.width) }
        if let contentItem { menu.insertItem(contentItem, at: menu.index(of: sectionItem) + 1) }
        (contentItem?.view as? AgentsBoardScrollView)?.offset = scrolled
    }

    private func makeBoardView(lanes: [ClaudeSectionModel.AgentLaneGroup], width: CGFloat) -> AgentsBoardView {
        let board = AgentsBoardView(width: width, lanes: lanes, model: model) { [weak self] row, columnWidth, main in
            guard let self else { return AgentCardView(width: columnWidth) }
            return self.makeCardView(for: row, width: columnWidth, below: main)
        }
        for column in board.columns { column.onMessageAll = { [weak self] peers in self?.onMessageAll?(peers) } }
        return board
    }

    private func makeCardView(for row: AgentSessionRow, width: CGFloat, below main: String?) -> AgentCardView {
        let expanded = viewOptions.isExpanded(row.stableID)
        let card = AgentCardView(width: width)
        card.copyText = { [weak self] text in self?.copyText(text) }
        card.onHide = { [weak self] key in self?.hideRow(key) }
        card.onMessage = { [weak self] peer in self?.onMessage?(peer) }
        card.onRead = { [weak self] row in self?.readClicked(row) }
        card.onToggleExpand = { [weak self] id in
            guard let self else { return }
            self.viewOptions.toggleExpanded(id)
            self.optionsChanged(mayChangeWidth: false)
        }
        card.endSession = { [weak self] session, finished in
            guard let self else { return }
            let snapshot = self.model
            guard snapshot.rows.contains(where: { $0.session?.pid == session.pid && snapshot.isCold($0) }) else {
                self.copyText(ClaudeSessionExit.resumeCommand(session))
                self.endSessions([session]) { ended in finished(ended.isEmpty ? .stillRunning : .exited) }
                return
            }
            self.endSessions([session]) { [weak self] ended in
                if let prompt = snapshot.handoff(for: ended) { self?.copyText(prompt) }
                finished(ended.isEmpty ? .stillRunning : .exited)
            }
        }
        card.endAgySession = { [weak self] gemini, finished in
            guard let self else { return }
            self.copyText(AgySessionExit.resumeCommand(gemini))
            self.endAgySession(gemini, finished)
        }
        card.update(row, model: model, expanded: expanded, below: main, reading: viewOptions.readings[row.stableID])
        return card
    }

    /// Unfolds the card with the texts, and pressed again closes it.
    private func readClicked(_ row: AgentSessionRow) {
        let id = row.stableID
        if viewOptions.readings.removeValue(forKey: id) != nil {
            viewOptions.expandedIDs.remove(id)
            return optionsChanged(mayChangeWidth: false)
        }
        let inbox = model.inbox(row), questionLog = model.questionLog(row), readTexts = readTexts
        Task { [weak self] in
            let reading = await Task.detached(priority: .userInitiated) { readTexts(inbox, questionLog) }.value
            guard let self else { return }
            viewOptions.readings[id] = reading
            viewOptions.expandedIDs.insert(id)
            optionsChanged(mayChangeWidth: false)
        }
    }

    private func makeEmptyStateView() -> AgentEmptyStateView {
        let cold = model.tuckedRows.count
        let message = cold == 0 ? "No matching agents" : "All quiet · \(cold) cold hidden"
        return AgentEmptyStateView(width: frame.width, message: message) { [weak self] in
            self?.setScope(.all)
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inset = Self.horizontalInset
        let contentWidth = width - inset * 2
        var y = bounds.height

        y -= ClaudeSectionModel.sessionsHeaderHeight
        let buttonHeight: CGFloat = 20
        var rightX = width - inset
        let popOutWidth: CGFloat = 24
        popOutButton.frame = NSRect(x: rightX - popOutWidth, y: y + 13, width: popOutWidth, height: buttonHeight)
        rightX = popOutButton.frame.minX - 5

        if !copyAllButton.isHidden {
            let copyWidth = max(64, copyAllButton.fittingWidth)
            copyAllButton.frame = NSRect(x: rightX - copyWidth, y: y + 13, width: copyWidth, height: buttonHeight)
            rightX = copyAllButton.frame.minX - 5
        }
        let addWidth = max(24, addButton.fittingWidth)
        addButton.frame = NSRect(x: rightX - addWidth, y: y + 13, width: addWidth, height: buttonHeight)

        // The sentence stands against the buttons and leaves the line under the title its words where the menu has the room.
        // Four points more than the words measure, or a label cuts its last one.
        let beside = ceil(max(sessionsLabel.intrinsicContentSize.width, sessionsDetail.intrinsicContentSize.width)) + 4
        let sentenceLeft = sentenceLine.place(from: inset + beside + SentenceLine.gap, to: addButton.frame.minX - SentenceLine.gap,
                                              bottom: y - 1, height: ClaudeSectionModel.sessionsHeaderHeight)
        let titleRight = sentenceLine.isHidden ? addButton.frame.minX - 8 : sentenceLeft - SentenceLine.gap
        sessionsLabel.frame = NSRect(x: inset, y: y + 14, width: max(60, titleRight - inset), height: 18)
        sessionsDetail.frame = NSRect(x: inset, y: y - 1, width: sentenceLine.isHidden ? contentWidth : titleRight - inset, height: 15)

        if !scopeTrack.isHidden {
            y -= ClaudeSectionModel.filterBarHeight
            let barY = y + 3
            let cleanW = cleanScopeButton.fittingWidth
            let allW = allScopeButton.fittingWidth
            let segPad: CGFloat = 2
            let trackW = cleanW + allW + segPad * 2 + 2
            scopeTrack.frame = NSRect(x: inset, y: barY, width: trackW, height: 22)
            cleanScopeButton.frame = NSRect(x: segPad, y: segPad, width: cleanW, height: 18)
            allScopeButton.frame = NSRect(x: segPad + cleanW + 2, y: segPad, width: allW, height: 18)

            var rightBarX = width - inset
            let densityW = densityButton.fittingWidth
            densityButton.frame = NSRect(x: rightBarX - densityW, y: barY + 1, width: densityW, height: 20)
            rightBarX = densityButton.frame.minX - 5
            if !messageEveryoneButton.isHidden {
                let everyoneW = messageEveryoneButton.fittingWidth
                messageEveryoneButton.frame = NSRect(x: rightBarX - everyoneW, y: barY + 1, width: everyoneW, height: 20)
                rightBarX = messageEveryoneButton.frame.minX - 5
            }

            var chipX = scopeTrack.frame.maxX + 6
            for button in [coldFilterButton, closeColdButton, closeAgyButton] where !button.isHidden {
                let w = button.fittingWidth
                if chipX + w <= rightBarX {
                    button.frame = NSRect(x: chipX, y: barY + 1, width: w, height: 20)
                    chipX += w + 4
                } else {
                    button.frame = .zero
                }
            }
        }
    }
}

/// The columns when they are higher than the screen has room for: they scroll here, and Quit stays in sight below.
/// The scroller always shows, because nothing else says that there are more agents.
@MainActor
final class AgentsBoardScrollView: NSScrollView {
    static let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    let board: AgentsBoardView

    init(board: AgentsBoardView, width: CGFloat, height: CGFloat) {
        self.board = board
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        scrollerStyle = .legacy
        verticalScrollElasticity = .none
        documentView = board
        setAccessibilityLabel("Agents, scrolls")
        offset = 0
    }

    required init?(coder: NSCoder) { nil }

    /// macOS sets the style of the pointing device in use. An overlay scroller hides itself.
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .legacy }
    }

    /// Points from the top. The board counts from its bottom, as views do.
    var offset: CGFloat {
        get { board.frame.height - contentView.bounds.maxY }
        set {
            let hidden = max(0, board.frame.height - contentView.bounds.height)
            contentView.scroll(to: NSPoint(x: 0, y: hidden - min(max(0, newValue), hidden)))
            reflectScrolledClipView(contentView)
        }
    }
}

/// Multi-lane horizontal board grouping agents into side-by-side columns
/// (`Claude Code`, `agy`, `Renamed`, `claude.ai`, `gemini.google.com`).
@MainActor
final class AgentsBoardView: NSView {
    private static let outerHorizontalInset: CGFloat = 12
    private static let topInset: CGFloat = 2
    private static let bottomInset: CGFloat = 6

    private(set) var columns: [AgentLaneColumnView] = []
    private let columnGap: CGFloat

    init(
        width: CGFloat,
        lanes: [ClaudeSectionModel.AgentLaneGroup],
        model: ClaudeSectionModel,
        makeCard: (AgentSessionRow, CGFloat, String?) -> AgentCardView
    ) {
        let gap: CGFloat = lanes.count >= 4 ? 8 : 10
        self.columnGap = gap
        let usableW = max(120, width - Self.outerHorizontalInset * 2 - gap * CGFloat(max(0, lanes.count - 1)))
        let colW = floor(usableW / CGFloat(max(1, lanes.count)))

        let builtColumns = lanes.map { group -> AgentLaneColumnView in
            let attached = model.attachedHelpers(in: group.rows)
            let cards = group.rows.map { makeCard($0, colW, attached[$0.stableID]) }
            let column = AgentLaneColumnView(lane: group.lane, cards: cards, width: colW, activityDotColor: Self.accent(group, model: model))
            column.recipients = model.messagePeers(in: group.rows)
            return column
        }
        let maxColH = builtColumns.map(\.naturalHeight).max() ?? 48
        let totalH = maxColH + Self.topInset + Self.bottomInset
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        self.columns = builtColumns
        for col in builtColumns {
            col.frame.size.height = maxColH
            addSubview(col)
        }
    }

    required init?(coder: NSCoder) { nil }

    var allCards: [AgentCardView] {
        columns.flatMap(\.cards)
    }

    private static func accent(_ group: ClaudeSectionModel.AgentLaneGroup, model: ClaudeSectionModel) -> NSColor? {
        let turns = group.rows.map { model.status($0).turn }
        return turns.contains(where: \.needsUser) ? Palette.amber : turns.contains(.working) ? Palette.blue : nil
    }

    /// Shows new readings in the cards that are there. False when agents came, went or moved, or a
    /// card needs another height: then the board is built anew.
    func update(lanes: [ClaudeSectionModel.AgentLaneGroup], model: ClaudeSectionModel, options: AgentViewOptions) -> Bool {
        guard columns.map(\.lane) == lanes.map(\.lane),
              zip(columns, lanes).allSatisfy({ $0.cards.map(\.rowID) == $1.rows.map(\.stableID) }) else { return false }
        for (column, group) in zip(columns, lanes) {
            let attached = model.attachedHelpers(in: group.rows)
            for (card, row) in zip(column.cards, group.rows) {
                let height = card.frame.height
                card.update(row, model: model, expanded: options.isExpanded(row.stableID), below: attached[row.stableID],
                            reading: options.readings[row.stableID])
                guard card.frame.height == height else { return false }
            }
            column.setActivity(Self.accent(group, model: model))
            column.recipients = model.messagePeers(in: group.rows)
        }
        return true
    }

    override func layout() {
        super.layout()
        guard !columns.isEmpty else { return }
        let usableW = max(120, bounds.width - Self.outerHorizontalInset * 2 - columnGap * CGFloat(columns.count - 1))
        let colW = floor(usableW / CGFloat(columns.count))
        let colH = max(0, bounds.height - Self.topInset - Self.bottomInset)
        var x = Self.outerHorizontalInset
        for col in columns {
            col.frame = NSRect(x: x, y: Self.bottomInset, width: colW, height: colH)
            x += colW + columnGap
        }
    }
}

/// One vertical column (`AgentPlatformLane`) holding its own card stack.
@MainActor
final class AgentLaneColumnView: NSView {
    private static let headerHeight: CGFloat = 28
    private static let bottomPadding: CGFloat = 5

    let lane: AgentPlatformLane
    let cards: [AgentCardView]
    let naturalHeight: CGFloat

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let activityDot = NSView()
    private let countPill = NSTextField(labelWithString: "")
    let messageAllButton = PillButton(symbol: "bubble.left", title: "Message all", accessibility: "Message all")
    var onMessageAll: (@MainActor ([AgentMailPeer]) -> Void)?
    /// Whom **Message all** writes to. Without anybody it is not there.
    var recipients: [AgentMailPeer] = [] {
        didSet {
            guard messageAllButton.isHidden != recipients.isEmpty else { return }
            messageAllButton.isHidden = recipients.isEmpty
            needsLayout = true
        }
    }

    init(lane: AgentPlatformLane, cards: [AgentCardView], width: CGFloat, activityDotColor: NSColor?) {
        self.lane = lane
        self.cards = cards
        self.naturalHeight = Self.headerHeight + cards.reduce(0) { $0 + $1.frame.height } + Self.bottomPadding
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: naturalHeight))

        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.028).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(Palette.increaseContrast ? 0.18 : 0.065).cgColor

        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: lane.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        iconView.contentTintColor = Palette.secondary
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.stringValue = lane.title
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = Palette.primary.withAlphaComponent(0.92)
        titleLabel.lineBreakMode = .byTruncatingTail

        activityDot.wantsLayer = true
        activityDot.layer?.cornerRadius = 3
        setActivity(activityDotColor)

        countPill.stringValue = "\(cards.count)"
        countPill.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        countPill.alignment = .center
        countPill.textColor = Palette.secondary
        countPill.drawsBackground = false
        countPill.isBordered = false
        countPill.wantsLayer = true
        countPill.layer?.cornerRadius = 6.5
        countPill.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(activityDot)
        messageAllButton.isHidden = true
        messageAllButton.toolTip = lane == .renamed ? "Write to every chat here that you named, and to nobody else"
            : "Write to every agent with a card in this column. No subagent gets it"
        messageAllButton.setAccessibilityLabel("Message all in \(lane.title)")
        messageAllButton.onClick = { [weak self] in
            guard let self else { return }
            self.onMessageAll?(self.recipients)
        }

        addSubview(countPill)
        addSubview(messageAllButton)
        cards.forEach(addSubview)

        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(lane.title), \(cards.count) \(cards.count == 1 ? "agent" : "agents")")
    }

    required init?(coder: NSCoder) { nil }

    func setActivity(_ color: NSColor?) {
        activityDot.layer?.backgroundColor = color?.cgColor
        guard activityDot.isHidden != (color == nil) else { return }
        activityDot.isHidden = color == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let headerY = bounds.height - Self.headerHeight
        iconView.frame = NSRect(x: 10, y: headerY + 8, width: 12, height: 12)

        let countTextW = ceil((countPill.stringValue as NSString).size(withAttributes: [.font: countPill.font as Any]).width)
        let countW = max(18, countTextW + 10)
        countPill.frame = NSRect(x: bounds.width - 10 - countW, y: headerY + 7, width: countW, height: 14)

        var titleMaxX = countPill.frame.minX - 6
        if !activityDot.isHidden {
            activityDot.frame = NSRect(x: countPill.frame.minX - 11, y: headerY + 11, width: 6, height: 6)
            titleMaxX = activityDot.frame.minX - 6
        }
        if !messageAllButton.isHidden {
            let messageW = messageAllButton.fittingWidth
            messageAllButton.frame = NSRect(x: titleMaxX - messageW, y: headerY + 5, width: messageW, height: 18)
            titleMaxX = messageAllButton.frame.minX - 6
        }
        titleLabel.frame = NSRect(x: 26, y: headerY + 6, width: max(40, titleMaxX - 26), height: 16)

        var y = headerY
        for card in cards {
            let h = card.frame.height
            y -= h
            card.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
        }
    }
}

/// Modern macOS dark-mode card for one agent inside the menu.
/// Compact by default (name + status pill + harness/model pill + workspace + context% + compact cache chip);
/// clicking the card or chevron expands all metadata (aliases, full cache stats, transcript paths, actions) in place.
@MainActor
final class AgentCardView: NSView {
    private static let outerHorizontalInset: CGFloat = 6
    private static let outerVerticalInset: CGFloat = 3
    private static let cardCornerRadius: CGFloat = 10
    private static let cardLeftPadding: CGFloat = 13
    private static let cardRightPadding: CGFloat = 9
    private static let cardTopPadding: CGFloat = 7
    private static let cardBottomPadding: CGFloat = 7
    private static let topRowHeight: CGFloat = 20
    private static let subtitleHeight: CGFloat = 15
    private static let telemetryRowHeight: CGFloat = 18
    private static let alertRowHeight: CGFloat = 20
    private static let actionBarHeight: CGFloat = 22
    private static let helperIndent: CGFloat = 18

    private let cardSurface = NSView()
    private let accentBar = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let statusPill = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private let harnessPill = NSTextField(labelWithString: "")
    private let detachedPill = NSTextField(labelWithString: "")
    private let workspaceLabel = NSTextField(labelWithString: "")
    private let contextLabel = NSTextField(labelWithString: "")
    private let cacheChipLabel = NSTextField(labelWithString: "")
    private let alertLabel = NSTextField(labelWithString: "")
    private let drawerDivider = NSView()
    private var detailLabels: [NSTextField] = []
    private var detailLines: [SessionLine] = []

    let copyButton = PillButton(symbol: "doc.on.doc", title: "", accessibility: "Copy agent details")
    let drawerCopyButton = PillButton(symbol: "doc.on.doc", title: "Copy", accessibility: "Copy")
    /// Only where there is a log.
    let copyFullButton = PillButton(symbol: "doc.on.doc", title: "Copy full", accessibility: "Copy full")
    let resumeButton = PillButton(symbol: "doc.on.doc", title: "", accessibility: "Copy the command that resumes this session")
    private var resumeCommand: String?
    let exitButton = PillButton(symbol: "xmark.circle", title: "Exit", accessibility: "Exit session")
    /// Beside the title of a card, and in a row of its own among a helper's details, whose line has no room for it.
    let messageButton = PillButton(symbol: "bubble.left", title: "Message", accessibility: "Message")
    /// Left of the title, where a web chat had the number of its open mails: Alexander drew it there (2026-12-29).
    let readButton = PillButton(symbol: "envelope.open", title: "Read", accessibility: "Read")
    let hideButton = PillButton(symbol: "minus.circle", title: "Remove", accessibility: "Remove")
    private let dashedEdge = CAShapeLayer()
    private var place: AgentPlace = .unlisted

    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { updateCardChrome() } }
    private var isExpanded = false
    private(set) var rowID = ""
    private var row: AgentSessionRow?
    /// Put together only when it is copied.
    private var copied: () -> AgentCopy? = { nil }
    /// What a closed card shows, as it was last drawn.
    private struct Look: Equatable {
        let name: String, title: String?, subtitle: String?, harness: String, workspace: String?
        let place: AgentPlace, below: String?, whose: String?
        let turn: ClaudeSessionsSnapshot.Turn, state: String
        let context: String, contextTone: AgentTone
        /// The gauge moves in steps of a point, not with every second.
        let chip: CompactCacheChip?, detached: Bool?
        let alert: AgentCardAlert?, dimmed: Bool, contrast: Bool, message: String?, readable: Int
        let width: CGFloat
    }
    private var look: Look?
    /// How often the card was drawn anew, for the check.
    private(set) var drawings = 0
    private var logPath: String?
    private var contextText = ""
    private var hasSubtitle = false
    private var hasAlert = false
    private var armed: (key: String, until: Date)?
    /// What the armed **Exit** would leave behind. The button says it in the width of its whole row.
    private var exitLeaves: String?
    private var exitTakesRow = false
    private var exiting: String?
    var leftBehind: @MainActor (AgentSessionRow) -> String? = { $0.leftBehind() }

    var onToggleExpand: (@MainActor (String) -> Void)?
    var onHide: (@MainActor (String) -> Void)?
    var onMessage: (@MainActor (AgentMailPeer) -> Void)?
    var onRead: (@MainActor (AgentSessionRow) -> Void)?
    var copyText: @MainActor (String) -> Void = Clipboard.copy
    var endSession: @MainActor (ClaudeSession, @escaping @MainActor @Sendable (ClaudeSessionExit.Outcome) -> Void) -> Void = { session, finished in
        Clipboard.copy(ClaudeSessionExit.resumeCommand(session))
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = ClaudeSessionExit.end(session)
            DispatchQueue.main.async { finished(outcome) }
        }
    }
    var endAgySession: @MainActor (GeminiSession, @escaping @MainActor @Sendable (AgySessionExit.Outcome) -> Void) -> Void = { session, finished in
        Clipboard.copy(AgySessionExit.resumeCommand(session))
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = AgySessionExit.end(session)
            DispatchQueue.main.async { finished(outcome) }
        }
    }

    init(width: CGFloat = 320) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 62))

        cardSurface.wantsLayer = true
        cardSurface.layer?.cornerRadius = Self.cardCornerRadius
        cardSurface.layer?.borderWidth = 1

        accentBar.wantsLayer = true
        accentBar.layer?.cornerRadius = 1.5

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        nameLabel.textColor = Palette.primary
        nameLabel.lineBreakMode = .byTruncatingMiddle

        subtitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = Palette.secondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isHidden = true

        statusPill.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        statusPill.alignment = .center
        statusPill.drawsBackground = false
        statusPill.isBordered = false
        statusPill.wantsLayer = true
        statusPill.layer?.cornerRadius = 7.5
        statusPill.layer?.borderWidth = 0.75
        statusPill.layer?.masksToBounds = true

        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.contentTintColor = Palette.secondary

        harnessPill.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        harnessPill.alignment = .center
        harnessPill.textColor = Palette.primary.withAlphaComponent(0.86)
        harnessPill.drawsBackground = false
        harnessPill.isBordered = false
        harnessPill.wantsLayer = true
        harnessPill.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        harnessPill.layer?.cornerRadius = 5
        harnessPill.layer?.masksToBounds = true

        detachedPill.font = NSFont.systemFont(ofSize: 9, weight: .semibold)
        detachedPill.alignment = .center
        detachedPill.drawsBackground = false
        detachedPill.isBordered = false
        detachedPill.wantsLayer = true
        detachedPill.layer?.cornerRadius = 5
        detachedPill.layer?.borderWidth = 0.75
        detachedPill.layer?.masksToBounds = true
        detachedPill.isHidden = true

        workspaceLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        workspaceLabel.textColor = Palette.detail
        workspaceLabel.lineBreakMode = .byTruncatingMiddle

        contextLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        contextLabel.alignment = .right
        contextLabel.lineBreakMode = .byClipping

        cacheChipLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        cacheChipLabel.alignment = .right
        cacheChipLabel.lineBreakMode = .byClipping
        cacheChipLabel.cell?.wraps = false
        cacheChipLabel.isHidden = true

        alertLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        alertLabel.lineBreakMode = .byTruncatingTail
        alertLabel.drawsBackground = false
        alertLabel.isBordered = false
        alertLabel.wantsLayer = true
        alertLabel.layer?.cornerRadius = 6
        alertLabel.layer?.borderWidth = 0.75
        alertLabel.layer?.masksToBounds = true
        alertLabel.isHidden = true

        drawerDivider.wantsLayer = true
        drawerDivider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.09).cgColor
        drawerDivider.isHidden = true

        copyButton.isSubtle = true
        copyButton.toolTip = ClaudeSectionModel.copyHelp
        copyButton.onClick = { [weak self] in self?.copySession { $0.copyButton.flashSymbolSuccess() } }

        drawerCopyButton.toolTip = ClaudeSectionModel.copyHelp
        drawerCopyButton.onClick = { [weak self] in self?.copySession { $0.drawerCopyButton.flashSuccess("Copied") } }
        copyFullButton.toolTip = ClaudeSectionModel.copyFullHelp
        copyFullButton.onClick = { [weak self] in self?.copySession(full: true) { $0.copyFullButton.flashSuccess("Copied") } }
        resumeButton.showsWhatIsCut = true
        resumeButton.onClick = { [weak self] in
            guard let self, let command = self.resumeCommand else { return }
            self.copyText(command)
            self.resumeButton.flashSuccess("Copied: paste it in a terminal")
        }
        exitButton.onClick = { [weak self] in self?.exitClicked() }
        messageButton.onClick = { [weak self] in
            guard let self, let peer = self.row?.messagePeer else { return }
            self.onMessage?(peer)
        }
        readButton.accentTone = .blue
        readButton.toolTip = "Read the question to you and the mail that waits for this agent. The agent still gets their mail"
        readButton.onClick = { [weak self] in
            guard let self, let row = self.row else { return }
            self.onRead?(row)
        }
        hideButton.onClick = { [weak self] in self?.hideClicked() }
        dashedEdge.fillColor = nil
        dashedEdge.lineWidth = 1
        dashedEdge.lineDashPattern = [5, 4]

        addSubview(cardSurface)
        cardSurface.layer?.addSublayer(dashedEdge)
        cardSurface.addSubview(accentBar)
        cardSurface.addSubview(nameLabel)
        cardSurface.addSubview(subtitleLabel)
        cardSurface.addSubview(copyButton)
        cardSurface.addSubview(statusPill)
        cardSurface.addSubview(chevronView)
        cardSurface.addSubview(harnessPill)
        cardSurface.addSubview(detachedPill)
        cardSurface.addSubview(workspaceLabel)
        cardSurface.addSubview(contextLabel)
        cardSurface.addSubview(cacheChipLabel)
        cardSurface.addSubview(alertLabel)
        cardSurface.addSubview(drawerDivider)
        cardSurface.addSubview(drawerCopyButton)
        cardSurface.addSubview(resumeButton)
        cardSurface.addSubview(copyFullButton)
        cardSurface.addSubview(exitButton)
        cardSurface.addSubview(hideButton)
        cardSurface.addSubview(messageButton)
        cardSurface.addSubview(readButton)

        let click = NSClickGestureRecognizer(target: self, action: #selector(cardClicked))
        click.delegate = self
        addGestureRecognizer(click)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Press to expand or collapse agent details")
        updateCardChrome()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private func updateCardChrome() {
        let highContrast = Palette.increaseContrast
        let fillAlpha: CGFloat = hovered ? 0.095 : isExpanded ? 0.075 : 0.055
        let borderAlpha: CGFloat = highContrast ? (hovered ? 0.45 : 0.28) : (hovered || isExpanded ? 0.17 : 0.09)
        let edge = NSColor.white.withAlphaComponent(borderAlpha).cgColor
        // Only a main agent is a card. A helper is a line, an agent without a name a dashed frame.
        switch place {
        case .main:
            cardSurface.layer?.backgroundColor = NSColor.white.withAlphaComponent(fillAlpha).cgColor
            cardSurface.layer?.borderColor = edge
        case .helper:
            cardSurface.layer?.backgroundColor = NSColor.white.withAlphaComponent(hovered ? 0.05 : 0).cgColor
            cardSurface.layer?.borderColor = NSColor.clear.cgColor
        case .unlisted:
            cardSurface.layer?.backgroundColor = NSColor.clear.cgColor
            cardSurface.layer?.borderColor = NSColor.clear.cgColor
        }
        dashedEdge.isHidden = place != .unlisted
        dashedEdge.strokeColor = NSColor.white.withAlphaComponent(highContrast ? 0.6 : 0.3).cgColor
    }

    @objc func cardClicked() {
        guard let row else { return }
        onToggleExpand?(row.stableID)
    }

    private func copySession(full: Bool = false, then answer: @escaping @MainActor (AgentCardView) -> Void) {
        guard let agent = copied() else { return }
        // The menu may have drawn the card anew before the log is read.
        Clipboard.read({ agent.text(full: full) }) { [copyText, weak self] text in
            copyText(text)
            if let self { answer(self) }
        }
    }

    private func hideClicked() {
        guard let key = row?.shadowKey else { return }
        onHide?(key)
    }

    private var exitKey: String? { row?.exitKey }

    private func exitClicked() {
        guard let row, let key = exitKey else { return }
        guard let armed, armed.key == key, armed.until > Date() else {
            armed = (key, Date().addingTimeInterval(5))
            exitLeaves = leftBehind(row)
            showExitState(key: key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.1) { [weak self] in
                guard let self, let armed = self.armed, armed.until <= Date() else { return }
                self.armed = nil
                if self.exitKey == armed.key { self.showExitState(key: armed.key) }
            }
            return
        }
        self.armed = nil
        exiting = key
        showExitState(key: key)
        switch row.subject {
        case .claude(let session, _):
            endSession(session) { [weak self] outcome in
                guard let self, self.exiting == key, self.exitKey == key else { return }
                self.exiting = nil
                self.exitButton.isEnabled = true
                self.exitButton.setContent(symbol: nil, title: outcome == .stillRunning ? "Still running" : "Exited")
                self.exitButton.isActive = false
                self.needsLayout = true
            }
        case .antigravity(let gemini, _):
            endAgySession(gemini) { [weak self] outcome in
                guard let self, self.exiting == key, self.exitKey == key else { return }
                self.exiting = nil
                self.exitButton.isEnabled = true
                self.exitButton.setContent(symbol: nil, title: outcome.title)
                self.exitButton.isActive = false
                self.needsLayout = true
            }
        default:
            exiting = nil
            exitButton.isEnabled = true
        }
    }

    private func showExitState(key: String) {
        let leaving = exiting == key
        let asking = armed?.key == key && (armed?.until ?? .distantPast) > Date()
        exitButton.setContent(symbol: leaving ? nil : "xmark.circle",
                              title: leaving ? "Exiting…" : asking ? ["Exit?", exitLeaves].compactMap(\.self).joined(separator: " ") : "Exit")
        exitButton.showsWhatIsCut = asking
        exitTakesRow = asking && exitLeaves != nil
        drawerCopyButton.isHidden = !isExpanded || exitTakesRow
        copyFullButton.isHidden = !isExpanded || exitTakesRow || logPath == nil
        exitButton.accentTone = asking ? .amber : .coral
        exitButton.isActive = asking
        exitButton.isEnabled = !leaving
        needsLayout = true
    }

    private var buttons: [PillButton] { [copyButton, readButton, messageButton, drawerCopyButton, copyFullButton, resumeButton, exitButton, hideButton] }

    override func accessibilityChildren() -> [Any]? { buttons.filter { !$0.isHidden } }

    override func accessibilityPerformPress() -> Bool {
        guard let row else { return false }
        if onToggleExpand != nil {
            onToggleExpand?(row.stableID)
        } else {
            copySession { $0.copyButton.flashSymbolSuccess() }
        }
        return true
    }

    override func accessibilityValue() -> Any? {
        guard let row else { return nil }
        var parts = [statusWord, subtitleLabel.isHidden ? "" : subtitleLabel.stringValue, row.context].filter { !$0.isEmpty }
        switch row.subject {
        case .claude(let session, _):
            // A card says it in its second line, a helper has none.
            if subtitleLabel.isHidden, session.status == .waiting, let reason = session.waitingFor, !reason.isEmpty { parts.append(reason) }
        case .antigravity, .geminiWeb, .webChat, .hosted, .peerOnly:
            break
        }
        if !contextText.isEmpty { parts.append(contextText) }
        if !alertLabel.isHidden { parts.append(alertLabel.stringValue) }
        if isExpanded {
            parts += detailLines.map {
                $0.plain.replacingOccurrences(of: "●", with: "warm")
                    .replacingOccurrences(of: "○ ", with: "")
                    .replacingOccurrences(of: "[▓░]+ ", with: "", options: .regularExpression)
            }
        } else if !cacheChipLabel.isHidden {
            parts.append(cacheChipLabel.stringValue)
        }
        return parts.joined(separator: "\n")
    }

    private var chevronPointsDown: Bool?

    private func look(_ row: AgentSessionRow, model: ClaudeSectionModel, status: AgentRowStatus, below main: String?) -> Look {
        let context = model.compactContext(row)
        var chip = model.compactCacheChip(row)
        if let shown = chip, case .gauge(let share) = shown.kind {
            chip = CompactCacheChip(kind: .gauge((share * 36).rounded() / 36), text: shown.text, tone: shown.tone)
        }
        return Look(name: model.boardName(row), title: model.chatTitle(row), subtitle: model.cardSubtitle(row, countsMail: model.readable(row) == 0),
                    harness: row.harnessBadge,
                    workspace: row.shortWorkspace, place: model.place(row), below: main, whose: model.lead(row, below: main).whose, turn: status.turn, state: status.boardText,
                    context: context.text, contextTone: context.tone, chip: chip, detached: row.isDetachedSurface ? model.isDetachedCold(row) : nil,
                    alert: model.cardAlert(row), dimmed: isDimmed(row, model: model), contrast: Palette.increaseContrast,
                    message: row.messagePeer?.messagingName, readable: model.readable(row), width: frame.width)
    }

    private func isDimmed(_ row: AgentSessionRow, model: ClaudeSectionModel) -> Bool {
        guard let session = row.session, model.autoFix[session.pid] != nil, case .closed? = model.autoFixState(session) else { return false }
        return true
    }

    /// - Parameter main: The name of the main agent that a helper stands below.
    /// - Parameter reading: What **Read** shows among the details of an open card.
    func update(_ row: AgentSessionRow, model: ClaudeSectionModel, expanded: Bool, below main: String? = nil, reading: AgentReading? = nil) {
        self.row = row
        self.rowID = row.stableID
        self.place = model.place(row)
        self.isExpanded = expanded
        self.copied = { model.agentCopy(for: row) }
        self.logPath = model.primaryTranscriptPath(for: row)
        self.contextText = model.contextText(row)

        let status = model.status(row)
        let turn = status.turn
        // A reading changes one or two agents; the other cards look as before and keep their layers. An open one is
        // always filled again, because its details count seconds.
        let now = expanded ? nil : look(row, model: model, status: status, below: main)
        if let now, now == look { return }
        look = now
        drawings += 1
        let accentColor: NSColor = switch turn {
        case .working: Palette.blue
        case .needsYou, .asksYou: Palette.amber
        case .done: Palette.mint
        case .terminalClosed: Palette.coral
        case .open, .unknown: Palette.secondary
        }

        accentBar.layer?.backgroundColor = (turn == .open || turn == .unknown)
            ? Palette.secondary.withAlphaComponent(0.45).cgColor
            : accentColor.cgColor

        let helper = place.isHelper
        let lead = model.lead(row, below: main)
        nameLabel.stringValue = (helper ? lead.mark + " " : "") + model.boardName(row)
        nameLabel.font = NSFont.systemFont(ofSize: helper ? 11 : 12.5, weight: helper ? .medium : .semibold)
        nameLabel.textColor = place == .unlisted ? Palette.secondary : helper ? Palette.primary.withAlphaComponent(0.85) : Palette.primary
        if helper, let beside = model.helperSubtitle(row, below: main) {
            let oneLine = NSMutableParagraphStyle()
            oneLine.lineBreakMode = .byTruncatingTail
            let line = NSMutableAttributedString(string: nameLabel.stringValue, attributes: [.font: nameLabel.font as Any, .foregroundColor: nameLabel.textColor as Any])
            line.append(NSAttributedString(string: "  " + beside, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: Palette.secondary]))
            line.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: line.length))
            nameLabel.attributedStringValue = line
        }
        nameLabel.lineBreakMode = helper ? .byTruncatingTail : .byTruncatingMiddle
        accentBar.isHidden = helper

        statusPill.stringValue = status.boardText
        statusWord = [status.boardWord, helper ? model.workingSubagents(row) : nil].compactMap(\.self).joined(separator: ", ")
        statusPill.textColor = accentColor
        statusPill.layer?.backgroundColor = helper ? NSColor.clear.cgColor
            : accentColor.withAlphaComponent(Palette.increaseContrast ? 0.24 : 0.14).cgColor
        statusPill.layer?.borderColor = helper ? NSColor.clear.cgColor
            : accentColor.withAlphaComponent(Palette.increaseContrast ? 0.55 : 0.30).cgColor

        if chevronPointsDown != expanded {
            chevronPointsDown = expanded
            chevronView.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: expanded ? "Collapse" : "Expand")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold))
        }

        let readable = helper ? 0 : model.readable(row)
        readButton.isHidden = helper || readable == 0 && reading == nil
        readButton.setContent(symbol: "envelope.open", title: readable == 0 ? "Read" : "Read \(readable)")
        readButton.isActive = reading != nil
        readButton.setAccessibilityLabel("Read \(readable) of \(model.boardName(row))")
        if !helper, let subtitle = model.cardSubtitle(row, countsMail: readButton.isHidden) {
            subtitleLabel.stringValue = subtitle
            subtitleLabel.isHidden = false
            hasSubtitle = true
        } else {
            subtitleLabel.stringValue = ""
            subtitleLabel.isHidden = true
            hasSubtitle = false
        }

        messageButton.isHidden = row.messagePeer == nil || helper && !expanded
        messageButton.setAccessibilityLabel("Message @\(row.messagePeer?.messagingName ?? "")")

        harnessPill.stringValue = row.harnessBadge
        if row.isDetachedSurface {
            let cold = model.isDetachedCold(row)
            detachedPill.stringValue = "detached"
            detachedPill.textColor = cold ? Palette.amber : Palette.secondary
            detachedPill.layer?.backgroundColor = (cold ? Palette.amber : NSColor.white).withAlphaComponent(cold ? 0.14 : 0.06).cgColor
            detachedPill.layer?.borderColor = (cold ? Palette.amber : NSColor.white).withAlphaComponent(cold ? 0.32 : 0.12).cgColor
            detachedPill.isHidden = false
        } else {
            detachedPill.isHidden = true
        }

        // A helper has one line; what more there is stands in the details.
        let isCard = !helper
        harnessPill.isHidden = !isCard
        if !isCard { detachedPill.isHidden = true }
        copyButton.isHidden = !isCard
        workspaceLabel.stringValue = row.shortWorkspace ?? ""
        workspaceLabel.isHidden = !isCard || (row.shortWorkspace ?? "").isEmpty

        let ctx = model.compactContext(row)
        contextLabel.stringValue = ctx.text
        contextLabel.textColor = ctx.tone == .neutral ? Palette.detail : ctx.tone.color
        contextLabel.isHidden = !isCard || ctx.text.isEmpty

        if isCard, let chip = model.compactCacheChip(row) {
            let chipColor = chip.tone.color
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            let attr = NSMutableAttributedString()
            switch chip.kind {
            case .gauge(let fraction):
                let gauge = SessionLine.gauge(fraction, color: chipColor, font: font)
                attr.append(NSAttributedString(attachment: gauge))
                attr.append(NSAttributedString(string: " \(chip.text)", attributes: [.font: font, .foregroundColor: chipColor]))
            case .dot(let symbol):
                attr.append(NSAttributedString(string: "\(symbol) \(chip.text)", attributes: [.font: font, .foregroundColor: chipColor]))
            case .pill:
                attr.append(NSAttributedString(string: chip.text, attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold), .foregroundColor: chipColor]))
            }
            cacheChipLabel.attributedStringValue = attr
            cacheChipLabel.isHidden = false
        } else {
            cacheChipLabel.stringValue = ""
            cacheChipLabel.isHidden = true
        }

        if isCard, let alert = model.cardAlert(row) {
            let alertColor = alert.tone.color
            alertLabel.stringValue = "  \(alert.text)  "
            alertLabel.textColor = alertColor
            alertLabel.layer?.backgroundColor = alertColor.withAlphaComponent(Palette.increaseContrast ? 0.22 : 0.12).cgColor
            alertLabel.layer?.borderColor = alertColor.withAlphaComponent(Palette.increaseContrast ? 0.50 : 0.28).cgColor
            alertLabel.isHidden = false
            hasAlert = true
        } else {
            alertLabel.stringValue = ""
            alertLabel.isHidden = true
            hasAlert = false
        }

        alphaValue = isDimmed(row, model: model) ? (Palette.increaseContrast ? 0.78 : 0.62) : 1

        let innerWidth = max(120, frame.width - Self.outerHorizontalInset * 2 - Self.cardLeftPadding - Self.cardRightPadding)
        if expanded {
            var lines: [SessionLine] = []
            if let ws = row.fullWorkspace {
                let meta: String
                switch row.subject {
                case .claude(let session, _): meta = "\(ws) · pid \(session.pid)"
                case .antigravity(let gemini, _):
                    meta = [ws, gemini.processText].compactMap(\.self).joined(separator: " · ")
                default: meta = ws
                }
                lines.append(SessionLine(meta, Palette.detail))
            }
            lines += model.detailLines(row, width: innerWidth)
            for index in lines.indices {
                let textWidth = (lines[index].plain as NSString).size(withAttributes: [.font: ClaudeSectionModel.detailFont]).width
                lines[index].rows = textWidth > innerWidth - 4 ? 2 : 1
            }
            detailLines = (reading.map { Self.lines($0, width: innerWidth) } ?? []) + lines
        } else {
            detailLines = []
        }

        while detailLabels.count < detailLines.count {
            let label = NSTextField(labelWithString: "")
            label.maximumNumberOfLines = 2
            label.cell?.wraps = true
            label.cell?.truncatesLastVisibleLine = true
            cardSurface.addSubview(label)
            detailLabels.append(label)
        }
        while detailLabels.count > detailLines.count {
            detailLabels.removeLast().removeFromSuperview()
        }
        for (label, line) in zip(detailLabels, detailLines) {
            label.maximumNumberOfLines = max(2, line.rows)
            label.attributedStringValue = line.attributed(ClaudeSectionModel.detailFont)
            label.toolTip = line.plain
            label.setAccessibilityValue(line.plain)
            label.isHidden = !expanded
        }

        drawerDivider.isHidden = !expanded
        drawerCopyButton.isHidden = !expanded
        resumeCommand = model.resumeCommand(row)
        resumeButton.isHidden = !expanded || resumeCommand == nil
        resumeButton.setContent(symbol: "doc.on.doc", title: resumeCommand ?? "")
        resumeButton.toolTip = resumeCommand.map { "Copy: \($0)" }
        copyFullButton.isHidden = !expanded || logPath == nil

        if expanded, let key = exitKey {
            exitButton.isHidden = false
            exitButton.toolTip = key.hasPrefix("agy:")
                ? "Click twice: copies the command that opens this agy chat again, then closes the window, and mail wakes them no more"
                : "Click twice: copies the command that resumes this session, then sends SIGINT"
            showExitState(key: key)
        } else {
            exitButton.isHidden = true
        }
        hideButton.isHidden = !expanded || row.shadowKey == nil
        hideButton.toolTip = "Takes this chat off the list. The chat goes on, and + adds it again"

        setAccessibilityLabel(helper ? ["Helper", model.boardName(row), lead.whose].compactMap(\.self).joined(separator: " ") : model.boardName(row))
        setAccessibilityRole(.button)
        setAccessibilityHelp("Press to expand or collapse agent details")
        setAccessibilityExpanded(expanded)

        frame.size.height = computedHeight()
        updateCardChrome()
        needsLayout = true
    }

    /// A text takes as many rows as it needs, up to this many. The tooltip has the rest.
    private static let readRows = 14

    private static func lines(_ reading: AgentReading, width: CGFloat) -> [SessionLine] {
        guard !reading.parts.isEmpty else { return [SessionLine("Nothing waits here any more", Palette.secondary)] }
        var lines: [SessionLine] = []
        for part in reading.parts {
            lines.append(SessionLine(part.head, Palette.secondary))
            var text = SessionLine(part.text, Palette.primary)
            // Four points less than the label has, because its cell keeps two on each side.
            let needed = (part.text as NSString).boundingRect(
                with: NSSize(width: width - 4, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: ClaudeSectionModel.detailFont]).height
            let one = ("X" as NSString).size(withAttributes: [.font: ClaudeSectionModel.detailFont]).height
            text.rows = min(readRows, max(1, Int((needed / one).rounded(.up))))
            lines.append(text)
        }
        if reading.more > 0 { lines.append(SessionLine("\(reading.more) more in Messages", Palette.secondary)) }
        return lines
    }

    /// The state as it is spoken, without the mark, and for a helper how many subagents work. A card says that in its second line.
    private var statusWord = ""

    /// The row under the name, with the title and **Message**. A helper has none.
    private var titleRowHeight: CGFloat {
        if place.isHelper { return 0 }
        return messageButton.isHidden && readButton.isHidden ? (hasSubtitle ? Self.subtitleHeight + 1 : 0) : Self.subtitleHeight + 4
    }

    private func computedHeight() -> CGFloat {
        var h = Self.cardTopPadding + Self.topRowHeight + 4 + Self.telemetryRowHeight + Self.cardBottomPadding
        if place.isHelper { h = Self.topRowHeight + 2 }
        h += titleRowHeight
        if hasAlert { h += Self.alertRowHeight + 5 }
        if isExpanded {
            h += 6 + 1 + 6
            h += CGFloat(detailLines.reduce(0) { $0 + $1.rows }) * ClaudeSectionModel.detailLineHeight
            h += 8 + Self.actionBarHeight
            if !resumeButton.isHidden { h += 6 + Self.actionBarHeight }
            if place.isHelper, !messageButton.isHidden { h += 6 + Self.actionBarHeight }
        }
        return h + Self.outerVerticalInset * 2
    }

    override func layout() {
        super.layout()
        let helper = place.isHelper
        var cardFrame = bounds.insetBy(dx: Self.outerHorizontalInset, dy: Self.outerVerticalInset)
        if helper {
            cardFrame.origin.x += Self.helperIndent
            cardFrame.size.width -= Self.helperIndent
        }
        cardSurface.frame = cardFrame
        dashedEdge.frame = cardSurface.bounds
        dashedEdge.path = CGPath(roundedRect: cardSurface.bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Self.cardCornerRadius,
                                 cornerHeight: Self.cardCornerRadius, transform: nil)
        let cardW = cardFrame.width
        let cardH = cardFrame.height
        accentBar.frame = NSRect(x: 4, y: 8, width: 3, height: max(12, cardH - 16))

        let leftX = Self.cardLeftPadding
        let rightEdge = cardW - Self.cardRightPadding
        let innerW = max(0, rightEdge - leftX)

        var y = cardH - (helper ? 1 : Self.cardTopPadding) - Self.topRowHeight
        let chevronW: CGFloat = 13
        chevronView.frame = NSRect(x: rightEdge - chevronW, y: y + 3, width: chevronW, height: 14)

        let statusTextW = ceil((statusPill.stringValue as NSString).size(withAttributes: [.font: statusPill.font as Any]).width)
        let statusW = statusTextW + 16
        statusPill.frame = NSRect(x: chevronView.frame.minX - 4 - statusW, y: y + 2, width: statusW, height: 16)

        let copyW: CGFloat = 20
        copyButton.frame = NSRect(x: statusPill.frame.minX - 3 - copyW, y: y + 1, width: copyW, height: 18)

        let nameEnd = copyButton.isHidden ? statusPill.frame.minX : copyButton.frame.minX
        nameLabel.frame = NSRect(x: helper ? 4 : leftX, y: y + 1, width: max(36, nameEnd - (helper ? 4 : leftX) - 5), height: 18)
        // An address is cut only when it does not fit a little smaller either.
        if !helper {
            for size in [12.5, 12, 11.5, 11, 10.5] as [CGFloat] {
                let font = NSFont.systemFont(ofSize: size, weight: .semibold)
                nameLabel.font = font
                if ceil((nameLabel.stringValue as NSString).size(withAttributes: [.font: font]).width) + 4 <= nameLabel.frame.width { break }
            }
        }
        y -= titleRowHeight
        var titleEnd = rightEdge
        if !helper, !messageButton.isHidden {
            let width = messageButton.fittingWidth
            messageButton.frame = NSRect(x: rightEdge - width, y: y, width: width, height: 18)
            titleEnd = messageButton.frame.minX - 6
        }
        var titleStart = leftX
        if !readButton.isHidden {
            readButton.frame = NSRect(x: leftX, y: y, width: readButton.fittingWidth, height: 18)
            titleStart = readButton.frame.maxX + 6
        }
        if hasSubtitle {
            subtitleLabel.frame = NSRect(x: titleStart, y: y + (messageButton.isHidden && readButton.isHidden ? 0 : 2),
                                         width: max(0, titleEnd - titleStart), height: Self.subtitleHeight)
        }

        if !helper { y -= (4 + Self.telemetryRowHeight) }
        var rightCursor = rightEdge
        if !cacheChipLabel.isHidden {
            let measured = ceil(cacheChipLabel.attributedStringValue.size().width) + 6
            let chipW = max(measured, ceil(cacheChipLabel.intrinsicContentSize.width) + 4)
            cacheChipLabel.frame = NSRect(x: rightCursor - chipW, y: y + 1, width: chipW, height: 16)
            rightCursor = cacheChipLabel.frame.minX - 5
        }
        if !contextLabel.isHidden {
            let ctxTextW = ceil((contextLabel.stringValue as NSString).size(withAttributes: [.font: contextLabel.font as Any]).width) + 6
            contextLabel.frame = NSRect(x: rightCursor - ctxTextW, y: y + 1, width: ctxTextW, height: 16)
            rightCursor = contextLabel.frame.minX - 5
        }

        var leftCursor = leftX
        let harnessTextW = ceil((harnessPill.stringValue as NSString).size(withAttributes: [.font: harnessPill.font as Any]).width)
        let harnessW = min(harnessTextW + 12, max(36, rightCursor - leftCursor))
        harnessPill.frame = NSRect(x: leftCursor, y: y + 1, width: harnessW, height: 16)
        leftCursor = harnessPill.frame.maxX + 4

        if !detachedPill.isHidden {
            let detTextW = ceil((detachedPill.stringValue as NSString).size(withAttributes: [.font: detachedPill.font as Any]).width)
            let detW = detTextW + 12
            if leftCursor + detW <= rightCursor {
                detachedPill.frame = NSRect(x: leftCursor, y: y + 1, width: detW, height: 16)
                leftCursor = detachedPill.frame.maxX + 4
            } else {
                detachedPill.frame = .zero
            }
        }
        if !workspaceLabel.isHidden {
            let wsW = max(0, rightCursor - leftCursor)
            workspaceLabel.frame = NSRect(x: leftCursor, y: y + 1, width: wsW, height: 16)
        }

        if hasAlert {
            y -= (5 + Self.alertRowHeight)
            let alertW = min(innerW, ceil(alertLabel.intrinsicContentSize.width) + 6)
            alertLabel.frame = NSRect(x: leftX, y: y + 1, width: alertW, height: 18)
        }

        if isExpanded {
            y -= 7
            drawerDivider.frame = NSRect(x: leftX, y: y, width: innerW, height: 1)
            y -= 6
            for (label, line) in zip(detailLabels, detailLines) {
                let lineH = CGFloat(line.rows) * ClaudeSectionModel.detailLineHeight
                y -= lineH
                label.frame = NSRect(x: leftX + line.indent, y: y, width: max(0, innerW - line.indent), height: lineH)
            }
            y -= (8 + Self.actionBarHeight)
            if !resumeButton.isHidden {
                resumeButton.frame = NSRect(x: leftX, y: y, width: innerW, height: Self.actionBarHeight)
                y -= (6 + Self.actionBarHeight)
            }
            if helper, !messageButton.isHidden {
                messageButton.frame = NSRect(x: leftX, y: y, width: innerW, height: Self.actionBarHeight)
                y -= (6 + Self.actionBarHeight)
            }
            var actionLeft = leftX
            let copyBtnW = max(56, drawerCopyButton.fittingWidth)
            drawerCopyButton.frame = NSRect(x: actionLeft, y: y, width: copyBtnW, height: Self.actionBarHeight)
            actionLeft = drawerCopyButton.frame.maxX + 6

            if !copyFullButton.isHidden {
                copyFullButton.frame = NSRect(x: actionLeft, y: y, width: max(72, copyFullButton.fittingWidth), height: Self.actionBarHeight)
            }
            if !exitButton.isHidden {
                let exitW = exitTakesRow ? innerW : max(52, exitButton.fittingWidth)
                exitButton.frame = NSRect(x: rightEdge - exitW, y: y, width: exitW, height: Self.actionBarHeight)
            }
            if !hideButton.isHidden {
                let hideW = max(74, hideButton.fittingWidth)
                hideButton.frame = NSRect(x: rightEdge - hideW, y: y, width: hideW, height: Self.actionBarHeight)
            }
        }
    }
}

extension AgentCardView: NSGestureRecognizerDelegate {
    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        let point = cardSurface.convert(event.locationInWindow, from: nil)
        return !buttons.contains { !$0.isHidden && $0.frame.contains(point) }
    }
}

/// Clean empty-state card when Clean filter hides all agents (for example only active detached workers exist).
@MainActor
final class AgentEmptyStateView: NSView {
    private let cardSurface = NSView()
    private let label = NSTextField(labelWithString: "")
    private let showAllButton = PillButton(symbol: nil, title: "Show all", accessibility: "Show all agents")

    init(width: CGFloat, message: String, onShowAll: @escaping @MainActor () -> Void) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 48))
        cardSurface.wantsLayer = true
        cardSurface.layer?.cornerRadius = 10
        cardSurface.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.045).cgColor
        cardSurface.layer?.borderWidth = 1
        cardSurface.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor

        label.stringValue = message
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = Palette.secondary
        label.lineBreakMode = .byTruncatingTail

        showAllButton.accentTone = .blue
        showAllButton.isActive = true
        showAllButton.onClick = onShowAll

        addSubview(cardSurface)
        cardSurface.addSubview(label)
        cardSurface.addSubview(showAllButton)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let card = bounds.insetBy(dx: 12, dy: 4)
        cardSurface.frame = card
        let btnW = max(58, showAllButton.fittingWidth)
        showAllButton.frame = NSRect(x: card.width - 10 - btnW, y: (card.height - 20) / 2, width: btnW, height: 20)
        label.frame = NSRect(x: 12, y: (card.height - 16) / 2, width: max(0, showAllButton.frame.minX - 18), height: 16)
    }
}

/// Crisp capsule button with optional SF Symbol, hover state, active highlight, and brief success flash.
@MainActor
final class PillButton: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { updateAppearance() } }
    private var pressed = false { didSet { updateAppearance() } }
    private var flashGeneration = 0
    private var savedSymbol: String?
    private var savedTitle = ""
    private var showingSuccess = false

    var onClick: (@MainActor () -> Void)?
    var isEnabled = true { didSet { updateAppearance() } }
    var isActive = false { didSet { updateAppearance() } }
    var isSubtle = false { didSet { updateAppearance() } }
    var usesSegmentStyle = false { didSet { updateAppearance() } }
    var accentTone: AgentTone = .neutral { didSet { updateAppearance() } }
    var currentTitle: String { titleLabel.stringValue }
    /// For a title that may be longer than the button, so that a cut one does not look complete.
    var showsWhatIsCut = false { didSet { titleLabel.lineBreakMode = showsWhatIsCut ? .byTruncatingMiddle : .byClipping } }

    init(symbol: String?, title: String, accessibility: String) {
        self.savedSymbol = symbol
        self.savedTitle = title
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        iconView.imageScaling = .scaleProportionallyDown
        titleLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byClipping
        titleLabel.cell?.wraps = false

        addSubview(iconView)
        addSubview(titleLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibility)
        setAccessibilityChildren([])
        applyContent(symbol: symbol, title: title)
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setContent(symbol: String?, title: String) {
        savedSymbol = symbol
        savedTitle = title
        guard !showingSuccess else { return }
        applyContent(symbol: symbol, title: title)
        needsLayout = true
    }

    /// The symbol that is shown: the same one set again would be drawn again.
    private var shownSymbol: String?

    private func applyContent(symbol: String?, title: String) {
        if let symbol, !symbol.isEmpty, symbol == shownSymbol {
            iconView.isHidden = false
        } else if let symbol, !symbol.isEmpty {
            shownSymbol = symbol
            let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            iconView.isHidden = false
        } else {
            shownSymbol = nil
            iconView.image = nil
            iconView.isHidden = true
        }
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
        titleLabel.isHidden = title.isEmpty
    }

    func flashSuccess(_ text: String) {
        flashGeneration += 1
        let gen = flashGeneration
        showingSuccess = true
        applyContent(symbol: "checkmark", title: text)
        updateAppearance()
        needsLayout = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.flashGeneration == gen else { return }
            self.showingSuccess = false
            self.applyContent(symbol: self.savedSymbol, title: self.savedTitle)
            self.updateAppearance()
            self.needsLayout = true
        }
    }

    func flashSymbolSuccess() {
        flashGeneration += 1
        let gen = flashGeneration
        showingSuccess = true
        applyContent(symbol: "checkmark", title: "")
        updateAppearance()
        needsLayout = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.flashGeneration == gen else { return }
            self.showingSuccess = false
            self.applyContent(symbol: self.savedSymbol, title: self.savedTitle)
            self.updateAppearance()
            self.needsLayout = true
        }
    }

    private var rawTextWidth: CGFloat {
        guard !titleLabel.isHidden else { return 0 }
        let font = titleLabel.font ?? NSFont.systemFont(ofSize: 10, weight: .semibold)
        return ceil((titleLabel.stringValue as NSString).size(withAttributes: [.font: font]).width)
    }

    var fittingWidth: CGFloat {
        let iconW: CGFloat = iconView.isHidden ? 0 : 11
        let textW = rawTextWidth
        let gap: CGFloat = (!iconView.isHidden && !titleLabel.isHidden) ? 4 : 0
        let sidePad: CGFloat = titleLabel.isHidden ? 10 : 14
        return iconW + gap + textW + sidePad
    }

    func press() {
        guard isEnabled else { return }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, onClick != nil else { return false }
        press()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside && isEnabled { press() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
    }

    private func updateAppearance() {
        layer?.cornerRadius = usesSegmentStyle ? 5.5 : 6
        if showingSuccess {
            layer?.backgroundColor = Palette.mint.withAlphaComponent(0.20).cgColor
            iconView.contentTintColor = Palette.mint
            titleLabel.textColor = Palette.mint
            return
        }
        let tint: NSColor
        let bg: NSColor
        if usesSegmentStyle {
            if isActive {
                tint = Palette.primary
                bg = NSColor.white.withAlphaComponent(pressed ? 0.24 : 0.16)
            } else {
                tint = hovered ? Palette.primary : Palette.secondary
                bg = hovered ? NSColor.white.withAlphaComponent(0.06) : .clear
            }
        } else if isActive {
            let accent = accentTone == .neutral ? Palette.primary : accentTone.color
            tint = accent
            bg = accent.withAlphaComponent(pressed ? 0.28 : hovered ? 0.22 : 0.16)
        } else if isSubtle {
            tint = hovered ? Palette.primary : Palette.secondary
            bg = pressed ? NSColor.white.withAlphaComponent(0.18)
                : hovered ? NSColor.white.withAlphaComponent(0.11) : .clear
        } else {
            tint = (accentTone == .coral && hovered) ? Palette.coral : (hovered ? Palette.primary : Palette.secondary)
            bg = pressed ? NSColor.white.withAlphaComponent(0.20)
                : hovered ? NSColor.white.withAlphaComponent(0.14) : NSColor.white.withAlphaComponent(0.08)
        }
        layer?.backgroundColor = bg.cgColor
        iconView.contentTintColor = isEnabled ? tint : tint.withAlphaComponent(0.45)
        titleLabel.textColor = isEnabled ? tint : tint.withAlphaComponent(0.45)
    }

    override func layout() {
        super.layout()
        let hasIcon = !iconView.isHidden
        let hasTitle = !titleLabel.isHidden
        let iconSize: CGFloat = 11
        let rawW = rawTextWidth
        // A label that shows what is cut needs 8 points beside its text; with 6 it cut one that had room.
        let fieldW = hasTitle ? rawW + 8 : 0
        let gap: CGFloat = (hasIcon && hasTitle) ? 3 : 0
        let contentW = (hasIcon ? iconSize : 0) + gap + rawW
        var x = max(4, floor((bounds.width - contentW) / 2))
        if hasIcon {
            iconView.frame = NSRect(x: x, y: floor((bounds.height - iconSize) / 2), width: iconSize, height: iconSize)
            x += iconSize + gap
        }
        if hasTitle {
            titleLabel.frame = NSRect(x: x - 4, y: floor((bounds.height - 14) / 2), width: max(0, min(fieldW, bounds.width - x)), height: 14)
        }
    }
}

/// Clickable copy caption in the Claude header and MCP sections.
@MainActor
final class FlashLabel: NSView {
    private let label: NSTextField
    var onClick: (@MainActor () -> Void)?

    init(text: String) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        label.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        label.textColor = Palette.secondary
        label.alignment = .center
        label.drawsBackground = true
        label.backgroundColor = Palette.track
        label.wantsLayer = true
        label.layer?.cornerRadius = 9
        label.layer?.masksToBounds = true
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        setAccessibilityChildren([])
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        label.frame = bounds
    }

    func setText(_ text: String) {
        label.stringValue = text
    }

    var fittingWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 14 }

    @objc private func clicked() {
        onClick?()
        flash(self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard onClick != nil else { return false }
        clicked()
        return true
    }
}

/// 150 ms background pulse as the only copy confirmation: no alert, no sound.
@MainActor
func flash(_ view: NSView) {
    view.wantsLayer = true
    let highlight = Palette.primary.withAlphaComponent(0.22).cgColor
    let pulse = CABasicAnimation(keyPath: "backgroundColor")
    pulse.fromValue = highlight
    pulse.toValue = NSColor.clear.cgColor
    pulse.duration = 0.15
    view.layer?.add(pulse, forKey: "flash")
}

enum Clipboard {
    /// Replaces the pasteboard contents. Goes through the general pasteboard
    /// on purpose so clipboard managers such as Maccy record it.
    @MainActor
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// False in the checks, which look at what was copied right after the click.
    @MainActor static var readsAside = true

    /// For a text that is put together out of logs, of which one can have more than 100 MB: the menu stays usable meanwhile.
    @MainActor
    static func read(_ text: @escaping @Sendable () -> String, then take: @escaping @MainActor @Sendable (String) -> Void) {
        guard readsAside else { return take(text()) }
        DispatchQueue.global(qos: .userInitiated).async {
            let text = text()
            DispatchQueue.main.async { take(text) }
        }
    }
}
