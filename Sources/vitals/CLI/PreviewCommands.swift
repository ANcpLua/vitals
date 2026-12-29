import AppKit
import VitalsClaude
import VitalsCore

@MainActor
enum PreviewCommands {
    static func sessions(_ arguments: [String]) throws {
        let directory = try directory(for: "sessions-preview", arguments: arguments)
        let now = Date()
        let telemetry = ClaudeTelemetrySnapshot(
            health: ClaudeHealth(level: .unavailable, label: "PREVIEW", detail: ""),
            usage: .unavailable("usage not read in preview"),
            capturedAt: now
        )
        let sample = try? SystemCommands.sample()
        let candidates = (sample?.processes ?? []).filter { $0.name == "claude" }.map(\.pid)
        let agyPIDs = (sample?.processes ?? []).filter { $0.name == "agy" }.map(\.pid)
        let browsers = Set((sample?.processes ?? []).map(\.name))
        let scan = ClaudeMonitor.scanSessions(
            candidates: candidates,
            agyPIDs: sample == nil ? nil : agyPIDs,
            runningBrowsers: sample == nil ? nil : browsers,
            root: ClaudeHome().root,
            now: now
        )
        var autoFix = scan.transcripts.autoFix
        for (pid, fix) in autoFix { autoFix[pid]?.status = GitHubPullRequests.fetch(fix.pr, now: now) }
        var processes: [Int32: ProcessUsage] = [:]
        for process in sample?.processes ?? [] where autoFix[process.pid] != nil {
            processes[process.pid] = ProcessUsage(cpuPercent: process.cpuPercent, footprintBytes: process.footprintBytes)
        }
        let live = ClaudeSectionModel(
            telemetry: telemetry,
            sessions: scan.discovery.sessions,
            now: now,
            burns: scan.transcripts.burns(at: now),
            caches: scan.transcripts.caches,
            autoFix: autoFix,
            processes: processes,
            gemini: scan.gemini.sessions,
            peers: RegisteredRoster.snapshot(),
            hiddenSessions: scan.discovery.hidden,
            transcripts: scan.transcriptGroups
        )
        let liveURL = directory.appendingPathComponent("live.png")
        let samplesURL = directory.appendingPathComponent("samples.png")
        let samplesAllURL = directory.appendingPathComponent("samples-all.png")
        let sampleModel = SessionsPreview.samples(now: now, telemetry: telemetry)
        try SessionsPreview.write(live, to: liveURL)
        try SessionsPreview.write(sampleModel, sentence: SentenceLineChecks.example, to: samplesURL)
        var expandedOptions = AgentViewOptions(scope: .all)
        if let firstID = sampleModel.displayedRows(for: expandedOptions).first?.stableID {
            expandedOptions.expandedIDs.insert(firstID)
        }
        try SessionsPreview.write(sampleModel, options: expandedOptions, to: samplesAllURL)
        Printer.out("wrote \(liveURL.path)")
        Printer.out("wrote \(samplesURL.path)")
        Printer.out("wrote \(samplesAllURL.path)")
        // Only the invented agents: this picture may leave the Mac.
        let windowURL = directory.appendingPathComponent("agents-window.png")
        try SessionsPreview.writeWindow(sampleModel, to: windowURL)
        Printer.out("wrote \(windowURL.path)")
        let detailsURL = directory.appendingPathComponent("agents-window-details.png")
        try SessionsPreview.writeWindow(sampleModel, details: true, to: detailsURL)
        Printer.out("wrote \(detailsURL.path)")
    }

    static func placement(_ arguments: [String]) throws {
        let directory = try directory(for: "placement-preview", arguments: arguments)
        let panel = PlacementPanel()
        let wave: [Double?] = (0..<120).map { 7 + 3 * sin(Double($0) / 9) }
        try panel.writePreview(nil, mbit: 0, best: 0, values: [], to: directory.appendingPathComponent("off.png"))
        for (name, mbit) in [("good", 9.6), ("fair", 7.0), ("poor", 3.1)] {
            let verdict = Placement.decide(uploadMbit: mbit, lostPing: false, reference: 10)
            try panel.writePreview(verdict, mbit: mbit, best: 10, values: wave, to: directory.appendingPathComponent("\(name).png"))
        }
        Printer.out("wrote off, good, fair and poor to \(directory.path)")
    }

