import AppKit
import CoreServices
import os
import VitalsClaude
import VitalsCore
import VitalsKernel
import VitalsMCP

@MainActor
enum MenuInteractionChecks {
    static func run() throws {
        AccessoryApplication.shared()
        Clipboard.readsAside = false
        let snapshot = processSnapshot()
        try checkPlacement(snapshot)
        try checkMembers(snapshot)
        try checkProcessTitles(snapshot)
        try checkSessions()
        try checkColdSessions()
        try checkAgentRows()
        try checkGeminiAgentRows()
        try checkTranscriptsMenu()
        try checkReadingMemory()
        try checkRegistryEvents()
        try checkFirstRunBurn()
        try checkServersAndTools()
        try XClipsPanelChecks.run()
        try MailQueueButtonChecks.run()
        try CanariesPanelChecks.run()
    }

    private static func checkPlacement(_ snapshot: Snapshot) throws {
        for (grade, tint) in [(PlacementGrade.good, Palette.mint), (PlacementGrade.fair, Palette.amber)] {
            let neutral = PlacementPanel.readoutColors(for: grade, reduceMotion: true)
            let colored = PlacementPanel.readoutColors(for: grade, reduceMotion: false)
            guard neutral.ink == NSColor.labelColor, neutral.surface == NSColor.windowBackgroundColor,
                  colored.ink == NSColor.black, colored.surface == tint else {
                throw CommandError.failure("Placement lost its readable foreground or verdict background for \(grade).")
            }
        }
        try checkLauncher()
        try checkListWindow()
    }

