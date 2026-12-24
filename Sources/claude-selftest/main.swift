import Foundation
import os
import VitalsClaude
import VitalsCore

var failures: [String] = []
// What this Mac kept about protected sessions is none of these checks' business.
ProtectedSessionStore.shared.detachFromDisk()

@MainActor
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        failures.append(message)
    }
}

func snapshot(
    health: ClaudeHealthLevel = .operational,
    utilization: Double = 10
) -> ClaudeTelemetrySnapshot {
    ClaudeTelemetrySnapshot(
        health: ClaudeHealth(
            level: health,
            label: health == .operational ? "OPERATIONAL" : "DEGRADED",
            detail: "Claude API"
        ),
        usage: .available([
            ClaudeUsageRow(
                id: "weekly_all",
                label: "Weekly · all models",
                fraction: min(utilization / 100, 1),
                detail: "\(Int(utilization))%",
                utilization: utilization
            )
        ]),
        capturedAt: Date(timeIntervalSince1970: 0)
    )
}

do {
    let usageData = Data(
        """
        {
          "limits": [
            {
              "kind": "weekly_scoped",
              "percent": 74,
              "resets_at": "2026-08-01T08:00:00.000000+00:00",
              "scope": {"model": {"display_name": "Fable"}}
            },
            {
              "kind": "future_limit",
              "percent": 99,
              "resets_at": null,
              "scope": null
            },
            {
              "kind": "session",
              "percent": 2,
              "resets_at": "2026-07-29T18:00:00.000000+00:00",
              "scope": null
            },
            {
              "kind": "weekly_all",
              "percent": 81,
              "resets_at": "2026-08-01T08:00:00.000000+00:00",
              "scope": null
            }
          ]
        }
        """.utf8
    )
    guard let now = ISO8601DateFormatter().date(
        from: "2026-07-29T14:00:00Z"
    ) else {
        throw SelftestError.invalidFixtureDate
    }
    let rows = try ClaudeUsageParser.parse(usageData, now: now)
    expect(
        rows.map(\.label) == [
            "5-hour limit",
            "Weekly · all models",
            "Weekly · Fable"
        ],
        "usage rows are not in the expected display order"
    )
    expect(
        rows.map(\.fraction) == [0.02, 0.81, 0.74],
        "usage fractions were not normalized"
    )
    expect(
        rows.map(\.detail) == [
            "2% · resets 4h",
            "81% · resets 3d",
            "74% · resets 3d"
        ],
        "usage reset details were not formatted correctly"
    )

    let operational = try ClaudeStatusParser.parse(Data(
        """
        {
          "status": {"indicator": "none", "description": "All Systems Operational"},
          "components": [{"name": "Claude API", "status": "operational"}]
        }
        """.utf8
    ))
    let degraded = try ClaudeStatusParser.parse(Data(
        """
        {
          "status": {"indicator": "minor", "description": "Partial degradation"},
          "components": [
            {"name": "Claude API", "status": "degraded_performance"},
            {"name": "Claude Code", "status": "operational"}
          ]
        }
        """.utf8
    ))
    expect(
        operational.level == .operational
            && operational.label == "OPERATIONAL",
        "operational status was not mapped correctly"
    )
    expect(
        degraded.level == .degraded
            && degraded.label == "DEGRADED"
            && degraded.detail == "Claude API",
        "degraded status did not identify the affected component"
    )

    var state = ClaudeAlertState()
    var decision = ClaudeAlerts.evaluate(
        snapshot: snapshot(utilization: 74),
        previous: state
    )
    expect(decision.triggered.isEmpty, "initial usage emitted an alert")
    state = decision.state

    decision = ClaudeAlerts.evaluate(
        snapshot: snapshot(utilization: 81),
        previous: state
    )
    expect(
        decision.triggered.map(\.message) == [
            "Weekly · all models reached 75%"
        ],
        "75% usage edge did not emit exactly once"
    )
    state = decision.state

    decision = ClaudeAlerts.evaluate(
        snapshot: snapshot(utilization: 82),
        previous: state
    )
    expect(decision.triggered.isEmpty, "usage alert repeated above its edge")
    state = decision.state

    decision = ClaudeAlerts.evaluate(
        snapshot: snapshot(utilization: 96),
        previous: state
    )
    expect(
        decision.triggered.map(\.message) == [
            "Weekly · all models reached 90%"
        ],
        "highest crossed usage edge was not selected"
    )
    state = decision.state

    decision = ClaudeAlerts.evaluate(
        snapshot: snapshot(utilization: 101),
        previous: state
    )
    expect(
        decision.triggered.map(\.message) == [
            "Weekly · all models reached 100%"
        ],
        "100% usage edge did not emit exactly once"
    )

    let initialHealth = ClaudeAlerts.evaluate(
        snapshot: snapshot(health: .operational),
        previous: ClaudeAlertState()
    )
    let degradedHealth = ClaudeAlerts.evaluate(
        snapshot: snapshot(health: .degraded),
        previous: initialHealth.state
    )
    let recoveredHealth = ClaudeAlerts.evaluate(
        snapshot: snapshot(health: .operational),
        previous: degradedHealth.state
    )
    expect(initialHealth.triggered.isEmpty, "initial health emitted an alert")
    expect(
        degradedHealth.triggered.map(\.title) == [
            "Vitals · Claude status"
        ],
        "health degradation did not emit an alert"
    )
    expect(
        recoveredHealth.triggered.isEmpty,
        "health recovery emitted an unwanted alert"
    )
    let denied = ClaudeUsageState.accessDenied
    expect(
        denied.isAccessDenied
            && denied.rows.isEmpty
            && denied.unavailableMessage == "Keychain access denied · Refresh to retry",
        "Keychain denial state is not explicit"
    )

    // Session registry: one local interactive session, one stale pid, one
    // cloud-shaped entry, one malformed file.
    let sessionsRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("vitals-claude-selftest-\(UUID().uuidString)", isDirectory: true)
    let sessionsDir = sessionsRoot.appendingPathComponent("sessions", isDirectory: true)
    try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: sessionsRoot) }
    let nowMillis: Int64 = 1_787_386_600_000
    let registryNow = Date(timeIntervalSince1970: Double(nowMillis) / 1_000)
    func write(_ name: String, _ json: String) throws {
        try Data(json.utf8).write(to: sessionsDir.appendingPathComponent(name))
    }
    try write("2663.json", """
        {"pid":2663,"sessionId":"b30104f9","cwd":"/Users/ancplua/projects/example-app",
         "startedAt":\(nowMillis - 420_000),"kind":"interactive","entrypoint":"cli",
         "name":"example-app-82","status":"busy","updatedAt":\(nowMillis - 1_000),"version":"2.1.239"}
        """)
    try write("1274.json", """
        {"pid":1274,"sessionId":"f2b61b80","cwd":"/Users/ancplua",
         "startedAt":\(nowMillis - 3_900_000),"kind":"interactive",
         "name":"ancplua-bd","status":"idle","updatedAt":\(nowMillis - 60_000)}
        """)
    try write("9999.json", """
        {"pid":9999,"sessionId":"dead","cwd":"/tmp","startedAt":\(nowMillis),"name":"dead-00","status":"idle"}
        """)
    try write("4242.json", """
        {"pid":4242,"sessionId":"cloud","cwd":"/","startedAt":\(nowMillis),"kind":"cloud","name":"Opus comparison","status":"idle"}
        """)
    try write("3001.json", """
        {"pid":3001,"sessionId":"bg01","cwd":"/Users/ancplua","startedAt":\(nowMillis - 600_000),"kind":"bg","jobId":"bg01",
         "name":"Setup health check","status":"waiting","waitingFor":"input needed","updatedAt":\(nowMillis - 2_000)}
        """)
    try write("3002.json", """
        {"pid":3002,"sessionId":"bg01","cwd":"/Users/ancplua","startedAt":\(nowMillis - 700_000),"kind":"interactive",
         "parkedJobId":"bg01","name":"parked terminal","status":"idle"}
        """)
    try write("3003.json", """
        {"pid":3003,"sessionId":"sup","cwd":"/","startedAt":\(nowMillis),"kind":"daemon","name":"supervisor","status":"idle"}
        """)
    try write("3004.json", """
        {"pid":3004,"sessionId":"worker","cwd":"/","startedAt":\(nowMillis),"kind":"daemon-worker","name":"pty host","status":"busy"}
        """)
    try write("3005.json", """
        {"pid":3005,"sessionId":"sh05","cwd":"/Users/ancplua","startedAt":\(nowMillis - 900_000),"kind":"interactive",
         "name":"shell-one","status":"shell"}
        """)
    // A process the daemon started ahead of time, a newer idle session whose
    // waitingFor has the wrong JSON type, a record whose parkedJobId is not a
    // string (absent to Claude Code, so not parked), and one without a status.
    try write("3006.json", """
        {"pid":3006,"sessionId":"sp06","cwd":"/","startedAt":\(nowMillis),"kind":"bg","jobId":"sp06","spare":true}
        """)
    try write("3007.json", """
        {"pid":3007,"sessionId":"id07","cwd":"/Users/ancplua","startedAt":\(nowMillis - 60_000),"kind":"interactive",
         "name":"fresh-idle","status":"idle","waitingFor":7}
        """)
    try write("3008.json", """
        {"pid":3008,"sessionId":"pk08","cwd":"/Users/ancplua","startedAt":\(nowMillis - 90_000),"kind":"interactive","parkedJobId":5,
         "name":"numeric job id","status":"idle"}
        """)
    try write("3009.json", """
        {"pid":3009,"sessionId":"un09","cwd":"/Users/ancplua","startedAt":\(nowMillis - 30_000),"kind":"interactive","name":"no-status"}
        """)
    // Idle for three days: listed while the process started when the record
    // says it did, gone when another process holds the pid.
    let longAgo = registryNow.addingTimeInterval(-4 * 86_400)
    let lstart = DateFormatter()
    lstart.locale = Locale(identifier: "en_US_POSIX")
    lstart.timeZone = TimeZone(secondsFromGMT: 0)
    lstart.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    for (pid, name) in [(3010, "three days idle"), (3011, "reused pid")] {
        try write("\(pid).json", """
            {"pid":\(pid),"sessionId":"old\(pid)","cwd":"/Users/ancplua","startedAt":\(nowMillis - 4 * 86_400_000),
             "updatedAt":\(nowMillis - 3 * 86_400_000),"kind":"bg","name":"\(name)","status":"idle",
             "procStart":"\(lstart.string(from: longAgo))"}
            """)
    }
    // The same age without a recorded process start: the 24 hour rule applies.
    try write("3012.json", """
        {"pid":3012,"sessionId":"old3012","cwd":"/Users/ancplua","startedAt":\(nowMillis - 4 * 86_400_000),
         "updatedAt":\(nowMillis - 3 * 86_400_000),"kind":"interactive","name":"no recorded start","status":"idle"}
        """)
    try write("1.json", "not json")
    try write("notes.json", """
        {"pid":1,"sessionId":"x","cwd":"/","startedAt":\(nowMillis)}
        """)
    let registry = ClaudeSessionStore.load(
        home: ClaudeHome(root: sessionsRoot),
        now: registryNow,
        isAlive: { $0 != 9999 },
        processStart: { pid in
            switch pid {
            case 3010, 3012: longAgo.addingTimeInterval(1)
            case 3011: longAgo.addingTimeInterval(600)
            default: nil
            }
        },
        lostTerminal: { [3001, 3009].contains($0) }
    )
    expect(registry.sessions.filter(\.terminalClosed).map(\.name) == ["no-status"],
           "only a terminal session can lose its terminal, not a background one")
    expect(
        registry.sessions.map { $0.name }
            == ["example-app-82", "shell-one", "Setup health check", "no-status", "fresh-idle", "numeric job id", "ancplua-bd", "three days idle"],
        "session registry did not filter dead, cloud, parked, spare, daemon, malformed, stale entries or sort working, waiting, rest: \(registry.sessions.map { $0.name })"
    )
    expect(registry.busyCount == 2, "busy and shell sessions both count as busy: \(registry.busyCount)")
    expect(registry.waitingCount == 1, "waiting session count is wrong: \(registry.waitingCount)")
    expect(registry.summary == "2 busy · 1 waiting · 5 idle", "sessions summary: \(registry.summary)")
    expect(
        registry.sessions.first { $0.pid == 3007 }?.statusText == "idle",
        "a waitingFor of the wrong JSON type must read as absent, not hide the session"
    )
    let paddedStart = try ClaudeSessionParser.parse(
        Data(#"{"pid":7,"sessionId":"s","cwd":"/","startedAt":1,"procStart":"Tue Nov  3 02:38:36 2026"}"#.utf8)
    )
    expect(
        paddedStart?.processStartedAt == Date(timeIntervalSince1970: 1_793_673_516),
        "procStart is the ps lstart layout in UTC, day padded with a space: \(String(describing: paddedStart?.processStartedAt))"
    )
    let unreadableStart = try ClaudeSessionParser.parse(
        Data(#"{"pid":7,"sessionId":"s","cwd":"/","startedAt":1,"procStart":"yesterday"}"#.utf8)
    )
    expect(
        unreadableStart != nil && unreadableStart?.processStartedAt == nil,
        "an unreadable procStart is absent, not an error"
    )
    let impossibleStart = try ClaudeSessionParser.parse(
        Data(#"{"pid":7,"sessionId":"s","cwd":"/","startedAt":1,"procStart":"Tue Nov 31 25:61:61 2026"}"#.utf8)
    )
    expect(impossibleStart != nil && impossibleStart?.processStartedAt == nil, "a date that does not exist is absent, not rolled over")
    let background = registry.sessions.first { $0.pid == 3001 }
    expect(
        background?.kind == "bg" && background?.displayKind == "background"
            && background?.status == .waiting && background?.statusText == "waiting: input needed",
        "a background session keeps its kind and says what it waits for: \(String(describing: background))"
    )
    expect(
        registry.sessions.first?.abbreviatedCwd(homeDirectory: "/Users/ancplua")
            == "~/projects/example-app"
            && registry.sessions.last?.abbreviatedCwd(homeDirectory: "/Users/ancplua") == "~",
        "cwd abbreviation is wrong"
    )
    expect(
        registry.sessions.first.map { registryNow.timeIntervalSince($0.startedAt) } == 420,
        "startedAt was not decoded from milliseconds"
    )
    let emptyRegistry = ClaudeSessionStore.load(
        home: ClaudeHome(root: sessionsRoot.appendingPathComponent("missing")),
        now: registryNow
    )
    expect(emptyRegistry.sessions.isEmpty, "missing sessions directory did not yield an empty snapshot")
    expect(emptyRegistry.summary == "none running", "empty sessions summary: \(emptyRegistry.summary)")
    expect(
        ClaudeSessionsSnapshot(sessions: registry.sessions.filter { $0.status != .waiting }, capturedAt: registryNow).summary
            == "2 busy · 5 idle",
        "the waiting part must only appear when a session waits"
    )

    let textSession = ClaudeSession(
        pid: 64779,
        sessionId: "8fda8e42-ad9a-4e43-9a38-11f4af698120",
        name: "ancplua-d6",
        kind: "interactive",
        status: .busy,
        cwd: "/Users/ancplua",
        startedAt: registryNow,
        updatedAt: registryNow,
        version: "2.1.261"
    )
    let registeredNames = textSession.rowNames(mailAddress: "claude-example-d6", transcriptTitle: "Investigate build output")
    expect(registeredNames.primary == "@claude-example-d6" && registeredNames.secondary == "Investigate build output",
           "the mailbox address takes precedence over native name and transcript title")
    let nativeNames = textSession.rowNames(mailAddress: nil, transcriptTitle: "ancplua-d6")
    expect(nativeNames.primary == "@ancplua-d6" && nativeNames.secondary == nil, "show the native address once")
    let spaced = registry.sessions.first { $0.pid == 3001 }?.rowNames(mailAddress: nil, transcriptTitle: nil)
    expect(spaced?.primary == "@\"Setup health check\"", "quote multi-word native addresses")
    expect(paddedStart?.rowNames(mailAddress: nil, transcriptTitle: nil).primary == "claude-7",
           "an unnamed registry record has a plain display label")
    expect(paddedStart?.rowNames(mailAddress: nil, transcriptTitle: "Untitled task").primary == "Untitled task",
           "use a transcript title for an unnamed session without inventing an address")
    expect(
        ClaudeSessionText.line(textSession)
            == "ancplua-d6  ·  interactive  ·  busy  ·  pid 64779  ·  /Users/ancplua  ·  session 8fda8e42-ad9a-4e43-9a38-11f4af698120  ·  Claude Code 2.1.261",
        "session clipboard line has the wrong shape: \(ClaudeSessionText.line(textSession))"
    )
    expect(
        ClaudeSessionText.lines(registry.sessions)
            == "example-app-82  ·  interactive  ·  busy  ·  pid 2663  ·  /Users/ancplua/projects/example-app  ·  session b30104f9  ·  Claude Code 2.1.239\n"
            + "shell-one  ·  interactive  ·  shell  ·  pid 3005  ·  /Users/ancplua  ·  session sh05\n"
            + "Setup health check  ·  background  ·  waiting: input needed  ·  pid 3001  ·  /Users/ancplua  ·  session bg01\n"
            + "no-status  ·  interactive  ·  terminal closed, was unknown  ·  pid 3009  ·  /Users/ancplua  ·  session un09\n"
            + "fresh-idle  ·  interactive  ·  idle  ·  pid 3007  ·  /Users/ancplua  ·  session id07\n"
            + "numeric job id  ·  interactive  ·  idle  ·  pid 3008  ·  /Users/ancplua  ·  session pk08\n"
            + "ancplua-bd  ·  interactive  ·  idle  ·  pid 1274  ·  /Users/ancplua  ·  session f2b61b80\n"
            + "three days idle  ·  background  ·  idle  ·  pid 3010  ·  /Users/ancplua  ·  session old3010\n",
        "session clipboard text does not list every session, one per line, version optional"
    )

    let credential = try ClaudeCredentialStore.decode(Data(
        """
        {"claudeAiOauth":{"accessToken":"sk-ant-test","expiresAt":1787400000000,"scopes":["user:inference"]}}

        """.utf8
    ))
    expect(
        credential.accessToken == "sk-ant-test" && credential.expiresAt == 1_787_400_000_000,
        "security -w output was not decoded"
    )
    do {
        _ = try ClaudeCredentialStore.decode(Data(#"{"claudeAiOauth":{"accessToken":"","expiresAt":1}}"#.utf8))
        failures.append("empty access token was accepted")
    } catch ClaudeTelemetryError.invalidCredential {
    }

    let home = ClaudeHome(environment: ["CLAUDE_CONFIG_DIR": "/tmp/claude-alt"])
    expect(
        home.sessionsDirectory.path == "/tmp/claude-alt/sessions",
        "CLAUDE_CONFIG_DIR override was not honored"
    )
    let defaultHome = ClaudeHome(environment: [:], homeDirectory: URL(fileURLWithPath: "/Users/x"))
    expect(
        defaultHome.root.path == "/Users/x/.claude",
        "default Claude home is not ~/.claude"
    )
} catch {
    failures.append("selftest threw: \(error)")
}

// A 429 (or any transient failure) keeps the last rows and their age; a
// fresh reading replaces them; access denial replaces them too.
let good = snapshot(utilization: 42)
let limited = ClaudeTelemetrySnapshot(health: good.health, usage: .unavailable("HTTP 429"), capturedAt: Date())
let kept = limited.keepingUsage(from: good)
expect(kept.usage == good.usage && kept.capturedAt == good.capturedAt, "429 must keep the previous rows and their capture time")
expect(limited.keepingUsage(from: nil) == limited, "no previous reading: the failure stands")
expect(snapshot(utilization: 50).keepingUsage(from: good).usage.rows.first?.utilization == 50, "a fresh reading must replace the old rows")
let denied = ClaudeTelemetrySnapshot(health: good.health, usage: .accessDenied, capturedAt: Date())
expect(denied.keepingUsage(from: good).usage.isAccessDenied, "access denial must not be papered over with old rows")

// Presentation helpers and the project slug.
let budgetNow = Date(timeIntervalSince1970: 1_800_000_000)
expect(ClaudeBurn.tokens(240_000) == "240k" && ClaudeBurn.tokens(1_260_000) == "1.3M" && ClaudeBurn.tokens(850) == "850", "token formatting")
expect(ClaudeTranscripts.slug("/Users/ancplua/projects/vitals") == "-Users-ancplua-projects-vitals", "project slug")

// Transcripts: assistant lines inside the window count once per message id
// even when streaming wrote several lines; older lines and user lines do not.
func line(_ type: String, id: String, at: Date, tokens: Int) -> String {
    let stamp = ISO8601DateFormatter()
    stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return "{\"type\":\"\(type)\",\"timestamp\":\"\(stamp.string(from: at))\",\"message\":{\"id\":\"\(id)\",\"usage\":{\"input_tokens\":\(tokens),\"output_tokens\":1,\"cache_creation_input_tokens\":2,\"cache_read_input_tokens\":3}}}"
}
let transcript = [
    line("assistant", id: "m1", at: budgetNow.addingTimeInterval(-60), tokens: 100),
    line("assistant", id: "m1", at: budgetNow.addingTimeInterval(-60), tokens: 100),
    line("assistant", id: "m2", at: budgetNow.addingTimeInterval(-3_600), tokens: 5_000),
    line("user", id: "u1", at: budgetNow.addingTimeInterval(-30), tokens: 999),
    "not json at all",
    line("assistant", id: "m3", at: budgetNow.addingTimeInterval(-120), tokens: 10)
].joined(separator: "\n")
let counted = ClaudeTranscripts.counts(in: transcript, since: budgetNow.addingTimeInterval(-900))
expect(counted.calls == 2 && counted.input == 110 && counted.output == 2 && counted.cacheWrite == 4 && counted.cacheRead == 6,
       "transcript counts must dedupe by message id and honor the window, got \(counted)")
expect(counted.total == 122 && counted.context == 60 && abs(counted.weighted - (110 + 5 + 0.6 + 10)) < 0.01, "totals, context and price weighting")

// A number no usage row has must not end the app: launchd would start it into the same line again.
let absurd = (1...3).map { line("assistant", id: "x\($0)", at: budgetNow.addingTimeInterval(-60), tokens: Int.max) }.joined(separator: "\n")
let held = ClaudeTranscripts.counts(in: absurd, since: budgetNow.addingTimeInterval(-900))
expect(held.calls == 3 && held.context > 0 && TranscriptFacts.read(absurd).lastContext != nil && PromptCacheParser.parse(absurd, subagent: false) != nil,
       "absurd token counts, got \(held)")

// Burn presentation.
let burn = SessionBurn(pid: 4242, name: "ancplua-a4", cwd: "/Users/ancplua/x", counts: TokenCounts(calls: 10, input: 320, output: 16_976, cacheWrite: 20_621, cacheRead: 3_542_066), minutes: 15)
expect(burn.short == "×10 · 356k (36%) ctx" && burn.long.contains("356k (36%) context each")
       && abs(burn.outputPerMinute - 1_131.7) < 0.1 && abs(burn.tokensPerMinute - 238_665.5) < 0.1,
       "burn presentation: \(burn.short) | \(burn.long) | \(burn.outputPerMinute)")

// The row says how full the session is. Seen on 2026-12-23: 49 own calls of 757k and 53 of its subagents of 113k
// made an average of 422k while the session stood at 795k.
let crowded = SessionBurn(pid: 1, name: "s", cwd: "/", counts: TokenCounts(calls: 102, cacheRead: 102 * 422_176), minutes: 15, lastContext: 795_315)
expect(crowded.short == "×102 · 795k (80%) ctx" && crowded.long.contains("422k (42%) context each"), "session beside subagents: \(crowded.short) | \(crowded.long)")

// Transcript facts: title, latest context, and whether the turn ended on a question.
do {
    func j(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }
    func say(_ text: String, context: Int = 0) -> String {
        j(["type": "assistant", "message": ["content": [["type": "text", "text": text]],
           "usage": ["input_tokens": context, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0]]])
    }
    let title = j(["type": "ai-title", "aiTitle": "Ping command for upload test"])
    let tool = j(["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Bash"]]]])
    let result = j(["type": "user", "message": ["content": [["type": "tool_result", "content": "ok"]]]])
    let prompt = j(["type": "user", "message": ["content": "yes, push it"]])
    let side = j(["type": "assistant", "isSidechain": true, "message": ["content": [["type": "text", "text": "Subagent asks?"]]]])

    let asked = TranscriptFacts.read([title, tool, result, say("Done.\n\nShould I push to GitHub?", context: 230_000)].joined(separator: "\n"))
    expect(asked == TranscriptFacts(title: "Ping command for upload test", lastContext: 230_000, asksUser: true),
           "a turn that ends on a question asks the user, got \(asked)")
    let renamed = TranscriptFacts.read([title, j(["type": "custom-title", "customTitle": "upload-ping"]),
                                        j(["type": "custom-title", "customTitle": "upload-ping-final"])].joined(separator: "\n"))
    expect(renamed.title == "Ping command for upload test" && renamed.customTitle == "upload-ping-final",
           "a /rename is kept next to Claude's own title, latest rename wins, got \(renamed)")
    let midQuestion = TranscriptFacts.read(say("Should I push? The repo is public."))
    expect(midQuestion.asksUser, "a question inside the last paragraph still asks")
    let done = TranscriptFacts.read([say("Is this right?\n\nIt is pushed and CI is green."), side].joined(separator: "\n"))
    expect(!done.asksUser, "only the last paragraph counts, and a subagent's question is not the session's")
    let answered = TranscriptFacts.read([say("Push?"), prompt].joined(separator: "\n"))
    let working = TranscriptFacts.read([say("Push?"), tool].joined(separator: "\n"))
    let fenced = TranscriptFacts.read(say("Run this:\n\n```\nls ?\n```\n\nThat lists it."))
    expect(!answered.asksUser && !working.asksUser && !fenced.asksUser,
           "a user prompt answers, a tool call continues the turn, a code block never asks")
    expect(ClaudeSessionsSnapshot.turn(.idle, asksUser: true) == .asksYou
           && ClaudeSessionsSnapshot.turn(.idle, asksUser: false) == .done
           && ClaudeSessionsSnapshot.turn(.waiting, asksUser: false) == .needsYou
           && ClaudeSessionsSnapshot.turn(.shell, asksUser: true) == .working, "turn from status and question")
    let now = Date()
    let a = ClaudeSession(pid: 1, sessionId: "a", name: "x-1", status: .idle, cwd: "/x", startedAt: now, updatedAt: now, version: nil)
    let b = ClaudeSession(pid: 2, sessionId: "b", name: "x-2", status: .idle, cwd: "/x", startedAt: now, updatedAt: now, version: nil)
    let c = ClaudeSession(pid: 3, sessionId: "c", name: "x-3", status: .busy, cwd: "/x", startedAt: now, updatedAt: now, version: nil)
    let summary = ClaudeSessionsSnapshot(sessions: [a, b, c], capturedAt: now).turnSummary { $0.pid == 1 }
    expect(summary == "1 working · 1 asks you · 1 done", "turn summary: \(summary)")
    let quiet = SessionBurn(pid: 1, name: "x", cwd: "/x", counts: TokenCounts(), minutes: 15, lastContext: 230_000)
    expect(quiet.short == "230k (23%) ctx" && quiet.long == "no calls in the last 15 min, last context 230k (23%)",
           "without calls in the window the latest context still shows with % of 1M: \(quiet.short) | \(quiet.long)")
}

// A closed terminal tab leaves the process reading from a terminal it no longer controls.
// A new session that gets a terminal as standard input has none either.
do {
    let master = posix_openpt(O_RDWR | O_NOCTTY)
    expect(master >= 0 && grantpt(master) == 0 && unlockpt(master) == 0, "a pseudo terminal opens")
    let terminal = open(ptsname(master), O_RDWR | O_NOCTTY)
    let nothing = open("/dev/null", O_RDONLY)
    defer { close(terminal); close(nothing); close(master) }
    func detached(input: Int32) -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        expect(posix_spawn(&pid, "/bin/sleep", &actions, &attributes, &arguments, nil) == 0, "sleep starts")
        return pid
    }
    let orphan = detached(input: terminal)
    let headless = detached(input: nothing)
    expect(ClaudeSessionStore.hasLostTerminal(orphan), "a terminal on input without a controlling terminal is a lost terminal")
    expect(!ClaudeSessionStore.hasLostTerminal(headless), "a process fed by /dev/null never had a terminal to lose")
    expect(ClaudeSessionStore.lostTerminal(orphan) == String(cString: ptsname(master)), "the lost terminal is named")
    let resumable = ClaudeSession(pid: orphan, sessionId: "abc", name: "it's me", status: .idle, cwd: "/a b",
                                  startedAt: Date(), updatedAt: Date(), version: nil)
    expect(ClaudeSessionExit.resumeCommand(resumable) == #"cd '/a b' && claude --resume 'abc' --name 'it'\''s me'"#,
           "resume command: \(ClaudeSessionExit.resumeCommand(resumable))")
    let emptyHome = ClaudeHome(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    expect(ClaudeSessionExit.end(resumable, home: emptyHome) == .notRunning && ClaudeSessionStore.processIsAlive(orphan),
           "a pid the registry does not hold is never signalled")
    for pid in [orphan, headless] where pid > 0 { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
}

// Prompt cache from transcript usage
do {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func request(_ id: String, at: Date, read: Int, write: Int, oneHour: Bool = true, model: String = "claude-opus-5-5", sidechain: Bool = false) -> String {
        let bucket = oneHour ? "\"ephemeral_1h_input_tokens\":\(write),\"ephemeral_5m_input_tokens\":0" : "\"ephemeral_1h_input_tokens\":0,\"ephemeral_5m_input_tokens\":\(write)"
        return #"{"type":"assistant","isSidechain":\#(sidechain),"version":"2.1.292","timestamp":"\#(iso.string(from: at))","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":2,"cache_read_input_tokens":\#(read),"cache_creation_input_tokens":\#(write),"cache_creation":{\#(bucket)}}}}"#
    }
    let transcript = [
        request("m1", at: t0, read: 0, write: 100_000),
        request("m2", at: t0.addingTimeInterval(600), read: 100_000, write: 2_000),
        request("m2", at: t0.addingTimeInterval(601), read: 100_000, write: 2_000),
        request("side", at: t0.addingTimeInterval(700), read: 0, write: 50_000, sidechain: true),
        #"{"type":"assistant","timestamp":"\#(iso.string(from: t0.addingTimeInterval(800)))","message":{"id":"x","model":"<synthetic>","usage":{"input_tokens":0}}}"#,
        request("m3", at: t0.addingTimeInterval(600 + 4_000), read: 0, write: 102_500)
    ].joined(separator: "\n")
    let cache = PromptCacheParser.parse(transcript, subagent: false)
    expect(cache?.requests == 3 && cache?.ttl == 3_600 && cache?.ttlSource == .observed, "cache requests and ttl: \(String(describing: cache))")
    expect(cache?.misses == 1 && cache?.lastMissCause == .expired && cache?.missRecacheTokens == 102_500, "expired miss: \(String(describing: cache))")
    expect(cache?.recacheTokens == 102_502 && cache?.lastRequestAt == t0.addingTimeInterval(4_600), "recache tokens and last request")
    if let cache {
        let last = cache.lastRequestAt
        let texts = [0, 61, 3_541, 3_600].map { PromptCacheText.brief(cache, now: last.addingTimeInterval($0)) }
        expect(texts == ["Cache · 60 min left", "Cache · 59 min left", "Cache · 1 min left", "Cache expired"], "cache time in a row: \(texts)")
    }
    let switched = PromptCacheParser.parse([
        request("a", at: t0, read: 0, write: 80_000, oneHour: false),
        request("b", at: t0.addingTimeInterval(60), read: 3_000, write: 80_000, oneHour: false, model: "claude-sonnet-5-5")
    ].joined(separator: "\n"), subagent: true)
    expect(switched?.ttl == 300 && switched?.lastMissCause == .modelSwitch, "5m bucket and model switch: \(String(describing: switched))")
    expect(PromptCacheParser.parse("{\"type\":\"user\"}", subagent: false) == nil, "nothing before the first API response")

    let now = t0
    let warm = PromptCache(ttl: 3_600, lastRequestAt: now.addingTimeInterval(-22 * 60), requests: 10, hitRatio: 0.91, recacheTokens: 912_000)
    expect(PromptCacheText.line(warm, now: now) == "cache ● ▓▓▓▓░ 38m left · hit 91% · misses 0", "warm line: \(PromptCacheText.line(warm, now: now))")
    expect(abs(warm.fractionLeft(now: now) - 38.0 / 60.0) < 0.0001 && warm.fractionLeft(now: now.addingTimeInterval(7_200)) == 0
           && warm.fractionLeft(now: now.addingTimeInterval(-3_600)) == 1, "the gauge's share runs from 1 to 0")
    // agy names no fixed TTL: show elapsed idle time + empirical warmth bands (fresh <5m, variable 5-90m,
    // likely cold >=90m) without a misleading countdown bar, keeping compactions separate from evictions.
    let implicitFresh = PromptCache(implicit: ImplicitCache(lastRequestAt: now.addingTimeInterval(-2 * 60), requests: 10, misses: 2,
                                                            missRepaidTokens: 400_000, hitRatio: 0.96, recacheTokens: 392_000))
    let implicitFreshMiss = PromptCache(implicit: ImplicitCache(lastRequestAt: now.addingTimeInterval(-30), requests: 10, misses: 3,
                                                                missRepaidTokens: 500_000, hitRatio: 0.89, recacheTokens: 392_000,
                                                                compactions: 1, lastHitRatio: 0.08, lastRequestMissed: true))
    let implicit = PromptCache(implicit: ImplicitCache(lastRequestAt: now.addingTimeInterval(-22 * 60), requests: 10, misses: 2,
                                                       missRepaidTokens: 400_000, hitRatio: 0.96, recacheTokens: 392_000,
                                                       compactions: 1, lastHitRatio: 0.98))
    expect(implicit.ttl == PromptCache.implicitWindow && implicit.ttlSource == .estimated && implicit.missRecacheTokens == 400_000,
           "implicit cache window: \(implicit)")
    expect(PromptCacheText.line(implicitFresh, now: now) == "cache ● 2m idle · hit 96% · misses 2",
           "implicit fresh line: \(PromptCacheText.line(implicitFresh, now: now))")
    expect(PromptCacheText.line(implicitFreshMiss, now: now) == "cache ◐ <1m idle · last miss · hit 89% · misses 3 · 1 compact",
           "implicit fresh-miss line: \(PromptCacheText.line(implicitFreshMiss, now: now))")
    expect(PromptCacheText.line(implicit, now: now) == "cache ◐ 22m idle (no TTL) · hit 96% · misses 2 · 1 compact",
           "implicit variable line: \(PromptCacheText.line(implicit, now: now))")
    expect(PromptCacheText.line(implicit, now: now.addingTimeInterval(68 * 60)) == "cache ○ likely cold (1h 30m idle) · re-caches 392k · hit 96% · 1 compact",
           "implicit cold line at 90m: \(PromptCacheText.line(implicit, now: now.addingTimeInterval(68 * 60)))")
    expect(!warm.isExpiring(now: now) && warm.isExpiring(now: now.addingTimeInterval(27 * 60)), "expiring under a fifth of the TTL")
    let cold = PromptCache(ttl: 3_600, lastRequestAt: now.addingTimeInterval(-7_200), requests: 10, misses: 1, lastMissCause: .expired, hitRatio: 0.9, recacheTokens: 912_400, version: "2.1.292")
    expect(PromptCacheText.line(cold, now: now) == "cache ○ cold · next message re-caches 912k tokens · last miss: expired", "cold line: \(PromptCacheText.line(cold, now: now))")
    expect(PromptCacheText.hint(cold, runningVersion: "2.1.293", instructionsEdited: true, now: now) == "large and cold: resume from summary", "large cold hint wins")
    expect(PromptCacheText.hint(warm, runningVersion: nil, instructionsEdited: false, now: now) == nil, "no hint where none applies")
    let upgraded = PromptCache(ttl: 3_600, lastRequestAt: now.addingTimeInterval(-60), requests: 2, hitRatio: 0.9, recacheTokens: 50_000, version: "2.1.291")
    expect(PromptCacheText.hint(upgraded, runningVersion: "2.1.292", instructionsEdited: false, now: now) == "Claude Code upgrade: expect one full re-read", "pending upgrade hint")
    let smallCold = PromptCache(ttl: 300, lastRequestAt: now.addingTimeInterval(-900), requests: 2, hitRatio: 0.5, recacheTokens: 50_000, version: "2.1.291")
    expect(PromptCacheText.hint(smallCold, runningVersion: "2.1.292", instructionsEdited: false, now: now) == nil, "a cold cache gets no re-read hint")
    let subagent = SubagentCache(id: "a", label: "Run tests", cache: PromptCache(ttl: 300, lastRequestAt: now.addingTimeInterval(-280), requests: 4, misses: 2, missRecacheTokens: 180_000, hitRatio: 0.4, recacheTokens: 92_000))
    expect(PromptCacheText.subagentLine(subagent, now: now) == "↳ Run tests · ● ▓░░░░ 20s left · misses 2, re-paid 180k", "subagent line: \(PromptCacheText.subagentLine(subagent, now: now))")

    let config = CacheTTLConfig.parse(settings: Data(#"{"promptCacheTtl":"5m","env":{"CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL":"1h"}}"#.utf8), environment: ["CLAUDE_CODE_PROMPT_CACHE_TTL": "1h"])
    expect(config == CacheTTLConfig(main: 3_600, subagent: 3_600), "ttl overrides: \(config)")

    // Instruction files: the CLAUDE.md names always, AGENTS.md unless the
    // built-in plugin is switched off; a link counts by its target's date.
    expect(
        PromptCacheScanner.agentsFilesLoaded(settings: Data(#"{"enabledPlugins":{"cc-plugin-agents-md@builtin":true}}"#.utf8))
            && !PromptCacheScanner.agentsFilesLoaded(settings: Data(#"{"enabledPlugins":{"cc-plugin-agents-md@builtin":false}}"#.utf8))
            && PromptCacheScanner.agentsFilesLoaded(settings: Data(#"{"enabledPlugins":{"other@builtin":false}}"#.utf8))
            && PromptCacheScanner.agentsFilesLoaded(settings: Data("{}".utf8))
            && PromptCacheScanner.agentsFilesLoaded(settings: nil),
        "the AGENTS.md plugin is on by default and off only when settings say so"
    )
    let instructionsRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("vitals-instructions-selftest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: instructionsRoot) }
    let instructionsHome = ClaudeHome(root: instructionsRoot.appendingPathComponent(".claude", isDirectory: true))
    let repo = instructionsRoot.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: instructionsHome.root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    func names(_ files: [URL]) -> [String] {
        files.map { $0.path.replacingOccurrences(of: instructionsRoot.path + "/", with: "") }
    }
    expect(
        names(PromptCacheScanner.instructionFiles(home: instructionsHome, cwd: repo.path, agentsFiles: false))
            == [".claude/CLAUDE.md", "repo/CLAUDE.md", "repo/CLAUDE.local.md", "repo/.claude/CLAUDE.md"],
        "instruction files without the AGENTS.md plugin"
    )
    let withAgents = PromptCacheScanner.instructionFiles(home: instructionsHome, cwd: repo.path, agentsFiles: true)
    expect(
        names(withAgents)
            == [".claude/CLAUDE.md", ".claude/AGENTS.md", "repo/CLAUDE.md", "repo/CLAUDE.local.md", "repo/.claude/CLAUDE.md", "repo/AGENTS.md", "repo/.claude/AGENTS.md"],
        "instruction files with the AGENTS.md plugin: \(names(withAgents))"
    )
    let deployed = instructionsRoot.appendingPathComponent("dotfiles-AGENTS.md")
    try Data("rules".utf8).write(to: deployed)
    try FileManager.default.createSymbolicLink(at: instructionsHome.root.appendingPathComponent("AGENTS.md"), withDestinationURL: deployed)
    let linkedAt = Date()
    try FileManager.default.setAttributes([.modificationDate: linkedAt.addingTimeInterval(3_600)], ofItemAtPath: deployed.path)
    expect(
        PromptCacheScanner.edited(withAgents, after: linkedAt.addingTimeInterval(1_800))
            && !PromptCacheScanner.edited(withAgents, after: linkedAt.addingTimeInterval(7_200))
            && !PromptCacheScanner.edited(
                PromptCacheScanner.instructionFiles(home: instructionsHome, cwd: repo.path, agentsFiles: false),
                after: linkedAt.addingTimeInterval(1_800)
            ),
        "an edit to the file a linked AGENTS.md points at counts, and only with the plugin on"
    )
    try FileManager.default.createSymbolicLink(
        at: repo.appendingPathComponent("AGENTS.md"), withDestinationURL: instructionsRoot.appendingPathComponent("missing.md")
    )
    expect(
        !PromptCacheScanner.edited([repo.appendingPathComponent("AGENTS.md")], after: .distantPast),
        "a link to nothing is no instruction file"
    )
    expect(
        PromptCacheScanner.edited([instructionsHome.root.appendingPathComponent("AGENTS.md")], after: linkedAt.addingTimeInterval(-60))
            && !PromptCacheScanner.edited([deployed], after: linkedAt.addingTimeInterval(3_700)),
        "a link made after the session started counts by its own date"
    )
    expect(PromptCacheParser.parse(request("z", at: t0, read: 10, write: 0), subagent: false, configured: 300)?.ttlSource == .setting, "configured ttl when nothing was written")

    let scanRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("vitals-transcript-selftest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scanRoot) }
    let home = ClaudeHome(root: scanRoot)
    let session = ClaudeSession(pid: 21, sessionId: "session", name: "demo", status: .idle, cwd: repo.path,
                                startedAt: t0, updatedAt: t0, version: nil)
    let project = home.root.appendingPathComponent("projects/\(ClaudeTranscripts.slug(session.cwd))")
    let agents = project.appendingPathComponent("session/subagents")
    let nested = agents.appendingPathComponent("deeper")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let main = project.appendingPathComponent("session.jsonl")
    let direct = agents.appendingPathComponent("direct.jsonl")
    let stale = agents.appendingPathComponent("stale.jsonl")
    let deep = nested.appendingPathComponent("deep.jsonl")
    try Data(#"{"description":"Run tests"}"#.utf8).write(to: agents.appendingPathComponent("direct.meta.json"))
    let mainRequest = request("main", at: t0, read: 10, write: 0)
    try Data(mainRequest.utf8).write(to: main)
    try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: main.path)
    let child = request("child", at: t0, read: 50, write: 0, sidechain: true)
    for file in [direct, stale, deep] {
        try Data(child.utf8).write(to: file)
        let modified = file == stale ? t0.addingTimeInterval(-3600) : t0
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }
    let readBefore = SessionTranscriptScanner.bytesRead.withLock { $0 }
    let everyFileOnce = mainRequest.utf8.count + 3 * child.utf8.count
    func bytesRead() -> Int { SessionTranscriptScanner.bytesRead.withLock { $0 } - readBefore }
    let scanner = SessionTranscriptScanner()
    let first = scanner.scan([session], autoFix: [:], home: home, now: t0)
    expect(first.burns.first?.counts.calls == 4 && first.burns.first?.lastContext == 12,
           "burn includes every nested transcript and takes context from the main session")
    expect(first.caches[session.pid]?.subagents.map(\.id) == ["direct"]
           && first.caches[session.pid]?.subagents.first?.label == "Run tests" && bytesRead() == everyFileOnce,
           "cache lists recent direct subagents and shares each transcript read with burn")
    let settings = Data(#"{"promptCacheTtl":"5m"}"#.utf8)
    try settings.write(to: home.settingsURL)
    let configured = CacheTTLConfig.parse(settings: settings, environment: ProcessInfo.processInfo.environment)
    let reconfigured = scanner.scan([session], autoFix: [:], home: home, now: t0)
    expect(reconfigured.caches[session.pid]?.main?.ttl == configured.main
           && reconfigured.caches[session.pid]?.main?.ttlSource == .setting && bytesRead() == everyFileOnce,
           "a changed TTL setting updates quiet sessions without rereading their transcripts")
    let expired = first.burns(at: t0.addingTimeInterval(ClaudeBurn.window + 1))[session.pid]
    expect(expired?.counts.calls == 0 && expired?.lastContext == 12 && bytesRead() == everyFileOnce,
           "the clock ages quiet burn counters without reading the filesystem")
    let aged = scanner.scan([session], autoFix: [:], home: home, now: t0.addingTimeInterval(3600))
    expect(aged.burns.first?.counts.calls == 0 && aged.burns.first?.lastContext == 12
           && aged.caches[session.pid]?.subagents.isEmpty == true && bytesRead() == everyFileOnce,
           "quiet files age out of both windows without another transcript read")

    // A rotated file can have the same length and modification time as its predecessor.
    try Data(request("main", at: t0, read: 20, write: 0).utf8).write(to: main, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: main.path)
    let changed = scanner.scan([session], autoFix: [:], home: home, now: t0)
    expect(changed.burns.first?.lastContext == 22 && changed.caches[session.pid]?.main?.recacheTokens == 22
           && bytesRead() == everyFileOnce + mainRequest.utf8.count, "rotation refreshes both reports with one read of the changed file")
    let writer = try FileHandle(forWritingTo: main)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data(("\r\n" + request("main", at: t0, read: 30, write: 0)).utf8))
    try writer.close()
    let appended = scanner.scan([session], autoFix: [:], home: home, now: t0)
    expect(appended.burns.first?.counts.calls == 4 && appended.burns.first?.lastContext == 32
           && appended.caches[session.pid]?.main?.requests == 1 && appended.caches[session.pid]?.main?.recacheTokens == 32
           && bytesRead() <= everyFileOnce + 4 * mainRequest.utf8.count, "a streamed update after CRLF replaces the usage once in both reports")
    try FileManager.default.removeItem(at: main)
    let missing = scanner.scan([session], autoFix: [:], home: home, now: t0)
    expect(missing.burns.first?.counts.calls == 3 && missing.burns.first?.lastContext == nil
           && missing.caches[session.pid]?.main == nil, "remaining children supply burn when the main transcript disappears")
    _ = scanner.scan([], autoFix: [:], home: home, now: t0)
    let readBeforeReopening = bytesRead()
    _ = scanner.scan([session], autoFix: [:], home: home, now: t0)
    expect(bytesRead() - readBeforeReopening == 3 * child.utf8.count, "closing a session releases its cached transcripts")

    let row = #"{"type":"ai-title","aiTitle":"Résumé"}"#
    try Data(("ignored €\n" + row).utf8).write(to: main)
    expect(ClaudeTranscripts.tail(main, bytes: row.utf8.count) == row
           && ClaudeTranscripts.tail(main, bytes: row.utf8.count + 2) == row,
           "byte-bounded tails keep a complete UTF-8 row at the boundary and after a split code point")
}

// Auto-fix sessions of the desktop app
do {
    let record = DesktopSessionStore.parse(Data(#"{"sessionId":"local_1","cliSessionId":"c1","isArchived":false,"prs":[{"prNumber":4,"repo":"o/r","state":"MERGED","autoFix":true,"dismissed":true},{"prNumber":700,"repo":"example-org/example","branch":"b","state":"OPEN","autoFix":true}]}"#.utf8))
    expect(record?.autoFixPR?.number == 700 && record?.cliSessionId == "c1", "desktop record: \(String(describing: record))")
    let arguments: [Int32: [String]] = [
        10: ["/Applications/Claude.app/Contents/Helpers/disclaimer", "--pgroup", "--", "/x/claude", "--resume=c1"],
        11: ["/x/claude.app/Contents/MacOS/claude", "--output-format", "stream-json", "--resume=c1"],
        12: ["/x/claude.app/Contents/MacOS/claude", "--output-format", "stream-json"],
        13: ["/Users/ancplua/.local/share/claude/versions/2.1.321", "--session-id", "c3"],
        14: ["/opt/other/versions/2.1.321", "--session-id", "c4"],
        15: ["/Users/ancplua/.local/share/claude/versions/helper", "--session-id", "c5"]
    ]
    expect(AutoFixMatch.pid(cliSessionId: "c1", arguments: arguments) == 11, "pid from --resume, not the disclaimer wrapper")
    expect(AutoFixMatch.pid(cliSessionId: "c3", arguments: arguments) == 13, "the native installer's versions/<version> executable is claude")
    expect(AutoFixMatch.pid(cliSessionId: "c4", arguments: arguments) == nil, "another tool's versions folder is not claude")
    expect(AutoFixMatch.pid(cliSessionId: "c5", arguments: arguments) == nil, "only a version-numbered file under claude/versions is claude")
    let fresh = DesktopCodeSession(localId: "local_2", cliSessionId: "c2", prs: [BoundPullRequest(number: 5, repo: "o/r")])
    let registry = [ClaudeSession(pid: 12, sessionId: "c2", name: "n", status: .idle, cwd: "/", startedAt: Date(), updatedAt: Date(), version: nil, hostSessionId: "local_2")]
    let matched = AutoFixMatch.sessions(records: [record!, fresh], registry: registry, arguments: arguments)
    expect(matched[11]?.pr.number == 700 && matched[12]?.pr.number == 5, "auto-fix sessions by pid: \(matched.keys.sorted())")

    let pr = Data(#"{"state":"OPEN","reviewDecision":"","mergeable":"MERGEABLE","autoMergeRequest":null,"statusCheckRollup":[]}"#.utf8)
    let approval = PullRequestStatus.parse(pr: pr, runs: Data(#"[{"status":"completed","conclusion":"action_required","workflowName":"build"}]"#.utf8), at: Date())
    expect(approval?.ci == .approval && approval?.reviewDecision == nil && approval?.autoMerge == false, "action_required run: \(String(describing: approval))")
    let failing = PullRequestStatus.parse(pr: Data(#"{"state":"OPEN","mergeable":"MERGEABLE","autoMergeRequest":{"mergeMethod":"SQUASH"},"statusCheckRollup":[{"__typename":"CheckRun","name":"ubuntu","status":"COMPLETED","conclusion":"FAILURE"},{"__typename":"StatusContext","context":"ci/x","state":"PENDING"}]}"#.utf8), runs: nil, at: Date())
    expect(failing?.ci == .failing && failing?.failingChecks == ["ubuntu"] && failing?.autoMerge == true, "failing rollup: \(String(describing: failing))")
    expect(PullRequestStatus.parse(pr: pr, runs: Data("[]".utf8), at: Date())?.ci == PullRequestStatus.CI.none, "no checks at all")

    let bound = BoundPullRequest(number: 700, repo: "example-org/example")
    func state(_ status: PullRequestStatus?, activity: AutoFixActivity? = nil, busy: Bool = false) -> AutoFixState {
        AutoFix.state(AutoFixSession(pid: 1, localId: "l", cliSessionId: nil, pr: bound, activity: activity, status: status), busy: busy)
    }
    let at = Date()
    expect(state(PullRequestStatus(state: "OPEN", ci: .pending, fetchedAt: at)) == .watching, "watching")
    expect(state(PullRequestStatus(state: "OPEN", ci: .failing, fetchedAt: at), activity: AutoFixActivity(kinds: ["CI failure"], at: at), busy: true) == .working, "working on event")
    expect(state(PullRequestStatus(state: "OPEN", ci: .failing, fetchedAt: at)) == .failing("CI failing"), "CI failing")
    expect(state(PullRequestStatus(state: "OPEN", ci: .passing, mergeable: "CONFLICTING", fetchedAt: at)) == .failing("merge conflict"), "merge conflict")
    expect(state(PullRequestStatus(state: "OPEN", ci: .approval, fetchedAt: at)).label == "waiting for approval", "waiting for approval")
    expect(state(PullRequestStatus(state: "OPEN", ci: .passing, mergeable: "MERGEABLE", fetchedAt: at)) == .ready, "green and mergeable")
    expect(state(PullRequestStatus(state: "MERGED", ci: .passing, fetchedAt: at)) == .closed("merged"), "merged is dimmed")

    let event = #"<ci-monitor-event>\"Auto-fix pull requests\" is watching o/r PR #7 and detected the following.\n\no/r PR #7 has 1 new review comment (quoted below).\nQuoted from GitHub\nComment 1 — review summary\n> has merge conflicts\n(End of quoted GitHub text.)\n</ci-monitor-event>"#
    let log = [
        #"{"type":"user","timestamp":"2026-10-07T01:00:00.000Z","message":{"role":"user","content":"\#(event)"}}"#,
        #"{"type":"assistant","timestamp":"2026-10-07T01:01:00.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"git push origin b"}}]}}"#,
        #"{"type":"user","timestamp":"2026-10-07T01:01:05.000Z","message":{"content":[{"type":"tool_result","content":"To github.com:o/r.git\n   4deb8d9..da8f1b6  b -> b"}]}}"#,
        #"{"type":"assistant","timestamp":"2026-10-07T01:02:00.000Z","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"gh api repos/o/r/pulls/7/comments/1/replies -f body=x"}}]}}"#
    ]
    let activity = AutoFixEvents.last(in: log.joined(separator: "\n"))
    expect(activity?.kinds == ["review comment"] && activity?.action == "pushed da8f1b6, replied" && activity?.unanswered == true, "event and action: \(String(describing: activity))")
    let answered = AutoFixEvents.last(in: (log + [#"{"type":"user","origin":{"kind":"human"},"message":{"content":"thanks"}}"#]).joined(separator: "\n"))
    expect(answered?.unanswered == false, "a human message ends the event")
    let turnOriginAnswered = AutoFixEvents.last(in: (log + [#"{"type":"user","turnOrigin":"human","message":{"content":"thanks"}}"#]).joined(separator: "\n"))
    expect(turnOriginAnswered?.unanswered == false, "a turnOrigin human message ends the event")
    let queuedAnswered = AutoFixEvents.last(in: (log + [#"{"type":"user","humanTurn":true,"message":{"content":"thanks"}}"#]).joined(separator: "\n"))
    expect(queuedAnswered?.unanswered == false, "a queued humanTurn message ends the event")
    let peerUnanswered = AutoFixEvents.last(in: (log + [#"{"type":"user","origin":{"kind":"peer"},"turnOrigin":"human","message":{"content":"peer"}}"#]).joined(separator: "\n"))
    expect(peerUnanswered?.unanswered == true, "a non-human origin keeps the event unanswered")
    expect(AutoFixEvents.kinds("x\nFailing checks (1):\n> \"build\"") == ["CI failure"], "CI failure entry line")
    expect(AutoFixEvents.kinds("o/r PR #7 has merge conflicts with main.") == ["merge conflict"], "merge conflict sentence")

    let file = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-event-selftest-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data((log[0] + "\n" + log[1] + "\n" + log[2].dropLast()).utf8).write(to: file)
    let writer = try FileHandle(forWritingTo: file)
    defer { try? writer.close() }
    try writer.seekToEnd()
    var reader = AutoFixEventReader()
    expect(reader.last(at: file)?.action == "pushed", "unfinished push result preserves the last complete action")
    try writer.write(contentsOf: Data("}".utf8))
    expect(reader.last(at: file)?.action == "pushed da8f1b6", "completed push result is visible before its newline")
    try writer.write(contentsOf: Data(("\n" + log[3] + "\n").utf8))
    expect(reader.last(at: file) == activity, "appended reply carries the event and push across reads")
    try writer.truncate(atOffset: 0)
    try writer.seek(toOffset: 0)
    try writer.write(contentsOf: Data(String(repeating: "{}\n", count: 500).utf8))
    expect(reader.last(at: file) == nil, "truncate and regrow discards the overwritten event")
    try Data((log[0] + "\n").utf8).write(to: file, options: .atomic)
    expect(reader.last(at: file)?.kinds == ["review comment"] && reader.last(at: file)?.action == "nothing",
           "replacement transcript starts with fresh event state")
}

// Status incidents as the incident page shows them
do {
    let summary = Data(#"{"status":{"indicator":"minor","description":"Minor Service Outage"},"components":[{"name":"Claude Console","status":"degraded_performance"}],"incidents":[{"name":"Elevated errors","incident_updates":[{"status":"identified","body":"Cause found.","created_at":"2026-10-07T17:28:02.568Z","display_at":"2026-10-07T17:28:02.568Z"},{"status":"investigating","body":"Still on it.","created_at":"2026-10-07T16:36:44.789Z","display_at":"2026-10-07T16:36:44.789Z"},{"status":"investigating","body":"Looking.","created_at":"2026-10-07T13:25:04.271Z","display_at":"2026-10-07T13:25:04.271Z"}]}]}"#.utf8)
    let health = try ClaudeStatusParser.parse(summary)
    let expected = "Claude Console\n\nElevated errors\n\nIdentified - Cause found.\nOct 07, 2026 - 17:28 UTC\n\nUpdate - Still on it.\nOct 07, 2026 - 16:36 UTC\n\nInvestigating - Looking.\nOct 07, 2026 - 13:25 UTC"
    expect(health.level == .degraded && health.hoverText == expected, "incident hover text:\n\(health.hoverText)")
} catch {
    expect(false, "status incidents: \(error)")
}

// Numbers that still look plausible when the unit is wrong: cache countdown and token sums.
do {
    let asked = Date(timeIntervalSince1970: 1_800_000_000)
    func cache(_ ttl: TimeInterval) -> PromptCache {
        PromptCache(ttl: ttl, lastRequestAt: asked, requests: 1, hitRatio: 0.9, recacheTokens: 912_000)
    }
    // (TTL, seconds since the last request, warm, expiring, text left, bar, the mistake a wrong value would be)
    let countdown: [(ttl: TimeInterval, age: TimeInterval, warm: Bool, expiring: Bool, left: String, bar: String, mistake: String)] = [
        (3_600, 0, true, false, "60m left", "▓▓▓▓▓", "5m would be the subagent TTL"),
        (3_600, 1_320, true, false, "38m left", "▓▓▓▓░", "22m would count up, not down"),
        (3_600, 2_880, true, false, "12m left", "▓░░░░", "exactly a fifth left is not yet expiring"),
        (3_600, 2_881, true, true, "11m left", "▓░░░░", "minutes round down, so the row never promises too much"),
        (3_600, 3_541, true, true, "59s left", "▓░░░░", "0m would hide the last minute"),
        (3_600, 3_599.5, true, true, "0s left", "▓░░░░", "warm until the TTL has fully passed"),
        (3_600, 3_600, false, false, "0s left", "░░░░░", "cold exactly at the TTL"),
        (300, 0, true, false, "5m left", "▓▓▓▓▓", "60m would be the main TTL"),
        (300, 170, true, false, "2m left", "▓▓▓░░", "130 s"),
        (300, 240, true, false, "1m left", "▓░░░░", "exactly a fifth left"),
        (300, 241, true, true, "59s left", "▓░░░░", "under a fifth of five minutes"),
        (300, 301, false, false, "0s left", "░░░░░", "a five-minute cache is cold where an hour-long one is warm"),
        (3_600, 301, true, false, "54m left", "▓▓▓▓▓", "the same age under the one-hour TTL")
    ]
    for row in countdown {
        let state = cache(row.ttl)
        let now = asked.addingTimeInterval(row.age)
        expect(state.isWarm(now: now) == row.warm && state.isExpiring(now: now) == row.expiring
               && PromptCacheText.left(state, now: now) == row.left && PromptCacheText.bar(state, now: now) == row.bar,
               "cache TTL \(Int(row.ttl)) s, \(row.age) s after the last request: got warm \(state.isWarm(now: now)), expiring \(state.isExpiring(now: now)), "
               + "\(PromptCacheText.left(state, now: now)), \(PromptCacheText.bar(state, now: now)); want \(row.warm), \(row.expiring), \(row.left), \(row.bar) (\(row.mistake))")
    }
    expect(cache(300).expiresAt == asked.addingTimeInterval(300) && cache(3_600).expiresAt == asked.addingTimeInterval(3_600),
           "the countdown runs from the last request, one TTL long")
    expect(PromptCacheText.ttl(300) == "5m" && PromptCacheText.ttl(3_600) == "1h", "TTL names")
    expect(CacheTTLConfig.seconds("5m") == 300 && CacheTTLConfig.seconds(" 1H ") == 3_600 && CacheTTLConfig.seconds("60") == nil
           && CacheTTLConfig.mainDefault == 3_600 && CacheTTLConfig.subagentDefault == 300,
           "TTL settings are 5m and 1h in seconds; a bare number is no setting")

    // Token text: the unit changes where the smaller one would print as 1000 of itself.
    let tokenText: [(value: Double, text: String, mistake: String)] = [
        (0, "0", "nothing"), (850, "850", "tokens"), (999.4, "999", "tokens"), (999.5, "1.0k", "1000 would be past the token range"),
        (1_000, "1.0k", "1k"), (9_949, "9.9k", "one decimal under 10k"), (9_950, "10k", "10.0k would keep the decimal"),
        (240_000, "240k", "0.2M would lose two digits"), (999_499, "999k", "the last value in thousands"),
        (999_500, "1.0M", "1000k would be past the thousands range"), (1_260_000, "1.3M", "1260k would stay in thousands"),
        (3_542_066, "3.5M", "3542k would stay in thousands")
    ]
    for row in tokenText {
        expect(ClaudeBurn.tokens(row.value) == row.text, "tokens(\(row.value)): got \(ClaudeBurn.tokens(row.value)), want \(row.text) (\(row.mistake))")
    }
    let kilo: [(tokens: Int, text: String)] = [(912_000, "912k"), (1_300_000, "1300k"), (180_499, "180k"), (180_500, "181k"), (400, "1k"), (0, "1k")]
    for row in kilo {
        expect(PromptCacheText.kilo(row.tokens) == row.text, "kilo(\(row.tokens)): got \(PromptCacheText.kilo(row.tokens)), want \(row.text)")
    }

    // Token sums: cache reads are part of the context and of the total, and weigh a tenth in the price.
    let counts: [(counts: TokenCounts, total: Int, context: Int, weighted: Double, mistake: String)] = [
        (TokenCounts(calls: 10, input: 320, output: 16_976, cacheWrite: 20_621, cacheRead: 3_542_066), 3_579_983, 356_300, 465_182.85,
         "a context of 2 094 would leave out the cache reads, 3 563 007 would not divide by the calls"),
        (TokenCounts(calls: 1, input: 100, output: 50, cacheWrite: 0, cacheRead: 0), 150, 100, 350, "output is not part of the context and weighs five times"),
        (TokenCounts(calls: 4, input: 0, output: 0, cacheWrite: 0, cacheRead: 1_000_000), 1_000_000, 250_000, 100_000, "a cache read weighs a tenth"),
        (TokenCounts(calls: 2, input: 0, output: 0, cacheWrite: 80_000, cacheRead: 0), 80_000, 40_000, 100_000, "a cache write weighs 1.25"),
        (TokenCounts(calls: 0, input: 0, output: 0, cacheWrite: 0, cacheRead: 0), 0, 0, 0, "no calls: no division by zero")
    ]
    for row in counts {
        expect(row.counts.total == row.total && row.counts.context == row.context && abs(row.counts.weighted - row.weighted) < 0.001,
               "token sums of \(row.counts): got total \(row.counts.total), context \(row.counts.context), weighted \(row.counts.weighted); "
               + "want \(row.total), \(row.context), \(row.weighted) (\(row.mistake))")
    }
    let sum = counts[0].counts + counts[1].counts
    expect(sum == TokenCounts(calls: 11, input: 420, output: 17_026, cacheWrite: 20_621, cacheRead: 3_542_066)
           && sum.total == counts[0].total + counts[1].total, "adding two windows adds every counter and the calls")
    // Per-minute rates divide by the window's minutes, not its seconds.
    let rates = SessionBurn(pid: 1, name: "s", cwd: "/", counts: counts[0].counts, minutes: 15)
    expect(abs(rates.tokensPerMinute - 238_665.53) < 0.01 && abs(rates.outputPerMinute - 1_131.73) < 0.01
           && abs(rates.weightedPerMinute - 31_012.19) < 0.01 && ClaudeBurn.window == 15 * 60,
           "per-minute rates over a 15-minute window: \(rates.tokensPerMinute), \(rates.outputPerMinute), \(rates.weightedPerMinute)")
    let fullBurn = SessionBurn(pid: 1, name: "s", cwd: "/", counts: TokenCounts(), minutes: 15, lastContext: 1_000_000)
    let emptyBurn = SessionBurn(pid: 1, name: "s", cwd: "/", counts: TokenCounts(), minutes: 15)
    expect(rates.short == "×10 · 356k (36%) ctx"
           && SessionBurn(pid: 1, name: "s", cwd: "/", counts: TokenCounts(), minutes: 15, lastContext: 230_400).short == "230k (23%) ctx"
           && fullBurn.short == "1.0M (100%) ctx"
           && fullBurn.long == "no calls in the last 15 min, last context 1.0M (100%)"
           && emptyBurn.short.isEmpty
           && emptyBurn.long == "no calls in the last 15 min",
           "the short burn text shows the context per call with % of 1M, or the last context without calls")
}

// Transcript lineage (`derived-from`), fallback project resolution, and earlier/nested subagents.
do {
    let header = """
        {"type":"file-history-snapshot"}
        {"type":"derived-from","v":1,"sessionId":"cur","sessions":[{"type":"claude_code_session","id":"parent-fork","via":"fork"},{"type":"claude_code_session","id":"parent-sub","via":"subprocess"},{"type":"claude_code_session","id":"parent-launch","via":"launch"},{"type":"claude_code_session","id":"parent-compact","via":"compact"},{"type":"claude_code_session","id":"cur","via":"fork"}]}
        """
    let ancestors = ClaudeTranscriptLineage.ancestorSessionIDs(inHeader: header, excluding: "cur")
    expect(ancestors == ["parent-fork", "parent-compact"],
           "derived-from must keep continuation links and ignore subprocess/launch: got \(ancestors)")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("claude-lineage-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let home = ClaudeHome(root: root)
    let altProject = root.appendingPathComponent("projects/-real-project-path", isDirectory: true)
    let oldSubDir = altProject.appendingPathComponent("old-sess/subagents", isDirectory: true)
    let curNestedDir = altProject.appendingPathComponent("cur-sess/subagents/workflows/wf_1", isDirectory: true)
    try fm.createDirectory(at: oldSubDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: curNestedDir, withIntermediateDirectories: true)

    let oldFile = altProject.appendingPathComponent("old-sess.jsonl")
    let curFile = altProject.appendingPathComponent("cur-sess.jsonl")
    try Data("{\"type\":\"custom-title\",\"customTitle\":\"Renamed\"}\n".utf8).write(to: oldFile)
    try Data("{\"type\":\"derived-from\",\"v\":1,\"sessionId\":\"cur-sess\",\"sessions\":[{\"type\":\"claude_code_session\",\"id\":\"old-sess\",\"via\":\"fork\"}]}\n".utf8)
        .write(to: curFile)
    try Data("{}\n".utf8).write(to: oldSubDir.appendingPathComponent("agent-old.jsonl"))
    try Data("{\"description\":\"Old worker\"}\n".utf8).write(to: oldSubDir.appendingPathComponent("agent-old.meta.json"))
    try Data("{}\n".utf8).write(to: curNestedDir.appendingPathComponent("agent-deep.jsonl"))
    try Data("{\"description\":\"Nested workflow\",\"spawnDepth\":2}\n".utf8)
        .write(to: curNestedDir.appendingPathComponent("agent-deep.meta.json"))

    let session = ClaudeSession(
        pid: 4242,
        sessionId: "cur-sess",
        name: "renamed-cli",
        status: .idle,
        cwd: "/symlink/project/path",
        startedAt: Date(timeIntervalSince1970: 1_796_400_000),
        updatedAt: Date(timeIntervalSince1970: 1_796_400_000),
        version: "2.1.336",
        processStartedAt: Date(timeIntervalSince1970: 1_796_399_990)
    )
    let scanner = SessionTranscriptScanner()
    let snap = scanner.scan([session], autoFix: [:], home: home, now: Date(timeIntervalSince1970: 1_796_400_010))
    let obs = snap.observations[4242]
    expect(obs?.currentFile?.path == curFile.standardizedFileURL.path,
           "cwd fallback did not resolve cur-sess.jsonl in sibling project folder: \(String(describing: obs?.currentFile))")
    expect(obs?.ancestorFiles.map(\.sessionId) == ["old-sess"],
           "fork ancestor old-sess not attached: \(String(describing: obs?.ancestorFiles))")
    let subLabels = Set((obs?.subagents ?? []).map(\.label))
    expect(subLabels == ["Old worker", "Nested workflow"],
           "subagents across current nested dir and ancestor session missing: \(subLabels)")
    let stickyBurn = snap.burns(at: Date(timeIntervalSince1970: 1_796_400_010), stickyCustomTitles: [4242: "Kept Title"])[4242]
    expect(stickyBurn?.customTitle == "Kept Title",
           "stickyCustomTitle did not project onto SessionBurn when tail lacked custom-title")
} catch {
    failures.append("transcript lineage fixture threw: \(error)")
}

// A transcript that grows is read on from its last line, and says what a fresh reading says.
do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("claude-append-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let home = ClaudeHome(root: root)
    let session = ClaudeSession(pid: 4343, sessionId: "grow", name: "grow", status: .busy, cwd: "/example/grow",
                                startedAt: Date(timeIntervalSince1970: 1_796_400_000), updatedAt: Date(timeIntervalSince1970: 1_796_400_000),
                                version: nil, processStartedAt: Date(timeIntervalSince1970: 1_796_399_990))
    let project = root.appendingPathComponent("projects/\(ClaudeTranscripts.slug(session.cwd))", isDirectory: true)
    try fm.createDirectory(at: project, withIntermediateDirectories: true)
    let file = project.appendingPathComponent("grow.jsonl")
    let start = Date(timeIntervalSince1970: 1_796_400_000)
    let stamps = ISO8601DateFormatter()
    func request(_ index: Int, text: String, padding: Int = 0) -> String {
        let at = stamps.string(from: start.addingTimeInterval(Double(index)))
        return "{\"type\":\"assistant\",\"timestamp\":\"\(at)\",\"uuid\":\"u\(index)\",\"message\":{\"id\":\"m\(index)\",\"model\":\"example\",\"content\":[{\"type\":\"text\",\"text\":\"\(text)\"}],\"usage\":{\"input_tokens\":\(index + 1),\"output_tokens\":2,\"cache_creation_input_tokens\":3000,\"cache_read_input_tokens\":\(1000 * index)}},\"padding\":\"\(String(repeating: "x", count: padding))\"}\n"
    }
    func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
    func said(_ scanner: SessionTranscriptScanner, at now: Date) -> String {
        let snapshot = scanner.scan([session], autoFix: [:], home: home, now: now)
        return "\(String(describing: snapshot.burns.first)) \(String(describing: snapshot.caches[4343]?.main))"
    }
    // About 1.5 MB, so that the window has already left the first lines behind.
    try Data((0..<300).map { request($0, text: "step \($0)", padding: 5_000) }.joined().utf8).write(to: file)
    let scanner = SessionTranscriptScanner()
    let now = start.addingTimeInterval(400)
    _ = said(scanner, at: now)
    let steps: [(String, String)] = [
        ("an appended request", request(300, text: "Which one do you want?")),
        ("half a line", String(request(301, text: "done").dropLast(40))),
        ("the rest of the line", String(request(301, text: "done").suffix(40))),
        ("a compaction and a title", "{\"type\":\"system\",\"subtype\":\"compact_boundary\"}\n{\"type\":\"custom-title\",\"customTitle\":\"Grown\"}\n"),
        ("a request after it", request(302, text: "And now?")),
        ("text that leaves the window", (303..<360).map { request($0, text: "step \($0)", padding: 9_000) }.joined()),
        ("an empty line", "\n")
    ]
    for (name, text) in steps {
        try append(text)
        let before = SessionTranscriptScanner.bytesRead.withLock { $0 }
        let grown = said(scanner, at: now)
        let read = SessionTranscriptScanner.bytesRead.withLock { $0 } - before
        // The bytes that hold the place and a line that was not complete come on top.
        expect(read <= text.utf8.count + 1_024, "\(name): \(read) bytes were read for \(text.utf8.count) new ones")
        let fresh = said(SessionTranscriptScanner(), at: now)
        // The title is the one thing a growing file keeps when the window has left it behind.
        expect(grown == fresh || grown.replacingOccurrences(of: "Optional(\"Grown\")", with: "nil") == fresh,
               "\(name): a transcript read on says \(grown), read anew \(fresh)")
    }
    // The same file rewritten in place, and one that got shorter, are read from the start.
    let rewritten = (0..<400).map { request($0, text: "other \($0)?", padding: 5_000) }.joined()
    for (name, text) in [("a rewritten file", rewritten), ("a shorter file", request(5, text: "short"))] {
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        let grown = said(scanner, at: now)
        let fresh = said(SessionTranscriptScanner(), at: now)
        expect(grown == fresh, "\(name): \(grown), not \(fresh)")
    }
} catch {
    failures.append("growing transcript fixture threw: \(error)")
}

// Protected sessions: a name protects while a session has it, and @cordinator's identity keeps it.
do {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("claude-protected-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: folder) }
    let file = folder.appendingPathComponent("protected.json")
    let alias = folder.appendingPathComponent("orchestrator.json")
    let home = ClaudeHome(root: folder.appendingPathComponent("home"))
    try fm.createDirectory(at: home.sessionsDirectory, withIntermediateDirectories: true)
    let start = Date(timeIntervalSince1970: 1_796_400_000)
    func session(_ id: String, name: String?, pid: Int32 = 71, start: Date? = start) -> ClaudeSession {
        ClaudeSession(pid: pid, sessionId: id, name: name, status: .idle, cwd: "/example", startedAt: .distantPast, updatedAt: .distantPast,
                      version: nil, processStartedAt: start)
    }
    func peer(_ session: String, _ address: String, aliases: [String] = [], harness: String = "claude", ref: String = "") -> AgentMailPeer {
        AgentMailPeer(name: "\(harness)-example-\(session)", label: address, harness: harness, session: session, live: false, cwd: "/example",
                      address: address, ref: ref, aliases: aliases)
    }
    func opened(_ url: URL = file) -> ProtectedSessionStore { ProtectedSessionStore(url: url, orchestrator: alias) }

    let store = opened()
    for name in ["cordinator", "Coordinator 2", "@cor-dinator"] {
        expect(store.current.protects(session("s-1", name: name)), "\(name) is not protected")
    }
    expect(!store.current.protects(session("s-2", name: "vitals-coordinator")) && !store.current.protects(session("s-2", name: nil)),
           "a session without the name is protected")
    store.learn([session("s-1", name: "cordinator"), session("s-2", name: "other", pid: 72), session("s-3", name: "coordinator-nami", pid: 73)], home: home)
    let again = opened()
    expect(again.current.protects(session("S-1", name: "renamed", pid: 90, start: nil)), "a rename and a restart of Vitals ended the protection")
    expect(again.current.protects(session("s-9", name: "after clear")), "a new session ID in the same process ended the protection")
    expect(!again.current.protects(session("s-9", name: "after clear", start: start.addingTimeInterval(60))), "a reused PID inherited the protection")
    expect(!again.current.protects(session("s-2", name: "other", pid: 72)), "a neighbour got the protection")
    expect(!again.current.protects(session("s-3", name: "renamed", pid: 73)), "a session that was called coordinator once stays protected")
    let mode = (try? fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
    expect(mode == 0o600, "the kept identities are readable for others")

    // The roster decides whose an address is. agent-mail gives chats numbers, so the session's own name can stand
    // among the aliases only.
    let numbered = opened(folder.appendingPathComponent("numbered.json"))
    let roster = [peer("s-6", "local-45", aliases: ["nami-f8", "cordinator"], ref: "00cf40"), peer("s-7", "local-46", aliases: ["other"]),
                  peer("s-8", "coordinator-x", harness: "agy")]
    numbered.learn([], peers: roster, home: home)
    expect(numbered.current.protects(session("s-6", name: "x", pid: 60)) && numbered.current.protects(peer("s-6", "renamed")),
           "a protected session with a number for an address is not known")
    for address in ["@local-45", "cordinator", "nami-f8 [00cf40]", "@local-45[00cf40]", "@\"nami f8\""] {
        expect(numbered.protects(address: address, among: roster), "\(address) is not protected")
    }
    expect(!numbered.protects(address: "@local-46", among: roster) && !numbered.protects(address: "coordinator-x", among: roster),
           "another chat's address or an agy chat is protected")
    expect(!numbered.protects(address: "nami-f8", among: [roster[1], peer("s-9", "nami-f8")]), "who has the name now is treated like who had it")
    expect(numbered.protects(address: "nami-f8", among: []) && !numbered.protects(address: "local-46", among: []), "without a roster an address is judged wrong")
    // @orchestrator is looked up with each send, so whom it means now counts.
    expect(!numbered.protects(address: "@orchestrator", among: roster), "an alias that is not set is protected")
    for (target, held) in [("cordinator", true), ("local-45 [00cf40]", true), ("other", false)] {
        try Data(#"{"address":"\#(target)","updated_at":"2026-12-24T00:00:00Z"}"#.utf8).write(to: alias)
        expect(numbered.protects(address: "@orchestrator", among: roster) == held, "@orchestrator for \(target) is judged wrong")
    }

    // Following the session files. All of these are processes of this check.
    func sleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }
    let layout = DateFormatter()
    layout.locale = Locale(identifier: "en_US_POSIX")
    layout.timeZone = TimeZone(secondsFromGMT: 0)
    layout.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    var writes = 0
    func register(_ process: Process, id: String, name: String, shift: TimeInterval = 0) throws {
        let pid = process.processIdentifier
        guard let begun = ClaudeSessionStore.processStartedAt(pid) else { return expect(false, "the test process is gone") }
        let now = Int(Date().timeIntervalSince1970 * 1_000)
        let url = home.sessionsDirectory.appendingPathComponent("\(pid).json")
        try Data(#"{"pid":\#(pid),"sessionId":"\#(id)","cwd":"/example","startedAt":\#(now),"updatedAt":\#(now),"name":"\#(name)","status":"idle","procStart":"\#(layout.string(from: begun.addingTimeInterval(shift)))"}"#.utf8)
            .write(to: url, options: .atomic)
        writes += 1
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(Double(writes))], ofItemAtPath: url.path)
    }
    let late = try sleeper(), bystander = try sleeper(), named = try sleeper(), plain = try sleeper()
    defer { for process in [late, bystander, named, plain] where process.isRunning { process.terminate() } }
    let follower = opened(folder.appendingPathComponent("follower.json"))
    func follow() { follower.follow([late.processIdentifier, bystander.processIdentifier], home: home) }
    try register(late, id: "f-1", name: "plain")
    try register(bystander, id: "b-1", name: "bystander")
    follow()
    expect(!follower.current.protects(session("f-1", name: "x", pid: 1)), "an ordinary session is kept")
    try register(late, id: "f-1", name: "cordinator")          // /rename, long after the start
    follow()
    try register(late, id: "f-1", name: "planner")             // renamed again
    try register(late, id: "f-2", name: "planner")             // /clear
    follow()
    expect(follower.current.protects(session("f-1", name: "x", pid: 1)) && follower.current.protects(session("f-2", name: "resumed", pid: 2)),
           "a name given after the start, or the ID after a /clear, is not kept for --resume")
    // /resume opens a conversation from before this process: that one is somebody else's.
    let transcripts = home.root.appendingPathComponent("projects/-example")
    try fm.createDirectory(at: transcripts, withIntermediateDirectories: true)
    let old = transcripts.appendingPathComponent("r-1.jsonl")
    try Data().write(to: old)
    try fm.setAttributes([.creationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: old.path)
    try register(late, id: "r-1", name: "elsewhere")
    follow()
    expect(!follower.current.protects(session("r-1", name: "x", pid: 3)), "a conversation opened with /resume is protected for good")
    expect(!follower.current.protects(session("b-1", name: "bystander", pid: 4)), "a bystander got the protection")

    // What the process rows leave alone: the session's process and everything above it, also when its file is gone.
    try register(named, id: "e-2", name: "cordinator")
    try register(plain, id: "e-1", name: "cordinator", shift: -3_600)   // left behind by an earlier process with this PID
    let held = again.protectedPIDs(home: home)
    expect(held.isSuperset(of: [named.processIdentifier, getpid(), getppid()]), "a process above a protected session can be ended")
    expect(!held.contains(bystander.processIdentifier) && !held.contains(plain.processIdentifier), "another process is held back")
    try fm.removeItem(at: home.sessionsDirectory.appendingPathComponent("\(late.processIdentifier).json"))
    expect(follower.protectedPIDs(home: home).contains(late.processIdentifier), "without its file a protected process can be ended")

    // The last barrier: ending asks about the session as its file has it now.
    try register(plain, id: "e-1", name: "other")
    try register(bystander, id: "s-1", name: "other")
    func end(_ process: Process, _ id: String) -> ClaudeSessionExit.Outcome {
        ClaudeSessionExit.end(session(id, name: "read earlier", pid: process.processIdentifier, start: nil), home: home, wait: 2, protected: again)
    }
    expect(end(named, "e-2") == .protected && named.isRunning, "a session renamed since the last reading was ended")
    expect(end(bystander, "s-1") == .protected && bystander.isRunning, "a session with a protected ID was ended")
    expect(end(plain, "e-1").ended && !plain.isRunning, "an ordinary session no longer ends")

    // A check keeps nothing on disk; what did not reach the disk goes there with the next reading.
    let detached = opened()
    detached.detachFromDisk()
    detached.learn([session("s-8", name: "cordinator", pid: 78)], home: home)
    expect(detached.current.protects(session("s-8", name: "x", pid: 1)) && !opened().current.protects(session("s-8", name: "x", pid: 1)),
           "a check wrote to the kept list")
    let blocked = folder.appendingPathComponent("blocked")
    try Data().write(to: blocked)
    let unsaved = opened(blocked.appendingPathComponent("kept.json"))
    unsaved.learn([session("l-1", name: "cordinator", pid: 79)], home: home)
    try fm.removeItem(at: blocked)
    unsaved.follow([], home: home)
    expect(opened(blocked.appendingPathComponent("kept.json")).current.protects(session("l-1", name: "x", pid: 2)), "a failed write stays lost")

    // A kept list that cannot be read protects everyone rather than no one.
    try Data("broken".utf8).write(to: file)
    expect(opened().current.protects(session("s-2", name: "other")), "an unreadable list protects nobody")
} catch {
    failures.append("protected session fixture threw: \(error)")
}

if failures.isEmpty {
    print("claude selftest: ok")
    exit(0)
}

for failure in failures {
    FileHandle.standardError.write(Data("claude selftest: \(failure)\n".utf8))
}
exit(1)

enum SelftestError: Error {
    case invalidFixtureDate
}
