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
        if let session = ClaudeSessionStore.load(home: ClaudeHome()).sessions.first(where: { $0.pid == pid }) {
            Printer.out("resume    \(ClaudeSessionExit.resumeCommand(session))")
            let outcome = ClaudeSessionExit.end(session)
            Printer.out("session   \(session.name) pid \(pid)  \(outcome.rawValue)")
            if outcome == .stillRunning { throw CommandError.failure("The session did not exit on SIGINT.") }
            return
        }
        let agySessions = GeminiSessionStore.load(home: GeminiHome()).sessions
            .filter { $0.environment == .antigravity && ($0.pid == pid || $0.windowPID == pid) }
        if let agy = agySessions.first {
            guard agy.ownPID == pid else {
                throw CommandError.failure("PID \(pid) is the shared agy server with all of its chats. `vitals gemini` shows a chat's own window pid; `agy server stop` ends the server.")
            }
            Printer.out("resume    \(AgySessionExit.resumeCommand(agy))")
            let outcome = AgySessionExit.end(agy)
            Printer.out("session   \(agy.fallbackName) pid \(pid)  \(outcome.rawValue)")
            if outcome == .stillRunning { throw CommandError.failure("The agy session did not exit on SIGINT.") }
            if outcome == .stillInMail { throw CommandError.failure("The window is closed, but agent-mail did not sign the chat out: mail still wakes them.") }
            return
        }
        throw CommandError.failure("No running Claude or standalone agy session has pid \(pid).")
    }

    static func gemini(_ arguments: [String] = []) throws {
        let includeUsage: Bool
        switch arguments {
        case []: includeUsage = false
        case ["--usage"]: includeUsage = true
        default: throw CommandError.usage("gemini [--usage]")
        }
        if includeUsage {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                let quota = await GeminiUsageClient().fetch()
                if let message = quota.usage.unavailableMessage { Printer.out("usage     \(message)") }
                for row in quota.usage.rows {
                    Printer.out("usage     \(column(row.label, 22))\(row.detail)")
                }
                done.signal()
            }
            done.wait()
        }
        let now = Date()
        let peers = RegisteredRoster.snapshot()
        let snapshot = GeminiSessionStore.load(detachedSharedIDs: AgentSessionRow.liveAgySessionIDs(from: peers), now: now)
        let rows = AgentSessionRow.merge([], gemini: snapshot.sessions, peers: peers, hiddenSessions: [])
            .filter { $0.gemini != nil || ($0.peer.map(GeminiSessionParser.isNeonCloudPeer) == true) }
        if rows.isEmpty {
            Printer.out("gemini    none detected")
            return
        }
        let relayCount = rows.filter { $0.gemini == nil && ($0.peer.map(GeminiSessionParser.isNeonCloudPeer) == true) }.count
        var parts: [String] = []
        if snapshot.antigravityCount > 0 { parts.append("\(snapshot.antigravityCount) agy") }
        if snapshot.geminiAppCount > 0 { parts.append("\(snapshot.geminiAppCount) gemini.app") }
        if relayCount > 0 { parts.append("\(relayCount) relay") }
        Printer.out("gemini    \(parts.joined(separator: " · "))")
        for row in rows {
            if let gemini = row.gemini {
                var detail = row.record(title: nil)
                if gemini.environment == .antigravity {
                    if row.peer != nil, let title = gemini.title { detail += "  ·  title \(title)" }
                    if !gemini.shortBurn.isEmpty { detail += "  ·  \(gemini.shortBurn)" }
                    if let cache = gemini.cache {
                        detail += "  ·  " + PromptCacheText.line(PromptCache(implicit: cache), now: now)
                    }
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
                               gemini.cache.map { PromptCacheText.line(PromptCache(implicit: $0), now: now) },
                               gemini.abbreviatedCwd()]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                Printer.out("session   \(row.primary(title: gemini.title))\(pidText)  agy · \(summary)")
            }
        }
    }

    static func transcripts(_ arguments: [String]) throws {
        let asJSON: Bool
        switch arguments {
        case []: asJSON = false
        case ["--json"]: asJSON = true
        default: throw CommandError.usage("transcripts [--json]")
        }
        let now = Date()
        let peers = RegisteredRoster.snapshot()
        let scan = scan(now: now, peers: peers)
        let rows = AgentSessionRow.merge(
            scan.discovery.sessions.sessions,
            gemini: scan.gemini.sessions,
            peers: peers,
            hiddenSessions: scan.discovery.hidden
        )
        var sticky: [Int32: String] = [:]
        for s in scan.discovery.sessions.sessions {
            if let t = scan.transcriptGroups["claude:\(s.pid)"]?.stickyCustomTitle { sticky[s.pid] = t }
        }
        let burns = scan.transcripts.burns(at: now, stickyCustomTitles: sticky)

        struct RowPayload: Encodable {
            let name: String
            let harness: String
            let pid: Int32?
            let sessionId: String
            let title: String?
            let customTitle: String?
            let entityKey: String
            let files: [TranscriptLink]
            let subagents: [SubagentTranscript]
        }

        var payloads: [RowPayload] = []
        for row in rows {
            guard let key = row.transcriptKey, let group = scan.transcriptGroups[key], !group.isEmpty else { continue }
            if let session = row.session {
                let burn = burns[session.pid]
                let title = burn?.title
                let custom = burn?.customTitle ?? group.stickyCustomTitle
                payloads.append(RowPayload(
                    name: row.primary(title: custom ?? title),
                    harness: "claude",
                    pid: session.pid,
                    sessionId: session.sessionId,
                    title: title,
                    customTitle: custom,
                    entityKey: group.entityKey,
                    files: group.files,
                    subagents: group.subagents
                ))
            } else if let gemini = row.gemini, gemini.environment == .antigravity {
                payloads.append(RowPayload(
                    name: row.primary(title: gemini.title),
                    harness: "agy",
                    pid: gemini.pid,
                    sessionId: gemini.sessionId,
                    title: gemini.title,
                    customTitle: group.stickyCustomTitle,
                    entityKey: group.entityKey,
                    files: group.files,
                    subagents: group.subagents
                ))
            }
        }

        if asJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(payloads)
            Printer.out(String(decoding: data, as: UTF8.self))
            return
        }
        if payloads.isEmpty {
            Printer.out("transcripts  none running")
            return
        }
        for payload in payloads {
            let pidPart = payload.pid.map { " pid \($0)" } ?? ""
            let group = AgentTranscriptGroup(
                entityKey: payload.entityKey,
                files: payload.files,
                subagents: payload.subagents,
                stickyCustomTitle: payload.customTitle
            )
            let earlierPart = group.earlier.isEmpty ? "" : " · +\(group.earlier.count) earlier"
            let subPart = group.subagents.isEmpty ? "" : " · \(group.subagents.count) \(group.subagents.count == 1 ? "subagent" : "subagents")"
            Printer.out("\(payload.name)  (\(payload.harness)\(pidPart)\(earlierPart)\(subPart))")
            for line in group.detailPathLines() {
                Printer.out("  \(line)")
            }
        }
    }

    /// What **Copy** and **Copy full** put on the clipboard, for an agent that looks up another one.
    static func copy(_ arguments: [String]) throws {
        let named = arguments.filter { $0 != "--full" }
        guard named.count == 1, arguments.count <= 2 else { throw CommandError.usage("copy NAME|SESSION-ID [--full]") }
        func plain(_ name: String) -> String { (name.hasPrefix("@") ? String(name.dropFirst()) : name).lowercased() }
        let now = Date()
        let peers = RegisteredRoster.snapshot()
        let scan = scan(now: now, peers: peers)
        let model = ClaudeSectionModel(
            telemetry: ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .unavailable, label: "", detail: ""),
                                               usage: .unavailable("not read"), capturedAt: now),
            sessions: scan.discovery.sessions, now: now, burns: scan.transcripts.burns(at: now), caches: scan.transcripts.caches,
            gemini: scan.gemini.sessions, peers: peers, hiddenSessions: scan.discovery.hidden,
            transcripts: scan.transcriptGroups
        )
        let row = model.rows.first { row in
            let names = [row.primary(title: model.title(row)), row.originalAddress, row.session?.sessionId, row.gemini?.sessionId]
            return (names.compactMap(\.self) + row.earlierNames).map(plain).contains(plain(named[0]))
        }
        guard let row else {
            let running = model.rows.map { $0.primary(title: model.title($0)) }.joined(separator: ", ")
            throw CommandError.failure("""
            no agent called \(named[0]) runs here. Running: \(running.isEmpty ? "none" : running). \
            The subagents of a Claude chat that has ended lie in the folder beside its log that has the log's name.
            """)
        }
        Printer.out(model.copyText(for: row, full: arguments.contains("--full")))
    }

    private static func scan(now: Date, peers: [AgentMailPeer]) -> ClaudeMonitor.Scan {
        // Who runs, and not their CPU: that takes two readings, a second apart.
        let processes = (try? Sampler.capture().get())?.processes
        return ClaudeMonitor.scanSessions(
            candidates: (processes ?? []).filter { $0.name == "claude" }.map(\.pid),
            agyPIDs: processes?.filter { $0.name == "agy" }.map(\.pid),
            runningBrowsers: processes.map { Set($0.map(\.name)) },
            detachedSharedIDs: AgentSessionRow.liveAgySessionIDs(from: peers),
            root: ClaudeHome().root,
            now: now,
            ledgerStore: TranscriptLedgerStore()
        )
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
