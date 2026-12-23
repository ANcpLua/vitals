import Darwin
import Foundation
import SQLite3
import VitalsCore
import VitalsKernel

func runGeminiSessionChecks() {
    checkGeminiURLsAndTitles()
    checkGeminiModelsAndAnnotations()
    checkAgyTranscriptParsing()
    checkChromiumSNSSParsing()
    checkGeminiSessionStoreEndToEnd()
    // With the record that drops the oldest pages of a tab, which the fixture has no use for.
    let pruned = snssRecord(command: 7, payload: u32(10) + i32(0)) + snssRecord(command: 11, payload: u32(10) + i32(1))
    runParserFuzzChecks(sessionFile: buildSyntheticSNSS(unixActiveTime: 1_796_378_400).prefix(8) + Data(navCommand(tabID: 10, index: 1, url: "https://gemini.google.com/app/a", title: "A") + pruned)
        + buildSyntheticSNSS(unixActiveTime: 1_796_378_400).dropFirst(8))
    print("ok    gemini sessions: agy locks/sqlite/transcripts and gemini.app SNSS tabs verified")
}

private func checkGeminiURLsAndTitles() {
    let basic = GeminiSessionParser.parseGeminiAppURL("https://gemini.google.com/app/abcdef0123456789")
    guard basic?.chatId == "abcdef0123456789",
          basic?.canonicalURL == "https://gemini.google.com/app/abcdef0123456789" else {
        fail("standard gemini.google.com/app/<id> URL did not parse")
    }
    let multiAccount = GeminiSessionParser.parseGeminiAppURL("https://GEMINI.GOOGLE.COM/u/2/app/chat_99-ab?hl=de#bottom")
    guard multiAccount?.chatId == "chat_99-ab",
          multiAccount?.canonicalURL == "https://gemini.google.com/app/chat_99-ab" else {
        fail("multi-account /u/<n>/app/<id> URL did not normalize")
    }
    let rejected = [
        "http://gemini.google.com/app/abcdef0123456789",
        "https://gemini.google.com/app",
        "https://gemini.google.com/app/",
        "https://gemini.google.com/app/ab",
        "https://gemini.google.com/customize/skills",
        "https://gemini.google.com/u/abc/app/abcdef0123456789",
        "https://gemini.google.com/app/abcdef/extra",
        "https://evil-gemini.google.com/app/abcdef0123456789",
        "https://example.com/app/abcdef0123456789"
    ]
    for url in rejected {
        guard GeminiSessionParser.parseGeminiAppURL(url) == nil else {
            fail("non-chat or unsafe URL was accepted as gemini.app: \(url)")
        }
    }

    guard GeminiSessionParser.cleanGeminiAppTitle("Sample Topic - Google Gemini") == "Sample Topic",
          GeminiSessionParser.cleanGeminiAppTitle("  Other Topic | Google Gemini  ") == "Other Topic",
          GeminiSessionParser.cleanGeminiAppTitle("Google Gemini") == nil,
          GeminiSessionParser.cleanGeminiAppTitle("Gemini") == nil,
          GeminiSessionParser.cleanGeminiAppTitle("   ") == nil else {
        fail("gemini.app title cleanup failed")
    }
}

