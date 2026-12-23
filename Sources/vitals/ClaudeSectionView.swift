import AppKit
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class ClaudeSectionView: NSView {
    private static let horizontalInset: CGFloat = 16
    private let contentWidth: CGFloat
    private let sectionLabel = NSTextField(labelWithString: "Claude")
    private let statusBadge = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let sessionsLabel = NSTextField(labelWithString: "Agents")
    private let sessionsDetail = NSTextField(labelWithString: "")
    private let copyAllLabel = FlashLabel(text: "Copy all")
    private let addLabel = FlashLabel(text: "+")
    private let refreshLabel = FlashLabel(text: "Refresh")
    /// Asks for fresh usage numbers and sessions. The caption says when they were last read.
    var onRefresh: (@MainActor () -> Void)?
    /// Draws the block again after **+** or **×**, without asking for usage numbers.
    var onShadowChange: (@MainActor () -> Void)?
    /// Writes what **+** and **×** change. Replaced by the interaction checks, which must not write `/tmp`.
    var updateShadow: @MainActor (@escaping (inout WebChatShadow) -> Void) -> Void = { change in
        _ = try? WebChatShadowStore().update(change)
    }
    /// What **+** reads. Replaced by the interaction checks, which must not read the clipboard.
    var readClipboard: @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) }
    /// Counts **+** clicks, so a rejection's caption is reset only by its own timer.
    private var addAttempt = 0
    private let moreButton = NSButton(title: "", target: nil, action: nil)
    private let closeColdButton = NSButton(title: "", target: nil, action: nil)
    /// "or close" was clicked once: until when a second click ends the cold sessions.
    private var closeArmedUntil: Date?
    private var closingCold = false
    /// What the last close did, shown in the button's place for a minute, also in the view that
    /// replaces this one when the list changes.
    static var closedNote: (text: String, until: Date)?
    /// Ends the sessions and reports the ones that are gone. Replaced by the interaction checks,
    /// which must not signal a process.
    var endSessions: @MainActor ([ClaudeSession], @escaping @MainActor @Sendable ([ClaudeSession]) -> Void) -> Void = { sessions, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let ended = sessions.filter { ClaudeSessionExit.end($0) != .stillRunning }
            DispatchQueue.main.async { finished(ended) }
        }
    }
    /// Ends a standalone `agy` session. Replaced by interaction checks so tests never signal a process.
    var endAgySession: @MainActor (GeminiSession, @escaping @MainActor @Sendable (AgySessionExit.Outcome) -> Void) -> Void = { session, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = AgySessionExit.end(session)
            DispatchQueue.main.async { finished(outcome) }
        }
    }
    private var usageRows: [MetricBarView] = []
    private var sessionRows: [ClaudeSessionRowView] = []
    private weak var sectionItem: NSMenuItem?
    private var remainingItems: [NSMenuItem] = []
    private(set) var sessionsExpanded = false
    private var details: [[SessionLine]]
    private var model: ClaudeSectionModel
    /// Replaced by interaction checks so clipboard tests never touch the user's pasteboard.
    var copyText: @MainActor (String) -> Void = Clipboard.copy

    init(model: ClaudeSectionModel, width: CGFloat = 352) {
        self.model = model
        let contentWidth = width - Self.horizontalInset * 2
        self.contentWidth = contentWidth
        details = model.visibleSessions.map { model.detailLines($0, width: contentWidth) }
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: model.height(with: details)))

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

        sessionsLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        sessionsLabel.textColor = Palette.primary
        sessionsDetail.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        sessionsDetail.lineBreakMode = .byTruncatingTail

        moreButton.isBordered = false
        moreButton.alignment = .left
        moreButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        moreButton.contentTintColor = Palette.secondary
        moreButton.target = self
        moreButton.action = #selector(toggleRemainingSessions)

        closeColdButton.isBordered = false
        closeColdButton.alignment = .left
        closeColdButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        closeColdButton.target = self
        closeColdButton.action = #selector(closeColdClicked)
        closeColdButton.setAccessibilityLabel("Close cold sessions")

        copyAllLabel.toolTip = "Copy every agent, including hidden ones"
        copyAllLabel.setAccessibilityLabel("Copy all agents")
        addLabel.toolTip = "Copy a claude.ai or gemini.google.com chat address, then click + to list that chat"
        addLabel.setAccessibilityLabel("Add web chat from clipboard")
        addLabel.onClick = { [weak self] in self?.addWebChat() }
        copyAllLabel.onClick = { [weak self] in
            guard let self else { return }
            self.copyText(self.model.copyAllText())
        }

        addSubview(sectionLabel)
        addSubview(statusBadge)
        addSubview(messageLabel)
        addSubview(sessionsLabel)
        addSubview(sessionsDetail)
        refreshLabel.setAccessibilityLabel("Refresh usage")
        refreshLabel.onClick = { [weak self] in self?.onRefresh?() }
        addSubview(copyAllLabel)
        addSubview(addLabel)
        addSubview(refreshLabel)
        addSubview(moreButton)
        addSubview(closeColdButton)
        rebuildRows()
        apply()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// "Refresh · 1m ago": the small button in the block's header, in place of a menu row.
    func setRefreshHint(_ hint: String) {
        refreshLabel.setText("Refresh · \(hint)")
        refreshLabel.setAccessibilityValue(hint)
        needsLayout = true
    }

    func add(to menu: NSMenu, expanded: Bool) {
        let item = NSMenuItem.wrapping(self, width: frame.width)
        menu.addItem(item)
        sectionItem = item
        sessionsExpanded = expanded
        updateRemainingSessions()
    }

    @objc private func toggleRemainingSessions() {
        sessionsExpanded.toggle()
        updateRemainingSessions()
    }

    /// **+**: lists the chat whose claude.ai or Gemini Web address is on the clipboard, and shows it
    /// again if **×** hid it today. Anything else leaves the list as it is and says so on the button.
    private func addWebChat() {
        addAttempt += 1
        guard let url = readClipboard().flatMap(WebChatLink.canonical) else {
            let attempt = addAttempt
            addLabel.setText("no chat address")
            addLabel.setAccessibilityValue("No chat address on the clipboard")
            needsLayout = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.addAttempt == attempt else { return }
                self.addLabel.setText("+")
                self.addLabel.setAccessibilityValue(nil)
                self.needsLayout = true
            }
            return
        }
        addLabel.setText("+")
        addLabel.setAccessibilityValue(nil)
        needsLayout = true
        updateShadow { $0.add(url, now: .now) }
        onShadowChange?()
    }

    /// **×** on a visible or a folded row.
    private func hideRow(_ key: String) {
        updateShadow { $0.hide(key, now: .now) }
        onShadowChange?()
    }

    private func updateRemainingSessions() {
        let count = model.hiddenSessionCount
        moreButton.isHidden = count == 0
        moreButton.title = sessionsExpanded ? "Show fewer sessions"
            : "Show \(count) more \(count == 1 ? "session" : "sessions")"
        moreButton.setAccessibilityExpanded(sessionsExpanded)
        updateCloseCold()

        guard let sectionItem, let menu = sectionItem.menu else { return }
        let remainingCount = sessionsExpanded ? count : 0
        while remainingItems.count > remainingCount {
            menu.removeItem(remainingItems.removeLast())
        }
        guard remainingCount > 0 else { return }

        // Each additional session is its own menu item so AppKit can scroll a long list.
        let firstIndex = menu.index(of: sectionItem) + 1
        for (offset, session) in model.foldedSessions.enumerated() {
            let lines = model.detailLines(session, width: contentWidth)
            let height = ClaudeSectionModel.rowHeight(lines)
            if offset < remainingItems.count, let row = remainingItems[offset].view as? ClaudeSessionRowView,
               row.frame.height == height {
                row.update(session, model: model, lines: lines)
                continue
            }
            let row = ClaudeSessionRowView(horizontalInset: Self.horizontalInset)
            row.copyText = { [weak self] text in self?.copyText(text) }
            row.onHide = { [weak self] key in self?.hideRow(key) }
            // Exit on a cold session leaves the handoff prompt on the clipboard, not only the way back.
            row.endSession = { [weak self] session, finished in
                guard let self else { return }
                let model = self.model
                guard model.rows.contains(where: { $0.session?.pid == session.pid && model.isCold($0) }) else {
                    self.copyText(ClaudeSessionExit.resumeCommand(session))
                    self.endSessions([session]) { ended in finished(ended.isEmpty ? .stillRunning : .exited) }
                    return
                }
                self.endSessions([session]) { [weak self] ended in
                    if let prompt = model.handoff(for: ended) { self?.copyText(prompt) }
                    finished(ended.isEmpty ? .stillRunning : .exited)
                }
            }
            row.endAgySession = { [weak self] gemini, finished in
                guard let self else { return }
                self.copyText(AgySessionExit.resumeCommand(gemini))
                self.endAgySession(gemini, finished)
            }
            row.frame.size.height = height
            row.update(session, model: model, lines: lines)
            let item = NSMenuItem.wrapping(row, width: frame.width)
            if offset < remainingItems.count {
                menu.removeItem(remainingItems[offset])
                remainingItems[offset] = item
            } else {
                remainingItems.append(item)
            }
            menu.insertItem(item, at: firstIndex + offset)
        }
    }

    /// "or close n cold" beside "Show n more sessions": the first click asks, the second within
    /// five seconds ends the cold sessions and copies the handoff prompt.
    private func updateCloseCold() {
        let cold = model.coldRows.count
        let asking = (closeArmedUntil ?? .distantPast) > Date()
        if closingCold {
            closeColdButton.title = "closing…"
        } else if asking {
            closeColdButton.title = "close \(cold) cold \(cold == 1 ? "session" : "sessions")?"
        } else if let note = Self.closedNote, note.until > Date() {
            closeColdButton.title = note.text
        } else {
            closeColdButton.title = "or close \(cold) cold"
        }
        let showsNote = !closingCold && !asking && (Self.closedNote?.until ?? .distantPast) > Date()
        closeColdButton.isHidden = model.hiddenSessionCount == 0 || (cold == 0 && !showsNote && !closingCold)
        closeColdButton.isEnabled = cold > 0 && !closingCold
        closeColdButton.contentTintColor = asking ? Palette.amber : Palette.secondary
        closeColdButton.setAccessibilityValue(closeColdButton.title)
        needsLayout = true
    }

    @objc private func closeColdClicked() {
        let cold = model.coldRows.compactMap(\.session)
        guard !cold.isEmpty, !closingCold else { return }
        guard let until = closeArmedUntil, until > Date() else {
            closeArmedUntil = Date().addingTimeInterval(5)
            Self.closedNote = nil
            updateCloseCold()
            return
        }
        closeArmedUntil = nil
        closingCold = true
        updateCloseCold()
        // The names and log files as they are now: the list forgets a session once it is gone.
        let model = model
        endSessions(cold) { [weak self] ended in
            let note: String
            if let prompt = model.handoff(for: ended) {
                self?.copyText(prompt)
                note = "closed \(ended.count) · prompt copied"
            } else {
                note = "still running"
            }
            ClaudeSectionView.closedNote = (note, Date().addingTimeInterval(60))
            self?.closingCold = false
            self?.updateCloseCold()
        }
    }

    /// A menu item cannot resize in place. Measure the new detail lines once
    /// and reuse them for both drawing and layout.
    @discardableResult
    func update(_ model: ClaudeSectionModel) -> Bool {
        let details = model.visibleSessions.map { model.detailLines($0, width: contentWidth) }
        guard model.usageBars.count == usageRows.count,
              details.count == sessionRows.count,
              model.height(with: details) == frame.height else { return false }
        self.model = model
        self.details = details
        apply()
        return true
    }

    private func rebuildRows() {
        usageRows.forEach { $0.removeFromSuperview() }
        sessionRows.forEach { $0.removeFromSuperview() }
        usageRows = model.usageBars.map { _ in MetricBarView() }
        sessionRows = model.visibleSessions.map { _ in
            let row = ClaudeSessionRowView()
            row.copyText = { [weak self] text in self?.copyText(text) }
            row.onHide = { [weak self] key in self?.hideRow(key) }
            row.endAgySession = { [weak self] gemini, finished in
                guard let self else { return }
                self.copyText(AgySessionExit.resumeCommand(gemini))
                self.endAgySession(gemini, finished)
            }
            return row
        }
        usageRows.forEach(addSubview)
        sessionRows.forEach(addSubview)
    }

    private func apply() {
        let health = model.telemetry.health
        let color: NSColor
        switch health.level {
        case .operational: color = Palette.mint
        case .degraded: color = Palette.amber
        case .outage: color = Palette.coral
        case .unavailable: color = Palette.secondary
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

        // Hosted and added chats have no turn to report, so they stay out of the turn counts.
        let turns = model.rows.map { model.status($0) }.filter { !$0.turnText.isEmpty && !$0.isHosted }.map(\.turn)
        let counts = Dictionary(grouping: turns, by: { $0 })
        sessionsDetail.stringValue = model.rows.isEmpty ? "none running" : ClaudeSessionsSnapshot.Turn.summaryOrder.compactMap { turn in
            counts[turn].map { "\($0.count) \(turn.rawValue)" }
        }.joined(separator: " · ")
        sessionsDetail.toolTip = sessionsDetail.stringValue
        sessionsDetail.textColor = turns.contains(where: \.needsUser) ? Palette.amber
            : turns.contains(.working) ? Palette.blue : Palette.detail
        copyAllLabel.isHidden = model.rows.isEmpty
        for (index, session) in model.visibleSessions.enumerated() {
            sessionRows[index].update(session, model: model, lines: details[index])
        }
        updateRemainingSessions()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inset = Self.horizontalInset
        let contentWidth = width - inset * 2
        var y = bounds.height - ClaudeSectionModel.headerHeight

        sectionLabel.frame = NSRect(x: inset, y: y + 5, width: contentWidth - 108, height: 20)
        let statusWidth = statusBadge.intrinsicContentSize.width + 14
        statusBadge.frame = NSRect(x: width - inset - statusWidth, y: y + 6, width: statusWidth, height: 16)
        let refreshWidth = min(refreshLabel.fittingWidth, max(0, statusBadge.frame.minX - inset - 70))
        refreshLabel.frame = NSRect(x: statusBadge.frame.minX - 8 - refreshWidth, y: y + 5, width: refreshWidth, height: 18)

        if !messageLabel.isHidden {
            y -= ClaudeSectionModel.messageHeight
            messageLabel.frame = NSRect(x: inset, y: y + 5, width: contentWidth, height: 16)
        }
        for row in usageRows {
            y -= ClaudeSectionModel.usageRowHeight
            row.frame = NSRect(x: inset, y: y, width: contentWidth, height: ClaudeSectionModel.usageRowHeight)
        }

        y -= ClaudeSectionModel.sessionsHeaderHeight
        let copyWidth: CGFloat = 58
        let addWidth = max(22, addLabel.fittingWidth)
        sessionsLabel.frame = NSRect(x: inset, y: y + 15, width: contentWidth - copyWidth - addWidth - 14, height: 18)
        sessionsDetail.frame = NSRect(x: inset, y: y, width: contentWidth, height: 15)
        copyAllLabel.frame = NSRect(x: width - inset - copyWidth, y: y + 15, width: copyWidth, height: 18)
        addLabel.frame = NSRect(x: copyAllLabel.frame.minX - 6 - addWidth, y: y + 15, width: addWidth, height: 18)

        for (row, lines) in zip(sessionRows, details) {
            let height = ClaudeSectionModel.rowHeight(lines)
            y -= height
            row.frame = NSRect(x: inset, y: y, width: contentWidth, height: height)
        }
        if model.hiddenSessionCount > 0 {
            y -= ClaudeSectionModel.moreHeight
            let moreWidth = min(ceil(moreButton.intrinsicContentSize.width) + 4, contentWidth)
            moreButton.frame = NSRect(x: inset, y: y, width: moreWidth, height: ClaudeSectionModel.moreHeight)
            closeColdButton.frame = NSRect(x: inset + moreWidth + 6, y: y, width: max(0, contentWidth - moreWidth - 6),
                                           height: ClaudeSectionModel.moreHeight)
        }
    }
}