    /// The window with every bird quiet, with one singing, and with the keyboard on a bird.
    static func canaries(_ arguments: [String]) throws {
        let directory = try directory(for: "canaries-preview", arguments: arguments)
        let names = try CanariesPanelChecks.writePreviews(to: directory)
        Printer.out("wrote \(names.joined(separator: ", ")) to \(directory.path)")
    }

    /// The clipboard panel in its states, drawn with a synthetic history in a temporary store.
    static func clipboard(_ arguments: [String]) throws {
        let directory = try directory(for: "clipboard-preview", arguments: arguments)
        let names = try MainActor.assumeIsolated { try ClipboardPanelChecks.writePreviews(to: directory) }
        Printer.out("wrote \(names.joined(separator: ", ")) to \(directory.path)")
    }

    /// The launcher in two sets of synthetic states, so that every tone, face and badge can be looked at.
    static func launcher(_ arguments: [String]) throws {
        let directory = try directory(for: "launcher-preview", arguments: arguments)
        func entry(_ id: String, _ name: String, _ caption: String, _ face: LauncherEntry.Face, _ status: LauncherStatus) -> LauncherEntry {
            LauncherEntry(id: id, name: name, caption: caption, face: face, status: status, key: .of(id)) {}
        }
        func entries(calm: Bool) -> [LauncherEntry] {
            let relay: LauncherStatus.RelayLink = calm ? .connected : .notSetUp
            return [
                entry("relay", "Hosted agents", "Hosted", .pill(relay.word), .relay(relay, label: calm ? "Connected since 21:52" : "Not set up")),
                entry("system", "System", "System", .pill(calm ? "GREEN" : "RED"),
                      .system(pressure: calm ? .green : .red, networkPerProcess: !calm)),
                entry("placement", "Hotspot placement", "Placement", .symbol("antenna.radiowaves.left.and.right"), LauncherStatus(.neutral, "idle")),
                entry("checklists", "Progress checklists", "Checklists", .symbol("checklist"), .checklists(open: calm ? 3 : 12)),
                entry("board", "I have time", "I have time", .symbol("figure.wave"), .board(stuck: !calm)),
                entry("clipboard", "Clipboard", "Clipboard", .symbol("doc.on.clipboard.fill"),
                      LauncherStatus(calm ? .neutral : .bad, calm ? "200 entries" : "200 entries · macOS denies pasteboard access")),
                entry("keys", "API keys", "API keys", .symbol("key.fill"),
                      calm ? LauncherStatus(.good, "24 registered · 24 present")
                          : LauncherStatus(.attention, "24 registered · 16 present · 3 missing · 6 need attention", count: 9)),
                entry("dotfiles", "Dotfiles", "Dotfiles", .symbol("arrow.triangle.2.circlepath"),
                      .dotfiles(checks: 3, failed: calm ? 0 : 1, checking: false)),
                entry("awake", "Stay awake", "Stay awake", .symbol("moon.zzz.fill"),
                      calm ? LauncherStatus(.good, "holding · lid open · AC") : LauncherStatus(.off, "off")),
                entry("mcp", "MCP servers", "MCP", .symbol("server.rack"), .servers(calm ? 5 : 0, tools: 62, probing: false)),
                entry("hotkeys", "Hotkeys", "Hotkeys", .symbol("command"), .hotkeys(WindowKeys(), refused: [])),
                entry("guard", "Guard", "Guard", .symbol("shield.lefthalf.filled"), .guarding(calm ? GuardMenuChecks.on : .none)),
                entry("transcripts", "Transcripts", "Transcripts", .symbol("doc.text.fill"), .transcripts(files: calm ? 23 : 0)),
                entry("x-clips", "X Clips", "X Clips", .symbol("scissors"),
                      LauncherStatus(.neutral, "clip X posts and articles to ~/Desktop/x-clips")),
                entry("sketch", "Sketch", "Sketch", .symbol("pencil"), .sketch(calm ? .off : .on)),
                entry("messages", "Message agents", "Messages", .symbol("bubble.left.and.bubble.right.fill"),
                      .mailQueue(calm ? .empty : MailQueueSummary(unread: 8, unanswered: 1, yours: 2))),
                entry("canaries", "Canaries", "Canaries", .symbol("bird.fill"), .canaries(calm ? nil : .example))
            ]
        }
        // One adapter beside the built-in features, as adapters/README.md describes it.
        var board = AdapterBoard()
        board.take("disk\t{\"text\": \"81 % of the disk is used\", \"state\": \"look\", \"rows\": [{\"text\": \"Projects\", \"detail\": \"212 GB\"}, {\"text\": \"Library\", \"detail\": \"96 GB\"}]}")
        let said = board.entries["disk"]
        let disk = entry("adapter.disk", "Disk", "Disk", .symbol("internaldrive"), .adapter(said))
        let launchers: [(String, [LauncherEntry], LauncherPage)] = [
            ("launcher-calm", entries(calm: true), .first),
            ("launcher-calm-page-2", entries(calm: true), .second),
            ("launcher-attention", entries(calm: false), .first),
            ("launcher-attention-page-2", entries(calm: false), .second),
            ("launcher-adapter", entries(calm: true) + [disk], .first)
        ]
        for (name, buttons, page) in launchers {
            let launcher = LauncherView(entries: buttons, width: MenuBarController.launcherWidth, page: page) {}
            let container = NSView(frame: launcher.frame)
            container.appearance = NSAppearance(named: .darkAqua)
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1).cgColor
            container.addSubview(launcher)
            container.layoutSubtreeIfNeeded()
            guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { throw CocoaError(.fileWriteUnknown) }
            container.cacheDisplay(in: container.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
        }
        func write(_ rep: NSBitmapImageRep?, _ name: String) throws {
            guard let png = rep?.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
        }
        try write(SystemWindow().previewImage(MenuInteractionChecks.processSnapshot(), folder: MenuInteractionChecks.sampleFolder, home: "/example"), "system-window")
        try write(MenuInteractionChecks.sampleListPanel().previewImage(), "list-window")
        try write(MenuListPanel(title: "Disk", autosaveName: "VitalsAdapterPreview", height: 240,
                                source: { AdapterSlices.menu(said) }).previewImage(), "adapter-window")
        for (name, state) in [("guard-window", GuardMenuChecks.on), ("guard-window-none", GuardState.none)] {
            let feature = GuardMenu(read: { state }, remove: { .cancelled })
            try write(feature.panel().previewImage(), name)
            withExtendedLifetime(feature) {}
        }
        let checklists = try ChecklistPanel.previewImages()
        for (name, image) in checklists { try write(image, name) }
        let now = Date()
        let quotas = ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .operational, label: "SAMPLE", detail: ""),
                                             usage: .unavailable("invented agents"), capturedAt: now)
        try SessionsPreview.write(SessionsPreview.samples(now: now, telemetry: quotas), sentence: SentenceLineChecks.example,
                                  to: directory.appendingPathComponent("agents-menu.png"))
        // The longest sentence there may be, in the narrowest menu, which is the one without any agent.
        try SessionsPreview.write(ClaudeSectionModel(telemetry: quotas, sessions: .empty, now: now), sentence: SentenceLineChecks.widest,
                                  to: directory.appendingPathComponent("agents-menu-none.png"))
        let names = launchers.map(\.0) + ["system-window", "list-window", "adapter-window", "guard-window", "guard-window-none"] + checklists.map(\.name)
            + ["agents-menu"]
        Printer.out("wrote \(names.joined(separator: ", ")) to \(directory.path)")
    }

    private static func directory(for command: String, arguments: [String]) throws -> URL {
        guard let path = arguments.first else { throw CommandError.usage("\(command) <directory>") }
        AccessoryApplication.shared()
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