private func checkGeminiModelsAndAnnotations() {
    guard GeminiSessionParser.isNeonModel("gemini-4-neon-xhigh"),
          GeminiSessionParser.isNeonModel("Gemini 4 Neon (XHigh)"),
          GeminiSessionParser.isNeonModel("gemini-4-neon"),
          !GeminiSessionParser.isNeonModel("gemini-helium-xhigh"),
          !GeminiSessionParser.isNeonModel("claude-opus-5-5-high"),
          !GeminiSessionParser.isNeonModel("gemini-4-hydrogen-high"),
          !GeminiSessionParser.isNeonModel(nil) else {
        fail("Neon model detection misclassified a model name")
    }
    guard GeminiSessionParser.isHeliumModel("gemini-helium-xhigh"),
          GeminiSessionParser.isHeliumModel("Gemini Helium (XHigh)"),
          GeminiSessionParser.isHeliumModel("gemini-helium"),
          !GeminiSessionParser.isHeliumModel("gemini-4-neon-xhigh"),
          !GeminiSessionParser.isHeliumModel("gemini-4-carbon-high"),
          !GeminiSessionParser.isHeliumModel("gemini-4-hydrogen-high"),
          !GeminiSessionParser.isHeliumModel("claude-opus-5-5-high"),
          !GeminiSessionParser.isHeliumModel(nil) else {
        fail("Helium model detection misclassified a model name")
    }
    guard GeminiSessionParser.isAllowedAgyModel("gemini-4-neon-xhigh"),
          GeminiSessionParser.isAllowedAgyModel("gemini-helium-xhigh"),
          GeminiSessionParser.isAllowedAgyModel("Gemini Helium (Low)"),
          !GeminiSessionParser.isAllowedAgyModel("gemini-4-carbon-high"),
          !GeminiSessionParser.isAllowedAgyModel("gemini-4-hydrogen-high"),
          !GeminiSessionParser.isAllowedAgyModel("claude-opus-5-5-high"),
          !GeminiSessionParser.isAllowedAgyModel(nil) else {
        fail("Allowed agy model detection misclassified a model name")
    }
    guard GeminiSessionParser.displayModel("gemini-4-neon-xhigh") == "neon xhigh",
          GeminiSessionParser.displayModel("Gemini 4 Neon (High)") == "neon high",
          GeminiSessionParser.displayModel("gemini-4-neon-medium") == "neon medium",
          GeminiSessionParser.displayModel("gemini-4-neon-low") == "neon low",
          GeminiSessionParser.displayModel("gemini-4-neon") == "neon",
          GeminiSessionParser.displayModel("gemini-helium-xhigh") == "helium xhigh",
          GeminiSessionParser.displayModel("Gemini Helium (High)") == "helium high",
          GeminiSessionParser.displayModel("gemini-helium-medium") == "helium medium",
          GeminiSessionParser.displayModel("gemini-helium-low") == "helium low",
          GeminiSessionParser.displayModel("gemini-helium") == "helium",
          GeminiSessionParser.displayModel("claude-opus-5-5-high") == "claude-opus-5-5-high" else {
        fail("displayModel formatting mismatch")
    }

    guard GeminiSessionParser.parseAnnotationTitle(#"title:"agy-neon-sample""#) == "agy-neon-sample",
          GeminiSessionParser.parseAnnotationTitle(#"title:"Escaped \"quote\" \\ slash"  plan_execute:true"#) == #"Escaped "quote" \ slash"#,
          GeminiSessionParser.parseAnnotationTitle(#"title:"\303\234bersicht""#) == "Übersicht",
          GeminiSessionParser.parseAnnotationTitle(#"title:"""#) == nil,
          GeminiSessionParser.parseAnnotationTitle(#"plan_execute:true"#) == nil else {
        fail("pbtxt annotation title parser failed")
    }

    guard GeminiSessionParser.parseWorkspacePath(#"["file:///Users/example/My%20Project"]"#) == "/Users/example/My Project",
          GeminiSessionParser.parseWorkspacePath(#"[]"#) == nil,
          GeminiSessionParser.parseWorkspacePath("not-json") == nil else {
        fail("workspace_uris parser failed")
    }

    let neonPeer = AgentMailPeer(name: "cloud-neon-sample-1a2b", label: "neon-sample-1a2b", harness: "cloud",
                                 session: "neon-sample-1a2b", live: true, cwd: "")
    let geminiViaPeer = AgentMailPeer(name: "cloud-gemini-skillcheck-4m9x", label: "gemini-skillcheck-4m9x", harness: "cloud",
                                      session: "gemini-skillcheck-4m9x", live: false, cwd: "", via: "gemini-web")
    let claudeViaNeonName = AgentMailPeer(name: "cloud-neon-spoof-1a2b", label: "neon-spoof-1a2b", harness: "cloud",
                                          session: "neon-spoof-1a2b", live: true, cwd: "", via: "claude.ai")
    let claudeCloud = AgentMailPeer(name: "cloud-fable-sample-3c4d", label: "fable-sample-3c4d", harness: "cloud",
                                    session: "fable-sample-3c4d", live: true, cwd: "")
    let genericCloud = AgentMailPeer(name: "cloud-review", label: "Review", harness: "cloud",
                                     session: "review", live: true, cwd: "")
    guard GeminiSessionParser.isNeonCloudPeer(neonPeer),
          GeminiSessionParser.isNeonCloudPeer(geminiViaPeer),
          !GeminiSessionParser.isNeonCloudPeer(claudeViaNeonName),
          !GeminiSessionParser.isNeonCloudPeer(claudeCloud),
          !GeminiSessionParser.isNeonCloudPeer(genericCloud) else {
        fail("hosted cloud peer classifier mislabeled a mailbox")
    }

    guard GeminiSessionParser.formatTokens(999_500) == "1.0M",
          GeminiSessionParser.formatTokens(9_950) == "10k",
          GeminiSessionParser.formatTokens(1_500) == "1.5k",
          GeminiSessionParser.formatTokens(420) == "420" else {
        fail("Gemini token unit threshold mismatch")
    }

    let full1M = GeminiSession(environment: .antigravity, sessionId: "full-1m", status: .idle, lastContext: 1_000_000)
    let idle281k = GeminiSession(environment: .antigravity, sessionId: "idle-281k", status: .idle, lastContext: 281_000)
    let activeHalf = GeminiSession(environment: .antigravity, sessionId: "active-half", status: .working, recentCalls: 2, averageContext: 500_000)
    let grown = GeminiSession(environment: .antigravity, sessionId: "grown", status: .working, recentCalls: 9, lastContext: 246_000, averageContext: 180_000)
    let callsOnly = GeminiSession(environment: .antigravity, sessionId: "calls-only", status: .working, recentCalls: 2)
    let emptyCtx = GeminiSession(environment: .antigravity, sessionId: "empty-ctx", status: .idle)
    guard full1M.shortBurn == "1.0M (100%) ctx",
          idle281k.shortBurn == "281k (28%) ctx",
          activeHalf.shortBurn == "×2 · 500k (50%) ctx",
          grown.shortBurn == "×9 · 246k (25%) ctx",
          callsOnly.shortBurn == "×2",
          emptyCtx.shortBurn.isEmpty else {
        fail("Gemini shortBurn 1M percentage formatting mismatch: \(full1M.shortBurn) / \(idle281k.shortBurn) / \(activeHalf.shortBurn)")
    }
}

private func checkAgyTranscriptParsing() {
    let now = GeminiSessionParser.parseTimestamp("2026-12-04T10:00:00Z")!
    guard GeminiSessionParser.parseTimestamp("2026-12-04T12:00:00+02:00") == now,
          GeminiSessionParser.parseTimestamp("2026-12-04T04:30:00-05:30") == now,
          GeminiSessionParser.parseTimestamp(" 2026-12-04 10:00:00.000000+00:00\n") == now,
          let frac = GeminiSessionParser.parseTimestamp("2026-12-04T10:00:00.250000Z"),
          abs(frac.timeIntervalSince(now) - 0.25) < 0.000001,
          GeminiSessionParser.parseTimestamp("2024-02-29T00:00:00Z") != nil,
          GeminiSessionParser.parseTimestamp("2026-02-29T00:00:00Z") == nil,
          GeminiSessionParser.parseTimestamp("2026-13-01T00:00:00Z") == nil,
          GeminiSessionParser.parseTimestamp("not-a-timestamp") == nil else {
        fail("Gemini timestamp fast parser mismatch")
    }

    let workingLog = """
    {"step_index":1,"type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T09:40:00Z"}
    {"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:40:05Z","model":"gemini-4-neon-xhigh","input_tokens":10000,"cache_read_tokens":0,"output_tokens":200}
    {"step_index":3,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:58:00Z","model":"gemini-4-neon-xhigh","input_tokens":10000,"cache_read_tokens":90000,"output_tokens":400,"tool_calls":[{"name":"run_command"}]}
    """
    let working = GeminiSessionParser.parseAgyTranscript(workingLog, now: now)
    guard working.status == .working,
          working.model == "gemini-4-neon-xhigh",
          working.recentCalls == 1,
          working.lastContext == 100_000,
          working.averageContext == 100_000,
          let workingCache = working.cache, workingCache.requests == 2,
          abs(workingCache.hitRatio - (90_000.0 / 110_000.0)) < 0.0001,
          workingCache.misses == 0, workingCache.lastMissAt == nil, workingCache.recacheTokens == 100_000,
          workingCache.lastRequestAt == GeminiSessionParser.parseTimestamp("2026-12-04T09:58:00Z"),
          !working.asksUser else {
        fail("working agy transcript facts mismatch: \(working)")
    }

    // A miss pays most of the prompt again: the third step reads nothing of the 100k before it.
    // The fourth reads them. The fifth is a shrunk conversation that pays for 900 new tokens,
    // under the floor, so it is no miss. The first step has nothing before it to miss.
    let missLog = workingLog + "\n" + """
    {"step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:58:30Z","model":"gemini-4-neon-xhigh","input_tokens":101000,"cache_read_tokens":0,"output_tokens":50,"tool_calls":[{"name":"run_command"}]}
    {"step_index":5,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:00Z","model":"gemini-4-neon-xhigh","input_tokens":2000,"cache_read_tokens":100000,"output_tokens":50,"tool_calls":[{"name":"run_command"}]}
    {"step_index":6,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:30Z","model":"gemini-4-neon-xhigh","input_tokens":900,"cache_read_tokens":20000,"output_tokens":50}
    """
    guard let missed = GeminiSessionParser.parseAgyTranscript(missLog, now: now).cache,
          missed.requests == 5, missed.misses == 1, missed.missRepaidTokens == 101_000,
          missed.lastMissAt == GeminiSessionParser.parseTimestamp("2026-12-04T09:58:30Z"),
          missed.lastRequestAt == GeminiSessionParser.parseTimestamp("2026-12-04T09:59:30Z"),
          missed.recacheTokens == 20_900 else {
        fail("agy cache misses mismatch: \(String(describing: GeminiSessionParser.parseAgyTranscript(missLog, now: now).cache))")
    }
    let undatedLog = #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","input_tokens":2000,"cache_read_tokens":18000}"#
    guard GeminiSessionParser.parseAgyTranscript(undatedLog, now: now).cache == nil,
          GeminiSessionParser.parseAgyTranscript("", now: now).cache == nil else {
        fail("an agy transcript without a dated model step has no cache clock to start")
    }

    let askingLog = """
    {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:00Z","model":"gemini-4-neon-high","input_tokens":2000,"cache_read_tokens":18000,"content":"Done with the check.\\n\\nShould I push this commit?"}
    """
    let asking = GeminiSessionParser.parseAgyTranscript(askingLog, now: now)
    guard asking.status == .idle, asking.asksUser else {
        fail("idle agy transcript ending with a question must set asksUser")
    }

    let codeQuestionLog = """
    {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:00Z","model":"gemini-4-neon-high","content":"Updated helper.\\n```swift\\nlet x = a ? b : c\\n```"}
    """
    guard !GeminiSessionParser.parseAgyTranscript(codeQuestionLog, now: now).asksUser else {
        fail("question mark inside a fenced code block must not set asksUser")
    }

    let canceledLog = """
    {"step_index":1,"type":"PLANNER_RESPONSE","status":"CANCELED","created_at":"2026-12-04T09:59:00Z","model":"gemini-4-neon-xhigh","tool_calls":[{"name":"read_file"}]}
    """
    guard GeminiSessionParser.parseAgyTranscript(canceledLog, now: now).status == .idle else {
        fail("canceled planner response must resolve as idle")
    }

    let rejectedPromptLog = """
    {"step_index":1,"type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T09:55:00Z"}
    """
    let summaryLater = GeminiSessionParser.parseTimestamp("2026-12-04 09:56:00.000000+00:00")!
    guard GeminiSessionParser.parseAgyTranscript(
        rejectedPromptLog, now: now, summaryStatus: "CASCADE_RUN_STATUS_IDLE", summaryUpdatedAt: summaryLater
    ).status == .idle else {
        fail("stale USER_INPUT superseded by IDLE summary must resolve as idle")
    }
}

private func snssRecord(command: UInt8, payload: [UInt8]) -> [UInt8] {
    let size = UInt16(payload.count + 1)
    return [UInt8(size & 0xFF), UInt8(size >> 8), command] + payload
}

private func u32(_ value: UInt32) -> [UInt8] {
    [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
}

private func i32(_ value: Int32) -> [UInt8] { u32(UInt32(bitPattern: value)) }

private func i64(_ value: Int64) -> [UInt8] {
    let raw = UInt64(bitPattern: value)
    return u32(UInt32(raw & 0xFFFF_FFFF)) + u32(UInt32(raw >> 32))
}

private func navCommand(tabID: UInt32, index: Int32, url: String, title: String) -> [UInt8] {
    let urlBytes = Array(url.utf8)
    let urlPad = [UInt8](repeating: 0, count: ((urlBytes.count + 3) & ~3) - urlBytes.count)
    let titleUnits = Array(title.utf16)
    var titleBytes: [UInt8] = []
    for unit in titleUnits {
        titleBytes.append(UInt8(unit & 0xFF))
        titleBytes.append(UInt8(unit >> 8))
    }
    let body = u32(tabID) + i32(index) + u32(UInt32(urlBytes.count)) + urlBytes + urlPad
        + u32(UInt32(titleUnits.count)) + titleBytes
    return snssRecord(command: 6, payload: u32(UInt32(body.count)) + body)
}

private func buildSyntheticSNSS(unixActiveTime: Double) -> Data {
    let chromeMicros = Int64((unixActiveTime + 11_644_473_600) * 1_000_000)
    var bytes: [UInt8] = [0x53, 0x4E, 0x53, 0x53] + u32(3)
    // Window 1 (active):
    // - Tab 10 (selected): gemini.google.com/app/chat0001
    // - Tab 11: started on gemini chat0002, then navigated away to example.com
    // - Tab 12: gemini chat0003, later closed
    // - Tab 13: duplicate of chat0001 (inactive, older)
    // - Tab 14: gemini.google.com/customize/skills (ignored non-chat page)
    // Window 2 (closed):
    // - Tab 20: gemini chat0004
    bytes += snssRecord(command: 20, payload: u32(1))
    bytes += snssRecord(command: 0, payload: u32(1) + u32(10))
    bytes += snssRecord(command: 2, payload: u32(10) + i32(0))
    bytes += snssRecord(command: 8, payload: u32(1) + i32(0))
    bytes += navCommand(tabID: 10, index: 0, url: "https://gemini.google.com/app/chat0001", title: "Release Checklist - Google Gemini")
    bytes += snssRecord(command: 7, payload: u32(10) + i32(0))
    bytes += snssRecord(command: 21, payload: u32(10) + u32(0) + i64(chromeMicros))

    bytes += snssRecord(command: 0, payload: u32(1) + u32(11))
    bytes += snssRecord(command: 2, payload: u32(11) + i32(1))
    bytes += navCommand(tabID: 11, index: 0, url: "https://gemini.google.com/app/chat0002", title: "Old Chat - Google Gemini")
    bytes += navCommand(tabID: 11, index: 1, url: "https://example.com/docs", title: "Docs")
    bytes += snssRecord(command: 7, payload: u32(11) + i32(1))

    bytes += snssRecord(command: 0, payload: u32(1) + u32(12))
    bytes += navCommand(tabID: 12, index: 0, url: "https://gemini.google.com/app/chat0003", title: "Closed Chat - Google Gemini")
    bytes += snssRecord(command: 16, payload: u32(12) + u32(0) + i64(chromeMicros))

    bytes += snssRecord(command: 0, payload: u32(1) + u32(13))
    bytes += snssRecord(command: 2, payload: u32(13) + i32(2))
    bytes += navCommand(tabID: 13, index: 0, url: "https://gemini.google.com/u/1/app/chat0001", title: "Duplicate - Google Gemini")
    bytes += snssRecord(command: 21, payload: u32(13) + u32(0) + i64(chromeMicros - 60_000_000))

    bytes += snssRecord(command: 0, payload: u32(1) + u32(14))
    bytes += navCommand(tabID: 14, index: 0, url: "https://gemini.google.com/customize/skills", title: "Google Gemini")

    bytes += snssRecord(command: 0, payload: u32(2) + u32(20))
    bytes += navCommand(tabID: 20, index: 0, url: "https://gemini.google.com/app/chat0004", title: "Closed Window - Google Gemini")
    bytes += snssRecord(command: 17, payload: u32(2) + u32(0) + i64(chromeMicros))

    // Truncated trailing record must be tolerated without dropping earlier commands.
    bytes += [0x50, 0x00, 0x06, 0x01]
    return Data(bytes)
}

private func checkChromiumSNSSParsing() {
    guard ChromiumSessionParser.parseTabs(Data("NOPE1234".utf8)) == nil,
          ChromiumSessionParser.parseTabs(Data([0x53, 0x4E, 0x53, 0x53])) == nil else {
        fail("invalid SNSS header must return nil")
    }
    let stamp: Double = 1_796_370_000
    let data = buildSyntheticSNSS(unixActiveTime: stamp)
    guard let tabs = ChromiumSessionParser.parseTabs(data) else {
        fail("valid synthetic SNSS failed to parse")
    }
    let sessions = GeminiSessionParser.geminiAppSessions(from: tabs, browser: "Chrome")
    guard sessions.count == 1,
          let first = sessions.first,
          first.sessionId == "chat0001",
          first.title == "Release Checklist",
          first.url == "https://gemini.google.com/app/chat0001",
          first.browser == "Chrome",
          first.status == .open,
          first.isActiveTab,
          let at = first.lastActiveAt, abs(at.timeIntervalSince1970 - stamp) < 0.01 else {
        fail("unexpected gemini.app sessions from SNSS: \(sessions)")
    }
}

private func checkGeminiSessionStoreEndToEnd() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("vitals-gemini-selftest-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    do {
        let gHome = GeminiHome(root: root.appendingPathComponent("antigravity-cli", isDirectory: true))
        try fm.createDirectory(at: gHome.presenceDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: gHome.annotationsDirectory, withIntermediateDirectories: true)

        let liveID = "11111111-1111-4111-8111-111111111111"
        let staleID = "22222222-2222-4222-8222-222222222222"
        let childID = "33333333-3333-4333-8333-333333333333"
        let liveLock = gHome.presenceDirectory.appendingPathComponent("\(liveID).lock")
        let staleLock = gHome.presenceDirectory.appendingPathComponent("\(staleID).lock")
        let childLock = gHome.presenceDirectory.appendingPathComponent("\(childID).lock")
        try Data().write(to: liveLock)
        try Data().write(to: staleLock)
        try Data().write(to: childLock)

        // Hold real advisory flocks on liveID and childID (childID must be filtered out as a subagent).
        let liveFD = Darwin.open(liveLock.path, O_RDONLY | O_CLOEXEC)
        let childFD = Darwin.open(childLock.path, O_RDONLY | O_CLOEXEC)
        guard liveFD >= 0, childFD >= 0,
              flock(liveFD, LOCK_EX | LOCK_NB) == 0,
              flock(childFD, LOCK_EX | LOCK_NB) == 0 else {
            fail("could not acquire fixture flock")
        }
        defer {
            flock(liveFD, LOCK_UN); close(liveFD)
            flock(childFD, LOCK_UN); close(childFD)
        }

        try #"title:"sample-neon-chat""#.write(to: gHome.annotationURL(for: liveID), atomically: true, encoding: .utf8)
        try #"{"model":"Gemini 4 Neon (XHigh)"}"#.write(to: gHome.settingsURL, atomically: true, encoding: .utf8)

        let logsDir = gHome.transcriptURL(for: liveID).deletingLastPathComponent()
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let transcript = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:00Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":45000,"tool_calls":[{"name":"read_file"}]}
        """
        try (transcript + "\n").write(to: gHome.transcriptURL(for: liveID), atomically: true, encoding: .utf8)

        var db: OpaquePointer?
        guard sqlite3_open(gHome.summariesDatabaseURL.path, &db) == SQLITE_OK, let db else {
            fail("could not create fixture conversation_summaries.db")
        }
        let schema = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT,
                title TEXT,
                status TEXT,
                workspace_uris TEXT,
                last_modified_time TEXT,
                parent_conversation_id TEXT,
                nesting_depth INTEGER,
                killed INTEGER
            );
            INSERT INTO conversation_summaries VALUES
                ('\(liveID)', 'Fallback Title', 'CASCADE_RUN_STATUS_IDLE', '["file:///Users/example/repo"]', '2026-12-04 09:58:00+00:00', '', 0, 0),
                ('\(childID)', 'Subagent', 'CASCADE_RUN_STATUS_RUNNING', '["file:///Users/example/repo"]', '2026-12-04 09:59:00+00:00', '\(liveID)', 1, 0);
            PRAGMA wal_checkpoint(TRUNCATE);
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            fail("could not seed fixture conversation_summaries.db")
        }
        sqlite3_close(db)
        // Ensure the checkpointed WAL case without -wal/-shm sidecars is exercised.
        try? fm.removeItem(atPath: gHome.summariesDatabaseURL.path + "-wal")
        try? fm.removeItem(atPath: gHome.summariesDatabaseURL.path + "-shm")

        // Chrome fixture with an empty newer Session_* so fallback to the previous valid one is verified.
        let chromeRoot = root.appendingPathComponent("Chrome", isDirectory: true)
        let sessionsDir = chromeRoot.appendingPathComponent("Default/Sessions", isDirectory: true)
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try buildSyntheticSNSS(unixActiveTime: 1_796_370_000).write(to: sessionsDir.appendingPathComponent("Session_100"))
        try Data().write(to: sessionsDir.appendingPathComponent("Session_200"))
        let browser = ChromiumBrowser(displayName: "Chrome", processNames: ["Google Chrome"], dataDirectory: chromeRoot)

        let now = GeminiSessionParser.parseTimestamp("2026-12-04T10:00:00Z")!
        let pid = getpid()

        // When Chrome is not running, only the locked top-level agy session is returned.
        let cliOnly = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            lostTerminal: { _ in false }
        )
        guard cliOnly.sessions.count == 1,
              let agy = cliOnly.sessions.first,
              agy.environment == .antigravity,
              agy.sessionId == liveID,
              agy.pid == pid,
              agy.title == "sample-neon-chat",
              agy.cwd == "/Users/example/repo",
              agy.displayModel == "neon xhigh",
              agy.isNeon,
              agy.status == .working,
              agy.shortBurn == "×1 · 50k (5%) ctx",
              let agyCache = agy.cache, agyCache.requests == 1, abs(agyCache.hitRatio - 0.9) < 0.0001,
              agyCache.misses == 0 else {
            fail("end-to-end agy discovery mismatch: \(cliOnly.sessions)")
        }

        // When Chrome is running, both agy and gemini.app sessions are returned.
        let both = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy", "Google Chrome"], now: now,
            lostTerminal: { _ in false }
        )
        guard both.antigravityCount == 1, both.geminiAppCount == 1,
              both.summary == "1 agy · 1 gemini.app",
              both.sessions.last?.environment == .geminiApp,
              both.sessions.last?.sessionId == "chat0001" else {
            fail("end-to-end combined discovery mismatch: \(both.sessions)")
        }

        // Appending a new JSONL line must parse incrementally and match a cold full read.
        let beforeIncremental = GeminiSessionStore.incrementalTranscriptReads.withLock { $0 }
        let appendedLine = #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:30Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":45000,"content":"All done?"}"# + "\n"
        let handle = try FileHandle(forUpdating: gHome.transcriptURL(for: liveID))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appendedLine.utf8))
        try handle.synchronize()

        let incremental = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            lostTerminal: { _ in false }
        )
        let afterIncremental = GeminiSessionStore.incrementalTranscriptReads.withLock { $0 }
        GeminiSessionStore.clearCaches()
        let cold = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            lostTerminal: { _ in false }
        )
        guard afterIncremental == beforeIncremental + 1,
              incremental.sessions == cold.sessions,
              let updated = incremental.sessions.first,
              updated.status == .idle,
              updated.asksUser,
              updated.recentCalls == 2,
              updated.cache?.requests == 2 else {
            fail("incremental agy transcript read mismatch: count \(beforeIncremental)->\(afterIncremental), inc=\(incremental.sessions), cold=\(cold.sessions)")
        }
        GeminiSessionStore.clearCaches()
    } catch {
        fail("gemini session store fixture error: \(error)")
    }
}