@MainActor
final class ClaudeSessionRowView: NSView {
    private let horizontalInset: CGFloat
    private let nameLabel = NSTextField(labelWithString: "")
    private let turnLabel = NSTextField(labelWithString: "")
    private let marker = NSTextField(labelWithString: "")
    private let cwdLabel = NSTextField(labelWithString: "")
    private let burnLabel = NSTextField(labelWithString: "")
    private var lineLabels: [NSTextField] = []
    private var lines: [SessionLine] = []
    private var row: AgentSessionRow?
    private var copiedText = ""
    private var burn: SessionBurn?
    let exitButton = NSButton(title: "Exit", target: nil, action: nil)
    /// Hides a hosted, Gemini Web or added chat for the rest of the day (``AgentSessionRow/shadowKey``).
    let hideButton = NSButton(title: "×", target: nil, action: nil)
    var onHide: (@MainActor (String) -> Void)?
    /// The session whose Exit was clicked once, and until when a second click ends it.
    private var armed: (key: String, until: Date)?
    private var exiting: String?
    /// Replaced by the interaction checks, which must neither signal a process nor take the clipboard.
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

    init(horizontalInset: CGFloat = 0) {
        self.horizontalInset = horizontalInset
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: ClaudeSectionModel.sessionRowHeight))

        wantsLayer = true
        layer?.cornerRadius = 5
        let click = NSClickGestureRecognizer(target: self, action: #selector(copySession))
        click.delegate = self
        addGestureRecognizer(click)
        exitButton.bezelStyle = .inline
        exitButton.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        exitButton.target = self
        exitButton.action = #selector(exitClicked)
        exitButton.toolTip = "Click twice: copies the command that resumes this session, then sends SIGINT"
        exitButton.isHidden = true
        hideButton.bezelStyle = .inline
        hideButton.font = NSFont.systemFont(ofSize: 11, weight: .bold)
        hideButton.target = self
        hideButton.action = #selector(hideClicked)
        hideButton.toolTip = "Hide this chat until tomorrow or until the Mac restarts; + shows an added one again"
        hideButton.setAccessibilityLabel("Hide for today")
        hideButton.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityChildren([exitButton, hideButton])
        setAccessibilityHelp("Press to copy the session and its details")

        // The messaging name is the row's largest text, in its turn's color.
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = Palette.primary
        nameLabel.lineBreakMode = .byTruncatingMiddle
        turnLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        turnLabel.alignment = .right

        marker.font = NSFont.systemFont(ofSize: 9, weight: .bold)
        marker.alignment = .center
        marker.drawsBackground = true
        marker.wantsLayer = true
        marker.layer?.cornerRadius = 7
        marker.layer?.masksToBounds = true
        marker.isHidden = true

        cwdLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        cwdLabel.lineBreakMode = .byTruncatingMiddle

        burnLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        burnLabel.alignment = .right

        addSubview(nameLabel)
        addSubview(turnLabel)
        addSubview(marker)
        addSubview(cwdLabel)
        addSubview(burnLabel)
        addSubview(exitButton)
        addSubview(hideButton)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    @objc private func copySession() {
        guard row != nil, !copiedText.isEmpty else { return }
        copyText(copiedText)
        flash(self)
    }

    @objc private func hideClicked() {
        guard let key = row?.shadowKey else { return }
        onHide?(key)
    }

    private var exitKey: String? {
        guard let row else { return nil }
        switch row.subject {
        case .claude(let session, _) where session.kind == "interactive":
            return "claude:\(session.sessionId)"
        case .antigravity(let gemini, _) where gemini.pid != nil && !gemini.isSharedServer:
            return "agy:\(gemini.sessionId)"
        default:
            return nil
        }
    }

    /// The first click asks, the second within five seconds ends the session.
    @objc private func exitClicked() {
        guard let row, let key = exitKey else { return }
        guard let armed, armed.key == key, armed.until > Date() else {
            armed = (key, Date().addingTimeInterval(5))
            showExitState(key: key)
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
                self.exitButton.title = outcome == .stillRunning ? "Still running" : "Exited"
                self.needsLayout = true
            }
        case .antigravity(let gemini, _):
            endAgySession(gemini) { [weak self] outcome in
                guard let self, self.exiting == key, self.exitKey == key else { return }
                self.exiting = nil
                self.exitButton.isEnabled = true
                self.exitButton.title = outcome == .stillRunning ? "Still running" : "Exited"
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
        exitButton.title = leaving ? "Exiting" : asking ? "Exit?" : "Exit"
        exitButton.contentTintColor = asking ? Palette.amber : Palette.secondary
        exitButton.isEnabled = !leaving
        needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool {
        guard row != nil else { return false }
        copySession()
        return true
    }

    override func accessibilityValue() -> Any? {
        guard let row else { return nil }
        let spokenLines = lines.map {
            $0.plain.replacingOccurrences(of: "●", with: "warm")
                .replacingOccurrences(of: "○ ", with: "")
                .replacingOccurrences(of: "[▓░]+ ", with: "", options: .regularExpression)
        }
        var summary = [turnLabel.stringValue, row.context].filter { !$0.isEmpty }
        switch row.subject {
        case .claude(let session, _):
            if session.status == .waiting, let reason = session.waitingFor, !reason.isEmpty { summary.append(reason) }
            if let burn { summary.append(burn.long) }
        case .antigravity(let gemini, _):
            if !gemini.shortBurn.isEmpty { summary.append(gemini.shortBurn) }
        case .geminiWeb, .webChat, .hosted, .peerOnly:
            break
        }
        if !marker.isHidden { summary.append(marker.stringValue) }
        return (summary + spokenLines).joined(separator: "\n")
    }

    func update(_ row: AgentSessionRow, model: ClaudeSectionModel, lines: [SessionLine]) {
        let session = row.session
        let burn = session.flatMap { model.burns[$0.pid] }
        self.row = row
        copiedText = model.copyText(for: row)
        self.lines = lines
        self.burn = burn
        // The turn, not the session's age: working, needs you (a prompt blocks
        // it), asks you (the turn ended on a question) or done.
        let status = model.status(row)
        let turn = status.turn
        let color: NSColor
        switch turn {
        case .working: color = Palette.blue
        case .needsYou, .asksYou: color = Palette.amber
        case .done: color = Palette.mint
        case .open: color = Palette.secondary
        case .terminalClosed: color = Palette.coral
        case .unknown: color = Palette.secondary
        }
        nameLabel.stringValue = row.primary(title: model.title(row))
        nameLabel.textColor = (turn == .unknown || turn == .open) ? Palette.primary : color
        cwdLabel.stringValue = row.context
        cwdLabel.textColor = Palette.detail
        turnLabel.stringValue = status.turnText
        turnLabel.textColor = color
        switch row.subject {
        case .claude:
            burnLabel.stringValue = burn?.short ?? ""
        case .antigravity(let gemini, _):
            burnLabel.stringValue = gemini.shortBurn
        case .geminiWeb(let gemini):
            if gemini.isActiveTab {
                burnLabel.stringValue = "active"
            } else if let at = gemini.lastActiveAt {
                let age = Format.age(since: at, now: model.now)
                burnLabel.stringValue = age == "just now" ? age : "\(age) ago"
            } else {
                burnLabel.stringValue = ""
            }
        case .webChat(let link):
            let age = Format.age(since: link.addedAt, now: model.now)
            burnLabel.stringValue = age == "just now" ? "added" : "added \(age) ago"
        case .hosted(let peer):
            if let at = peer.lastCallAt {
                let age = Format.age(since: at, now: model.now)
                burnLabel.stringValue = age == "just now" ? age : "\(age) ago"
            } else {
                burnLabel.stringValue = ""
            }
        case .peerOnly:
            burnLabel.stringValue = ""
        }
        burnLabel.textColor = Palette.detail

        if let session, let fix = model.autoFix[session.pid], let state = model.autoFixState(session) {
            let stateColor = Palette.autoFix(state)
            marker.stringValue = AutoFix.marker(fix.pr)
            marker.textColor = stateColor
            marker.backgroundColor = stateColor.withAlphaComponent(Palette.increaseContrast ? 0.32 : 0.15)
            marker.layer?.borderWidth = Palette.increaseContrast ? 1 : 0
            marker.layer?.borderColor = stateColor.cgColor
            marker.toolTip = "Auto-fix: the desktop app wakes this session on CI failures, merge conflicts and review comments. State: \(state.label)"
            marker.isHidden = false
            if case .closed = state {
                alphaValue = Palette.increaseContrast ? 0.75 : 0.55
            } else {
                alphaValue = 1
            }
        } else {
            marker.isHidden = true
            alphaValue = 1
        }

        while lineLabels.count < lines.count {
            let label = NSTextField(labelWithString: "")
            label.maximumNumberOfLines = 2
            label.cell?.wraps = true
            label.cell?.truncatesLastVisibleLine = true
            addSubview(label)
            lineLabels.append(label)
        }
        while lineLabels.count > lines.count {
            lineLabels.removeLast().removeFromSuperview()
        }
        for (label, line) in zip(lineLabels, lines) {
            label.attributedStringValue = line.attributed(ClaudeSectionModel.detailFont)
            label.toolTip = line.plain
            // A drawn gauge is an attachment character; VoiceOver reads the text it stands for.
            label.setAccessibilityValue(line.plain)
        }

        toolTip = (model.tooltipLines(for: row) + ["Click to copy"]).joined(separator: "\n")
        setAccessibilityLabel(nameLabel.stringValue)
        if let key = exitKey {
            exitButton.isHidden = false
            exitButton.toolTip = key.hasPrefix("agy:")
                ? "Click twice: copies the command that resumes this agy chat, then sends SIGINT"
                : "Click twice: copies the command that resumes this session, then sends SIGINT"
            showExitState(key: key)
        } else {
            exitButton.isHidden = true
        }
        hideButton.isHidden = row.shadowKey == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let content = bounds.insetBy(dx: horizontalInset, dy: 0)
        let width = content.width
        let top = bounds.height - ClaudeSectionModel.sessionRowHeight
        let gap: CGFloat = 8
        let turnWidth = ceil(turnLabel.intrinsicContentSize.width) + 4
        var nameEnd = content.maxX - turnWidth
        if !exitButton.isHidden {
            let buttonWidth = ceil(exitButton.intrinsicContentSize.width) + 4
            exitButton.frame = NSRect(x: nameEnd - 4 - buttonWidth, y: top + 15, width: buttonWidth, height: 16)
            nameEnd = exitButton.frame.minX
        }
        if !hideButton.isHidden {
            let buttonWidth = max(18, ceil(hideButton.intrinsicContentSize.width) + 4)
            hideButton.frame = NSRect(x: nameEnd - 4 - buttonWidth, y: top + 15, width: buttonWidth, height: 16)
            nameEnd = hideButton.frame.minX
        }
        nameLabel.frame = NSRect(x: content.minX, y: top + 14, width: max(0, nameEnd - content.minX - gap), height: 18)
        turnLabel.frame = NSRect(x: content.maxX - turnWidth, y: top + 15, width: turnWidth, height: 16)

        var cwdX: CGFloat = 0
        if !marker.isHidden {
            let markerWidth = min(ceil(marker.intrinsicContentSize.width) + 8, width / 3)
            marker.frame = NSRect(x: content.minX, y: top + 1, width: markerWidth, height: 14)
            cwdX = markerWidth + 4
        }
        cwdLabel.frame = NSRect(
            x: content.minX + cwdX,
            y: top,
            width: max(0, width - cwdX - burnLabel.intrinsicContentSize.width - 4 - gap),
            height: 15
        )
        let burnWidth = ceil(burnLabel.intrinsicContentSize.width) + 4
        burnLabel.frame = NSRect(x: content.maxX - burnWidth, y: top, width: burnWidth, height: 15)
        var y = top
        for (label, line) in zip(lineLabels, lines) {
            let height = CGFloat(line.rows) * ClaudeSectionModel.detailLineHeight
            y -= height
            let x = line.indent
            label.frame = NSRect(x: content.minX + x, y: y + 1, width: max(0, width - x), height: height)
        }
    }
}

extension ClaudeSessionRowView: NSGestureRecognizerDelegate {
    /// A click on Exit is the button's alone; elsewhere it copies the row.
    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        return (exitButton.isHidden || !exitButton.frame.contains(point))
            && (hideButton.isHidden || !hideButton.frame.contains(point))
    }
}

/// Clickable copy caption in the Claude and MCP sections.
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

    /// The caption changes with the state it reports; the accessibility label stays the action's name.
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
}
