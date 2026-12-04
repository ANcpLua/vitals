import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel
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
            let geminiSessions = rows.compactMap(\.gemini)
            if !geminiSessions.isEmpty {
                let snapshot = GeminiSessionsSnapshot(sessions: geminiSessions, capturedAt: now)
                Printer.out("gemini    \(snapshot.summary)")
                for row in rows where row.gemini != nil {
                    Printer.out("  " + row.record(title: nil))
                }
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

    static func gemini() {
        let now = Date()
        let snapshot = GeminiSessionStore.load(now: now)
        let peers = RegisteredRoster.snapshot()
        let rows = AgentSessionRow.merge([], gemini: snapshot.sessions, peers: peers, hiddenSessions: [])
            .filter { $0.gemini != nil || ($0.peer.map { $0.harness == "agy" || GeminiSessionParser.isNeonCloudPeer($0) } == true) }
        if rows.isEmpty {
            Printer.out("gemini    none detected")
            return
        }
        let relayCount = rows.filter { $0.gemini == nil && ($0.peer.map(GeminiSessionParser.isNeonCloudPeer) == true) }.count
        let agyOnlyCount = rows.filter { $0.gemini == nil && $0.peer?.harness == "agy" }.count
        var parts: [String] = []
        let agyTotal = snapshot.antigravityCount + agyOnlyCount
        if agyTotal > 0 { parts.append("\(agyTotal) agy") }
        if snapshot.geminiAppCount > 0 { parts.append("\(snapshot.geminiAppCount) gemini.app") }
        if relayCount > 0 { parts.append("\(relayCount) relay") }
        Printer.out("gemini    \(parts.joined(separator: " · "))")
        for row in rows {
            if let gemini = row.gemini {
                var detail = row.record(title: nil)
                if gemini.environment == .antigravity {
                    if row.peer != nil, let title = gemini.title { detail += "  ·  title \(title)" }
                    if !gemini.shortBurn.isEmpty { detail += "  ·  \(gemini.shortBurn)" }
                    if let cache = gemini.cacheSummary { detail += "  ·  \(cache)" }
                } else if let at = gemini.lastActiveAt, !gemini.isActiveTab {
                    let age = Format.age(since: at, now: now)
                    detail += "  ·  " + (age == "just now" ? age : "\(age) ago")
                }
                Printer.out("  \(detail)")
            } else {
                Printer.out("  \(row.record(title: nil))")
            }
        }
    }

    static func burn() {
        let now = Date()
        let home = ClaudeHome()
        let rows = AgentSessionRow.localRows(home: home, now: now)
        let printed = rows.filter { $0.session != nil || $0.gemini?.environment == .antigravity }
        if printed.isEmpty { Printer.out("session   none running") }
        for row in printed {
            if let session = row.session {
                let burn = ClaudeTranscripts.burn(for: session, home: home, now: now)
                Printer.out("session   \(row.primary(title: burn.title)) pid \(session.pid)  \(burn.long) · \(session.abbreviatedCwd())")
            } else if let gemini = row.gemini, gemini.environment == .antigravity {
                let pidText = gemini.pid.map { " pid \($0)" } ?? ""
                let summary = [gemini.displayModel, gemini.shortBurn.isEmpty ? "no calls in the last 15 min" : gemini.shortBurn,
                               gemini.cacheSummary, gemini.abbreviatedCwd()]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                Printer.out("session   \(row.primary(title: gemini.title))\(pidText)  agy · \(summary)")
            }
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