    /// Names come from the mail roster only, a helper is never a card, an agent without an address says
    /// so, and Clean leaves out the cold Claude sessions.
    private static func checkColdSessions() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let telemetry = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .operational, label: "SAMPLE", detail: ""),
                                                usage: .unavailable("usage not read in the check"), capturedAt: now)
        let model = SessionsPreview.samples(now: now, telemetry: telemetry)
        let cleanRows = model.displayedRows(for: AgentViewOptions())
        let allRows = model.displayedRows(for: AgentViewOptions(scope: .all))
        let nobody = "Not in the mail list"
        let clean = cleanRows.map(model.boardName)
        guard model.coldRows.map({ $0.session?.name }) == ["Review notes"],
              clean == ["@localOrchestrator-01", "@localWorker-02", "@localWorker-10", "@nightly-analyzer", "@localOrchestrator-21", "@example-build",
                        "@neon-skill-check", "@localOrchestrator-08", nobody],
              allRows.map(model.boardName).filter({ !clean.contains($0) }) == ["@localOrchestrator-06"],
              model.isDetachedCold(cleanRows[2]), !model.isDetachedCold(cleanRows[6]) else {
            throw CommandError.failure("The board does not list main agents with their helpers below and the nameless last: \(clean).")
        }
        try checkBoardLooks(model, rows: allRows)
        try checkBoardWindow(model, rows: model.displayedRows(for: AgentViewOptions()))
        // In its own column a helper of another column's agent stands alone.
        guard let agy = model.displayedLanes().first(where: { $0.lane == .antigravity }), model.attachedHelpers(in: agy.rows).isEmpty else {
            throw CommandError.failure("The detached agy chat looks like a helper of the agy chat above it.")
        }
        try checkRenamed(now: now, telemetry: telemetry)
        try checkBoardOrder(now: now, telemetry: telemetry)
        try checkWebChats(model)
        try checkTitles(now: now, telemetry: telemetry)
        try checkNarrowButton()
        try checkInvisibleWindows()
        // Copy all always prints every agent, including hidden detached workers and cold sessions.
        let copyAll = model.copyAllText()
        guard copyAll.contains("Background skill check"),
              copyAll.contains("Stale detached refactor"),
              copyAll.contains("@localOrchestrator-06"), copyAll.contains("Sort the example files") else {
            throw CommandError.failure("Copy all dropped a detached or cold agent.")
        }

        let cleanLanes = model.displayedLanes(for: AgentViewOptions())
        guard cleanLanes.map(\.lane) == [.claudeCode, .antigravity, .renamed],
              model.menuWidth(for: AgentViewOptions()) == 926,
              model.menuWidth(for: AgentViewOptions(), maxWidth: 600) == 600,
              // Nobody there: the launcher and the quotas still stand side by side.
              ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now).menuWidth(for: AgentViewOptions()) == 674 else {
            throw CommandError.failure("Multi-lane grouping or adaptive width clamping failed for 3 lanes.")
        }
        // Verify MenuTopRowView pairs the 352pt LauncherView beside ClaudeUsagePanelView without overlap.
        let topLauncher = LauncherView(entries: [], width: 352) {}
        let topUsage = ClaudeUsagePanelView(model: model, width: 420)
        let topRow = MenuTopRowView(launcher: topLauncher, usagePanel: topUsage, width: 780)
        topRow.layoutSubtreeIfNeeded()
        guard topLauncher.frame.width == 352, topUsage.frame.minX >= topLauncher.frame.maxX else {
            throw CommandError.failure("MenuTopRowView did not place 352pt LauncherView cleanly beside ClaudeUsagePanelView.")
        }

        try SentenceLineChecks.run(busy: model, empty: ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now))
        ClaudeSectionView.closedNote = nil
        @MainActor final class Log { var copied: [String] = []; var ended: [[Int32]] = [] }
        let log = Log()
        let boardWidth = model.menuWidth(for: AgentViewOptions())
        let view = ClaudeSectionView(model: model, width: boardWidth)
        view.copyText = { log.copied.append($0) }
        view.endSessions = { sessions, finished in
            log.ended.append(sessions.map(\.pid))
            finished(sessions)
        }
        let menu = NSMenu()
        view.add(to: menu)
        guard menu.items.count == 2,
              let board = menu.items[1].view as? AgentsBoardView,
              board.columns.map(\.lane) == [.claudeCode, .antigravity, .renamed],
              board.allCards.count == cleanRows.count else {
            throw CommandError.failure("The menu did not render 3 columns with \(cleanRows.count) cards.")
        }
        // Message all writes to the main agents of its column, Message everyone to those of all columns. No helper gets it
        // but one that Alexander named.
        var written: [[String]] = []
        view.onMessageAll = { written.append($0.map(\.messagingName)) }
        board.columns.forEach { $0.messageAllButton.press() }
        view.messageEveryoneButton.press()
        let columns = [["localOrchestrator-01", "localOrchestrator-21"], ["localOrchestrator-08"], ["nightly-analyzer", "example-build", "neon-skill-check"]]
        guard Array(written.dropLast()) == columns, written.last.map(Set.init) == Set(columns.joined()),
              Set(model.messagePeers(in: allRows).map(\.messagingName)) == Set(columns.joined()).union(["localOrchestrator-06"]) else {
            throw CommandError.failure("Message all and Message everyone write to \(written).")
        }
        view.layoutSubtreeIfNeeded()
        for column in board.columns {
            column.layoutSubtreeIfNeeded()
            guard !column.messageAllButton.isHidden, column.bounds.contains(column.messageAllButton.frame), column.messageAllButton.frame.minX > 60 else {
                throw CommandError.failure("Message all of \(column.lane.title) stands at \(column.messageAllButton.frame).")
            }
        }
        guard !view.messageEveryoneButton.isHidden, view.bounds.contains(view.messageEveryoneButton.frame),
              ClaudeSectionView(model: ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now)).messageEveryoneButton.isHidden else {
            throw CommandError.failure("Message everyone stands at \(view.messageEveryoneButton.frame), or stands there with nobody to write to.")
        }
        try checkRead(model, width: boardWidth)
        // A new reading of the same agents changes the cards that are there.
        guard view.update(SessionsPreview.samples(now: now.addingTimeInterval(1), telemetry: telemetry)),
              menu.items[1].view === board, board.allCards.count == cleanRows.count else {
            throw CommandError.failure("The columns were built anew for a reading of the same agents.")
        }

        // Columns higher than the screen has room for scroll in their place, and a new reading or a card that
        // unfolds leaves them where they were.
        let tight = NSMenu()
        let limited = ClaudeSectionView(model: model, width: boardWidth)
        limited.boardLimit = 200
        limited.add(to: tight, scrolled: 40)
        guard board.frame.height > 200, let scroll = tight.items[1].view as? AgentsBoardScrollView, scroll.frame.height == 200,
              scroll.board.allCards.count == cleanRows.count, scroll.board.frame.width <= scroll.contentView.bounds.width,
              scroll.offset == 40 else {
            throw CommandError.failure("Columns higher than their limit do not scroll within it.")
        }
        scroll.offset = 10_000
        guard scroll.contentView.bounds.minY == 0 else { throw CommandError.failure("The last agent cannot be scrolled to.") }
        scroll.offset = 40
        guard limited.update(SessionsPreview.samples(now: now.addingTimeInterval(1), telemetry: telemetry)),
              tight.items[1].view === scroll, limited.boardOffset == 40 else {
            throw CommandError.failure("A new reading built the scrolled columns anew or moved them.")
        }
        scroll.board.allCards[0].cardClicked()
        guard let unfolded = tight.items[1].view as? AgentsBoardScrollView, unfolded !== scroll,
              unfolded.frame.height == 200, limited.boardOffset == 40 else {
            throw CommandError.failure("Unfolding a card moved the scrolled columns or made them higher than their limit.")
        }

        guard let close = view.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Close cold sessions" }),
              !close.isHidden, close.currentTitle == "Close 1 cold" else {
            throw CommandError.failure("The filter bar did not offer Close 1 cold for its one cold session.")
        }
        close.press()
        guard close.currentTitle == "Close 1 cold?", log.ended.isEmpty, log.copied.isEmpty else {
            throw CommandError.failure("One click on Close 1 cold already ended sessions, or did not ask.")
        }
        close.press()
        guard log.ended == [[41_003]], log.copied.count == 1, close.currentTitle == "closed 1 · copied",
              log.copied[0].hasPrefix("1 Claude Code session was closed because the prompt cache was cold."),
              log.copied[0].contains("@localOrchestrator-06 · /Users/example/RiderProjects/example"),
              log.copied[0].contains("resume: cd '/Users/example/RiderProjects/example' && claude --resume '00000000-0000-4000-8000-000000041003'") else {
            throw CommandError.failure("The second click did not end the cold session and copy its handoff prompt: \(log.ended), \(log.copied.first?.prefix(200) ?? "nothing copied").")
        }
        ClaudeSectionView.closedNote = nil

        // Close all agy asks once, then gives every agy chat to be ended and copies the ways back.
        ClaudeSectionView.closedAgyNote = nil
        let chats = model.agySessions
        var endedAgy: [[String]] = []
        view.endAllAgy = { sessions, finished in
            endedAgy.append(sessions.map(\.sessionId))
            finished(AgySessionExit.AllOutcome(closed: sessions.count, total: sessions.count, server: .stopped))
        }
        let working = chats.filter(\.status.isWorking).count
        let question = "Close all \(chats.count) agy?" + (working > 0 ? " \(working) working" : "")
        guard chats.count > 1, let closeAgy = view.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Close all agy chats" }),
              !closeAgy.isHidden, closeAgy.currentTitle == "Close all \(chats.count) agy" else {
            throw CommandError.failure("The filter bar did not offer Close all for its agy chats.")
        }
        log.copied = []
        closeAgy.press()
        view.layoutSubtreeIfNeeded()
        guard closeAgy.currentTitle == question, closeAgy.frame.width > 0, endedAgy.isEmpty, log.copied.isEmpty else {
            throw CommandError.failure("One click on Close all agy already ended chats, or did not ask: \(closeAgy.currentTitle).")
        }
        closeAgy.press()
        guard endedAgy == [chats.map(\.sessionId)], log.copied == [model.agyResumeCommands],
              closeAgy.currentTitle == "Closed \(chats.count) · server stopped" else {
            throw CommandError.failure("The second click did not close all agy chats: \(endedAgy), \(closeAgy.currentTitle).")
        }
        // The last agents went with it: the line under the title says so, because the filter bar is gone.
        let nobodyLeft = ClaudeSectionView(model: ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now), width: 674)
        guard nobodyLeft.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "Closed \(chats.count) · server stopped" }) else {
            throw CommandError.failure("With no agent left the menu does not say what Close all agy did.")
        }
        ClaudeSectionView.closedAgyNote = nil
        // In the narrowest menu of two columns it still has room beside the cold buttons, with its question too.
        let narrow = ClaudeSectionView(model: model, width: 674)
        guard let narrowAgy = narrow.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Close all agy chats" }) else {
            throw CommandError.failure("The narrow menu has no Close all agy.")
        }
        for step in ["closed", "asking"] {
            narrow.needsLayout = true
            narrow.layoutSubtreeIfNeeded()
            guard narrowAgy.frame.width > 0 else { throw CommandError.failure("Close all agy has no room in the narrow menu while \(step).") }
            if step == "closed" { narrowAgy.press() }
        }
        let panel = AgentsPanelModel(section: model)
        panel.copyText = { _ in }
        panel.endAllAgy = { sessions, finished in
            endedAgy.append(sessions.map(\.sessionId))
            finished(AgySessionExit.AllOutcome(closed: 1, total: sessions.count, server: .stillRunning))
        }
        panel.closeAllAgyClicked()
        guard endedAgy.count == 1 else { throw CommandError.failure("One click on Close all agy in the window already ended chats.") }
        panel.closeAllAgyClicked()
        guard endedAgy.count == 2, panel.closedAgyNote == "Closed 1 of \(chats.count) · server still runs" else {
            throw CommandError.failure("Close all agy in the window did not say what is left: \(panel.closedAgyNote ?? "nothing").")
        }
        // A question nobody answers goes away by itself, and the next click asks again.
        panel.endSessions = { _, _ in log.ended.append([]) }
        let endedBefore = log.ended.count
        panel.askingTime = 0.3
        for _ in 1...2 {
            panel.closeColdClicked()
            guard panel.closeColdArmedUntil != nil, log.ended.count == endedBefore else {
                throw CommandError.failure("One click on Close cold in the window did not ask.")
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
            guard panel.closeColdArmedUntil == nil else {
                throw CommandError.failure("Close cold in the window still asks after its time.")
            }
        }
    }

    /// What each place looks like and says, open and closed, and that no other name shows up.
    private static func checkBoardLooks(_ model: ClaudeSectionModel, rows: [AgentSessionRow]) throws {
        // The title stands in the second line of a card and nowhere in the first; other names never show.
        let foreign = ["Label of", "earlier-", "-example-", "Explore desktop"]
        let titles = ["@localOrchestrator-01": "12 subagents working · Sessions view", "Not in the mail list": "Sort the example files",
                      "@nightly-analyzer": "input needed · ↳ for @local-01 · Nightly analyzer run"]
        // What VoiceOver hears first of a helper: their state, and how many subagents work.
        let states = ["@localWorker-02": "working, 3 subagents", "@localWorker-10": "done", "@neon-skill-check": "done"]
        var heights: [String: Set<CGFloat>] = [:]
        let attached = model.attachedHelpers(in: rows)
        guard Set(rows.filter { attached[$0.stableID] != nil }.map(model.boardName)) == ["@localWorker-02", "@localWorker-10", "@neon-skill-check"] else {
            throw CommandError.failure("A helper stands below an agent that is not its own.")
        }
        for row in rows {
            let place = model.place(row)
            for expanded in [false, true] {
                let card = AgentCardView(width: 320)
                card.update(row, model: model, expanded: expanded, below: attached[row.stableID])
                card.layoutSubtreeIfNeeded()
                func texts(_ view: NSView) -> [String] {
                    (view.isHidden ? [] : [(view as? NSTextField)?.stringValue, view.toolTip].compactMap { $0 }
                        + view.subviews.filter { !$0.isHidden }.flatMap(texts)) + [view.accessibilityLabel() ?? ""]
                }
                let shown = texts(card)
                // The details of an open card may name what it was called before.
                if let name = foreign.first(where: { name in shown.contains { $0.contains(name) && !(expanded && $0.hasPrefix("formerly ")) } }) {
                    throw CommandError.failure("The board shows \(name) beside the mail address of \(model.boardName(row)): \(shown).")
                }
                let name = model.boardName(row)
                if let title = titles[name], !shown.contains(where: { $0.hasPrefix(title) && !$0.hasPrefix(name) }) {
                    throw CommandError.failure("\(name) does not say what it is about: \(shown).")
                }
                // A reading that changes nothing about a closed card leaves its layers alone.
                if !expanded {
                    let before = card.drawings
                    card.update(row, model: model, expanded: false, below: attached[row.stableID])
                    guard card.drawings == before else { throw CommandError.failure("\(name) is drawn again although nothing changed.") }
                    card.update(row, model: model, expanded: false, below: attached[row.stableID] == nil ? "@example-other" : nil)
                    guard card.drawings == before + 1 else { throw CommandError.failure("\(name) looks as before although it changed.") }
                    card.update(row, model: model, expanded: false, below: attached[row.stableID])
                }
                // The command that opens the conversation again carries the ID of the running session.
                if let session = row.session {
                    var copied: String?
                    card.copyText = { copied = $0 }
                    if expanded, !card.resumeButton.isHidden { card.resumeButton.press() }
                    let command = UUID(uuidString: session.sessionId) == nil ? nil : "claude --resume \(session.sessionId)"
                    guard card.resumeButton.isHidden == (!expanded || command == nil), copied == (expanded ? command : nil) else {
                        throw CommandError.failure("The details of \(name) copy \(copied ?? "nothing") to resume it.")
                    }
                }
                // Message writes to this agent, on the card or among a helper's details, and lies inside the card.
                var written: String?
                card.onMessage = { written = $0.name }
                card.messageButton.press()
                let offered = row.messagePeer != nil && (expanded || !place.isHelper)
                guard card.messageButton.isHidden != offered, written == row.messagePeer?.name,
                      !offered || (card.messageButton.superview?.bounds.contains(card.messageButton.frame) == true
                                   && card.messageButton.accessibilityLabel() == "Message @\(row.messagePeer?.messagingName ?? "")") else {
                    throw CommandError.failure("Message on \(name) writes to \(written ?? "nobody") from \(card.messageButton.frame).")
                }
                switch place {
                case .main(let name):
                    if !expanded { heights["main", default: []].insert(card.frame.height) }
                    guard card.accessibilityLabel() == name, shown.contains(name), !card.copyButton.isHidden else {
                        throw CommandError.failure("The main agent \(name) reads \(String(describing: card.accessibilityLabel())).")
                    }
                case .helper(let name):
                    if !expanded { heights["helper", default: []].insert(card.frame.height) }
                    let spoken = (card.accessibilityValue() as? String)?.components(separatedBy: "\n").first
                    guard card.accessibilityLabel() == "Helper \(name)", spoken == states[name], shown.contains(where: { $0.hasPrefix("↳ " + name) }), card.copyButton.isHidden else {
                        throw CommandError.failure("The helper \(name) reads \(String(describing: card.accessibilityLabel())), \(spoken ?? "nothing"), \(shown).")
                    }
                case .unlisted:
                    // It opens like any other card, by click and by VoiceOver.
                    var toggled = 0
                    card.onToggleExpand = { _ in toggled += 1 }
                    card.cardClicked()
                    guard card.accessibilityPerformPress(), toggled == 2 else {
                        throw CommandError.failure("An agent without a mail address cannot be expanded (\(toggled) of 2).")
                    }
                    guard card.accessibilityLabel() == "Not in the mail list", !card.copyButton.isHidden else {
                        throw CommandError.failure("An agent without a mail address reads \(shown).")
                    }
                }
            }
        }
        guard let card = heights["main"]?.min(), let line = heights["helper"]?.max(), line * 2 < card else {
            throw CommandError.failure("A helper takes as much room as a main agent: \(heights).")
        }
    }

    /// The title on the card: found by search, of the conversation that runs now, and also for a web chat that
    /// agent-mail calls by a number. Only a UUID goes into a command.
    private static func checkTitles(now: Date, telemetry: ClaudeTelemetrySnapshot) throws {
        func session(_ pid: Int32, _ id: String, _ name: String?) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: id, name: name, status: .idle, cwd: "/work/example", startedAt: now, updatedAt: now, version: nil)
        }
        func burn(_ pid: Int32, title: String?, given: String?) -> SessionBurn {
            SessionBurn(pid: pid, name: "x", cwd: "/work/example", counts: TokenCounts(), minutes: 15, title: title, customTitle: given)
        }
        let id = "11111111-1111-4111-8111-111111111111"
        let web = AgentMailPeer(name: "cloud-opus-plan-1a2b", label: "opus-plan-1a2b", harness: "cloud", session: "opus-plan-1a2b", live: true, cwd: "",
                                address: "cloud-07", lastCallAt: now)
        let model = ClaudeSectionModel(telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: [
            session(1, id, "after the clear"), session(2, "$(touch x)", "example-0a"), session(3, "", "renamed here")
        ], capturedAt: now), now: now, burns: [1: burn(1, title: "Automatic", given: "before the clear"), 2: burn(2, title: "Automatic title", given: nil),
                                               3: burn(3, title: "Automatic", given: "renamed here")], peers: [web])
        func row(_ pid: Int32) -> AgentSessionRow { model.rows.first { $0.session?.pid == pid }! }
        let nameless = AgentSessionRow(subject: .claude(session(4, "", nil), peer: nil))
        guard nameless.primary(title: "Untitled task") == "Untitled task", nameless.primary(title: nil) == "claude-4" else {
            throw CommandError.failure("A session without a name is called \(nameless.primary(title: nil)).")
        }
        let titles = [1, 2, 3].map { model.chatTitle(row($0)) }
        guard titles == ["after the clear", "Automatic title", "renamed here"],
              model.titlesByPeerName["cloud-opus-plan-1a2b"] == "opus-plan-1a2b" else {
            throw CommandError.failure("The titles read \(titles).")
        }
        guard model.displayedRows(for: AgentViewOptions(scope: .all, searchQuery: "automatic title")).map({ $0.session?.pid }) == [2] else {
            throw CommandError.failure("A title on the board is not found by search.")
        }
        guard model.resumeCommand(row(1)) == "claude --resume \(id)", model.resumeCommand(row(2)) == nil, model.resumeCommand(row(3)) == nil else {
            throw CommandError.failure("Something else than a session ID goes into a command.")
        }
    }

    /// The windows of the checks are on the screen, but nobody sees them.
    private static func checkInvisibleWindows() throws {
        let ways: [(NSWindow) -> Void] = [{ $0.orderFront(nil) }, { $0.makeKeyAndOrderFront(nil) }, { $0.orderFrontRegardless() },
                                          { $0.orderFront(nil); $0.makeKey() }]
        for show in ways {
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            show(window)
            guard window.isVisible, window.alphaValue == 0, window.ignoresMouseEvents, !window.isKeyWindow else {
                throw CommandError.failure("The window of a check is \(window.isVisible ? "seen on the screen, in the way of the mouse or has the keyboard" : "not opened").")
            }
        }
    }

    /// AppKit turns a negative width round, and the title of a button narrower than its margin stood out on the left.
    private static func checkNarrowButton() throws {
        let button = PillButton(symbol: nil, title: "claude --resume", accessibility: "Copy")
        button.frame = NSRect(x: 0, y: 0, width: 2, height: 22)
        button.layout()
        guard let title = button.subviews.first(where: { $0 is NSTextField }), title.frame.minX >= 0 else {
            throw CommandError.failure("The title of a narrow button stands out on the left.")
        }
        // In the narrowest column of the menu, what a click answers is not cut.
        let resume = PillButton(symbol: "doc.on.doc", title: "claude --resume 00000000-0000-4000-8000-000000000000", accessibility: "Copy")
        resume.showsWhatIsCut = true
        resume.frame = NSRect(x: 0, y: 0, width: 240, height: 22)
        resume.layout()
        for answer in ["Copied: paste it in a terminal", "Copied"] {
            resume.flashSuccess(answer)
            resume.layout()
            guard let field = resume.subviews.compactMap({ $0 as? NSTextField }).first, let cell = field.cell, field.stringValue == answer,
                  cell.expansionFrame(withFrame: field.bounds, in: field).isEmpty else {
                throw CommandError.failure("The answer \(answer) of a button is cut.")
            }
        }
    }

    /// In the Agents window each main agent is one button for VoiceOver and agents, with its name and state, and an open
    /// card's buttons say different things.
    private static func checkBoardWindow(_ model: ClaudeSectionModel, rows: [AgentSessionRow]) throws {
        // On macOS 27.0.1, which GitHub's runner had on 2026-12-26, SwiftUI's own answer to `accessibilityLabel` calls
        // itself without end when it is asked inside the app. On 27.3 it answers.
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)) else {
            Printer.out("skip  the elements of the Agents window: SwiftUI cannot be asked for them before macOS 27.3")
            return
        }
        let panel = AgentsPanel(initialModel: model, rememberingAutosave: false)
        panel.setContentSize(NSSize(width: 1_700, height: 900))
        panel.attachContentIfNeeded()
        defer { panel.contentView = nil }
        guard let content = panel.contentView else { throw CommandError.failure("The Agents window has no content.") }
        // SwiftUI builds these elements only once somebody asks for them the way VoiceOver does. The method returns
        // nothing, so `perform`, which expects an object back, is not for it.
        typealias Setter = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Void
        let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        guard let app = NSApp, app.responds(to: set) else { throw CommandError.failure("AppKit no longer takes AXEnhancedUserInterface.") }
        func assist(_ on: Bool) { unsafeBitCast(app.method(for: set), to: Setter.self)(app, set, NSNumber(value: on), "AXEnhancedUserInterface" as NSString) }
        assist(true)
        defer { assist(false) }
        func ask(_ element: Any, _ question: String) -> String? {
            let element = element as AnyObject, question = NSSelectorFromString(question)
            return element.responds(to: question) ? element.perform(question)?.takeUnretainedValue() as? String : nil
        }
        // A lazy column names only what is in view. The depth has an end, in case an element names one above it.
        func elements(_ element: Any, depth: Int = 0) -> [Any] {
            guard depth < 12 else { return [] }
            var children = (element as? any NSAccessibilityProtocol)?.accessibilityChildren() ?? []
            let visible = NSSelectorFromString("accessibilityVisibleChildren")
            if children.isEmpty, ask(element, "accessibilityRole") == "AXOpaqueProviderGroup", (element as AnyObject).responds(to: visible) {
                children = (element as AnyObject).perform(visible)?.takeUnretainedValue() as? [Any] ?? []
            }
            return [element] + children.flatMap { elements($0, depth: depth + 1) }
        }
        func buttons() -> [(label: String, value: String)] {
            content.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            return elements(content).filter { ask($0, "accessibilityRole") == "AXButton" }
                .map { (ask($0, "accessibilityLabel") ?? "", ask($0, "accessibilityValue") ?? "") }
        }
        let mains = rows.filter { if case .helper = model.place($0) { false } else { true } }
        let closed = buttons()
        for row in mains {
            guard closed.contains(where: { $0.label.hasPrefix("Agent \(model.boardName(row))") && $0.value.hasSuffix(", collapsed") }) else {
                throw CommandError.failure("\(model.boardName(row)) has no element of its own in the window: \(closed).")
            }
        }
        panel.store.options.expandedIDs = [mains[0].stableID]
        let open = buttons()
        guard open.contains(where: { $0.label.hasPrefix("Agent \(model.boardName(mains[0]))") && $0.value.hasSuffix(", expanded") }),
              ["Copy", "Copy full", "Show in Finder", "Exit"].allSatisfy({ name in open.contains { $0.label == name } }) else {
            throw CommandError.failure("An open card in the window offers \(open.map(\.label)).")
        }
        func exit() -> NSRect? {
            _ = buttons()
            let frame = NSSelectorFromString("accessibilityFrame")
            let button = elements(content).first { ask($0, "accessibilityRole") == "AXButton" && ask($0, "accessibilityLabel")?.hasPrefix("Exit") == true } as AnyObject?
            guard let button, button.responds(to: frame), let method = button.method(for: frame) else { return nil }
            return unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector) -> NSRect).self)(button, frame)
        }
        let place = exit()
        panel.store.leftBehind = { _ in "1 unread mail" }
        panel.store.exitClicked(for: mains[0])
        let asking = exit()
        guard let place, let asking, asking.minY == place.minY, elements(content).contains(where: { ask($0, "accessibilityValue")?.hasPrefix("Exit leaves") == true || ask($0, "accessibilityLabel")?.hasPrefix("Exit leaves") == true }) else {
            throw CommandError.failure("The question of Exit moved the button away from the pointer: \(String(describing: place)) to \(String(describing: asking))")
        }
        // The cache line draws its gauge; the cells that stand for it are for plain text only.
        let spoken = elements(content).filter { ask($0, "accessibilityRole") == "AXStaticText" }.flatMap { [ask($0, "accessibilityLabel"), ask($0, "accessibilityValue")].compactMap(\.self) }
        guard spoken.contains(where: { $0.hasPrefix("cache ● ") && $0.contains("left") }), !spoken.contains(where: { $0.contains("▓") || $0.contains("░") }) else {
            throw CommandError.failure("The cache line of an open card reads \(spoken.filter { $0.hasPrefix("cache") }).")
        }
    }

    /// Who stands below whom, and which rows count.
    private static func checkBoardOrder(now: Date, telemetry: ClaudeTelemetrySnapshot) throws {
        func session(_ pid: Int32) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: "s\(pid)", name: "s\(pid)", status: .idle, cwd: "/example", startedAt: now, updatedAt: now, version: nil)
        }
        func peer(_ pid: Int32, _ chain: String...) -> AgentMailPeer {
            AgentMailPeer(name: "claude-example-\(pid)", label: "x", harness: "claude", session: "s\(pid)", live: true, cwd: "/example",
                          address: String(chain.last!.dropFirst()), chain: chain)
        }
        func agy(_ id: String, shared: Bool = true, environment: GeminiEnvironment = .antigravity) -> GeminiSession {
            GeminiSession(environment: environment, sessionId: id, pid: environment == .antigravity ? 90 : nil, status: .idle, isSharedServer: shared)
        }
        func agyPeer(_ id: String, _ address: String, reportTo: String? = nil) -> AgentMailPeer {
            AgentMailPeer(name: "neon-example-\(id)", label: "x", harness: "agy", session: id, live: true, cwd: "/example", address: address, reportTo: reportTo)
        }
        let tab = "0123456789abcdef"
        let added = WebChatShadow(day: WebChatShadow.day(of: now), added: [WebChatLink(url: "https://gemini.google.com/app/\(tab)", addedAt: now)])
        let model = ClaudeSectionModel(
            telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: [1, 2, 3, 4, 5].map(session), capturedAt: now), now: now,
            gemini: [agy("a"), agy("b"), agy(tab, environment: .geminiApp), agy("fedcba9876543210", environment: .geminiApp)],
            peers: [peer(1, "@localOrchestrator-01"), peer(2, "@localOrchestrator-01", "@localOrchestrator-02"), peer(3, "@local-01", "@localWorker-02", "@localWorker-03"),
                    peer(4, "@localOrchestrator-04"), peer(5, "@unbekannt", "@localWorker-05"),
                    agyPeer("a", "local-06"), agyPeer("b", "local-07"),
                    AgentMailPeer(name: "claude-example-9", label: "x", harness: "claude", session: "s9", live: true, cwd: "/example", address: "local-09")],
            shadow: added,
            // The shared agy server hangs below agent 4, and agent 4 runs in tmux.
            starters: [4: .tmux, 90: .agent(4)], awaited: ["s9"])
        let shown = model.displayedRows(for: AgentViewOptions(scope: .all))
        let names = shown.map(model.boardName)
        guard names == ["@localOrchestrator-01", "@localOrchestrator-02", "@localWorker-03", "@localOrchestrator-04", "@local-06", "@local-07", "gemini.app chat", "@localWorker-05"],
              Set(shown.filter { model.attachedHelpers(in: shown)[$0.stableID] != nil }.map(model.boardName)) == ["@localOrchestrator-02", "@localWorker-03"],
              model.rows.count == shown.count else {
            throw CommandError.failure("The board reads \(names), counted as \(model.rows.count).")
        }
    }

    /// The chats that Alexander named stand together in one column, Claude Code and agy mixed, and nowhere else. One of them
    /// is a card, or a line below another named one that gave it its work. `↳` says whose the work is.
    private static func checkRenamed(now: Date, telemetry: ClaudeTelemetrySnapshot) throws {
        func session(_ pid: Int32) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: "s\(pid)", name: "s\(pid)", status: .idle, cwd: "/example", startedAt: now, updatedAt: now, version: nil)
        }
        func agy(_ id: String, subagents: [SubagentTranscript] = []) -> GeminiSession {
            GeminiSession(environment: .antigravity, sessionId: id, pid: 90, status: .idle, subagents: subagents, isSharedServer: true)
        }
        func peer(_ harness: String, _ session: String, _ chain: String...) -> AgentMailPeer {
            AgentMailPeer(name: "\(harness)-example-\(session)", label: "x", harness: harness, session: session, live: true, cwd: "/example",
                          address: String(chain.last!.dropFirst()), chain: chain)
        }
        let child = SubagentTranscript(id: "d", label: "x", parentSessionId: "c", path: "/example/d.jsonl", modifiedAt: now)
        let model = ClaudeSectionModel(
            telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: [1, 2, 3, 4].map(session), capturedAt: now), now: now,
            gemini: [agy("a"), agy("b"), agy("c", subagents: [child]), agy("e")],
            peers: [peer("claude", "s1", "@localOrchestrator-01"), peer("claude", "s2", "@river"), peer("claude", "s3", "@river", "@stone"),
                    peer("claude", "s4", "@stone", "@localWorker-04"), peer("agy", "a", "@localOrchestrator-01", "@maple"),
                    peer("agy", "b", "@localOrchestrator-77", "@localWorker-08"), peer("agy", "c", "@localOrchestrator-09"),
                    peer("agy", "e", "@unbekannt", "@localWorker-10")])
        let lanes = model.displayedLanes()
        func read(_ rows: [AgentSessionRow]) -> [String] {
            let attached = model.attachedHelpers(in: rows)
            return rows.map { row in
                guard model.place(row).isHelper else { return [model.boardName(row), model.cardSubtitle(row)].compactMap(\.self).joined(separator: " ") }
                let lead = model.lead(row, below: attached[row.stableID])
                return [lead.mark, model.boardName(row), lead.whose].compactMap(\.self).joined(separator: " ")
            }
        }
        guard lanes.map(\.lane) == [.claudeCode, .antigravity, .renamed], lanes.map({ read($0.rows) }) == [
            ["@localOrchestrator-01 s1", "↳ @localWorker-04 for @stone"],
            // Whoever gave the order may have ended, and a subagent that does not work is not to be seen.
            ["@localOrchestrator-09 x", "↳ @localWorker-08 for @local-77", "◦ @localWorker-10"],
            ["@river s2", "↳ @stone", "@maple ↳ for @local-01 · x"]
        ] else {
            throw CommandError.failure("The chats with a name of their own stand like this: \(lanes.map { read($0.rows) }).")
        }
        guard lanes.map({ model.messagePeers(in: $0.rows).map(\.messagingName) }) == [["localOrchestrator-01"], ["localOrchestrator-09"], ["river", "stone", "maple"]] else {
            throw CommandError.failure("Message all writes to \(lanes.map { model.messagePeers(in: $0.rows).map(\.messagingName) }).")
        }
    }

    /// The launcher's buttons: each is one accessibility element with its feature's name and its
    /// state in words, and a press closes the menu and then opens the feature. Real clicks are
    /// proven on the installed app.
    private static func checkLauncher() throws {
        @MainActor final class Log { var events: [String] = [] }
        let log = Log()
        func entry(_ id: String, _ face: LauncherEntry.Face, _ status: LauncherStatus) -> LauncherEntry {
            LauncherEntry(id: id, name: "Feature \(id)", caption: id, face: face, status: status, key: .of(id)) { log.events.append("open \(id)") }
        }
        let entries = [
            entry("link", .pill(LauncherStatus.RelayLink.connected.word), .relay(.connected, label: "Connected since 21:52")),
            entry("system", .pill("YELLOW"), .system(pressure: .yellow, networkPerProcess: false)),
            entry("spot", .symbol("antenna.radiowaves.left.and.right"), LauncherStatus(.neutral, "idle")),
            entry("checklists", .symbol("checklist"), .checklists(open: 2)),
            entry("register", .symbol("key.fill"), LauncherStatus(.attention, "3 missing · 6 need attention", count: 9)),
            entry("transcripts", .symbol("doc.text.fill"), .transcripts(files: 0))
        ]
        let launcher = LauncherView(entries: entries, width: 352) { log.events.append("dismiss") }
        launcher.layoutSubtreeIfNeeded()
        guard launcher.buttons.count == 6, launcher.frame.height == LauncherView.height(rows: 2),
              launcher.buttons[0].frame.minY == launcher.buttons[4].frame.minY,
              launcher.buttons[5].frame.maxY <= launcher.buttons[0].frame.minY,
              launcher.buttons[5].frame.minX == launcher.buttons[0].frame.minX,
              launcher.buttons[4].frame.maxX <= launcher.bounds.maxX else {
            throw CommandError.failure("The launcher did not lay six buttons out in rows of five.")
        }
        for (button, entry) in zip(launcher.buttons, entries) {
            guard button.isAccessibilityElement(), button.accessibilityLabel() == entry.name,
                  button.accessibilityValue() as? String == entry.status.text,
                  button.accessibilityRole() == .button else {
                throw CommandError.failure("The launcher button \(entry.id) is not one accessibility element with its name, state and role.")
            }
        }
        guard launcher.buttons[3].accessibilityHelp() == "Control Shift L opens and closes it from any app.",
              launcher.buttons[0].accessibilityHelp() == nil else {
            throw CommandError.failure("A launcher button does not say its key, or says one it does not have.")
        }
        guard launcher.buttons[3].accessibilityValue() as? String == "2 open lists",
              launcher.buttons[3].accessibilityPerformPress(), log.events == ["dismiss", "open checklists"] else {
            throw CommandError.failure("A press on a launcher button did not close the menu and then open its feature: \(log.events).")
        }
        // The arrows walk the grid and Return presses the button they stopped on.
        func key(_ code: UInt16) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                               context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                               keyCode: code) else {
                throw CommandError.failure("The launcher check could not make a key event.")
            }
            launcher.keyDown(with: event)
        }
        try key(124)
        try key(125)
        guard launcher.buttons[5].isFocused, !launcher.buttons[0].isFocused else {
            throw CommandError.failure("Right, down did not move the keyboard focus to the sixth launcher button.")
        }
        try key(123)
        try key(36)
        guard launcher.buttons[4].isFocused, log.events.suffix(2) == ["dismiss", "open register"] else {
            throw CommandError.failure("Left and Return did not press the fifth launcher button: \(log.events).")
        }
        var changed = entries
        changed[3] = entry("checklists", .symbol("checklist"), .checklists(open: 1))
        guard launcher.update(changed), launcher.buttons[3].accessibilityValue() as? String == "1 open list",
              !launcher.update(Array(changed.dropLast())) else {
            throw CommandError.failure("The launcher did not update a button in place, or kept its buttons when a feature left.")
        }
        try checkLauncherPages()
        try checkHotkeys()
    }

    /// A row waits for its new keys, takes free ones, refuses others with the reason under it, and Undo brings the old back.
    private static func checkHotkeys() throws {
        guard let scratch = ScratchDefaults() else { throw CommandError.failure("Hotkeys: no scratch preferences.") }
        defer { scratch.remove() }
        let feature = HotkeysMenu(defaults: scratch.defaults)
        feature.show(true)
        defer { feature.show(false) }
        func row(_ start: String) throws -> NSMenuItem {
            guard let item = feature.menu?.items.first(where: { $0.title.hasPrefix(start) }) else {
                throw CommandError.failure("Hotkeys: no row \(start) in \(feature.menu?.items.map(\.title) ?? []).")
            }
            return item
        }
        func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) throws -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                               context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                               keyCode: code) else { throw CommandError.failure("Hotkeys: no key event.") }
            return feature.take(event)
        }
        func expect(_ condition: Bool, _ message: String) throws {
            if !condition { throw CommandError.failure("Hotkeys: \(message) \(feature.menu?.items.map { "\($0.title) (\($0.toolTip ?? ""))" } ?? [])") }
        }
        try expect(try !press(38, [.control, .shift]), "keys are taken although no row waits.")
        feature.rowPressed(try row("Message agents"))
        try expect(try row("Message agents").title == "Message agents · press the new keys", "the row does not say that it waits.")
        try expect(try press(37, [.control, .shift]) && feature.waiting == nil
                       && row("Message agents").toolTip == "⌃⇧L opens Progress checklists already. ⌃⇧M stays.", "taken keys are not refused in words.")
        feature.rowPressed(try row("Message agents"))
        try expect(try press(53, []) && feature.waiting == nil && row("Message agents").title == "Message agents · ⌃⇧M", "Escape did not keep the keys.")
        feature.rowPressed(try row("Message agents"))
        try expect(try press(38, [.control, .shift]) && row("Message agents").title == "Message agents · ⌃⇧J"
                       && WindowKeysStore.read(scratch.defaults).of("messages")?.sign == "⌃⇧J", "free keys were not taken and kept.")
        feature.undoPressed(try row("Undo"))
        try expect(try row("Message agents").title == "Message agents · ⌃⇧M" && !row("Reset all hotkeys").isEnabled, "Undo did not bring the old keys back.")
    }

    /// The page button turns the page in the open menu, always from the same cell, and says what the other page reports.
    private static func checkLauncherPages() throws {
        @MainActor final class Log { var events: [String] = [] }
        let log = Log()
        func entry(_ id: String, _ status: LauncherStatus = LauncherStatus(.neutral, "idle")) -> LauncherEntry {
            LauncherEntry(id: id, name: "Feature \(id)", caption: id, face: .symbol("key.fill"), status: status) { log.events.append("open \(id)") }
        }
        func expect(_ condition: Bool, _ message: String) throws {
            if !condition { throw CommandError.failure("Launcher pages: \(message) \(log.events)") }
        }
        let first = ["system", "checklists", "board", "clipboard", "transcripts", "x-clips", "sketch", "messages"].map { entry($0) }
        func second(_ keys: LauncherStatus) -> [LauncherEntry] {
            [entry("relay"), entry("placement"), entry("keys", keys), entry("dotfiles"), entry("awake"), entry("mcp")]
        }
        let entries = first + second(LauncherStatus(.attention, "3 missing", count: 3))
        let launcher = LauncherView(entries: entries, width: 352, onPage: { log.events.append($0.name) }) { log.events.append("dismiss") }
        launcher.layoutSubtreeIfNeeded()
        func ids() -> [String] { launcher.buttons.map(\.entry.id) }
        try expect(ids() == first.map(\.id) + ["page"], "the first page shows \(ids()).")
        try expect(launcher.frame.height == LauncherView.height(rows: 2), "nine buttons and the page button do not take two rows.")
        let turn = launcher.buttons[8]
        let place = turn.frame
        try expect(turn.accessibilityLabel() == "Page 2" && turn.accessibilityValue() as? String == "wants a look: Feature keys"
                       && turn.accessibilityRole() == .button && turn.entry.status.badge == "!",
                   "the page button does not say which feature behind it wants a look.")
        try expect(abs(place.maxX - launcher.buttons[4].frame.maxX) < 0.5 && place.maxY <= launcher.buttons[4].frame.minY,
                   "the page button is not in the last cell.")

        try expect(turn.accessibilityPerformPress() && log.events == ["Page 2"], "a press on Page 2 closed the menu or turned nothing.")
        try expect(ids() == ["relay", "placement", "keys", "dotfiles", "awake", "mcp", "page"], "the second page shows \(ids()).")
        try expect(launcher.buttons[6] === turn && turn.frame == place && turn.accessibilityLabel() == "Page 1",
                   "the way back is not where the way there was.")
        try expect(launcher.buttons.allSatisfy { $0.superview === launcher && $0.frame.width > 0 } && launcher.subviews.count == 7,
                   "buttons of the first page stayed, or new ones have no place.")
        try expect((launcher.accessibilityChildren() as? [LauncherButton]).map { $0.map(\.entry.id) } == ids(),
                   "VoiceOver reads another page than the one shown.")

        // Down from the third button passes the empty cells and reaches the page button; Return turns, the focus stays.
        for code: UInt16 in [124, 124, 124, 125, 36] {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                               context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                               keyCode: code) else { throw CommandError.failure("Launcher pages: no key event.") }
            launcher.keyDown(with: event)
        }
        try expect(launcher.page == .first && launcher.buttons[8].isFocused && log.events == ["Page 2", "Page 1"],
                   "the keyboard did not reach the page button or lost its place.")
        try expect(launcher.update(first + second(LauncherStatus(.bad, "keys.json cannot be read")))
                       && turn.accessibilityValue() as? String == "broken: Feature keys" && turn.entry.status.badge == "×",
                   "a change on the hidden page did not reach the page button.")
        let again = LauncherView(entries: entries, width: 352, page: .second) {}
        try expect(again.buttons.first?.entry.id == "relay" && again.frame.height == launcher.frame.height,
                   "a menu that is drawn anew loses its page or its height.")
    }

    /// A feature's window draws its menu as rows: text, an action, a checked choice, and under a row
    /// what its tooltip said. A click on a row runs the item's own action with the item as sender.
    private static func checkListWindow() throws {
        final class Target: NSObject {
            var chosen: [String] = []
            @objc func choose(_ sender: NSMenuItem) { chosen.append(sender.title) }
        }
        let target = Target()
        let menu = NSMenu()
        menu.addItem(.label("Two servers"))
        let action = NSMenuItem(title: "Check again", action: #selector(Target.choose(_:)), keyEquivalent: "")
        action.target = target
        action.toolTip = "Runs the check now."
        menu.addItem(action)
        menu.addItem(.separator())
        let choice = NSMenuItem(title: "Always", action: #selector(Target.choose(_:)), keyEquivalent: "")
        choice.target = target
        choice.state = .on
        menu.addItem(choice)
        var visible: [Bool] = []
        let frameName = "VitalsCheckPanel-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(frameName)") }
        let panel = MenuListPanel(title: "Check", autosaveName: frameName, source: { menu },
                                  visibilityChanged: { visible.append($0) })
        panel.reload()
        let rows = panel.rows.compactMap { $0 as? MenuListRow }
        guard panel.rows.count == 4, rows.count == 3, !rows[0].isActionable, rows[0].accessibilityRole() == .staticText,
              rows[1].isActionable, rows[1].accessibilityRole() == .button, rows[1].accessibilityLabel() == "Check again",
              (rows[1].accessibilityValue() as? String)?.contains("Runs the check now.") == true,
              (rows[2].accessibilityValue() as? String)?.contains("selected") == true else {
            throw CommandError.failure("The list window did not draw a label, an action with its detail, a separator and a checked choice.")
        }
        guard rows[1].accessibilityPerformPress(), !rows[0].accessibilityPerformPress(), target.chosen == ["Check again"] else {
            throw CommandError.failure("A press on a list row did not run its item's action: \(target.chosen).")
        }
        // Tab reaches the rows that act, and Return presses the one in focus.
        guard rows[1].acceptsFirstResponder, rows[1].canBecomeKeyView, !rows[0].acceptsFirstResponder,
              let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                                           keyCode: 36) else {
            throw CommandError.failure("A list row that acts cannot take the keyboard focus, or a text row can.")
        }
        rows[1].keyDown(with: enter)
        guard target.chosen == ["Check again", "Check again"] else {
            throw CommandError.failure("Return on a focused list row did not run its item's action: \(target.chosen).")
        }
        choice.state = .off
        panel.reload()
        guard (panel.rows.last as? MenuListRow)?.accessibilityValue() == nil, visible.isEmpty else {
            throw CommandError.failure("The list window kept a checked choice after its item changed, or told the feature it was shown.")
        }
        // Opening tells the feature to start, closing tells it to stop and drops the rows: a closed
        // window does no work. The window stays invisible and takes no focus during the check.
        panel.alphaValue = 0
        panel.open(activating: false)
        guard panel.isVisible, visible == [true], panel.rows.count == 4 else {
            throw CommandError.failure("Opening the list window did not start its feature once: \(visible).")
        }
        // A window that opens for the first time sits in the middle of the screen, not in its corner.
        let corner = (panel.screen ?? NSScreen.main)?.frame.origin ?? .zero
        guard panel.frame.origin != corner else {
            throw CommandError.failure("A list window that opened for the first time sat in the screen's corner: \(panel.frame).")
        }
        // No row has the keyboard until Tab is pressed, so that Space after opening presses nothing.
        // A row that has it keeps it when the rows are drawn again, as after a choice.
        let opened = panel.rows.compactMap { $0 as? MenuListRow }
        guard panel.firstResponder === panel, opened.count == 3, panel.makeFirstResponder(opened[1]) else {
            throw CommandError.failure("A list window that just opened had a row in keyboard focus: \(String(describing: panel.firstResponder)).")
        }
        choice.state = .on
        panel.reload()
        guard let kept = panel.firstResponder as? MenuListRow, kept !== opened[1], kept.accessibilityLabel() == "Check again" else {
            throw CommandError.failure("The keyboard focus left its row when the rows were drawn again: \(String(describing: panel.firstResponder)).")
        }
        panel.performClose(nil)
        guard !panel.isVisible, visible == [true, false], panel.rows.isEmpty else {
            throw CommandError.failure("Closing the list window did not stop its feature and drop its rows: \(visible), \(panel.rows.count) rows.")
        }
        // A feature that builds its window again, as System does when the network column comes or
        // goes, hands the keyboard to the same row of the new window.
        let slot = WindowSlot()
        var built: [MenuListPanel] = []
        let make = {
            let next = MenuListPanel(title: "Check", autosaveName: frameName, source: { menu })
            next.alphaValue = 0
            built.append(next)
            return next
        }
        slot.toggle(activating: false, make)
        guard let first = built.last, let focused = first.rows.compactMap({ $0 as? MenuListRow }).first(where: \.isActionable),
              first.makeFirstResponder(focused) else {
            throw CommandError.failure("The window slot did not open a window whose row takes the keyboard.")
        }
        slot.rebuild(activating: false, make)
        guard built.count == 2, !first.isVisible, let second = built.last, second.isVisible,
              (second.firstResponder as? MenuListRow)?.accessibilityLabel() == "Check again" else {
            throw CommandError.failure("A window that was built again did not keep the keyboard on its row.")
        }
        slot.discard()
        guard !second.isVisible else { throw CommandError.failure("The window slot kept its window after it was discarded.") }
        // A process row says which process it is and what it uses, not "NSMenuItem".
        let processRow = ProcessRowView(showsNetwork: false)
        processRow.update(cpu: 12, mem: 300 * 1_048_576, name: "example ×3", exited: false, peak: 40, series: [], net: nil)
        let hostedRow = MenuListViewRow(hosting: processRow, submenu: NSMenu(), title: NSMenuItem().title)
        guard hostedRow.accessibilityRole() == .button, hostedRow.accessibilityLabel() == "example ×3",
              let said = hostedRow.accessibilityValue() as? String, said.contains("CPU 12%"), said.contains("memory"),
              said.contains("peak 40% in 60 s"), said.contains("opens choices") else {
            throw CommandError.failure("A process row did not name its process and what it uses: \(String(describing: hostedRow.accessibilityLabel())), \(String(describing: hostedRow.accessibilityValue())).")
        }
        let system = SystemWindow()
        _ = system.record(processSnapshot())
        guard !system.isVisible, system.processes.rowCount == 0 else {
            throw CommandError.failure("The closed System window kept process rows.")
        }
        // A saved narrow window near the screen's right edge must stay on screen when reopened wider.
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let narrowName = "VitalsWideCheck-\(UUID().uuidString)"
            defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(narrowName)") }
            let savedX = Int(visible.maxX - 352)
            let savedY = Int(visible.minY + 100)
            let saved = "\(savedX) \(savedY) 352 400 \(Int(screen.frame.minX)) \(Int(screen.frame.minY)) \(Int(screen.frame.width)) \(Int(screen.frame.height)) "
            UserDefaults.standard.set(saved, forKey: "NSWindow Frame \(narrowName)")
            let wide = MenuListPanel(title: "Wide", autosaveName: narrowName, width: 440, source: { menu })
            wide.alphaValue = 0
            wide.open(activating: false)
            defer { wide.performClose(nil) }
            guard wide.frame.width == 440, wide.frame.maxX <= visible.maxX + 0.5 else {
                throw CommandError.failure("A wider list window poked past the right edge of the screen: \(wide.frame) vs \(visible).")
            }
        }
    }

    /// A feature window with the kinds of rows the features use, from invented entries.
    static func sampleListPanel() -> MenuListPanel {
        let menu = NSMenu()
        let state = NSMenuItem.label("Example keys · 3 registered · 2 present · 1 missing", color: Palette.amber)
        menu.addItem(state)
        menu.addItem(.separator())
        for (line, color, detail) in [
            ("example-api · keychain example-service · present · auth passed · presence checked 4m ago", Palette.mint,
             "Used by the example worker.\nClick opens https://example.com/keys\napi: valid · checked 2026-01-01T00:00:00Z"),
            ("example-token · file ~/.config/example/token · missing", Palette.coral,
             "Created on the provider's page and stored by the setup script. This note is long on purpose, to show how a detail that runs over several lines is cut after the third line while the rest stays in the tooltip and the accessibility value."),
            ("example-webhook · reference vault · present · auth needs checking", Palette.amber, "webhook: unknown · never checked")
        ] {
            let row = NSMenuItem(title: line, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
            row.setTitle(line, color: color, size: 12.5)
            row.toolTip = detail
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let chosen = NSMenuItem(title: "Always", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        chosen.state = .on
        chosen.setTitle("Always")
        menu.addItem(chosen)
        let other = NSMenuItem(title: "While the lid is open", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        other.setTitle("While the lid is open")
        menu.addItem(other)
        let more = NSMenuItem(title: "example-server · 12 tools", action: nil, keyEquivalent: "")
        more.setTitle("example-server · 12 tools")
        more.submenu = NSMenu()
        menu.addItem(more)
        menu.addItem(.label("Presence and authentication are separate. Each key lists its results and times."))
        return MenuListPanel(title: "Example", autosaveName: "VitalsPreviewPanel-\(UUID().uuidString)", width: 560, source: { menu })
    }

    static func processSnapshot() -> Snapshot {
        let memory = MemoryView(total: 16, wired: 1, compressed: 2, app: 3, cachedFiles: 4, free: 6,
                                available: 10, used: 6, swapRate: 0, swapUsed: 0, swapTotal: 0, pressure: .green)
        var processes: [ProcessView] = []
        for index in 0..<22 {
            let pid = Int32(1100 + index)
            let value = 22 - index
            processes.append(ProcessView(pid: pid, ppid: index == 0 ? 0 : 1100, name: "example-\(index)",
                                         cpuPercent: Double(value), footprintBytes: UInt64(value), residentBytes: 1))
        }
        // Two terminal tabs: a busy agent with two tests, and a shell that waits.
        for (pid, ppid, name, cpu) in [(1200, 1, "zsh", 0.0), (1201, 1200, "claude", 3), (1202, 1201, "python3", 90),
                                       (1203, 1201, "python3", 88), (1210, 1, "zsh", 0)] as [(Int32, Int32, String, Double)] {
            processes.append(ProcessView(pid: pid, ppid: ppid, name: name, cpuPercent: cpu,
                                         footprintBytes: 40 * 1_048_576, residentBytes: 1))
        }
        return Snapshot(cpuPercent: 0, attributedCpuPercent: 0, cores: 1, memory: memory,
                        disk: DiskView(free: 30, available: 40, total: 60), processes: processes)
    }

    /// Where the invented terminal tabs run.
    static func sampleFolder(_ pid: Int32) -> String? {
        switch pid {
        case 1201: "/example/projects/sample-service"
        case 1200, 1210, 1211, 1212: "/example/projects/website"
        default: nil
        }
    }

    /// What a click on a process row opens, filled as AppKit does it.
    private static func choices(of item: NSMenuItem) -> [NSMenuItem] {
        guard let submenu = item.submenu else { return [] }
        submenu.delegate?.menuNeedsUpdate?(submenu)
        return submenu.items.filter { !$0.isSeparatorItem }
    }

    /// A row stays while its terminal tab changes, and says and offers what runs there now.
    private static func checkProcessTitles(_ snapshot: Snapshot) throws {
        let processes = ProcessMenu()
        processes.folder = sampleFolder
        processes.home = "/example"
        let menu = NSMenu()
        processes.addItems(to: menu, snapshot: processes.record(snapshot), limit: 10)
        let items = menu.items.filter { $0.view is ProcessRowView }
        let rows = items.compactMap { $0.view as? ProcessRowView }
        func expect(_ labels: [String], _ moment: String) throws {
            guard rows.map(\.rowLabel) == labels else {
                throw CommandError.failure("Process rows \(moment) read \(rows.map(\.rowLabel)), not \(labels).")
            }
        }
        /// The next sample: some processes gone, some new or changed.
        func sample(without gone: Set<Int32> = [], with more: [ProcessView] = []) {
            let replaced = gone.union(more.map(\.pid))
            let next = Snapshot(cpuPercent: 0, attributedCpuPercent: 0, cores: 1, memory: snapshot.memory, disk: snapshot.disk,
                                processes: snapshot.processes.filter { !replaced.contains($0.pid) } + more)
            processes.update(processes.record(next))
        }
        func process(_ pid: Int32, _ ppid: Int32, _ name: String, _ cpu: Double) -> ProcessView {
            ProcessView(pid: pid, ppid: ppid, name: name, cpuPercent: cpu, footprintBytes: 1_048_576, residentBytes: 1)
        }
        func targets(_ item: NSMenuItem) -> Set<Int32> {
            Set(choices(of: item).compactMap { ($0.representedObject as? NSNumber)?.int32Value })
        }
        let example = "example-0  ×22"
        try expect([example, "claude · sample-service  ×4", "zsh · website"], "at the start")
        guard rows[1].toolTip?.hasPrefix("~/projects/sample-service · ") == true,
              rows[0].toolTip?.hasPrefix("60 s window") == true,
              rows[1].rowValue.contains(", in ~/projects/sample-service"),
              !rows[0].rowValue.contains(", in ") else {
            throw CommandError.failure("Process row tooltip or accessibility value did not include the abbreviated folder path: \(String(describing: rows[1].toolTip)), \(rows[1].rowValue).")
        }
        guard items[1].submenu?.appearance?.name == .darkAqua else {
            throw CommandError.failure("Process row popup menu lost darkAqua appearance for Light Mode readability.")
        }
        guard targets(items[2]) == [1210] else { throw CommandError.failure("A waiting shell does not offer its own actions.") }

        // An agent starts in the waiting shell. The click must not go on offering to kill the shell alone.
        sample(with: [process(1211, 1210, "claude", 250)])
        try expect([example, "claude · sample-service  ×4", "claude · website  ×2"], "after an agent started")
        let members = choices(of: items[2])
        guard targets(items[2]).isEmpty, members.count == 2, members.contains(where: { $0.title.hasSuffix("claude  [1211]") }),
              members.contains(where: { $0.title.hasSuffix("zsh  [1210]") }) else {
            throw CommandError.failure("A row whose tab changed offers the old processes: \(members.map(\.title)).")
        }
        // Closing the popup clears tracked member rows so closed menus are not updated every tick.
        if let sub = items[2].submenu {
            guard processes.rowCount == 5 else {
                throw CommandError.failure("Opening a 2-member popup did not track its member rows: \(processes.rowCount).")
            }
            sub.delegate?.menuDidClose?(sub)
            guard processes.rowCount == 3 else {
                throw CommandError.failure("Closing a popup left stale member rows behind: \(processes.rowCount).")
            }
        }
        guard rows[2].rowValue.contains("peak 250%") else {
            throw CommandError.failure("The history of a row leaves out a process that started later: \(rows[2].rowValue).")
        }

        // Nested shell: zsh -> bash -> swift-build. When the outer zsh exits, the row follows bash -> swift-build.
        sample(with: [process(1211, 1210, "bash", 1), process(1212, 1211, "swift-build", 120)])
        try expect([example, "claude · sample-service  ×4", "swift-build · website  ×3"], "with a nested shell script")
        sample(without: [1210], with: [process(1211, 1, "bash", 1), process(1212, 1211, "swift-build", 120)])
        try expect([example, "claude · sample-service  ×4", "swift-build · website  ×2"], "after the outer shell ended")

        // Re-sync the waiting shell tab and verify ending an agent returns to zsh.
        sample(without: [1201, 1202, 1203, 1211, 1212])
        try expect([example, "zsh · website", "swift-build · website  exited"], "after the agents ended")
        guard rows[2].rowValue.contains("peak 250%") else {
            throw CommandError.failure("The history of a row forgot a process that just ended: \(rows[2].rowValue).")
        }

        // The shell ends and its agent goes on without it, as after a closed tab.
        sample()
        sample(without: [1200], with: [process(1201, 1, "claude", 3)])
        try expect([example, "claude · sample-service  ×3", "swift-build · website  exited"], "after the shell ended before its agent")
        sample(without: [1200, 1201, 1202, 1203])
        try expect([example, "claude · sample-service  exited", "swift-build · website  exited"], "after the agent ended too")
        guard targets(items[1]).isEmpty, choices(of: items[1]).map(\.isEnabled) == [false] else {
            throw CommandError.failure("A row whose processes are gone still offers actions.")
        }
    }

    private static func checkMembers(_ snapshot: Snapshot) throws {
        let processes = ProcessMenu()
        let menu = NSMenu()
        processes.addItems(to: menu, snapshot: snapshot, limit: 10)
        menu.update()
        guard let first = menu.items.first(where: \.hasSubmenu), !choices(of: first).isEmpty, let members = first.submenu,
              let more = members.item(withTitle: "Show 2 more members"),
              more.isEnabled, let hidden = more.submenu, hidden.items.count == 2 else {
            throw CommandError.failure("The process group did not expose its two hidden members.")
        }
        guard hidden.appearance?.name == .darkAqua else {
            throw CommandError.failure("The overflow member submenu lost darkAqua appearance.")
        }
        for (index, row) in hidden.items.enumerated() {
            let expectedPID = 1120 + index
            let actions = row.submenu?.items.filter { !$0.isSeparatorItem } ?? []
            guard actions.map(\.title) == ["Resume", "Interrupt (graceful)", "Kill (force)"], row.submenu?.appearance?.name == .darkAqua, actions.allSatisfy({
                $0.target === processes && $0.action != nil && ($0.representedObject as? NSNumber)?.intValue == expectedPID
            }) else {
                throw CommandError.failure("The hidden process \(expectedPID) lost its process actions.")
            }
        }
    }

    private static func checkSessions() throws {
        let now = Date()
        let telemetry = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .unavailable, label: "TEST", detail: ""),
                                               usage: .unavailable("fixture"), capturedAt: now)
        let sessions = (1...6).map { index in
            ClaudeSession(pid: Int32(index), sessionId: "sample-\(index)", name: "Worker \(index)", status: .idle,
                          cwd: "/example", startedAt: now, updatedAt: now, version: nil)
        }
        let model = ClaudeSectionModel(
            telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now), now: now,
            peers: [AgentMailPeer(name: "reviewer", label: "Review", harness: "other", session: "thread",
                                  live: true, cwd: "/example")], pendingQuestions: ["reviewer"])
        let section = ClaudeSectionView(model: model, width: MenuBarController.menuWidth)
        let menu = NSMenu()
        section.add(to: menu)
        func cards() -> [AgentCardView] { (menu.items.last?.view as? AgentsBoardView)?.allCards ?? [] }
        // One platform is one column, with all 7 agents in it.
        guard menu.items.count == 2, cards().count == 7, let card = cards().first,
              card.accessibilityLabel() == "@reviewer",
              cards().dropFirst().allSatisfy({ $0.accessibilityLabel() == "Not in the mail list" }),
              let collapsedValue = card.accessibilityValue() as? String,
              collapsedValue.contains("asks you") else {
            throw CommandError.failure("The redesigned Agents section did not render all seven cards directly: \(cards().count).")
        }
        let collapsedHeight = card.frame.height
        guard card.accessibilityPerformPress(),
              let expandedCard = cards().first,
              expandedCard.frame.height > collapsedHeight,
              let expandedValue = expandedCard.accessibilityValue() as? String,
              expandedValue.contains("Cache expiry not reported") else {
            throw CommandError.failure("Expanding a card in place did not reveal its detail drawer.")
        }
        // Details expands every card, says that it is on, and pressed again closes them.
        guard let density = section.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Details of every agent" }) else {
            throw CommandError.failure("Missing Details density toggle button.")
        }
        density.press()
        guard section.viewOptions.showAllDetails,
              let firstExpanded = cards().first,
              firstExpanded.frame.height > collapsedHeight else {
            throw CommandError.failure("Details toggle did not expand all agent cards.")
        }
        density.press()
        guard !section.viewOptions.showAllDetails else {
            throw CommandError.failure("Details did not close the cards again.")
        }

        // Columns go while the menu is open, which keeps its width (`MenuFit.openWidth`): the one that is left fills it.
        let three = SessionsPreview.samples(now: now, telemetry: telemetry), width = three.menuWidth(for: AgentViewOptions())
        let open = ClaudeSectionView(model: three, width: width), openMenu = NSMenu()
        open.add(to: openMenu)
        let updated = open.update(model, targetWidth: width), left = openMenu.items.last?.view as? AgentsBoardView
        left?.layoutSubtreeIfNeeded()
        guard updated, left?.columns.map(\.frame.minX) == [12], left?.columns.map(\.frame.maxX) == [width - 12] else {
            throw CommandError.failure("The column that is left does not fill the open menu: \(left?.columns.map(\.frame) ?? []) of \(width).")
        }

        // Verify the standalone SwiftUI AgentsPanel model (search, scope, Copy all).
        let panelModel = AgentsPanelModel(section: SessionsPreview.samples(now: now, telemetry: telemetry))
        var panelCopied: String?
        panelModel.copyText = { panelCopied = $0 }
        panelModel.options.searchQuery = "localworker-10"
        guard panelModel.displayedRows.count == 1,
              panelModel.displayedRows[0].gemini?.title == "Stale detached refactor" else {
            throw CommandError.failure("AgentsPanel search did not match the detached cold agent.")
        }
        panelModel.copyAll()
        guard let copied = panelCopied,
              copied.contains("Background skill check"),
              copied.contains("@localOrchestrator-06") else {
            throw CommandError.failure("AgentsPanel Copy all did not export every agent regardless of search/filter.")
        }
    }

    /// **Read** stands left of the title of a card for which mail waits, shows that mail in the card, and leaves it unread.
    private static func checkRead(_ sample: ClaudeSectionModel, width: CGFloat) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-read-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try MailQueueFixture.write(to: folder)
        func queue() throws -> MailQueue {
            guard case .success(let snapshot)? = MailQueueStore(url: store).read() else { throw CommandError.failure("The invented mail was not read.") }
            return MailQueue(rows: snapshot.rows, peers: snapshot.peers)
        }
        let before = try queue()
        guard before.waitingCounts == [MailQueueFixture.builder: 2, MailQueueFixture.reviewer: 3, MailQueueFixture.docs: 1, MailQueueFixture.webChat: 3] else {
            throw CommandError.failure("The mail that waits for each chat is counted as \(before.waitingCounts).")
        }
        var model = sample
        guard let row = model.rows.first(where: { $0.peer?.messagingName == "example-build" }), let inbox = model.inbox(row) else {
            throw CommandError.failure("The samples have no agent for whom mail can wait.")
        }
        model.waitingMail = [inbox: 3]
        let view = ClaudeSectionView(model: model, width: width)
        view.readTexts = { asked, log in
            asked == inbox && log == nil ? AgentReading.read(inbox: MailQueueFixture.webChat, questionLog: nil, store: store) : AgentReading(parts: [])
        }
        let menu = NSMenu()
        view.add(to: menu)
        func card() -> AgentCardView? { (menu.items.last?.view as? AgentsBoardView)?.allCards.first { $0.rowID == row.stableID } }
        func texts() -> String { card()?.accessibilityValue() as? String ?? "" }
        guard let closed = card(), !closed.readButton.isHidden, closed.readButton.currentTitle == "Read 3",
              (menu.items.last?.view as? AgentsBoardView)?.allCards.filter({ !$0.readButton.isHidden }).map(\.rowID)
                == model.displayedLanes().flatMap(\.rows).filter({ model.readable($0) > 0 && !model.place($0).isHelper }).map(\.stableID) else {
            throw CommandError.failure("Read does not stand on the card with mail alone, with its number.")
        }
        closed.layoutSubtreeIfNeeded()
        guard closed.readButton.frame.width > 0, closed.readButton.frame.maxX < closed.messageButton.frame.minX,
              abs(closed.readButton.frame.minY - closed.messageButton.frame.minY) < 1 else {
            throw CommandError.failure("Read stands at \(closed.readButton.frame), Message at \(closed.messageButton.frame).")
        }
        let height = closed.frame.height
        closed.readButton.press()
        let deadline = Date().addingTimeInterval(5)
        while view.viewOptions.readings.isEmpty, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        guard let open = card(), open.frame.height > height + 100, open.readButton.isActive,
              texts().contains("The build is green on the sample branch."), texts().contains("Step 1: invented line of a long report") else {
            throw CommandError.failure("Read did not show the mail in its card: \(texts())")
        }
        guard try queue() == before else { throw CommandError.failure("Looking at the mail changed it.") }
        open.readButton.press()
        guard view.viewOptions.readings.isEmpty, let again = card(), again.frame.height == height else {
            throw CommandError.failure("Read did not close the card again.")
        }
        // The question of a session is the end of its transcript.
        let log = folder.appendingPathComponent("question.jsonl")
        try Data(#"{"type":"assistant","message":{"content":[{"type":"text","text":"Built.\n\nShall I push it?"}]}}"#.utf8).write(to: log)
        guard AgentReading.read(inbox: nil, questionLog: log.path, store: store).parts == [.init(head: "Asks you", text: "Built.\nShall I push it?")] else {
            throw CommandError.failure("Read does not show the question of a session.")
        }
    }

    /// The chats on claude.ai and in Gemini Web are nowhere on the board: no column, card, number or recipient, and not
    /// in **Copy all**. One that Alexander added by its address is, and a checklist still names a web chat that wrote it.
    private static func checkWebChats(_ model: ClaudeSectionModel) throws {
        let everything = AgentViewOptions(scope: .all)
        guard model.rows.allSatisfy({ $0.peer?.harnessKind != .cloud }),
              !model.copyAllText().contains("cloud-"), model.messagePeers(in: model.displayedRows(for: everything)).allSatisfy({ $0.harnessKind != .cloud }) else {
            throw CommandError.failure("The board knows a web chat that Alexander did not add: \(model.rows.map(model.boardName)).")
        }
        let web = [AgentMailPeer(name: "cloud-07", label: "opus-example-4r8t", harness: "cloud", session: "opus-example-4r8t", live: true, cwd: "",
                                 via: "claude.ai", lastCallAt: model.now, unreadCount: 2, openRequests: 1)]
        var shadow = WebChatShadow(day: WebChatShadow.day(of: model.now))
        let alone = ClaudeSectionModel(telemetry: model.telemetry, sessions: .empty, now: model.now, peers: web, shadow: shadow)
        let quiet = ClaudeSectionView(model: alone, width: 674)
        guard alone.rows.isEmpty, alone.titlesByPeerName == ["cloud-07": "opus-example-4r8t"], quiet.buildContentView() == nil,
              quiet.messageEveryoneButton.isHidden, quiet.subviews.contains(where: { ($0 as? NSTextField)?.stringValue == "none running" }) else {
            throw CommandError.failure("With nobody but web chats the menu does not say that nothing runs: \(alone.rows.map(alone.boardName)).")
        }
        shadow.add("https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb", now: model.now)
        shadow.add("https://gemini.google.com/app/0123456789abcdef", now: model.now)
        let local = model.rows.compactMap(\.session)
        let agy = model.rows.compactMap(\.gemini)
        let added = ClaudeSectionModel(telemetry: model.telemetry, sessions: ClaudeSessionsSnapshot(sessions: local, capturedAt: model.now), now: model.now,
                                       gemini: agy, peers: web, shadow: shadow)
        guard added.displayedLanes(for: everything).map(\.lane) == [.claudeCode, .antigravity, .claudeWeb, .geminiWeb],
              added.rows.count == local.count + agy.count + 2, added.menuWidth(for: everything) == 1_144,
              added.menuWidth(for: everything, maxWidth: 900) == 900 else {
            throw CommandError.failure("The chats added with + have no columns of their own: \(added.rows.map(added.boardName)).")
        }
    }

    private static func checkAgentRows() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        let telemetry = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .operational, label: "TEST", detail: ""),
                                               usage: .unavailable("fixture"), capturedAt: now)
        func peer(_ name: String, _ harness: String, _ id: String, live: Bool = true) -> AgentMailPeer {
            AgentMailPeer(name: name, label: "Review", harness: harness, session: id, live: live,
                          cwd: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("example").path)
        }
        let sample = SessionsPreview.samples(now: now, telemetry: telemetry)
        let sessions = sample.rows.compactMap(\.session)
        let id = sessions[0].sessionId
        let peers = [peer("reviewer", "claude", id.uppercased()), peer("other-fixture", "other", id),
                     peer("app", "app", ""), peer("app", "app", ""), peer("human", "human", ""),
                     peer("retired", "other", "old", live: false), peer("inbox", "claude", "hidden"),
                     peer("remote", "claude", "remote-session"), peer("cloud-review", "cloud", "review")]
        let relay = ClaudeSession(pid: 17, sessionId: "hidden", name: "other-fixture", status: .busy,
                                 cwd: "/fixture/.local/state/agent-mail", startedAt: now, updatedAt: now, version: nil)
        let model = ClaudeSectionModel(telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: sessions + [sessions[0], relay], capturedAt: now), now: now,
            burns: sample.burns, caches: sample.caches, peers: peers, pendingQuestions: ["other-fixture"],
            hiddenSessions: ["hidden"])
        func status(_ name: String) -> AgentRowStatus? { model.rows.first { $0.peer?.name == name }.map(model.status) }
        guard model.rows.count == sessions.count + 3,
              Set(model.rows.compactMap { $0.peer?.name }) == ["reviewer", "other-fixture", "app", "remote"],
              let first = model.rows.first, first.primary(title: model.title(first)) == "@reviewer",
              let cache = status("reviewer"), cache.turn == .working,
              cache.cacheText(at: now).contains("left"),
              cache.cacheText(at: now.addingTimeInterval(3600)).contains("cold"),
              let other = status("other-fixture"), other.turn.needsUser, other.pendingQuestion,
              model.rows.first(where: { $0.peer?.name == "other-fixture" })?.context == "other · ~/example",
              other.cacheText(at: now) == "Cache expiry not reported",
              let app = model.rows.first(where: { $0.peer?.name == "app" }),
              app.context.isEmpty, app.record(title: model.title(app)) == "@app",
              case let cloud = model.row(for: peers[8]),
              cloud.primary(title: nil) == "@cloud-review", cloud.context == "cloud",
              model.detailLines(app, width: 320).map(\.plain) == ["Cache expiry not reported"],
              model.rows[1].primary(title: nil) == sessions[1].name,
              model.status(model.rows[1]).turn == .needsYou,
              model.status(model.rows[2]).turn == .asksYou,
              sample.caches[sessions[0].pid]?.subagents.count == 1 else {
            throw CommandError.failure("Agent identity, question or main-thread cache disagrees across menu surfaces.")
        }

        // A renamed session: its name is the top line, and every value under it says what it is.
        let renamed = AgentMailPeer(name: "claude-example-0123456789", label: "Onboarding guide", harness: "claude",
                                    session: id, live: true, cwd: "/example", address: "Onboarding-guide", ref: "00cf40",
                                    aliases: ["example-6b", "claude-example-0123456789"])
        let named = ClaudeSectionModel(telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [sessions[0]], capturedAt: now), now: now,
            burns: sample.burns, caches: sample.caches, peers: [renamed])
        let labeled = named.rows.first.map { named.detailLines($0, width: 320).map(\.plain) } ?? []
        guard let row = named.rows.first, row.primary(title: named.title(row)) == "@Onboarding-guide",
              !labeled.contains(where: { $0.contains("Track prompt") || $0.contains("0123456789") }),
              labeled.contains("formerly example-6b"),
              row.record(title: named.title(row)).hasPrefix("@Onboarding-guide") else {
            throw CommandError.failure("A renamed session does not lead with its mail address, or shows another name: \(labeled).")
        }
        let renamedView = AgentCardView()
        var renamedCopied: String?
        renamedView.copyText = { renamedCopied = $0 }
        renamedView.update(row, model: named, expanded: true)
        guard renamedView.copyButton.accessibilityPerformPress(),
              let claudeCopied = renamedCopied,
              claudeCopied.contains("Address & harness: @Onboarding-guide · claude ("),
              claudeCopied.contains("Original address: @claude-example-0123456789"),
              claudeCopied.contains("Earlier name: example-6b"),
              claudeCopied.contains("State & PID: "),
              claudeCopied.contains("Workspace: \(sessions[0].cwd)"),
              claudeCopied.contains("Session: \(sessions[0].sessionId)"),
              claudeCopied.contains("Auto title: Track prompt cache changes in the menu"),
              claudeCopied.contains("Cache stats: "), renamedView.toolTip == nil else {
            throw CommandError.failure("Renamed Claude card copy lost labeled headers: \(renamedCopied ?? "nil")")
        }

        let orphan = ClaudeSession(pid: 9, sessionId: "orphan", name: "closed-tab", status: .waiting, cwd: "/example",
                                   startedAt: now, updatedAt: now, version: nil, waitingFor: "dialog open",
                                   terminalClosed: true)
        let closed = ClaudeSectionModel(telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [orphan], capturedAt: now), now: now,
            peers: [peer("closed-tab", "claude", "orphan")])
        guard let lost = closed.rows.first, closed.status(lost).turn == .terminalClosed,
              !closed.status(lost).turn.needsUser,
              lost.record(title: nil).contains("terminal closed, was waiting: dialog open"),
              closed.detailLines(lost, width: 320).contains(where: { $0.plain.hasSuffix("pid 9") }) else {
            throw CommandError.failure("A session whose terminal is gone still asks for an answer.")
        }

        let rowView = AgentCardView()
        var ended: [Int32] = []
        rowView.endSession = { session, _ in ended.append(session.pid) }
        rowView.update(lost, model: closed, expanded: true)
        guard !rowView.exitButton.isHidden, rowView.exitButton.currentTitle == "Exit" else {
            throw CommandError.failure("An expanded terminal session card has no Exit button.")
        }
        rowView.exitButton.press()
        guard ended.isEmpty, rowView.exitButton.currentTitle == "Exit?" else {
            throw CommandError.failure("One click on Exit must only ask.")
        }
        rowView.exitButton.press()
        guard ended == [9], rowView.exitButton.currentTitle == "Exiting…", !rowView.exitButton.isEnabled else {
            throw CommandError.failure("The second click on Exit did not end the session once.")
        }

        let controller = ClaudeMonitor()
        controller.setRoster(peers)
        controller.setPendingQuestions(["other-fixture"])
        func turn() -> ClaudeSessionsSnapshot.Turn? {
            let board = controller.model()
            return board.rows.first { $0.peer?.name == "other-fixture" }.map { board.status($0).turn }
        }
        guard turn() == .asksYou else {
            throw CommandError.failure("The board does not show the open question of an agent.")
        }
        controller.setPendingQuestions([])
        guard turn() == .unknown else {
            throw CommandError.failure("Clearing the scanner result left a stale question.")
        }

        let directory = URL(fileURLWithPath: "/fixture/.local/state/agent-mail")
        let chat = ClaudeSession(pid: 8, sessionId: "fixture-id", name: "agent-mail inbox", status: .busy,
                                 cwd: directory.path, startedAt: now, updatedAt: now, version: nil)
        guard chat.isMailWorker(arguments: ["/bin/claude", "-p", "fixture"], directory: directory),
              !chat.isMailWorker(arguments: ["/bin/claude", "--resume", "inbox"], directory: directory),
              !chat.isMailWorker(arguments: ["/bin/claude", "--", "-p"], directory: directory),
              !chat.isMailWorker(arguments: ["/bin/python", "-p"], directory: directory),
              !chat.isMailWorker(arguments: nil, directory: directory),
              !sessions[0].isMailWorker(arguments: ["claude", "-p"], directory: directory) else {
            throw CommandError.failure("Inbox worker identification must match the launch mode and directory.")
        }
    }

    private static func checkGeminiAgentRows() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        let telemetry = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .operational, label: "TEST", detail: ""),
                                               usage: .unavailable("fixture"), capturedAt: now)
        let agySession = GeminiSession(
            environment: .antigravity,
            sessionId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
            pid: 55_001,
            title: "agy-neon-sample",
            model: "gemini-4-neon-xhigh",
            status: .working,
            cwd: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("example").path,
            lastActiveAt: now,
            recentCalls: 6,
            lastContext: 180_000,
            averageContext: 180_000,
            cache: ImplicitCache(lastRequestAt: now.addingTimeInterval(-22 * 60), requests: 10, misses: 1,
                                 hitRatio: 0.91, recacheTokens: 180_000)
        )
        let webSession = GeminiSession(
            environment: .geminiApp,
            sessionId: "deadbeef12345678",
            title: "Fixture Web Chat",
            status: .open,
            url: "https://gemini.google.com/app/deadbeef12345678",
            browser: "Chrome",
            isActiveTab: true,
            lastActiveAt: now.addingTimeInterval(-120)
        )
        // Expired agent-mail lease for a still-locked local agy chat must still merge into one row.
        let agyPeer = AgentMailPeer(
            name: "neon-example-0123456789", label: "neon-example-0123456789", harness: "agy",
            session: agySession.sessionId.uppercased(), live: false, cwd: agySession.cwd ?? ""
        )
        // Stale live agent-mail lease with no locked local agy process (killed or deleted before Stop)
        // must not appear as a ghost row in Active Sessions or `vitals gemini`.
        let staleAgyPeer = AgentMailPeer(
            name: "neon-stale-deadbeef00", label: "neon-stale-deadbeef00", harness: "agy",
            session: "99999999-9999-4999-8999-999999999999", live: true, cwd: "/example"
        )
        let neonCloud = AgentMailPeer(
            name: "cloud-neon-web-1a2b", label: "neon-web-1a2b", harness: "cloud",
            session: "neon-web-1a2b", live: true, cwd: ""
        )
        let claudeCloud = AgentMailPeer(
            name: "cloud-fable-web-3c4d", label: "fable-web-3c4d", harness: "cloud",
            session: "fable-web-3c4d", live: true, cwd: ""
        )
        let agyTranscript = AgentTranscriptGroup(
            entityKey: "agy:\(agySession.sessionId)",
            files: [
                TranscriptLink(
                    sessionId: agySession.sessionId,
                    path: "/example/transcript.jsonl",
                    fullPath: "/example/transcript_full.jsonl",
                    firstSeenAt: now,
                    isCurrent: true
                )
            ]
        )
        let model = ClaudeSectionModel(
            telemetry: telemetry,
            sessions: .empty,
            now: now,
            gemini: [agySession, webSession],
            peers: [agyPeer, staleAgyPeer, neonCloud, claudeCloud],
            transcripts: ["agy:\(agySession.sessionId)": agyTranscript]
        )
        // A tab without a mail address is no agent of the board; `vitals gemini` still lists it.
        guard model.rows.count == 1, !model.rows.contains(where: { $0.gemini?.environment == .geminiApp }),
              !model.rows.contains(where: { $0.peer?.name == "neon-stale-deadbeef00" }),
              let agyRow = model.rows.first(where: { $0.gemini?.environment == .antigravity }),
              agyRow.primary(title: model.title(agyRow)) == "@neon-example-0123456789",
              agyRow.context == "agy · neon xhigh · ~/example",
              model.status(agyRow).turn == .working,
              model.detailLines(agyRow, width: 320).map(\.plain) == [
                  "cache ◐ 22m idle (no TTL) · hit 91% · misses 1",
                  "jsonl: transcript.jsonl (+full)"
              ],
              // An agy chat draws no fake countdown gauge bar: the variable band (5-90m) is amber
              // and says that Gemini has no fixed TTL.
              model.detailLines(agyRow, width: 320)[0].segments.contains(where: {
                  $0.color == Palette.amber && $0.text == "◐ 22m idle (no TTL)" && $0.gauge == nil
              }),
              let webRow = AgentSessionRow.merge([], gemini: [webSession], peers: [], hiddenSessions: []).first,
              webRow.primary(title: model.title(webRow)) == "Fixture Web Chat",
              webRow.context == "gemini.app · Chrome",
              model.status(webRow).turn == .open,
              model.detailLines(webRow, width: 320).map(\.plain) == [
                  "active tab · gemini.google.com/app/deadbeef12345678"
              ],
              webRow.record(title: nil).contains("https://gemini.google.com/app/deadbeef12345678"),
              model.row(for: neonCloud).context == "gemini.app · cloud", model.row(for: claudeCloud).context == "cloud" else {
            throw CommandError.failure("Gemini Neon rows (agy, gemini.app or relay peer) did not merge or render as expected.")
        }

        let sectionView = ClaudeSectionView(model: model)
        var copiedAll: String?
        sectionView.copyText = { copiedAll = $0 }
        guard let copyAllButton = sectionView.subviews.first(where: { $0.accessibilityLabel() == "Copy all agents" }),
              copyAllButton.accessibilityPerformPress(),
              let allText = copiedAll,
              allText.contains("Address & harness: @neon-example-0123456789 · agy\nModel & effort: neon xhigh\nState & PID: working · pid 55001\n"),
              allText.contains("Conversation: \(agySession.sessionId)\nTitle: agy-neon-sample\nContext & burn: ×6 · 180k (35%) ctx\nCache stats: cache ◐ 22m idle (no TTL) · hit 91% · misses 1\nTranscript paths:\n  jsonl: /example/transcript.jsonl\nEarlier logs, subagents, notes and the rest: vitals copy @neon-example-0123456789 --full"),
              !allText.contains("Fixture Web Chat"), !allText.contains("@cloud-") else {
            throw CommandError.failure("Copy all did not emit labeled multi-block headers: \(copiedAll ?? "nil")")
        }

        // Hosted relay freshness, platform via provenance and clean detail lines.
        let freshGemini = AgentMailPeer(
            name: "cloud-gemini-skillcheck-4m9x", label: "gemini-skillcheck-4m9x", harness: "cloud",
            session: "gemini-skillcheck-4m9x", live: true, cwd: "",
            via: "gemini-web", lastCallAt: now.addingTimeInterval(-120)
        )
        let freshClaude = AgentMailPeer(
            name: "cloud-opus-check-1a2b", label: "opus-check-1a2b", harness: "cloud",
            session: "opus-check-1a2b", live: true, cwd: "",
            via: "claude.ai", lastCallAt: now.addingTimeInterval(-60)
        )
        let staleCloud = AgentMailPeer(
            name: "cloud-opus-rollout-v2k7", label: "opus-rollout-v2k7", harness: "cloud",
            session: "opus-rollout-v2k7", live: true, cwd: "",
            via: "claude.ai", lastCallAt: now.addingTimeInterval(-30 * 60)
        )
        let ancientCloud = AgentMailPeer(
            name: "cloud-opus-old-9z9z", label: "opus-old-9z9z", harness: "cloud",
            session: "opus-old-9z9z", live: false, cwd: "",
            via: "claude.ai", lastCallAt: now.addingTimeInterval(-3 * 86_400)
        )
        let ancientOpenCloud = AgentMailPeer(
            name: "cloud-opus-pending-7p7p", label: "opus-pending-7p7p", harness: "cloud",
            session: "opus-pending-7p7p", live: false, cwd: "",
            via: "claude.ai", lastCallAt: now.addingTimeInterval(-5 * 3600),
            unreadCount: 2, openRequests: 1
        )
        let dormantCloud = AgentMailPeer(
            name: "cloud-opus-notes-3q3q", label: "opus-notes-3q3q", harness: "cloud",
            session: "opus-notes-3q3q", live: false, cwd: "",
            via: "claude.ai", lastCallAt: now.addingTimeInterval(-3 * 86_400),
            unreadCount: 2
        )
        let hostedModel = ClaudeSectionModel(
            telemetry: telemetry, sessions: .empty, now: now,
            peers: [freshGemini, freshClaude, staleCloud, ancientCloud, ancientOpenCloud, dormantCloud]
        )
        // The terminal still lists hosted chats. Idle ghosts (>2h, 0 open, 0 unread) and every one silent for over a day
        // (unread mail or not) are left out; recent (<2h) and pending ones stay.
        let hostedPeers = [freshGemini, freshClaude, staleCloud, ancientCloud, ancientOpenCloud, dormantCloud]
        let hostedRows = AgentSessionRow.merge([], peers: hostedPeers, hiddenSessions: [], now: now)
        guard hostedModel.rows.isEmpty, hostedRows.map({ $0.peer?.name }) == ["cloud-opus-check-1a2b", "cloud-gemini-skillcheck-4m9x",
                                                         "cloud-opus-rollout-v2k7", "cloud-opus-pending-7p7p"],
              let claudeHostedRow = hostedRows.first,
              let geminiHostedRow = hostedRows.first(where: { $0.peer?.name == "cloud-gemini-skillcheck-4m9x" }),
              let pendingHostedRow = hostedRows.first(where: { $0.peer?.name == "cloud-opus-pending-7p7p" }),
              claudeHostedRow.context == "claude.ai · cloud",
              geminiHostedRow.context == "gemini.app · cloud",
              hostedModel.status(claudeHostedRow).turnText == "hosted",
              hostedModel.detailLines(claudeHostedRow, width: 320).map(\.plain) == ["last call 1m ago · hosted relay inbox"],
              hostedModel.detailLines(geminiHostedRow, width: 320).map(\.plain) == ["last call 2m ago · hosted relay inbox"],
              hostedModel.detailLines(pendingHostedRow, width: 320).map(\.plain) == ["last call 5h ago · 1 open · 2 unread · hosted relay inbox"] else {
            throw CommandError.failure("Hosted relay freshness or via platform did not match: rows=\(hostedRows.map { $0.peer?.name ?? "" })")
        }

        // × hides a row for the day; + lists a chat by its address and shows it again.
        let addedURL = "https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"
        var shadow = WebChatShadow(day: WebChatShadow.day(of: now))
        shadow.hide(WebChatShadow.hostedKey("cloud-opus-rollout-v2k7"), now: now)
        shadow.add(addedURL, now: now.addingTimeInterval(-300))
        let shadowModel = ClaudeSectionModel(
            telemetry: telemetry, sessions: .empty, now: now,
            peers: [freshGemini, freshClaude, staleCloud, ancientCloud, ancientOpenCloud, dormantCloud], shadow: shadow
        )
        guard AgentSessionRow.merge([], peers: hostedPeers, hiddenSessions: [], shadow: shadow, now: now).map({ $0.shadowKey ?? "" })
                == ["cloud:cloud-opus-check-1a2b", "cloud:cloud-gemini-skillcheck-4m9x", "cloud:cloud-opus-pending-7p7p", "link:\(addedURL)"],
              shadowModel.rows.count == 1, let addedRow = shadowModel.rows.last,
              addedRow.context == "claude.ai · added",
              addedRow.primary(title: nil) == "claude.ai chat 5bc5c9fa",
              shadowModel.detailLines(addedRow, width: 320).map(\.plain) == ["added 5m ago · claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"],
              shadowModel.copyText(for: addedRow).contains("URL: \(addedURL)") else {
            throw CommandError.failure("× or + did not change Active Sessions: \(shadowModel.rows.map { $0.shadowKey ?? "" })")
        }
        let hostedView = AgentCardView()
        var hidden: String?
        hostedView.onHide = { hidden = $0 }
        hostedView.update(addedRow, model: shadowModel, expanded: true)
        guard !hostedView.hideButton.isHidden, hostedView.exitButton.isHidden,
              hostedView.hideButton.accessibilityLabel() == "Remove",
              (hostedView.accessibilityChildren() ?? []).contains(where: { ($0 as AnyObject) === hostedView.hideButton }) else {
            throw CommandError.failure("The open card of an added chat did not offer Remove as a reachable button.")
        }
        hostedView.hideButton.press()
        guard hidden == "link:\(addedURL)" else {
            throw CommandError.failure("Remove on the card of an added chat did not name it: \(String(describing: hidden))")
        }

        let rowView = AgentCardView()
        var agyCopied: String?
        var endedAgy: [String] = []
        rowView.copyText = { agyCopied = $0 }
        rowView.endAgySession = { session, finished in
            endedAgy.append(session.sessionId)
            finished(.exited)
        }
        rowView.update(agyRow, model: model, expanded: true)
        guard !rowView.exitButton.isHidden, rowView.exitButton.currentTitle == "Exit", rowView.hideButton.isHidden,
              model.compactContext(agyRow).text == "35%",
              (rowView.accessibilityValue() as? String)?.contains("\n180k (35%) ctx") == true,
              rowView.copyButton.accessibilityPerformPress(),
              agyCopied == model.copyText(for: agyRow), agyCopied?.contains("Model & effort: neon xhigh") == true,
              rowView.toolTip == nil else {
            throw CommandError.failure("Standalone agy cards must offer Exit when expanded, show how near the chat is to its compaction, and copy labeled headers.")
        }
        // Copy leaves out what Copy full has, and an agent without a log has nothing more to give.
        rowView.layoutSubtreeIfNeeded()
        guard agyCopied?.contains("transcript_full") == false, rowView.copyFullButton.accessibilityPerformPress(),
              agyCopied?.contains("\n  jsonl full: /example/transcript_full.jsonl") == true, agyCopied?.contains("--full") == false,
              rowView.copyFullButton.frame.minX >= rowView.drawerCopyButton.frame.maxX,
              rowView.copyFullButton.frame.maxX <= rowView.exitButton.frame.minX else {
            throw CommandError.failure("Copy full does not give the whole agent, or lies over another button: \(agyCopied ?? "nothing copied")")
        }
        // Off the main thread: the click returns before the text is there.
        Clipboard.readsAside = true
        agyCopied = nil
        rowView.copyFullButton.press()
        let answered = agyCopied != nil
        let deadline = Date().addingTimeInterval(5)
        while agyCopied == nil, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        Clipboard.readsAside = false
        guard !answered, agyCopied == model.copyText(for: agyRow, full: true) else {
            throw CommandError.failure("Copy full holds up the menu while it reads the log, or copies nothing.")
        }
        rowView.exitButton.press()
        guard endedAgy.isEmpty, rowView.exitButton.currentTitle == "Exit?" else {
            throw CommandError.failure("One click on agy Exit must only ask.")
        }
        rowView.exitButton.press()
        guard endedAgy == [agySession.sessionId], rowView.exitButton.currentTitle == "Exited" else {
            throw CommandError.failure("The second click on agy Exit did not end the session once: \(endedAgy)")
        }

        // Shared-server agy rows never expose Exit (would signal the shared server process) and show detached context.
        let detachedSession = GeminiSession(
            environment: .antigravity, sessionId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
            pid: 55_099, title: "detached-chat", model: "gemini-4-neon-xhigh", status: .working,
            cwd: "/example", lastActiveAt: now, isSharedServer: true, isDetached: true
        )
        let detachedModel = ClaudeSectionModel(
            telemetry: telemetry,
            geminiUsage: GeminiUsageSnapshot(
                usage: .available([
                    GeminiUsageRow(id: "gemini-5h", label: "Gemini · 5-hour", fraction: 0.06, detail: "6% · resets 4h", utilization: 6),
                    GeminiUsageRow(id: "gemini-weekly", label: "Gemini · Weekly", fraction: 0.76, detail: "76% · resets 3d", utilization: 76)
                ]),
                capturedAt: now
            ),
            sessions: .empty,
            now: now,
            gemini: [detachedSession]
        )
        guard let detachedRow = detachedModel.rows.first,
              detachedRow.context == "agy (detached) · neon xhigh · /example",
              detachedModel.copyText(for: detachedRow).contains("State: working (detached on shared server)\n"),
              detachedModel.usageBars.map(\.label) == ["Gemini · 5-hour", "Gemini · Weekly"] else {
            throw CommandError.failure("Detached shared-server agy row or compact Gemini usage bars did not match.")
        }
        let detachedView = AgentCardView()
        detachedView.update(detachedRow, model: detachedModel, expanded: true)
        guard detachedView.exitButton.isHidden else {
            throw CommandError.failure("Shared-server agy cards must hide Exit so one card never kills the shared server.")
        }
        for (window, offered) in [(nil, false), (55_100, true)] as [(Int32?, Bool)] {
            let attached = GeminiSession(environment: .antigravity, sessionId: detachedSession.sessionId, pid: 55_099,
                                         status: .idle, cwd: "/example", isSharedServer: true, windowPID: window)
            let attachedModel = ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now, gemini: [attached])
            detachedView.update(attachedModel.rows[0], model: attachedModel, expanded: true)
            guard detachedView.exitButton.isHidden != offered,
                  !attachedModel.copyText(for: attachedModel.rows[0]).contains("55099"),
                  (attachedModel.rows[0].exitKey != nil) == offered else {
                throw CommandError.failure("A shared-server card offers Exit when its window is known, and only then: \(String(describing: window))")
            }
        }
        // A chat without a window has Exit while mail wakes it, and the question says what stays behind.
        let mailedModel = ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now, gemini: [detachedSession], peers: [
            AgentMailPeer(name: "neon-example-d", label: "x", harness: "agy", session: detachedSession.sessionId, live: true, cwd: "/example")
        ])
        let leaves = "12 unread mails, a report owed"
        var signedOut: [String] = []
        let mailedView = AgentCardView(width: 290)
        mailedView.copyText = { _ in }
        mailedView.leftBehind = { _ in leaves }
        mailedView.endAgySession = { session, finished in
            signedOut.append(session.sessionId)
            finished(.stillInMail)
        }
        mailedView.update(mailedModel.rows[0], model: mailedModel, expanded: true)
        mailedView.exitButton.press()
        mailedView.layoutSubtreeIfNeeded()
        guard signedOut.isEmpty, mailedView.exitButton.currentTitle == "Exit? \(leaves)", mailedView.drawerCopyButton.isHidden,
              mailedView.exitButton.frame.width > 220 else {
            throw CommandError.failure("The question of Exit must say what stays behind: \(mailedView.exitButton.currentTitle)")
        }
        mailedView.exitButton.press()
        guard signedOut == [detachedSession.sessionId], mailedView.exitButton.currentTitle == "Still gets mail", !mailedView.drawerCopyButton.isHidden else {
            throw CommandError.failure("Exit on a chat without a window must sign it out, and say when that failed: \(mailedView.exitButton.currentTitle)")
        }
        let window = AgentsPanelModel(section: mailedModel)
        window.leftBehind = { _ in leaves }
        window.askingTime = 0.3
        window.exitClicked(for: mailedModel.rows[0])
        guard window.exitLeaves == leaves, window.isExitArmed(for: mailedModel.rows[0].exitKey ?? "") else {
            throw CommandError.failure("The Agents window must say what Exit leaves behind.")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
        guard window.armedExitKey == nil, window.armedExitUntil == nil else {
            throw CommandError.failure("Exit in the Agents window still asks after its time.")
        }
        let usageSection = ClaudeUsagePanelView(model: detachedModel, width: 320)
        usageSection.layoutSubtreeIfNeeded()
        let metricBars = usageSection.subviews.compactMap { $0 as? MetricBarView }
        guard metricBars.count == 2,
              metricBars.map({ $0.accessibilityLabel() }) == ["Gemini · 5-hour", "Gemini · Weekly"] else {
            throw CommandError.failure("Compact Gemini quota bars did not render beside the launcher: \(metricBars.count)")
        }

        let claudeSession = ClaudeSession(
            pid: 55_002, sessionId: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", name: "claude-1m",
            status: .idle, cwd: "/example", startedAt: now, updatedAt: now, version: "2.1.337"
        )
        var claudeModel = ClaudeSectionModel(
            telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [claudeSession], capturedAt: now),
            now: now,
            peers: [AgentMailPeer(name: "claude-1m", label: "claude-1m", harness: "claude", session: claudeSession.sessionId, live: true, cwd: "/example")]
        )
        let claudeRow = claudeModel.rows[0]
        // How full the session is, not the average of its calls. Seen on 2026-12-23: 49 own calls of 757k and 53 of its
        // subagents of 113k made an average of 422k while the session stood at 795k.
        for (counts, last, percent, words) in [(TokenCounts(), 1_000_000, "100%", "1.0M (100%) ctx"),
                                               (TokenCounts(calls: 102, cacheRead: 102 * 422_176), 795_315, "80%", "795k (80%) ctx"),
                                               // Without a latest call the average has to do.
                                               (TokenCounts(calls: 10, cacheRead: 3_563_000), nil, "36%", "356k (36%) ctx")] as [(TokenCounts, Int?, String, String)] {
            claudeModel.burns = [claudeSession.pid: SessionBurn(pid: claudeSession.pid, name: claudeSession.name, cwd: claudeSession.cwd,
                                                                counts: counts, minutes: 15, lastContext: last)]
            rowView.update(claudeRow, model: claudeModel, expanded: false)
            guard claudeModel.compactContext(claudeRow).text == percent,
                  (rowView.accessibilityValue() as? String)?.contains(words) == true else {
                throw CommandError.failure("Claude cards must show token usage with 1M-base percentage, not \(claudeModel.compactContext(claudeRow).text) for \(words).")
            }
        }
        for (age, chip) in [(0.0, "60m"), (61, "58m"), (3_541, "59s"), (3_600, "cold")] {
            claudeModel.caches = [claudeSession.pid: SessionCache(main: PromptCache(ttl: 3_600, lastRequestAt: now.addingTimeInterval(-age),
                                                                                    requests: 1, hitRatio: 0.9, recacheTokens: 1_000))]
            guard claudeModel.compactCacheChip(claudeRow)?.text == chip else {
                throw CommandError.failure("The card of a Claude session gives its cache \(claudeModel.compactCacheChip(claudeRow)?.text ?? "no time"), not \(chip).")
            }
        }
    }

    /// One scan over many logs must not keep the bytes of all of them until it ends.
    private static func checkReadingMemory() throws {
        let home = ClaudeHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("vitals-reading-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: home.root) }
        let now = Date()
        let sessions = (1...32).map { ClaudeSession(pid: $0, sessionId: "log-\($0)", name: "log", status: .idle, cwd: "/example", startedAt: now, updatedAt: now, version: nil) }
        let folder = home.root.appendingPathComponent("projects/\(ClaudeTranscripts.slug("/example"))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let megabyte = Data(String(repeating: #"{"type":"example","text":"\#(String(repeating: "x", count: 990))"}"# + "\n", count: 1_100).utf8)
        for session in sessions { try megabyte.write(to: folder.appendingPathComponent("\(session.sessionId).jsonl")) }
        func used() throws -> Int {
            guard let bytes = Sampler.footprint(getpid()) else { throw CommandError.failure("The memory of this process could not be read.") }
            return Int(bytes) / 1_048_576
        }
        let before = try used(), read = SessionTranscriptScanner.bytesRead.withLock { $0 }
        _ = SessionTranscriptScanner().scan(sessions, autoFix: [:], home: home, now: now)
        let kept = try used() - before
        guard SessionTranscriptScanner.bytesRead.withLock({ $0 }) - read > 30 << 20 else { throw CommandError.failure("The invented logs were not read.") }
        guard kept < 16 else { throw CommandError.failure("Reading 32 logs of 1 MB kept \(kept) MB until the scan ended.") }
    }

    private static func checkTranscriptsMenu() throws {
        let now = Date(timeIntervalSince1970: 100_000)
        let telemetry = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .operational, label: "TEST", detail: ""),
                                               usage: .unavailable("fixture"), capturedAt: now)
        let session = ClaudeSession(pid: 99, sessionId: "22222222-2222-4222-8222-222222222222",
                                    name: "worker-renamed", status: .idle, cwd: "/example",
                                    startedAt: now, updatedAt: now, version: "2.1.336")
        let group = AgentTranscriptGroup(
            entityKey: "claude:pid:99@100000",
            files: [
                TranscriptLink(sessionId: "22222222-2222-4222-8222-222222222222",
                               path: "/example/22222222-2222-4222-8222-222222222222.jsonl",
                               firstSeenAt: now, isCurrent: true),
                TranscriptLink(sessionId: "11111111-1111-4111-8111-111111111111",
                               path: "/example/11111111-1111-4111-8111-111111111111.jsonl",
                               firstSeenAt: now.addingTimeInterval(-600), isCurrent: false)
            ],
            subagents: [
                SubagentTranscript(id: "agent-1", label: "Explore fixture",
                                   parentSessionId: "11111111-1111-4111-8111-111111111111",
                                   path: "/example/subagents/agent-1.jsonl", depth: 1)
            ],
            stickyCustomTitle: "Renamed"
        )
        let model = ClaudeSectionModel(
            telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [session], capturedAt: now),
            now: now,
            transcripts: ["claude:99": group]
        )
        guard let row = model.rows.first else {
            throw CommandError.failure("Missing row in transcript menu check.")
        }
        let lines = model.detailLines(row, width: 320).map(\.plain)
        guard lines.contains("jsonl: 22222222….jsonl · +1 earlier") else {
            throw CommandError.failure("Compact transcript line missing on agent row: \(lines)")
        }
        let short = model.copyText(for: row)
        guard short.contains("22222222-2222-4222-8222-222222222222.jsonl"), !short.contains("11111111"), !short.contains("Explore fixture") else {
            throw CommandError.failure("Copy does not keep to the log of the chat itself: \(short)")
        }
        let tip = model.copyText(for: row, full: true)
        guard tip.contains("22222222-2222-4222-8222-222222222222.jsonl"),
              tip.contains("earlier jsonl: /example/11111111-1111-4111-8111-111111111111.jsonl"),
              tip.contains("Explore fixture: /example/subagents/agent-1.jsonl") else {
            throw CommandError.failure("The copied record did not list current, earlier and subagent .jsonl paths: \(tip)")
        }
        let transcriptsMenu = TranscriptsMenu()
        guard let rootItem = transcriptsMenu.makeItem(model: model),
              rootItem.attributedTitle?.string == "Transcripts · 3 files",
              let rootSub = rootItem.submenu,
              let agentSub = rootSub.items.first?.submenu,
              agentSub.items.contains(where: { $0.title.contains("22222222-2222-4222-8222-222222222222.jsonl") }),
              agentSub.items.contains(where: { $0.title.contains("11111111….jsonl") }),
              agentSub.items.contains(where: { $0.title.contains("Explore fixture") }) else {
            throw CommandError.failure("Transcripts submenu did not expose current, earlier and subagent .jsonl items.")
        }
        // A tooltip covers the choices that open beside its item.
        let files = agentSub.items.filter { $0.submenu != nil }
        guard files.count == 3, files.allSatisfy({ $0.toolTip == nil && $0.submenu?.item(withTitle: "Show in Finder") != nil }),
              files.first?.submenu?.items.first?.attributedTitle?.string.hasSuffix("22222222-2222-4222-8222-222222222222.jsonl") == true else {
            throw CommandError.failure("A transcript file has a tooltip over its choices, or its choices do not show the path.")
        }
        let emptyModel = ClaudeSectionModel(telemetry: telemetry, sessions: .empty, now: now)
        guard !transcriptsMenu.update(model: emptyModel) else {
            throw CommandError.failure("TranscriptsMenu.update should request re-render when transcripts disappear.")
        }
    }

    private static func checkRegistryEvents() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let home = ClaudeHome(root: directory.appendingPathComponent("claude"))
        let desktop = directory.appendingPathComponent("desktop", isDirectory: true)
        let workspace = directory.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let instructionFile = workspace.appendingPathComponent("CLAUDE.md")
        try Data("# initial\n".utf8).write(to: instructionFile)
        let file = home.sessionsDirectory.appendingPathComponent("7.json")
        let session = ClaudeSession(pid: 7, sessionId: "demo", name: "local", status: .idle, cwd: workspace.path,
                                    startedAt: .distantPast, updatedAt: .distantPast, version: nil)
        let scope = SessionEventPaths(home: home, desktop: desktop,
                                      sessions: [session], fixes: [:])
        let project = home.root.appendingPathComponent("projects/\(ClaudeTranscripts.slug(session.cwd))")
        let main = project.appendingPathComponent("demo.jsonl")
        let physicalWorkspace = workspace.resolvingSymlinksInPath().path
        let coversWorkspace = scope.roots.contains { root in
            root == workspace.path || root == physicalWorkspace
                || workspace.path.hasPrefix(root + "/") || physicalWorkspace.hasPrefix(root + "/")
        }
        guard !coversWorkspace,
              scope.requiresDiscovery(for: file.path) == true,
              scope.requiresDiscovery(for: main.path) == false,
              scope.requiresDiscovery(for: instructionFile.path) == false,
              scope.requiresDiscovery(for: project.appendingPathComponent("demo/subagents/worker.jsonl").path) == false,
              scope.requiresDiscovery(for: project.appendingPathComponent("old.jsonl").path) == nil else {
            throw CommandError.failure("Session observation included unrelated history, watched workspace root recursively, or missed a live input.")
        }

        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let observer = SessionRegistryObserver()
        defer { observer.stop() }
        var changes = 0
        var transcriptChanges = 0
        func awaitChange(after previous: Int, transcriptsOnly: Bool = false) throws {
            let deadline = Date().addingTimeInterval(6)
            while (transcriptsOnly ? transcriptChanges : changes) == previous, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            guard (transcriptsOnly ? transcriptChanges : changes) > previous else {
                throw CommandError.failure("Missing session filesystem event.")
            }
        }
        observer.observe(scope, since: FSEventsGetCurrentEventId()) { discovery in
            changes += 1
            if !discovery { transcriptChanges += 1 }
        }
        try FileManager.default.createDirectory(at: home.sessionsDirectory, withIntermediateDirectories: true)
        try Data("before".utf8).write(to: file)
        try awaitChange(after: 0)
        let registered = changes
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("update".utf8))
        try handle.close()
        try awaitChange(after: registered)
        let written = changes
        try Data("replacement".utf8).write(to: file, options: .atomic)
        try awaitChange(after: written)

        let beforeTranscript = transcriptChanges
        try Data("fixture".utf8).write(to: main)
        try awaitChange(after: beforeTranscript, transcriptsOnly: true)

        let beforeInstruction = transcriptChanges
        try Data("# atomic edit\n".utf8).write(to: instructionFile, options: .atomic)
        try awaitChange(after: beforeInstruction, transcriptsOnly: true)

        observer.stop()
        let afterStop = transcriptChanges
        try Data("# after stop\n".utf8).write(to: instructionFile, options: .atomic)
        let settle = Date().addingTimeInterval(0.3)
        while Date() < settle { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard transcriptChanges == afterStop else {
            throw CommandError.failure("SessionRegistryObserver fired an instruction-file event after stop().")
        }
    }

    private static func checkFirstRunBurn() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let config = home.appendingPathComponent(".claude", isDirectory: true)
        let registry = config.appendingPathComponent("sessions", isDirectory: true)
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: registry, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        let entry: [String: Any] = [
            "pid": pid, "sessionId": "example-id", "name": "Local chat", "cwd": home.path,
            "startedAt": Int64(Date().timeIntervalSince1970 * 1000), "status": "idle"
        ]
        try JSONSerialization.data(withJSONObject: entry).write(to: registry.appendingPathComponent("\(pid).json"))

        let mail = bin.appendingPathComponent("agent-mail")
        let script = """
        #!/bin/sh
        [ "$#" -eq 3 ] && [ "$1" = list ] && [ "$2" = --json ] && [ "$3" = --snapshot ] || exit 64
        exec /bin/cat "$HOME/registered.json"
        """
        try Data(script.utf8).write(to: mail)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mail.path)
        let registered = home.appendingPathComponent("registered.json")
        func runBurn() throws -> String {
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["burn"]
            process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "CLAUDE_CONFIG_DIR": config.path]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CommandError.failure("Fixture burn command failed.") }
            return String(decoding: data, as: UTF8.self)
        }

        let peer = AgentMailPeer(name: "first-run-reviewer", label: "Review", harness: "claude",
                                 session: "EXAMPLE-ID", live: true, cwd: home.path)
        try JSONEncoder().encode([peer]).write(to: registered)
        let first = try runBurn()
        guard first.contains("session   @first-run-reviewer pid \(pid) ") else {
            throw CommandError.failure("A fresh burn process did not resolve its registered address before menu startup.")
        }
        try Data("[]".utf8).write(to: registered)
        let second = try runBurn()
        guard second.contains("session   Local chat pid \(pid) "), !second.contains("@first-run-reviewer") else {
            throw CommandError.failure("A fresh burn process retained an address removed from the roster.")
        }
    }

    private static func checkServersAndTools() throws {
        let now = Date()
        let servers = (1...9).map { index in
            MCPServer(name: "server-\(index)", scope: .user, transport: .stdio(command: "fixture", arguments: [], environment: [:]),
                      workingDirectory: nil, status: ["/example": .enabled])
        }
        let tools = (1...42).map { MCPTool(name: "tool-\($0)", description: "Fixture tool \($0)") }
        let cache = MCPToolCache(records: ["server-9": MCPProbeRecord(tools: tools, error: nil, probedAt: now)])
        var copied: String?
        let mcp = MCPMenu(snapshot: MCPSnapshot(servers: servers, projects: ["/example"], capturedAt: now),
                          cache: cache) { copied = $0 }
        let menu = NSMenu()
        mcp.addItems(to: menu, width: 352)
        menu.update()
        guard let moreServers = menu.item(withTitle: "Show 1 more server"), moreServers.isEnabled,
              let server = moreServers.submenu?.items.first?.submenu,
              server.item(withTitle: "Probe tools now (launches the server)") != nil,
              server.item(withTitle: "Copy ToolSearch query (42 tools)") != nil else {
            throw CommandError.failure("The hidden MCP server lost its server menu.")
        }
        guard let moreTools = server.item(withTitle: "Show 2 more tools"), moreTools.isEnabled,
              let hidden = moreTools.submenu, hidden.items.map(\.title) == ["tool-41", "tool-42"] else {
            throw CommandError.failure("The hidden MCP tools were unavailable or reordered.")
        }
        hidden.performActionForItem(at: 1)
        guard copied == MCPText.callableName(server: "server-9", tool: "tool-42") else {
            throw CommandError.failure("The hidden MCP tool did not copy its callable name.")
        }
        try checkServerSwitch()
    }

    /// The window keeps a server's row while it is open, so each click has to turn round what the one before it did.
    private static func checkServerSwitch() throws {
        let home = ClaudeHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("vitals-mcp-\(UUID().uuidString)", isDirectory: true))
        try FileManager.default.createDirectory(at: home.root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home.root) }
        try Data(#"{"mcpServers": {"fixture": {"type": "stdio", "command": "/usr/bin/true"}}}"#.utf8).write(to: home.configFileURL)
        let mcp = MCPMenu(cache: MCPToolCache(), home: home)
        defer { withExtendedLifetime(mcp) {} }
        mcp.reload(sessionDirectories: [])
        let menu = NSMenu()
        mcp.addItems(to: menu, width: 440, visibleLimit: .max)
        guard let row = menu.items.first(where: { ($0.view as? MenuListRowContent)?.rowLabel == "fixture" }), let choices = row.submenu,
              let words = row.view as? MenuListRowContent else {
            throw CommandError.failure("The MCP server of this check has no row with choices.")
        }
        // A click recognizer of its own takes the click that opens the choices.
        guard row.view?.gestureRecognizers.isEmpty == true else {
            throw CommandError.failure("The MCP server's view takes the click that opens its choices.")
        }
        for (title, after) in [("✓ ~", "disabled"), ("○ ~ · disabled", "enabled"), ("✓ ~", "disabled")] {
            // What AppKit does when the choices open.
            choices.delegate?.menuNeedsUpdate?(choices)
            let index = choices.indexOfItem(withTitle: title)
            guard index >= 0 else {
                throw CommandError.failure("The MCP choices do not offer \(title): \(choices.items.map(\.title)).")
            }
            choices.performActionForItem(at: index)
            let config = try JSONSerialization.jsonObject(with: Data(contentsOf: home.configFileURL)) as? [String: Any]
            let project = (config?["projects"] as? [String: Any])?[FileManager.default.homeDirectoryForCurrentUser.path] as? [String: Any]
            guard (project?["disabledMcpServers"] as? [String] ?? []).contains("fixture") == (after == "disabled"), words.rowValue.hasPrefix(after) else {
                throw CommandError.failure("After \(title) the MCP server is not \(after): \(words.rowValue).")
            }
        }
    }
}
