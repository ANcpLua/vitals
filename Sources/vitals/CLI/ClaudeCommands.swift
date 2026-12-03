import Foundation
import VitalsClaude
import VitalsMCP

enum ClaudeCommands {
    static func telemetry() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let telemetry = await ClaudeTelemetryClient().fetch()
            Printer.out("status    \(telemetry.health.label)  \(telemetry.health.detail)")
            if let message = telemetry.usage.unavailableMessage { Printer.out("usage     \(message)") }
            for row in telemetry.usage.rows {
                Printer.out("usage     \(column(row.label, 22))\(row.detail)")
            }
            let now = Date()
            let rows = AgentSessionRow.localRows(home: ClaudeHome(), now: now)
            let sessions = ClaudeSessionsSnapshot(sessions: rows.compactMap(\.session), capturedAt: now)
            Printer.out("sessions  \(sessions.sessions.count) local · \(sessions.summary)  (\(ClaudeHome().sessionsDirectory.path))")
            for row in rows {
                guard let session = row.session else { continue }
                let status = column(session.status.rawValue, 7)
                let name = row.primary(title: nil)
                let age = column(Format.age(since: session.startedAt), 9)
                Printer.out("  \(name) \(status) \(age) \(session.abbreviatedCwd())")
            }
            done.signal()
        }
        done.wait()
    }

    /// What the Exit button does: print the way back, then send SIGINT.
    static func endSession(_ arguments: [String]) throws {
        guard arguments.count == 1, let pid = Int32(arguments[0]) else { throw CommandError.usage("end-session PID") }
        guard let session = ClaudeSessionStore.load(home: ClaudeHome()).sessions.first(where: { $0.pid == pid }) else {
            throw CommandError.failure("No running Claude session has pid \(pid).")
        }
        Printer.out("resume    \(ClaudeSessionExit.resumeCommand(session))")
        let outcome = ClaudeSessionExit.end(session)
        Printer.out("session   \(session.name) pid \(pid)  \(outcome.rawValue)")
        if outcome == .stillRunning { throw CommandError.failure("The session did not exit on SIGINT.") }
    }

    static func burn() {
        let now = Date()
        let home = ClaudeHome()
        let rows = AgentSessionRow.localRows(home: home, now: now)
        if rows.isEmpty { Printer.out("session   none running") }
        for row in rows {
            guard let session = row.session else { continue }
            let burn = ClaudeTranscripts.burn(for: session, home: home, now: now)
            Printer.out("session   \(row.primary(title: burn.title)) pid \(session.pid)  \(burn.long) · \(session.abbreviatedCwd())")
        }
    }

    static func mcp(refresh: Bool) {
        let directories = ClaudeSessionStore.load().sessions.map(\.cwd)
        let snapshot = MCPConfigStore.load(sessionDirectories: directories)
        var cache = MCPToolCache.load()
        if refresh {
            for server in snapshot.servers where server.transport.isProbeable {
                Printer.err("probing \(server.name) …")
                cache.records[server.name] = MCPProbeRecord(result: MCPProbe.tools(of: server))
            }
            try? cache.save()
        }
        Printer.out("projects  \(snapshot.projects.joined(separator: ", "))")
        Printer.out("servers   \(snapshot.servers.count) · \(cache.toolCount) cached tools")
        Printer.out(MCPText.lines(snapshot.servers, tools: cache.tools))
    }

    private static func column(_ value: String, _ width: Int) -> String {
        value.padding(toLength: width, withPad: " ", startingAt: 0)
    }
}
