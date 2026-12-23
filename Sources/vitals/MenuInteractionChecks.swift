import AppKit
import CoreServices
import VitalsClaude
import VitalsCore
import VitalsMCP

@MainActor
enum MenuInteractionChecks {
    static func run() throws {
        AccessoryApplication.shared()
        let snapshot = processSnapshot()
        try checkPlacement(snapshot)
        try checkMembers(snapshot)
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

    /// The Claude block folds away only the Claude Code sessions whose prompt cache is cold, and
    /// "or close" ends exactly those, after a second click, and leaves the handoff prompt on the clipboard.
    private static func checkColdSessions() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let telemetry = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .operational, label: "SAMPLE", detail: ""),
                                                usage: .unavailable("usage not read in the check"), capturedAt: now)
        let model = SessionsPreview.samples(now: now, telemetry: telemetry)
        guard model.coldRows.map({ $0.session?.name }) == ["Review notes"], model.visibleSessions.count == 5,
              // An agy chat is never folded as cold: its clock is an estimate.
              model.visibleSessions.last?.gemini?.environment == .antigravity,
              !model.visibleSessions.contains(where: { model.isCold($0) }), model.hiddenSessionCount == 1,
              model.foldedSessions.last?.session?.name == "Review notes" else {
            throw CommandError.failure("The Claude block did not fold away exactly the session with the cold cache.")
        }
        var tight = model
        tight.sessionRowLimit = 2
        guard tight.visibleSessions.count == 2, tight.foldedSessions.count == 4,
              tight.foldedSessions.last?.session?.name == "Review notes" else {
            throw CommandError.failure("With room for two agents the block did not fold the rest away with the cold session last.")
        }
        ClaudeSectionView.closedNote = nil
        @MainActor final class Log { var copied: [String] = []; var ended: [[Int32]] = [] }
        let log = Log()
        let view = ClaudeSectionView(model: model, width: 352)
        view.copyText = { log.copied.append($0) }
        view.endSessions = { sessions, finished in
            log.ended.append(sessions.map(\.pid))
            finished(sessions)
        }
        let menu = NSMenu()
        view.add(to: menu, expanded: false)
        guard let close = view.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == "Close cold sessions" }),
              !close.isHidden, close.title == "or close 1 cold" else {
            throw CommandError.failure("The block did not offer to close its one cold session.")
        }
        close.performClick(nil)
        guard close.title == "close 1 cold session?", log.ended.isEmpty, log.copied.isEmpty else {
            throw CommandError.failure("One click on \"or close\" already ended sessions, or did not ask.")
        }
        close.performClick(nil)
        guard log.ended == [[41_003]], log.copied.count == 1, close.title == "closed 1 · prompt copied",
              log.copied[0].hasPrefix("1 Claude Code session was closed because its prompt cache was cold."),
              log.copied[0].contains("Review notes · /Users/example/Projects/example"),
              log.copied[0].contains("resume: cd '/Users/example/Projects/example' && claude --resume 'sample-41003'") else {
            throw CommandError.failure("The second click did not end the cold session and copy its handoff prompt: \(log.ended), \(log.copied.first?.prefix(200) ?? "nothing copied").")
        }
        ClaudeSectionView.closedNote = nil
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
        return Snapshot(cpuPercent: 0, attributedCpuPercent: 0, cores: 1, memory: memory,
                        disk: DiskView(free: 30, available: 40, total: 60), processes: processes)
    }

    private static func checkMembers(_ snapshot: Snapshot) throws {
        let processes = ProcessMenu()
        let menu = NSMenu()
        processes.addItems(to: menu, snapshot: snapshot, limit: 10)
        menu.update()
        guard let members = menu.items.compactMap(\.submenu).first,
              let more = members.item(withTitle: "Show 2 more members"),
              more.isEnabled, let hidden = more.submenu, hidden.items.count == 2 else {
            throw CommandError.failure("The process group did not expose its two hidden members.")
        }
        for (index, row) in hidden.items.enumerated() {
            let expectedPID = 1120 + index
            let actions = row.submenu?.items.filter { !$0.isSeparatorItem } ?? []
            guard actions.count == 4, actions.allSatisfy({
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
        let section = ClaudeSectionView(model: ClaudeSectionModel(
            telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now), now: now,
            peers: [AgentMailPeer(name: "reviewer", label: "Review", harness: "other", session: "thread",
                                  live: true, cwd: "/example")], pendingQuestions: ["reviewer"]))
        let menu = NSMenu()
        section.add(to: menu, expanded: false)
        guard let button = section.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Show 1 more session" }) else {
            throw CommandError.failure("The seventh session has no expansion button.")
        }
        button.performClick(nil)
        guard section.sessionsExpanded, menu.items.count == 2, button.title == "Show fewer sessions",
              let row = menu.items.last?.view as? ClaudeSessionRowView, row.accessibilityLabel() == "@reviewer",
              let value = row.accessibilityValue() as? String, value.contains("asks you"),
              value.contains("Cache expiry not reported") else {
            throw CommandError.failure("Clicking Show 1 more session did not reveal the session.")
        }
        button.performClick(nil)
        guard !section.sessionsExpanded, menu.items.count == 1 else {
            throw CommandError.failure("Clicking Show fewer sessions did not collapse the session.")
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
              Array(labeled.prefix(3)) == ["auto title: Track prompt cache changes in the menu",
                                           "original address: @claude-example-0123456789", "earlier name: example-6b"],
              row.record(title: named.title(row)).hasPrefix("@Onboarding-guide") else {
            throw CommandError.failure("A renamed session does not lead with its messaging name and label the rest.")
        }
        let renamedView = ClaudeSessionRowView()
        var renamedCopied: String?
        renamedView.copyText = { renamedCopied = $0 }
        renamedView.update(row, model: named, lines: named.detailLines(row, width: 320))
        guard renamedView.accessibilityPerformPress(),
              let claudeCopied = renamedCopied,
              claudeCopied.contains("Address & harness: @Onboarding-guide · claude ("),
              claudeCopied.contains("Original address: @claude-example-0123456789"),
              claudeCopied.contains("Earlier name: example-6b"),
              claudeCopied.contains("State & PID: "),
              claudeCopied.contains("Workspace: \(sessions[0].cwd)"),
              claudeCopied.contains("Session: \(sessions[0].sessionId)"),
              claudeCopied.contains("Auto title: Track prompt cache changes in the menu"),
              claudeCopied.contains("Cache stats: "),
              let claudeTip = renamedView.toolTip,
              claudeTip.contains("Address & harness: @Onboarding-guide · claude ("),
              claudeTip.contains("prompt cache: TTL "),
              claudeTip.hasSuffix("\nClick to copy") else {
            throw CommandError.failure("Renamed Claude row copy or tooltip lost labeled headers: \(renamedCopied ?? "nil")")
        }

        let orphan = ClaudeSession(pid: 9, sessionId: "orphan", name: "closed-tab", status: .waiting, cwd: "/example",
                                   startedAt: now, updatedAt: now, version: nil, waitingFor: "dialog open",
                                   terminalClosed: true)
        let closed = ClaudeSectionModel(telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [orphan], capturedAt: now), now: now)
        guard let lost = closed.rows.first, closed.status(lost).turn == .terminalClosed,
              !closed.status(lost).turn.needsUser,
              lost.record(title: nil).contains("terminal closed, was waiting: dialog open"),
              closed.detailLines(lost, width: 320).contains(where: { $0.plain.hasSuffix("pid 9") }) else {
            throw CommandError.failure("A session whose terminal is gone still asks for an answer.")
        }

        let rowView = ClaudeSessionRowView()
        var ended: [Int32] = []
        rowView.endSession = { session, _ in ended.append(session.pid) }
        rowView.update(lost, model: closed, lines: [])
        guard !rowView.exitButton.isHidden, rowView.exitButton.title == "Exit" else {
            throw CommandError.failure("A terminal session has no Exit button.")
        }
        rowView.exitButton.performClick(nil)
        guard ended.isEmpty, rowView.exitButton.title == "Exit?" else {
            throw CommandError.failure("One click on Exit must only ask.")
        }
        rowView.exitButton.performClick(nil)
        guard ended == [9], rowView.exitButton.title == "Exiting", !rowView.exitButton.isEnabled else {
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
        guard model.rows.count == 4,
              !model.rows.contains(where: { $0.peer?.name == "neon-stale-deadbeef00" }),
              let agyRow = model.rows.first(where: { $0.gemini?.environment == .antigravity }),
              agyRow.primary(title: model.title(agyRow)) == "@neon-example-0123456789",
              agyRow.context == "agy · neon xhigh · ~/example",
              model.status(agyRow).turn == .working,
              model.detailLines(agyRow, width: 320).map(\.plain) == [
                  "title: agy-neon-sample",
                  "cache ◐ 22m idle (no TTL) · hit 91% · misses 1",
                  "jsonl: transcript.jsonl (+full)"
              ],
              // An agy chat draws no fake countdown gauge bar: the variable band (5-90m) is amber
              // and the tooltip explains that Gemini has no fixed TTL.
              model.detailLines(agyRow, width: 320)[1].segments.contains(where: {
                  $0.color == Palette.amber && $0.text == "◐ 22m idle (no TTL)" && $0.gauge == nil
              }),
              model.tooltipLines(for: agyRow).contains(where: { $0.contains("implicit cache (no fixed TTL)") }),
              let webRow = model.rows.first(where: { $0.gemini?.environment == .geminiApp }),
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
              allText.contains("\n\nName & harness: Fixture Web Chat · gemini.app · Chrome\nState: active tab\nURL: https://gemini.google.com/app/deadbeef12345678"),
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
        let hostedView = ClaudeSessionRowView()
        var hidden: String?
        hostedView.onHide = { hidden = $0 }
        hostedView.update(claudeHostedRow, model: hostedModel, lines: hostedModel.detailLines(claudeHostedRow, width: 320))
        guard !hostedView.hideButton.isHidden, hostedView.exitButton.isHidden,
              hostedView.hideButton.accessibilityLabel() == "Hide for today",
              (hostedView.accessibilityChildren() ?? []).contains(where: { ($0 as AnyObject) === hostedView.hideButton }) else {
            throw CommandError.failure("A hosted row did not offer × as a reachable button.")
        }
        hostedView.hideButton.performClick(nil)
        guard hidden == "cloud:cloud-opus-check-1a2b" else {
            throw CommandError.failure("× on a hosted row did not name its inbox: \(String(describing: hidden))")
        }

        let rowView = ClaudeSessionRowView()
        var agyCopied: String?
        var endedAgy: [String] = []
        rowView.copyText = { agyCopied = $0 }
        rowView.endAgySession = { session, finished in
            endedAgy.append(session.sessionId)
            finished(.exited)
        }
        rowView.update(agyRow, model: model, lines: model.detailLines(agyRow, width: 320))
        let agyTexts = rowView.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue)
        guard !rowView.exitButton.isHidden, rowView.exitButton.title == "Exit", rowView.hideButton.isHidden,
              agyTexts.contains("×6 · 180k (18%) ctx"),
              (rowView.accessibilityValue() as? String)?.contains("×6 · 180k (18%) ctx") == true,
              rowView.accessibilityPerformPress(),
              agyCopied == model.copyText(for: agyRow),
              rowView.toolTip?.contains("Model & effort: neon xhigh") == true else {
            throw CommandError.failure("Standalone agy rows must offer Exit, show token usage with 1M-base percentage, and copy labeled headers.")
        }
        rowView.exitButton.performClick(nil)
        guard endedAgy.isEmpty, rowView.exitButton.title == "Exit?" else {
            throw CommandError.failure("One click on agy Exit must only ask.")
        }
        rowView.exitButton.performClick(nil)
        guard endedAgy == [agySession.sessionId], rowView.exitButton.title == "Exited" else {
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
        let detachedView = ClaudeSessionRowView()
        detachedView.update(detachedRow, model: detachedModel, lines: detachedModel.detailLines(detachedRow, width: 320))
        guard detachedView.exitButton.isHidden else {
            throw CommandError.failure("Shared-server agy rows must hide Exit so one row never kills the shared server.")
        }
        let usageSection = ClaudeSectionView(model: detachedModel, width: 352)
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
            burns: [claudeSession.pid: claudeBurn]
        )
        let claudeRow = claudeModel.rows[0]
        rowView.update(claudeRow, model: claudeModel, lines: claudeModel.detailLines(claudeRow, width: 320))
        let claudeTexts = rowView.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue)
        guard claudeTexts.contains("1.0M (100%) ctx"),
              (rowView.accessibilityValue() as? String)?.contains("last context 1.0M (100%)") == true else {
            throw CommandError.failure("Claude rows must show token usage with 1M-base percentage.")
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
        let rowView = ClaudeSessionRowView()
        rowView.update(row, model: model, lines: model.detailLines(row, width: 320))
        guard let tip = rowView.toolTip,
              tip.contains("22222222-2222-4222-8222-222222222222.jsonl"),
              tip.contains("earlier jsonl: /example/11111111-1111-4111-8111-111111111111.jsonl"),
              tip.contains("Explore fixture: /example/subagents/agent-1.jsonl") else {
            throw CommandError.failure("Row tooltip did not list current, earlier and subagent .jsonl paths.")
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
