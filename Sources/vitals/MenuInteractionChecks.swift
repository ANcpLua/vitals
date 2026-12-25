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
        let snapshot = processSnapshot()
        try checkPlacement(snapshot)
        try checkMembers(snapshot)
        try checkProcessTitles(snapshot)
        try checkSessions()
        try checkColdSessions()
        try checkAgentRows()
        try checkGeminiAgentRows()
        try checkTranscriptsMenu()
        try checkRegistryEvents()
        try checkFirstRunBurn()
        try checkServersAndTools()
        try XClipsPanelChecks.run()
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
              clean == ["@localOrchestrator-01", "@nightly-analyzer", "@localWorker-02", "@RefTrace-21", "@example-build", "@neon-review",
                        "@cloud-neon-web-7k2p", "@cloud-opus-review-4r8t", "@neon-skill-check", "@helium-refactor", nobody],
              allRows.map(model.boardName).filter({ !clean.contains($0) }) == ["@example-6b"],
              model.isDetachedCold(cleanRows[9]), !model.isDetachedCold(cleanRows[8]) else {
            throw CommandError.failure("The board does not list main agents with their helpers below and the nameless last: \(clean).")
        }
        try checkBoardLooks(model, rows: allRows)
        // In its own column a helper of another column's agent stands alone.
        guard let agy = model.displayedLanes().first(where: { $0.lane == .antigravity }), model.attachedHelpers(in: agy.rows).isEmpty else {
            throw CommandError.failure("The detached agy chats look like helpers of the agy chat above them.")
        }
        try checkBoardOrder(now: now, telemetry: telemetry)
        try checkTitles(now: now, telemetry: telemetry)
        try checkRoleDesk(now: now, telemetry: telemetry)
        try checkTyping()
        // Copy all always prints every agent, including hidden detached workers and cold sessions.
        let copyAll = model.copyAllText()
        guard copyAll.contains("Background skill check"),
              copyAll.contains("Stale detached refactor"),
              copyAll.contains("@example-6b"), copyAll.contains("Sort the example files") else {
            throw CommandError.failure("Copy all dropped a detached or cold agent.")
        }

        let cleanLanes = model.displayedLanes(for: AgentViewOptions())
        guard cleanLanes.map(\.lane) == [.claudeCode, .antigravity, .claudeWeb, .geminiWeb],
              model.usesMultiColumnLayout(for: AgentViewOptions()),
              model.menuWidth(for: AgentViewOptions()) == 1_144,
              model.menuWidth(for: AgentViewOptions(), maxWidth: 900) == 900,
              model.menuWidth(for: AgentViewOptions(layout: .list)) == MenuBarController.menuWidth else {
            throw CommandError.failure("Multi-lane grouping or adaptive width clamping failed for 4 lanes.")
        }
        // Verify MenuTopRowView pairs the 352pt LauncherView beside ClaudeUsagePanelView without overlap.
        let topLauncher = LauncherView(entries: [], width: 352) {}
        let topUsage = ClaudeUsagePanelView(model: model, width: 420)
        let topRow = MenuTopRowView(launcher: topLauncher, usagePanel: topUsage, width: 780)
        topRow.layoutSubtreeIfNeeded()
        guard topLauncher.frame.width == 352, topUsage.frame.minX >= topLauncher.frame.maxX else {
            throw CommandError.failure("MenuTopRowView did not place 352pt LauncherView cleanly beside ClaudeUsagePanelView.")
        }

        ClaudeSectionView.closedNote = nil
        @MainActor final class Log { var copied: [String] = []; var ended: [[Int32]] = [] }
        let log = Log()
        let boardWidth = model.menuWidth(for: AgentViewOptions())
        let view = ClaudeSectionView(model: model, width: boardWidth, options: AgentViewOptions(), showsUsageSection: false)
        view.copyText = { log.copied.append($0) }
        view.endSessions = { sessions, finished in
            log.ended.append(sessions.map(\.pid))
            finished(sessions)
        }
        let menu = NSMenu()
        view.add(to: menu)
        guard menu.items.count == 2,
              let board = menu.items[1].view as? AgentsBoardView,
              board.columns.map(\.lane) == [.claudeCode, .antigravity, .claudeWeb, .geminiWeb],
              board.allCards.count == cleanRows.count else {
            throw CommandError.failure("Columns mode did not render 4 platform lane columns with \(cleanRows.count) cards.")
        }
        // A new reading of the same agents changes the cards that are there.
        guard view.update(SessionsPreview.samples(now: now.addingTimeInterval(1), telemetry: telemetry)),
              menu.items[1].view === board, board.allCards.count == cleanRows.count else {
            throw CommandError.failure("The columns were built anew for a reading of the same agents.")
        }

        // Switching to List mode renders each card as its own menu item cleanly.
        guard let layoutBtn = view.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Toggle platform columns or single list" }) else {
            throw CommandError.failure("Multi-lane header did not expose the Columns/List toggle button.")
        }
        layoutBtn.press()
        guard view.viewOptions.layout == .list, menu.items.count == 1 + cleanRows.count else {
            throw CommandError.failure("Switching to List mode did not flatten the board into individual card items.")
        }
        layoutBtn.press()
        guard view.viewOptions.layout == .columns, menu.items.count == 2 else {
            throw CommandError.failure("Switching back to Columns mode did not restore the multi-lane board.")
        }

        guard let close = view.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Close cold sessions" }),
              !close.isHidden, close.currentTitle == "Close 1" else {
            throw CommandError.failure("The filter bar did not offer Close 1 for its one cold session.")
        }
        close.press()
        guard close.currentTitle == "Close 1?", log.ended.isEmpty, log.copied.isEmpty else {
            throw CommandError.failure("One click on Close 1 already ended sessions, or did not ask.")
        }
        close.press()
        guard log.ended == [[41_003]], log.copied.count == 1, close.currentTitle == "closed 1 · copied",
              log.copied[0].hasPrefix("1 Claude Code session was closed because its prompt cache was cold."),
              log.copied[0].contains("@example-6b · /Users/example/RiderProjects/example"),
              log.copied[0].contains("resume: cd '/Users/example/RiderProjects/example' && claude --resume '00000000-0000-4000-8000-000000041003'") else {
            throw CommandError.failure("The second click did not end the cold session and copy its handoff prompt: \(log.ended), \(log.copied.first?.prefix(200) ?? "nothing copied").")
        }
        ClaudeSectionView.closedNote = nil
    }

    /// What each place looks like and says, open and closed, and that no other name shows up.
    private static func checkBoardLooks(_ model: ClaudeSectionModel, rows: [AgentSessionRow]) throws {
        // The title stands in the second line of a card and nowhere in the first; other names never show.
        let foreign = ["Label of", "earlier-", "-example-", "Explore desktop"]
        let titles = ["@localOrchestrator-01": "Sessions view", "Not in the mail list": "Sort the example files"]
        var heights: [String: Set<CGFloat>] = [:]
        let attached = model.attachedHelpers(in: rows)
        guard Set(rows.filter { attached.contains($0.stableID) }.map(model.boardName)) == ["@nightly-analyzer", "@localWorker-02"] else {
            throw CommandError.failure("A helper stands below an agent that is not its own.")
        }
        for row in rows {
            let place = model.place(row)
            for expanded in [false, true] {
                let card = AgentCardView(width: 320)
                card.update(row, model: model, expanded: expanded, attached: attached.contains(row.stableID))
                card.layoutSubtreeIfNeeded()
                func texts(_ view: NSView) -> [String] {
                    (view.isHidden ? [] : [(view as? NSTextField)?.stringValue, view.toolTip].compactMap { $0 }
                        + view.subviews.filter { !$0.isHidden }.flatMap(texts)) + [view.accessibilityLabel() ?? ""]
                }
                let shown = texts(card)
                if let name = foreign.first(where: { name in shown.contains { $0.contains(name) } }) {
                    throw CommandError.failure("The board shows \(name) beside the mail address of \(model.boardName(row)): \(shown).")
                }
                let name = model.boardName(row)
                if let title = titles[name], !shown.contains(where: { $0.hasPrefix(title) && !$0.hasPrefix(name) }) {
                    throw CommandError.failure("\(name) does not say what it is about: \(shown).")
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
                switch place {
                case .main(let name):
                    if !expanded { heights["main", default: []].insert(card.frame.height) }
                    guard card.accessibilityLabel() == name, shown.contains(name), !card.copyButton.isHidden else {
                        throw CommandError.failure("The main agent \(name) reads \(String(describing: card.accessibilityLabel())).")
                    }
                case .helper(let name):
                    if !expanded { heights["helper", default: []].insert(card.frame.height) }
                    guard card.accessibilityLabel() == "Helper \(name)", shown.contains(where: { $0.hasPrefix((attached.contains(row.stableID) ? "↳ " : "◦ ") + name) }), card.copyButton.isHidden else {
                        throw CommandError.failure("The helper \(name) reads \(String(describing: card.accessibilityLabel())), \(shown).")
                    }
                case .unlisted:
                    // It opens like any other card, by click and by VoiceOver.
                    var toggled = 0
                    card.onToggleExpand = { _ in toggled += 1 }
                    _ = card.perform(Selector(("cardClicked")))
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
        let titles = [1, 2, 3].map { model.chatTitle(row($0)) }
        guard titles == ["after the clear", "Automatic title", "renamed here"],
              model.rows.first(where: { $0.peer != nil }).flatMap(model.chatTitle) == "opus-plan-1a2b" else {
            throw CommandError.failure("The titles read \(titles).")
        }
        guard model.displayedRows(for: AgentViewOptions(scope: .all, searchQuery: "automatic title")).map({ $0.session?.pid }) == [2] else {
            throw CommandError.failure("A title on the board is not found by search.")
        }
        guard model.resumeCommand(row(1)) == "claude --resume \(id)", model.resumeCommand(row(2)) == nil, model.resumeCommand(row(3)) == nil else {
            throw CommandError.failure("Something else than a session ID goes into a command.")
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
              Set(shown.filter { model.attachedHelpers(in: shown).contains($0.stableID) }.map(model.boardName)) == ["@localOrchestrator-02", "@localWorker-03"],
              model.rows.count == shown.count else {
            throw CommandError.failure("The board reads \(names), counted as \(model.rows.count).")
        }
    }

    /// One click gives one role: the pane gets one prompt, a second click changes nothing, and the
    /// row says what happens until the name is in the roster.
    private static func checkRoleDesk(now: Date, telemetry: ClaudeTelemetrySnapshot) throws {
        func session(_ pid: Int32, _ status: ClaudeSession.Status) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: "role-\(pid)", name: "role-\(pid)", status: status, cwd: "/example",
                          startedAt: now, updatedAt: now, version: nil)
        }
        func model(_ sessions: [ClaudeSession], peers: [AgentMailPeer] = []) -> ClaudeSectionModel {
            ClaudeSectionModel(telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now), now: now, peers: peers)
        }
        guard let pane = TmuxPane(environment: ["TMUX": "/tmp/example,71,0", "TMUX_PANE": "%3"]), pane.server == 71,
              TmuxPane(environment: ["TMUX": "/tmp/example,71,0", "TMUX_PANE": "%3; rm"]) == nil, TmuxPane(environment: ["TMUX": "/tmp/example", "TMUX_PANE": "%3"]) == nil,
              TmuxPane(environment: [:]) == nil else {
            throw CommandError.failure("A tmux pane is not read from its two variables.")
        }
        let sent = OSAllocatedUnfairLock(initialState: [String]())
        let refusal = OSAllocatedUnfairLock<TmuxPane.Refusal?>(initialState: nil)
        let desk = RoleDesk(pane: { $0 == 3 ? nil : pane }, submit: { _, _, line in
            sent.withLock { $0.append(line) }
            return refusal.withLock { $0 }
        }, alias: { "localOrchestrator-46" })
        func local(_ address: String, session: String, signedOut: Date? = nil) -> AgentMailPeer {
            AgentMailPeer(name: "claude-example-\(session)", label: "x", harness: "claude", session: session, live: true, cwd: "/example", address: address, signedOut: signedOut)
        }
        // The one that `@orchestrator` means and everybody whom somebody named one, also a web chat that is no longer on
        // the board and that agent-mail calls by a number. Not who only has the number of an orchestrator, signed out,
        // or whose inbox has closed.
        let web = AgentMailPeer(name: "cloud-orchestrator", label: "orchestrator", harness: "cloud", session: "orchestrator", live: false, cwd: "",
                                address: "cloud-07", lastCallAt: now.addingTimeInterval(-3 * 3_600))
        let closed = AgentMailPeer(name: "claude-example-closed", label: "orchestrator-old", harness: "claude", session: "closed", live: false, cwd: "/example",
                                   address: "local-43", reachable: false)
        let named = AgentMailPeer(name: "claude-example-named", label: "orchestrator-main", harness: "claude", session: "named", live: true, cwd: "/example",
                                  address: "local-42", aliases: ["orchestrator-main"])
        let roster = [web, closed, named, local("localOrchestrator-46", session: "o"), local("localWorker-47", session: "w"),
                      local("localOrchestrator-44", session: "gone", signedOut: now), local("localOrchestrator-45", session: "n"), local("cordinator", session: "c")]
        let sessions = [session(1, .idle), session(2, .busy), session(3, .idle), session(4, .waiting), session(5, .idle)]
        let asking = SessionBurn(pid: 5, name: "asks", cwd: "/example", counts: TokenCounts(), minutes: 15, asksUser: true)
        var board = ClaudeSectionModel(telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now), now: now, burns: [5: asking], peers: roster)
        func offers(_ at: Date = .now) -> [RoleOffer?] {
            let all = desk.offers(for: board, roster: roster, now: at)
            return sessions.map { session in board.rows.first { $0.session?.pid == session.pid }.flatMap { all[$0.stableID] } }
        }
        func row(_ pid: Int32) -> AgentSessionRow { board.rows.first { $0.session?.pid == pid }! }
        // One that ended its turn with a question would take the prompt for the answer.
        let targets = RoleDesk.orchestrators(in: roster, alias: "localOrchestrator-46")
        let lines = [AgentRole.worker: RoleDesk.prompt(.worker, orchestrators: targets), .orchestrator: RoleDesk.prompt(.orchestrator, orchestrators: targets)]
        guard offers() == [RoleOffer(lines: lines), .busy, .unreachable, .asksFirst, .asksFirst] else {
            throw CommandError.failure("The offers of an idle, a working, an unreachable, a waiting and an asking agent read \(offers()).")
        }
        // Until agent-mail has answered, nobody is known not to be signed in.
        board.rosterRead = false
        guard desk.offers(for: board, roster: nil).isEmpty, board.boardName(row(1)) == "The mail list is not read yet" else {
            throw CommandError.failure("Agents are offered a role before the mail list was read.")
        }
        desk.assign(.worker, to: row(1))
        board.rosterRead = true
        _ = offers()
        func settle(_ done: () -> Bool) { let end = Date().addingTimeInterval(3); while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        for pid in 1...5 { desk.assign(.worker, to: row(Int32(pid))) }
        desk.assign(.orchestrator, to: row(1))
        settle { !sent.withLock { $0.isEmpty } }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard targets == ["cloud-07", "local-42", "localOrchestrator-46"], sent.withLock({ $0 }) == [lines[.worker]],
              offers() == [.waking(.worker), .busy, .unreachable, .asksFirst, .asksFirst],
              offers(.now.addingTimeInterval(RoleDesk.patience + 5)).first == RoleOffer(lines: lines, note: RoleOffer.noAnswer(.worker).note) else {
            throw CommandError.failure("Two clicks on one agent, or one on a busy one, sent \(sent.withLock { $0 }); offers \(offers()).")
        }
        // After a minute without an answer, or after a wake that was not typed, the choice is there again.
        refusal.withLock { $0 = .notInFront }
        _ = offers(.now.addingTimeInterval(RoleDesk.patience + 5))
        desk.assign(.orchestrator, to: row(1))
        let refused = RoleOffer(lines: lines, note: RoleOffer.refused(.notInFront).note)
        settle { offers().first == refused }
        guard offers().first == refused, sent.withLock({ $0 }) == [lines[.worker], lines[.orchestrator]] else {
            throw CommandError.failure("A prompt that was not typed reads as under way: \(offers()).")
        }
        // The card says which chat is woken, and a button what it does.
        var shown = board
        shown.offers = desk.offers(for: board, roster: roster, now: .now)
        guard shown.wakeText(row(1)) == "\(refused.note) Types one line into its terminal: wake “role-1” as",
              shown.wakeText(row(2)) == RoleOffer.busy.note, shown.wakeLabel(row(1), .worker) == "Wake role-1 as worker: types one line into its terminal" else {
            throw CommandError.failure("The wake row reads \(shown.wakeText(row(1)) ?? "nothing").")
        }
        let card = AgentCardView(width: 320)
        var clicked: [AgentRole] = []
        card.onRole = { clicked.append($1) }
        func update(_ pid: Int32) { card.update(row(pid), model: shown, expanded: false) }
        update(1)
        AgentRole.allCases.forEach { card.roleButtons[$0]?.press() }
        let help = card.roleButtons[.worker]?.toolTip
        let reachable = (card.accessibilityChildren() ?? []).compactMap { ($0 as? PillButton)?.accessibilityLabel() }
        update(2)
        guard clicked == AgentRole.allCases, help == "Types into its terminal: \(lines[.worker]!)",
              AgentRole.allCases.allSatisfy({ reachable.contains(shown.wakeLabel(row(1), $0)) }), card.roleButtons.values.allSatisfy(\.isHidden) else {
            throw CommandError.failure("The wake buttons of a card: \(clicked), \(reachable), \(help ?? "no help").")
        }
        let worker = RoleDesk.prompt(.worker, orchestrators: ["cloud-07", "localOrchestrator-46"]), alone = RoleDesk.prompt(.worker, orchestrators: [])
        let orchestrator = RoleDesk.prompt(.orchestrator, orchestrators: targets)
        guard worker.hasPrefix("Report to: @cloud-07, @localOrchestrator-46. Vitals: "),
              worker.contains("`agent-mail report-to @cloud-07 @localOrchestrator-46` and then `agent-mail join`"),
              alone.contains("`Human:` line"), !alone.contains("report-to"),
              orchestrator.contains("Run `agent-mail report-to --clear` and then `agent-mail join`"), !orchestrator.contains("Report to:"),
              [worker, alone, orchestrator].allSatisfy({ !$0.contains("\n") }),
              RoleDesk.orchestrators(in: [local("orchestrator;x", session: "e")], alias: "orchestrator;x").isEmpty else {
            throw CommandError.failure("The prompt for a role names the wrong command or report target: \(worker) | \(orchestrator)")
        }
        // Once the name is in the roster, the row is an agent like any other; once it signed out, it has none again.
        let joined = model([sessions[0]], peers: [local("localWorker-02", session: "role-1")])
        let left = model([sessions[0]], peers: [local("localWorker-02", session: "role-1", signedOut: now)])
        guard desk.offers(for: joined, roster: roster).isEmpty, joined.rows.first.map(joined.boardName) == "@localWorker-02",
              left.rows.first.map(left.place) == .unlisted else {
            throw CommandError.failure("An agent that signed in still offers a role, or one that signed out keeps its name.")
        }
    }

    /// Typing into a terminal, with a tmux of its own: only what the agent itself reads gets the line.
    private static func checkTyping() throws {
        guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].first(where: FileManager.default.isExecutableFile(atPath:)) else {
            Printer.out("skip  typing into tmux: no tmux here")
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let socket = folder.appendingPathComponent("s").path
        @discardableResult func run(_ arguments: [String]) -> String {
            let task = Process()
            let output = Pipe()
            task.executableURL = URL(fileURLWithPath: tmux)
            task.arguments = ["-S", socket] + arguments
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            guard (try? task.run()) != nil else { return "" }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer {
            run(["kill-server"])
            try? FileManager.default.removeItem(at: folder)
        }
        // A stand-in for an agent, with an input like the one of Claude Code 2.1.358: a long line breaks into rows of 40,
        // Ctrl-U takes the last row only, and the first Return is missed. It writes down what it hears. Its child has
        // no terminal of its own but the same variables, as a session has that another agent started.
        let script = folder.appendingPathComponent("agent.pl")
        try Data(#"""
        my $folder = shift; my $draft = ""; my $deaf = 1;
        unless (my $child = fork) { open STDIN, "<", "/dev/null"; open STDOUT, ">", "/dev/null"; exec "sleep", "60" }
        else { open my $file, ">", "$folder/child"; print $file $child }
        system "stty raw -echo"; $| = 1;
        sub show { my @rows = $draft =~ /.{1,40}/g; print "\e[H\e[2J------\r\n\xe2\x9d\xaf ", join("\r\n  ", @rows), "\r\n", "\xe2\x94\x80" x 6, "\r\n" }
        show();
        while (sysread STDIN, my $key, 1) {
            if ($key eq "\r") {
                next if $draft ne "" && $deaf-- > 0;
                open my $file, ">>", "$folder/heard"; print $file "$draft\n"; $draft = "";
            } elsif ($key eq "\x15") { my $left = length($draft) % 40 || 40; $draft = length($draft) > $left ? substr($draft, 0, -$left) : "" }
            else { $draft .= $key }
            show();
        }
        """#.utf8).write(to: script)
        run(["-f", "/dev/null", "new-session", "-d", "-x", "120", "-y", "20", "-s", "check", "exec /usr/bin/perl \(script.path) \(folder.path)"])
        func text(_ name: String) -> String { ((try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func until(_ done: () -> Bool) -> Bool { let end = Date().addingTimeInterval(10); while !done(), Date() < end { usleep(50_000) }; return done() }
        guard until({ !text("child").isEmpty && run(["capture-pane", "-p", "-t", "check"]).contains("❯") }), let child = Int32(text("child")),
              let agent = Int32(run(["display-message", "-p", "-t", "check", "#{pane_pid}"])),
              // What both have in their environment. macOS hides that of its own programs, so it is put together here.
              let pane = TmuxPane(environment: ["TMUX": "\(socket),\(run(["display-message", "-p", "-t", "check", "#{pid}"])),0",
                                                "TMUX_PANE": run(["display-message", "-p", "-t", "check", "#{pane_id}"])]) else {
            throw CommandError.failure("The stand-in agent did not start in tmux.")
        }
        let program = URL(fileURLWithPath: tmux)
        var asked = 0
        // Longer than a row, as the real one is.
        let line = "Report to: @example-01. Vitals: run `agent-mail join`; it prints your address, and that is your name."
        let other = "Report to: another one, and then again a text that takes more than one row of the input."
        guard pane.submit(line, to: child, tmux: program, isReady: { true }) == .notInFront else {
            throw CommandError.failure("A line for a child went to its parent's terminal.")
        }
        guard pane.submit(line, to: agent, tmux: program, isReady: { asked += 1; return false }) == .changed, asked == 1 else {
            throw CommandError.failure("A line went to an agent that no longer waits, asked \(asked) times.")
        }
        run(["send-keys", "-t", "check", "-l", "half a sentence"])
        guard until({ run(["capture-pane", "-p", "-t", "check"]).contains("half") }), pane.submit(line, to: agent, tmux: program, isReady: { true }) == .noPrompt else {
            throw CommandError.failure("A line was added to a draft.")
        }
        run(["send-keys", "-t", "check", "C-u"])
        run(["copy-mode", "-t", "check"])
        guard until({ !run(["capture-pane", "-p", "-t", "check"]).contains("half") }), pane.submit(line, to: agent, tmux: program, isReady: { true }) == .scrolledBack else {
            throw CommandError.failure("A line went to a terminal that is scrolled back.")
        }
        run(["send-keys", "-t", "check", "-X", "cancel"])
        guard text("heard").isEmpty, pane.submit(line, to: agent, tmux: program, isReady: { true }) == nil, until({ text("heard") == line }) else {
            throw CommandError.failure("The agent heard: \(text("heard"))")
        }
        // Somebody types in the same moment: their letters do not go along, and nothing stays behind.
        var typed = false
        guard pane.submit(other, to: agent, tmux: program, isReady: {
            if !typed { run(["send-keys", "-t", pane.pane, "-l", "ja"]) }
            typed = true
            return true
        }) == .noPrompt else {
            throw CommandError.failure("A line was added to what somebody had just begun to type.")
        }
        run(["send-keys", "-t", pane.pane, "C-u"])
        var looks = 0
        guard until({ TmuxPane.input(run(["capture-pane", "-p", "-t", pane.pane])) == "" }), pane.submit(other, to: agent, tmux: program, isReady: {
            looks += 1
            if looks == 2 { run(["send-keys", "-t", pane.pane, "-l", "ja"]) }
            return true
        }) == .mixed, TmuxPane.input(run(["capture-pane", "-p", "-t", pane.pane])) == "", text("heard") == line else {
            throw CommandError.failure("A line went along with what somebody typed, or stayed in the input: \(text("heard"))")
        }
        // Synchronized panes all get what one of them gets.
        run(["split-window", "-d", "-t", "check", "sleep 60"])
        run(["set-option", "-w", "-t", "check", "synchronize-panes", "on"])
        guard pane.submit(other, to: agent, tmux: program, isReady: { true }) == .notInFront else {
            throw CommandError.failure("A line went to every pane of the window.")
        }
        run(["set-option", "-w", "-t", "check", "synchronize-panes", "off"])
        // It stops waiting between the text and the Return: the text is taken back.
        looks = 0
        guard pane.submit(other, to: agent, tmux: program, isReady: { looks += 1; return looks == 1 }) == .changed,
              TmuxPane.input(run(["capture-pane", "-p", "-t", pane.pane])) == "", text("heard") == line else {
            throw CommandError.failure("A line was sent to an agent that no longer waits, or stayed in its input: \(text("heard"))")
        }
        let store = folder.appendingPathComponent("no-store.sqlite")
        guard RosterNames.isSignedIn("role-1", in: store) == nil else {
            throw CommandError.failure("Without a readable mail store an agent counts as not signed in.")
        }
        guard let stranger = TmuxPane(environment: ["TMUX": "\(socket),1,0", "TMUX_PANE": pane.pane]),
              stranger.submit(line, to: agent, tmux: program, isReady: { true }) == .unreachable else {
            throw CommandError.failure("A line went to a tmux server that is not the agent's.")
        }
    }

    /// The launcher's buttons: each is one accessibility element with its feature's name and its
    /// state in words, and a press closes the menu and then opens the feature. Real clicks are
    /// proven on the installed app.
    private static func checkLauncher() throws {
        @MainActor final class Log { var events: [String] = [] }
        let log = Log()
        func entry(_ id: String, _ face: LauncherEntry.Face, _ status: LauncherStatus) -> LauncherEntry {
            LauncherEntry(id: id, name: "Feature \(id)", caption: id, face: face, status: status) { log.events.append("open \(id)") }
        }
        let entries = [
            entry("relay", .pill(LauncherStatus.RelayLink.connected.word), .relay(.connected, label: "Connected since 21:52")),
            entry("system", .pill("YELLOW"), .system(pressure: .yellow, networkPerProcess: false)),
            entry("placement", .symbol("antenna.radiowaves.left.and.right"), LauncherStatus(.neutral, "idle")),
            entry("checklists", .symbol("checklist"), .checklists(waiting: 2)),
            entry("keys", .symbol("key.fill"), LauncherStatus(.attention, "3 missing · 6 need attention", count: 9)),
            entry("transcripts", .symbol("doc.text.fill"), .transcripts(files: 0))
        ]
        let launcher = LauncherView(entries: entries, width: 352) { log.events.append("dismiss") }
        launcher.layoutSubtreeIfNeeded()
        guard launcher.buttons.count == 6, launcher.frame.height == LauncherView.height(for: 6),
              launcher.buttons[0].frame.minY == launcher.buttons[3].frame.minY,
              launcher.buttons[4].frame.maxY <= launcher.buttons[0].frame.minY,
              launcher.buttons[4].frame.minX == launcher.buttons[0].frame.minX else {
            throw CommandError.failure("The launcher did not lay six buttons out in rows of four.")
        }
        for (button, entry) in zip(launcher.buttons, entries) {
            guard button.isAccessibilityElement(), button.accessibilityLabel() == entry.name,
                  button.accessibilityValue() as? String == entry.status.text,
                  button.accessibilityRole() == .button else {
                throw CommandError.failure("The launcher button \(entry.id) is not one accessibility element with its name, state and role.")
            }
        }
        guard launcher.buttons[3].accessibilityValue() as? String == "2 for you",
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
        try key(124)
        try key(125)
        guard launcher.buttons[5].isFocused, !launcher.buttons[1].isFocused else {
            throw CommandError.failure("Right, right, down did not move the keyboard focus to the sixth launcher button.")
        }
        try key(123)
        try key(36)
        guard launcher.buttons[4].isFocused, log.events.suffix(2) == ["dismiss", "open keys"] else {
            throw CommandError.failure("Left and Return did not press the fifth launcher button: \(log.events).")
        }
        var changed = entries
        changed[3] = entry("checklists", .symbol("checklist"), .checklists(waiting: 0))
        guard launcher.update(changed), launcher.buttons[3].accessibilityValue() as? String == "nothing waits for you",
              !launcher.update(Array(changed.dropLast())) else {
            throw CommandError.failure("The launcher did not update a button in place, or kept its buttons when a feature left.")
        }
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
            guard actions.count == 4, row.submenu?.appearance?.name == .darkAqua, actions.allSatisfy({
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
        // All 7 agents render immediately as card items (no "Show more" fold button).
        guard menu.items.count == 8,
              let card = menu.items[1].view as? AgentCardView,
              card.accessibilityLabel() == "@reviewer",
              menu.items.dropFirst(2).allSatisfy({ ($0.view as? AgentCardView)?.accessibilityLabel() == "Not in the mail list" }),
              let collapsedValue = card.accessibilityValue() as? String,
              collapsedValue.contains("asks you") else {
            throw CommandError.failure("The redesigned Agents section did not render all seven cards directly: items=\(menu.items.count).")
        }
        let collapsedHeight = card.frame.height
        guard card.accessibilityPerformPress(),
              let expandedCard = menu.items[1].view as? AgentCardView,
              expandedCard.frame.height > collapsedHeight,
              let expandedValue = expandedCard.accessibilityValue() as? String,
              expandedValue.contains("Cache expiry not reported") else {
            throw CommandError.failure("Expanding a card in place did not reveal its detail drawer.")
        }
        // Details toggle expands every card and Compact restores compact cards.
        guard let density = section.subviews.compactMap({ $0 as? PillButton }).first(where: { $0.accessibilityLabel() == "Toggle detailed agent cards" }) else {
            throw CommandError.failure("Missing Details density toggle button.")
        }
        density.press()
        guard section.viewOptions.showAllDetails,
              let firstExpanded = menu.items[1].view as? AgentCardView,
              firstExpanded.frame.height > collapsedHeight else {
            throw CommandError.failure("Details toggle did not expand all agent cards.")
        }
        density.press()
        guard !section.viewOptions.showAllDetails else {
            throw CommandError.failure("Compact toggle did not restore compact cards.")
        }

        // Verify the standalone SwiftUI AgentsPanel model (search, scope, Copy all).
        let panelModel = AgentsPanelModel(section: SessionsPreview.samples(now: now, telemetry: telemetry))
        var panelCopied: String?
        panelModel.copyText = { panelCopied = $0 }
        panelModel.options.searchQuery = "helium-ref"
        guard panelModel.displayedRows.count == 1,
              panelModel.displayedRows[0].gemini?.title == "Stale detached refactor" else {
            throw CommandError.failure("AgentsPanel search did not match the detached cold agent.")
        }
        panelModel.copyAll()
        guard let copied = panelCopied,
              copied.contains("Background skill check"),
              copied.contains("@example-6b") else {
            throw CommandError.failure("AgentsPanel Copy all did not export every agent regardless of search/filter.")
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
        let status = model.statusByPeerName
        guard model.rows.count == sessions.count + 4,
              Set(status.keys) == ["reviewer", "other-fixture", "app", "remote", "cloud-review"],
              let first = model.rows.first, first.primary(title: model.title(first)) == "@reviewer",
              let cache = status["reviewer"], cache.turn == .working,
              cache.cacheText(at: now).contains("left"),
              cache.cacheText(at: now.addingTimeInterval(3600)).contains("cold"),
              let other = status["other-fixture"], other.turn.needsUser, other.pendingQuestion,
              model.rows.first(where: { $0.peer?.name == "other-fixture" })?.context == "other · ~/example",
              other.cacheText(at: now) == "Cache expiry not reported",
              let app = model.rows.first(where: { $0.peer?.name == "app" }),
              app.context.isEmpty, app.record(title: model.title(app)) == "@app",
              let cloud = model.rows.first(where: { if case .hosted = $0.subject { return true }; return false }),
              cloud.primary(title: nil) == "@cloud-review", cloud.context == "cloud",
              model.detailLines(app, width: 320).map(\.plain) == ["Cache expiry not reported"],
              model.rows[1].primary(title: nil) == sessions[1].name,
              model.status(model.rows[1]).turn == .needsYou,
              model.status(model.rows[2]).turn == .asksYou,
              !model.detailLines(first, width: 320).contains(where: { $0.plain.contains("Explore desktop store") }),
              model.cacheTooltip(sessions[0])?.contains("Explore desktop store") == true else {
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
              !labeled.contains(where: { $0.contains("Track prompt") || $0.contains("0123456789") || $0.contains("example-6b") }),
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
        guard controller.statusByPeerName["other-fixture"]?.turn == .asksYou else {
            throw CommandError.failure("The composer could not read the pending question.")
        }
        controller.setPendingQuestions([])
        guard controller.statusByPeerName["other-fixture"]?.turn == .unknown else {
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
                                 missRepaidTokens: 170_000, hitRatio: 0.91, recacheTokens: 180_000)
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
        guard model.rows.count == 3, !model.rows.contains(where: { $0.gemini?.environment == .geminiApp }),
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
              // and the tooltip explains that Gemini has no fixed TTL.
              model.detailLines(agyRow, width: 320)[0].segments.contains(where: {
                  $0.color == Palette.amber && $0.text == "◐ 22m idle (no TTL)" && $0.gauge == nil
              }),
              model.tooltipLines(for: agyRow).contains(where: { $0.contains("implicit cache (no fixed TTL)") }),
              let webRow = AgentSessionRow.merge([], gemini: [webSession], peers: [], hiddenSessions: []).first,
              webRow.primary(title: model.title(webRow)) == "Fixture Web Chat",
              webRow.context == "gemini.app · Chrome",
              model.status(webRow).turn == .open,
              model.detailLines(webRow, width: 320).map(\.plain) == [
                  "active tab · gemini.google.com/app/deadbeef12345678"
              ],
              webRow.record(title: nil).contains("https://gemini.google.com/app/deadbeef12345678"),
              model.rows.first(where: { $0.peer?.name == "cloud-neon-web-1a2b" })?.context == "gemini.app · cloud",
              model.rows.first(where: { $0.peer?.name == "cloud-fable-web-3c4d" })?.context == "cloud" else {
            throw CommandError.failure("Gemini Neon rows (agy, gemini.app or relay peer) did not merge or render as expected.")
        }

        let sectionView = ClaudeSectionView(model: model)
        var copiedAll: String?
        sectionView.copyText = { copiedAll = $0 }
        guard let copyAllButton = sectionView.subviews.first(where: { $0.accessibilityLabel() == "Copy all agents" }),
              copyAllButton.accessibilityPerformPress(),
              let allText = copiedAll,
              allText.contains("Address & harness: @neon-example-0123456789 · agy\nModel & effort: neon xhigh\nState & PID: working · pid 55001\n"),
              allText.contains("Conversation: \(agySession.sessionId)\nTitle: agy-neon-sample\nContext & burn: ×6 · 180k (18%) ctx\nCache stats: cache ◐ 22m idle (no TTL) · hit 91% · misses 1\nTranscript paths:\n  jsonl: /example/transcript.jsonl\n  jsonl full: /example/transcript_full.jsonl"),
              !allText.contains("Fixture Web Chat"),
              allText.contains("Address & harness: @cloud-neon-web-1a2b · gemini.app · cloud\nState: hosted · hosted relay inbox") else {
            throw CommandError.failure("Copy all did not emit labeled multi-block headers: \(copiedAll ?? "nil")")
        }

        // Hosted relay freshness, platform via provenance, clean detail lines, and 60-min composer activity.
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
        let hostedRecipients = AgentMailRecipients.select(
            [freshGemini, freshClaude, staleCloud, ancientCloud, ancientOpenCloud, dormantCloud],
            activity: hostedModel.mailActivity,
            filter: AgentMailRecipientFilter(),
            now: now
        ).map(\.name)
        // Idle hosted ghosts (>2h, 0 open, 0 unread) and every hosted chat silent for over a day
        // (unread mail or not) auto-hide; recent (<2h) and pending hosted rows stay visible.
        guard hostedModel.rows.map({ $0.peer?.name }) == ["cloud-opus-check-1a2b", "cloud-gemini-skillcheck-4m9x",
                                                         "cloud-opus-rollout-v2k7", "cloud-opus-pending-7p7p"],
              let claudeHostedRow = hostedModel.rows.first,
              let geminiHostedRow = hostedModel.rows.first(where: { $0.peer?.name == "cloud-gemini-skillcheck-4m9x" }),
              let pendingHostedRow = hostedModel.rows.first(where: { $0.peer?.name == "cloud-opus-pending-7p7p" }),
              claudeHostedRow.context == "claude.ai · cloud",
              geminiHostedRow.context == "gemini.app · cloud",
              hostedModel.status(claudeHostedRow).turnText == "hosted",
              hostedModel.detailLines(claudeHostedRow, width: 320).map(\.plain) == ["last call 1m ago · hosted relay inbox"],
              hostedModel.detailLines(geminiHostedRow, width: 320).map(\.plain) == ["last call 2m ago · hosted relay inbox"],
              hostedModel.detailLines(pendingHostedRow, width: 320).map(\.plain) == ["last call 5h ago · 1 open · 2 unread · hosted relay inbox"],
              hostedRecipients == ["cloud-opus-check-1a2b", "cloud-gemini-skillcheck-4m9x", "cloud-opus-rollout-v2k7"] else {
            throw CommandError.failure("Hosted relay freshness, via platform or composer quiet filter did not match: rows=\(hostedModel.rows.map { $0.peer?.name ?? "" }), recipients=\(hostedRecipients)")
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
        guard shadowModel.rows.map({ $0.shadowKey ?? "" }) == ["cloud:cloud-opus-check-1a2b", "cloud:cloud-gemini-skillcheck-4m9x",
                                                               "cloud:cloud-opus-pending-7p7p", "link:\(addedURL)"],
              let addedRow = shadowModel.rows.last,
              addedRow.context == "claude.ai · added",
              addedRow.primary(title: nil) == "claude.ai chat 5bc5c9fa",
              shadowModel.detailLines(addedRow, width: 320).map(\.plain) == ["added 5m ago · claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"],
              shadowModel.copyText(for: addedRow).contains("URL: \(addedURL)") else {
            throw CommandError.failure("× or + did not change Active Sessions: \(shadowModel.rows.map { $0.shadowKey ?? "" })")
        }
        let hostedView = AgentCardView()
        var hidden: String?
        hostedView.onHide = { hidden = $0 }
        hostedView.update(claudeHostedRow, model: hostedModel, expanded: true)
        guard !hostedView.hideButton.isHidden, hostedView.exitButton.isHidden,
              hostedView.hideButton.accessibilityLabel() == "Hide for today",
              (hostedView.accessibilityChildren() ?? []).contains(where: { ($0 as AnyObject) === hostedView.hideButton }) else {
            throw CommandError.failure("An expanded hosted card did not offer Hide today as a reachable button.")
        }
        hostedView.hideButton.press()
        guard hidden == "cloud:cloud-opus-check-1a2b" else {
            throw CommandError.failure("Hide today on a hosted card did not name its inbox: \(String(describing: hidden))")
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
              model.compactContext(agyRow).text == "×6 · 18%",
              (rowView.accessibilityValue() as? String)?.contains("×6 · 180k (18%) ctx") == true,
              rowView.copyButton.accessibilityPerformPress(),
              agyCopied == model.copyText(for: agyRow), agyCopied?.contains("Model & effort: neon xhigh") == true,
              rowView.toolTip == nil else {
            throw CommandError.failure("Standalone agy cards must offer Exit when expanded, show 1M-base percentage, and copy labeled headers.")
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
              detachedModel.copyText(for: detachedRow).contains("State & PID: working (detached) · pid 55099"),
              detachedModel.usageBars.map(\.label) == ["Gemini · 5-hour", "Gemini · Weekly"] else {
            throw CommandError.failure("Detached shared-server agy row or compact Gemini usage bars did not match.")
        }
        let detachedView = AgentCardView()
        detachedView.update(detachedRow, model: detachedModel, expanded: true)
        guard detachedView.exitButton.isHidden else {
            throw CommandError.failure("Shared-server agy cards must hide Exit so one card never kills the shared server.")
        }
        let usageSection = ClaudeSectionView(model: detachedModel, width: MenuBarController.menuWidth)
        usageSection.layoutSubtreeIfNeeded()
        let metricBars = usageSection.subviews.compactMap { $0 as? MetricBarView }
        guard metricBars.count == 2,
              metricBars.map({ $0.accessibilityLabel() }) == ["Gemini · 5-hour", "Gemini · Weekly"] else {
            throw CommandError.failure("Compact Gemini quota bars did not render in ClaudeSectionView: \(metricBars.count)")
        }

        let claudeSession = ClaudeSession(
            pid: 55_002, sessionId: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", name: "claude-1m",
            status: .idle, cwd: "/example", startedAt: now, updatedAt: now, version: "2.1.337"
        )
        let claudeBurn = SessionBurn(
            pid: claudeSession.pid, name: claudeSession.name, cwd: claudeSession.cwd,
            counts: TokenCounts(), minutes: 15, lastContext: 1_000_000
        )
        let claudeModel = ClaudeSectionModel(
            telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [claudeSession], capturedAt: now),
            now: now,
            burns: [claudeSession.pid: claudeBurn],
            peers: [AgentMailPeer(name: "claude-1m", label: "claude-1m", harness: "claude", session: claudeSession.sessionId, live: true, cwd: "/example")]
        )
        let claudeRow = claudeModel.rows[0]
        rowView.update(claudeRow, model: claudeModel, expanded: false)
        guard claudeModel.compactContext(claudeRow).text == "100%",
              (rowView.accessibilityValue() as? String)?.contains("last context 1.0M (100%)") == true else {
            throw CommandError.failure("Claude cards must show token usage with 1M-base percentage.")
        }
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
        guard lines.contains("jsonl: 22222222….jsonl · +1 earlier · 1 subagent") else {
            throw CommandError.failure("Compact transcript line missing on agent row: \(lines)")
        }
        let tip = model.copyText(for: row)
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
    }
}
