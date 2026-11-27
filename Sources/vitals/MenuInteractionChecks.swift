import AppKit
import VitalsClaude
import VitalsCore
import VitalsMCP

@MainActor
enum MenuInteractionChecks {
    static func run() throws {
        _ = NSApplication.shared
        let snapshot = processSnapshot()
        try checkPlacement(snapshot)
        try checkMembers(snapshot)
        try checkSessions()
        try checkServersAndTools()
    }

    private static func checkPlacement(_ snapshot: Snapshot) throws {
        var presses = 0
        let dashboard = VitalsDashboardView(snapshot: snapshot) { presses += 1 }
        dashboard.layoutSubtreeIfNeeded()
        guard let button = dashboard.subviews.first(where: { $0.accessibilityLabel() == "Placement" }),
              button.frame.midX > dashboard.bounds.midX, button.frame.midY > dashboard.bounds.midY,
              button.accessibilityPerformPress(), presses == 1 else {
            throw CommandError.failure("The Placement button in the upper-right corner did not activate.")
        }
    }

    private static func processSnapshot() -> Snapshot {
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
        let sessions = (1...7).map { index in
            ClaudeSession(pid: Int32(index), sessionId: "sample-\(index)", name: "Worker \(index)", status: .idle,
                          cwd: "/example", startedAt: now, updatedAt: now, version: nil)
        }
        let section = ClaudeSectionView(model: ClaudeSectionModel(
            telemetry: telemetry, sessions: ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now), now: now))
        let menu = NSMenu()
        section.add(to: menu, expanded: false)
        guard let button = section.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Show 1 more session" }) else {
            throw CommandError.failure("The seventh session has no expansion button.")
        }
        button.performClick(nil)
        guard section.sessionsExpanded, menu.items.count == 2, button.title == "Show fewer sessions" else {
            throw CommandError.failure("Clicking Show 1 more session did not reveal the session.")
        }
        button.performClick(nil)
        guard !section.sessionsExpanded, menu.items.count == 1 else {
            throw CommandError.failure("Clicking Show fewer sessions did not collapse the session.")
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
