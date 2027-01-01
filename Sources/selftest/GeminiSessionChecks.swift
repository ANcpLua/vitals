import Darwin
import Foundation
import SQLite3
import VitalsCore
import VitalsKernel

func runGeminiSessionChecks() {
    checkGeminiURLsAndTitles()
    checkGeminiModelsAndAnnotations()
    checkGeminiUsageParsing()
    checkAgyTranscriptParsing()
    checkAgySessionExit()
    checkAgyWindows()
    checkChromiumSNSSParsing()
    checkGeminiSessionStoreEndToEnd()
    // With the record that drops the oldest pages of a tab, which the fixture has no use for.
    let pruned = snssRecord(command: 7, payload: u32(10) + i32(0)) + snssRecord(command: 11, payload: u32(10) + i32(1))
    runParserFuzzChecks(sessionFile: buildSyntheticSNSS(unixActiveTime: 1_796_378_400).prefix(8) + Data(navCommand(tabID: 10, index: 1, url: "https://gemini.google.com/app/a", title: "A") + pruned)
        + buildSyntheticSNSS(unixActiveTime: 1_796_378_400).dropFirst(8))
    print("ok    gemini sessions: quota, agy exit, locks/shared-server/sqlite/transcripts and gemini.app SNSS tabs verified")
}

private func checkGeminiUsageParsing() {
    let now = GeminiSessionParser.parseTimestamp("2026-12-23T15:25:00Z")!
    let json = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.2429, "reset_time": "2026-12-27T00:00:24Z"},
                {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.9441, "reset_time": "2026-12-23T19:59:16Z"}
              ]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [
                {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.24, "reset_time": "2026-12-23T22:02:25Z"},
                {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 1.0}
              ]
            }
          ]
        }
      }
    }
    """
    do {
        let rows = try GeminiUsageParser.parse(Data(json.utf8), now: now)
        guard rows.count == 2,
              rows[0].id == "gemini-5h", rows[0].label == "Gemini · 5-hour",
              rows[0].detail == "6% · resets 5h",
              abs(rows[0].fraction - (1.0 - 0.9441)) < 0.0001,
              rows[1].id == "gemini-weekly", rows[1].label == "Gemini · Weekly",
              rows[1].detail == "76% · resets 4d",
              abs(rows[1].fraction - (1.0 - 0.2429)) < 0.0001 else {
            fail("GeminiUsageParser mismatch (must include only Gemini 5h then Weekly, never 3p/Claude+GPT): \(rows)")
        }
        let good = GeminiUsageSnapshot(usage: .available(rows), capturedAt: now)
        let failed = GeminiUsageSnapshot(usage: .unavailable("timeout"), capturedAt: now.addingTimeInterval(60))
        guard failed.keepingUsage(from: good) == good else {
            fail("GeminiUsageSnapshot.keepingUsage must keep prior rows on transient errors")
        }
        let initDecision = GeminiUsageAlerts.evaluate(snapshot: good, previous: GeminiUsageAlertState())
        guard initDecision.triggered.isEmpty, initDecision.state.initialized else {
            fail("GeminiUsageAlerts must not fire on initial sample")
        }
        let spiked = GeminiUsageSnapshot(
            usage: .available([GeminiUsageRow(id: "gemini-weekly", label: "Gemini · Weekly", fraction: 0.92, detail: "92%", utilization: 92)]),
            capturedAt: now.addingTimeInterval(300)
        )
        let fired = GeminiUsageAlerts.evaluate(snapshot: spiked, previous: initDecision.state)
        guard fired.triggered == [GeminiUsageAlert(title: "Vitals · Gemini usage", message: "Gemini · Weekly reached 90%")] else {
            fail("GeminiUsageAlerts did not trigger at 90%: \(fired.triggered)")
        }
    } catch {
        fail("GeminiUsageParser threw on valid agy usage JSON: \(error)")
    }
}

/// Chats on the shared server: which process is whose window, and Exit ends that one alone.
private func checkAgyWindows() {
    let a = "aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa", b = "bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb"
    func line(_ clock: String, _ message: String) -> String { "I1226 \(clock).123456     800 example.go:42] \(message)\n" }
    func started(_ pid: Int32) -> String { line("07:15:10", "Starting language server process with pid \(pid)") }
    func shows(_ id: String, at clock: String = "07:15:18") -> String { line(clock, "Streaming conversation \(id)") }
    func window(_ pid: Int32, _ pieces: String...) -> AgyWindow {
        var log = AgyWindow.Log()
        pieces.forEach { log.append($0) }
        return AgyWindow(pid: pid, log: log)
    }
    let helper = line("07:16:00", "Starting conversation update stream for \(b)")
    let stopped = line("08:00:00", "Stopping conversation stream")
    let torn = String(shows(a).dropLast(20))
    let cases: [(String, [AgyWindow], [String: Int32])] = [
        ("two windows, a helper's stream is no chat", [window(11, started(11), shows(a) + helper), window(12, started(12) + shows(b))], [a: 11, b: 12]),
        ("a window that went to another chat", [window(11, started(11) + shows(a), stopped + shows(b, at: "08:00:01"))], [b: 11]),
        ("a window that left its chat", [window(11, started(11) + shows(a) + stopped)], [:]),
        ("one chat in two windows", [window(11, started(11) + shows(a)), window(12, started(12) + shows(a))], [:]),
        ("two windows with one log", [window(11, started(11) + shows(b)), window(12, started(11) + shows(b))], [:]),
        ("a log that two windows wrote, one of them gone", [window(11, started(11) + torn + helper + shows(b))], [:]),
        ("a chat in a second window with such a log", [window(11, started(11) + shows(a)), window(12, started(12) + torn + helper + shows(a))], [:]),
        ("a log of another process", [window(11, started(12) + shows(a))], [:]),
        ("text that only quotes such lines", [window(11, started(11) + "Streaming conversation \(a)\n" + line("07:16:00", "said: Streaming conversation \(a)"))], [:])
    ]
    for (name, windows, expected) in cases where AgyWindow.byConversation(windows) != expected {
        fail("agy windows, \(name): \(AgyWindow.byConversation(windows))")
    }

    let unbegun: [(String, [AgyWindow], [Int32])] = [
        ("one just opened, beside one with a chat", [window(11, started(11)), window(12, started(12) + shows(a))], [11]),
        ("a window that left its chat", [window(11, started(11) + shows(a) + stopped)], [11]),
        ("a log that two windows write", [window(11, started(11) + torn + helper)], []),
        ("a log of another process, or without a start", [window(11, started(12)), window(13, helper)], [])
    ]
    for (name, windows, expected) in unbegun where AgyWindow.withoutChat(windows) != expected {
        fail("agy windows without a chat, \(name): \(AgyWindow.withoutChat(windows))")
    }

    // Real processes stand in for the windows and for servers. This one is the server that the file names.
    let home = GeminiHome(root: FileManager.default.temporaryDirectory.appendingPathComponent("vitals-agy-windows-\(UUID().uuidString)", isDirectory: true))
    defer { try? FileManager.default.removeItem(at: home.root) }
    var running: [Process] = []
    defer { running.forEach { $0.terminate() } }
    do {
        for directory in [home.logDirectory, home.daemonDirectory, home.presenceDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        func file(_ url: URL) throws -> FileHandle {
            try Data().write(to: url)
            return try FileHandle(forWritingTo: url)
        }
        /// The lock of a chat, held for as long as the handle or a process that has it is there.
        func lock(_ chat: String) throws -> FileHandle {
            let handle = try file(home.presenceDirectory.appendingPathComponent("\(chat).lock"))
            guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { fail("could not lock \(chat)") }
            return handle
        }
        /// Waits for input that never comes. Not with `/bin/sh`: it goes on as another program, and for up to 3 ms
        /// meanwhile nobody can read its arguments, by which a server is known (red on CI, 2026-12-27).
        func start(_ path: String, _ arguments: [String] = [], out: FileHandle = .nullDevice, error: FileHandle = .nullDevice) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardInput = Pipe()
            process.standardOutput = out
            process.standardError = error
            try process.run()
            running.append(process)
            return process.processIdentifier
        }
        func chats(_ pids: [Int32]) -> [String: GeminiSession] {
            Dictionary(uniqueKeysWithValues: GeminiSessionStore.loadAntigravity(home: home, agyPIDs: pids).map { ($0.sessionId, $0) })
        }
        func alive(_ pid: Int32) -> Bool { running.contains { $0.processIdentifier == pid && $0.isRunning } }

        // Stands in for agent-mail: it knows chats a and b, writes down what it is asked, and fails while `broken` is there.
        let script = home.root.appendingPathComponent("agent-mail"), calls = home.root.appendingPathComponent("calls"), broken = home.root.appendingPathComponent("broken")
        let peers = [a, b].map { #"{"name":"neon-\#($0.prefix(1))","label":"x","harness":"agy","session":"\#($0)","live":true,"cwd":""}"# }
        try """
            #!/bin/sh
            echo "$*" >> '\(calls.path)'
            [ "$1" = list ] && echo '[\(peers.joined(separator: ","))]' && exit
            [ -e '\(broken.path)' ] && exit 1
            [ "$2" = @neon-a ] && echo '{"session":"\(a)"}' || echo '{"session":"\(b)"}'
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let mail = AgentMailClient(executable: script)
        func end(_ session: GeminiSession, _ pids: [Int32]) -> AgySessionExit.Outcome {
            AgySessionExit.end(session, home: home, agyPIDs: pids, mail: mail)
        }
        /// Whom agent-mail was asked to sign out since the last look.
        func signedOut() -> [String] {
            defer { try? FileManager.default.removeItem(at: calls) }
            return ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.hasPrefix("leave ") }.map { String($0.dropFirst(6)) }
        }

        try Data(#"{"pid":\#(getpid()),"port":50555}"#.utf8).write(to: home.sharedServerURL)
        let held = [try lock(a), try lock(b)]
        let logs = try ["cli-1.log", "cli-2.log"].map { try file(home.logDirectory.appendingPathComponent($0)) }
        let first = try start("/bin/cat", error: logs[0]), second = try start("/bin/cat", error: logs[1])
        try logs[0].write(contentsOf: Data((started(first) + shows(a)).utf8))
        try logs[1].write(contentsOf: Data((started(second) + shows(b)).utf8))
        let pids = [getpid(), first, second]
        let drawn = chats(pids)
        guard let card = drawn[a], card.pid == getpid(), card.ownPID == first, drawn[b]?.ownPID == second,
              card.processText == "shared server · window pid \(first)",
              card.plainLine().contains("shared server pid \(getpid())  ·  window pid \(first)") else {
            fail("agy windows were not found by their logs: \(drawn.values.map { $0.plainLine() })")
        }
        // A window that was just opened: it is found without a chat, until one begins in it.
        let freshLog = try file(home.logDirectory.appendingPathComponent("cli-3.log"))
        let fresh = try start("/bin/cat", error: freshLog)
        try freshLog.write(contentsOf: Data(started(fresh).utf8))
        func new(_ hasTerminal: (Int32) -> Bool = { _ in true }) -> [AgyNewWindow] {
            GeminiSessionStore.windowsWithoutChat(home: home, agyPIDs: pids + [fresh], hasTerminal: hasTerminal)
        }
        guard new().map(\.pid) == [fresh], new()[0].cwd == Sampler.workingDirectory(getpid()), new()[0].openedAt != nil,
              new({ _ in false }).isEmpty else {
            fail("a window without a chat was not found, or one without a terminal was: \(new())")
        }
        try freshLog.write(contentsOf: Data(shows(b).utf8))
        guard new().isEmpty else { fail("a window whose chat has begun still counts as new: \(new())") }
        // The first window goes to another chat after its card was drawn, and comes back.
        try logs[0].write(contentsOf: Data((stopped + shows(b, at: "08:00:01")).utf8))
        let moved = end(card, pids)
        guard moved == .sharedServer, signedOut().isEmpty, alive(first), chats(pids)[a]?.processText == "shared server", chats(pids)[a]?.ownPID == nil else {
            fail("Exit must leave a window alone that shows another chat now: \(moved)")
        }
        try logs[0].write(contentsOf: Data((line("08:00:02", "Stopping conversation stream") + shows(a, at: "08:00:03")).utf8))
        let ended = end(card, pids), left = signedOut()
        guard ended == .exited, left == ["@neon-a"], !alive(first), alive(second) else {
            fail("Exit on a shared-server chat must end its window, sign that chat out and touch no other: \(ended) \(left)")
        }
        // The window closes, but agent-mail fails. Without a window the chat keeps its Exit, which then only signs it out.
        guard let other = chats(pids)[b] else { fail("the second chat is gone") }
        try Data().write(to: broken)
        let half = end(other, pids)
        try FileManager.default.removeItem(at: broken)
        flock(held[1].fileDescriptor, LOCK_UN)
        let later = GeminiSessionStore.loadAntigravity(home: home, agyPIDs: [getpid()], detachedSharedIDs: [b]).first { $0.sessionId == b }
        guard half == .stillInMail, !alive(second), signedOut() == ["@neon-b"], let later, later.isDetached,
              later.exitKey(getsMail: true) != nil, later.exitKey(getsMail: false) == nil,
              end(later, [getpid()]) == .exited, signedOut() == ["@neon-b"] else {
            fail("a chat that agent-mail did not sign out must say so and stay reachable for Exit: \(half)")
        }
        withExtendedLifetime(held) {}

        // A server that no file names: one says so in its command, the other has two main chats.
        try FileManager.default.removeItem(at: home.sharedServerURL)
        let c = "cccccccc-3333-4333-8333-cccccccccccc", d = "dddddddd-4444-4444-8444-dddddddddddd", e = "eeeeeeee-5555-4555-8555-eeeeeeeeeeee"
        let f = "ffffffff-6666-4666-8666-ffffffffffff", g = "99999999-7777-4777-8777-999999999999", h = "88888888-9999-4999-8999-888888888888"
        let i = "77777777-8888-4888-8888-777777777777"
        let named = try start("/bin/bash", ["-c", "read line", "agy", "server", "run"], out: try lock(c))
        let full = try start("/bin/cat", out: try lock(d), error: try lock(e))
        let remote = try start("/bin/bash", ["-c", "read line", "agy", "remote-control", "serve"], out: try lock(g))
        let hub = try start("/bin/bash", ["-c", "read line", "agy", "--hub"], out: try lock(i))
        let alone = try start("/bin/cat", out: try lock(f))
        // One that only the file names, while the command of another server says so too.
        let filed = try start("/bin/cat", out: try lock(h))
        try Data(#"{"pid":\#(filed)}"#.utf8).write(to: home.sharedServerURL)
        for (chat, server) in [(c, named), (d, full), (e, full), (g, remote), (h, filed), (i, hub)] {
            // The card was drawn while Vitals took the process for the chat's own.
            let old = GeminiSession(environment: .antigravity, sessionId: chat, pid: server, status: .idle)
            let pids = [named, server, filed]
            guard let now = chats(pids)[chat], now.isSharedServer, now.ownPID == nil,
                  end(old, pids) == .sharedServer, signedOut().isEmpty, alive(server) else {
                fail("no server may have Exit: \(chats(pids).values.map { $0.plainLine() })")
            }
        }
        guard let own = chats([alone])[f], own.ownPID == alone, own.processText == "pid \(alone)",
              end(own, [alone]) == .exited, signedOut().isEmpty, !alive(alone), alive(named), alive(full) else {
            fail("a chat with a process of its own must keep Exit")
        }

        // Close all: the chat with a process of its own ends, then `agy server stop` ends the server with the chat that
        // had no window, which agent-mail signs out. The stand-in for agy notes its arguments and ends the server.
        let j = "66666666-aaaa-4aaa-8aaa-666666666666"
        let server = try start("/bin/cat"), single = try start("/bin/cat", out: try lock(j)), asked = home.root.appendingPathComponent("asked")
        try Data(#"{"pid":\#(server)}"#.utf8).write(to: home.sharedServerURL)
        let agy = home.root.appendingPathComponent("agy")
        try "#!/bin/sh\necho \"$*\" >> '\(asked.path)'\nkill \(server)\n".write(to: agy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agy.path)
        let everyone = [GeminiSession(environment: .antigravity, sessionId: j, pid: single, status: .idle),
                        GeminiSession(environment: .antigravity, sessionId: a, pid: server, status: .working, isSharedServer: true)]
        let kept = AgySessionExit.endAll([everyone[1]], home: home, agyPIDs: [server, single], mail: mail, agy: nil, wait: 0.2)
        // agent-mail signed the chat out, but it goes on at the server.
        guard kept == .init(closed: 0, total: 1, server: .stillRunning), !kept.isComplete, signedOut() == ["@neon-a"], alive(server), alive(single) else {
            fail("a chat on a server that runs on is not closed: \(kept)")
        }
        // An agy that refuses is an answer: nobody waits for the server then.
        let refusing = home.root.appendingPathComponent("refusing"), asking = Date()
        try "#!/bin/sh\nexit 1\n".write(to: refusing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: refusing.path)
        let refused = AgySessionExit.endAll([], home: home, agyPIDs: [server], mail: mail, agy: refusing.path, wait: 30)
        guard refused.server == .stillRunning, alive(server), Date().timeIntervalSince(asking) < 20 else { fail("a refused stop must be said at once: \(refused)") }
        _ = signedOut()
        // Another server is not stopped, so its chat is not closed.
        let elsewhere = GeminiSession(environment: .antigravity, sessionId: c, pid: named, status: .idle, isSharedServer: true)
        let all = AgySessionExit.endAll(everyone + [elsewhere], home: home, agyPIDs: [server, single, named], mail: mail, agy: agy.path)
        guard all == .init(closed: 2, total: 3, server: .stopped), !alive(server), !alive(single), alive(named), signedOut() == ["@neon-a"],
              (try? String(contentsOf: asked, encoding: .utf8)) == "server stop\n",
              AgySessionExit.endAll([], home: home, agyPIDs: [named], mail: mail, agy: agy.path).server == .none else {
            fail("Close all must end every chat and the server that the file names, and no other: \(all)")
        }
        GeminiSessionStore.clearCaches()
    } catch {
        fail("agy windows fixture error: \(error)")
    }
}

private func checkAgySessionExit() {
    let standalone = GeminiSession(
        environment: .antigravity, sessionId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        pid: 99_999, status: .idle, cwd: "/Users/example/it's here"
    )
    let shared = GeminiSession(
        environment: .antigravity, sessionId: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
        pid: getpid(), status: .working, cwd: "/Users/example/repo", isSharedServer: true, isDetached: true
    )
    let noCwd = GeminiSession(
        environment: .antigravity, sessionId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
        pid: 99_998, status: .idle
    )
    guard AgySessionExit.resumeCommand(standalone) == #"cd '/Users/example/it'\''s here' && agy --resume 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'"#,
          AgySessionExit.resumeCommand(shared) == #"cd '/Users/example/repo' && agy --server --resume 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'"#,
          AgySessionExit.resumeCommand(shared, serverStopped: true) == "cd '/Users/example/repo' && agy --resume '\(shared.sessionId)'",
          AgySessionExit.resumeCommand(noCwd) == #"agy --resume 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'"# else {
        fail("AgySessionExit.resumeCommand mismatch: \(AgySessionExit.resumeCommand(standalone))")
    }
    for (window, detached) in [(6, true), (5, false)] as [(Int32, Bool)] {
        let chat = GeminiSession(environment: .antigravity, sessionId: "a", pid: 5, status: .idle,
                                 isSharedServer: true, isDetached: detached, windowPID: window)
        guard chat.ownPID == nil else { fail("a detached chat has no window, and the server is nobody's window") }
    }
    let emptyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-agy-exit-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: emptyRoot) }
    guard AgySessionExit.end(standalone, home: GeminiHome(root: emptyRoot)) == .notRunning else {
        fail("AgySessionExit.end must return .notRunning when PID does not hold the conversation lock")
    }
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
          !GeminiSessionParser.isNeonModel("gemini-4-carbon-high"),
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

    func neon(calls: Int = 0, last: Int? = nil, average: Int? = nil, model: String = "gemini-4-neon-xhigh") -> GeminiSession {
        GeminiSession(environment: .antigravity, sessionId: "example", model: model, status: .idle,
                      recentCalls: calls, lastContext: last, averageContext: average)
    }
    // The three chats of 2026-12-26 that Vitals showed at 11, 16 and 29 %, and one just before it is compacted.
    let shown = [(113_000, "113k (22%) ctx"), (164_000, "164k (32%) ctx"), (282_000, "282k (55%) ctx"), (550_000, "550k (107%) ctx")]
    for (tokens, text) in shown where neon(last: tokens).shortBurn != text {
        fail("agy's context is not measured against its compaction: \(neon(last: tokens).shortBurn) instead of \(text)")
    }
    let texts = [neon(calls: 2, average: 256_000), neon(calls: 9, last: 246_000, average: 180_000), neon(calls: 2), neon(),
                 // Nobody saw this one compact, so there is no 100 %.
                 neon(last: 434_000, model: "gemini-4-helium-high")].map(\.shortBurn)
    guard texts == ["×2 · 256k (50%) ctx", "×9 · 246k (48%) ctx", "×2", "", "434k ctx"] else {
        fail("agy's calls and context read \(texts)")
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
          missed.requests == 5, missed.misses == 1,
          missed.compactions == 0, !missed.lastRequestMissed,
          missed.lastMissAt == GeminiSessionParser.parseTimestamp("2026-12-04T09:58:30Z"),
          missed.lastRequestAt == GeminiSessionParser.parseTimestamp("2026-12-04T09:59:30Z"),
          missed.recacheTokens == 20_900 else {
        fail("agy cache misses mismatch: \(String(describing: GeminiSessionParser.parseAgyTranscript(missLog, now: now).cache))")
    }

    // Auto-compaction (`CHECKPOINT`) and model switches reset the prompt by design and must not
    // be counted as implicit-cache eviction misses.
    let compactLog = """
    {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:50:00Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":445000}
    {"step_index":2,"type":"CHECKPOINT","status":"DONE","created_at":"2026-12-04T09:51:00Z","input_tokens":20000,"cache_read_tokens":450000}
    {"step_index":3,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:51:30Z","model":"gemini-4-neon-xhigh","input_tokens":28000,"cache_read_tokens":0}
    {"step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:52:00Z","model":"gemini-helium-low","input_tokens":30000,"cache_read_tokens":0}
    {"step_index":5,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:53:00Z","model":"gemini-helium-low","input_tokens":32000,"cache_read_tokens":0}
    """
    guard let compacted = GeminiSessionParser.parseAgyTranscript(compactLog, now: now).cache,
          compacted.compactions == 1, compacted.misses == 1, compacted.lastRequestMissed,
          compacted.lastMissAt == GeminiSessionParser.parseTimestamp("2026-12-04T09:53:00Z") else {
        fail("CHECKPOINT / model-switch / eviction miss separation failed: \(String(describing: GeminiSessionParser.parseAgyTranscript(compactLog, now: now).cache))")
    }
    // Until the first answer after a compaction the size before it is no longer shown, as it stood for minutes.
    let lines = compactLog.split(separator: "\n").map(String.init)
    let justCompacted = GeminiSessionParser.parseAgyTranscript(lines[0...1].joined(separator: "\n"), now: now)
    let answered = GeminiSessionParser.parseAgyTranscript(lines[0...2].joined(separator: "\n"), now: now)
    let compactedChat = GeminiSession(environment: .antigravity, sessionId: "example", model: "gemini-4-neon-xhigh", status: .idle,
                                      lastContext: justCompacted.lastContext, averageContext: justCompacted.averageContext, cache: justCompacted.cache)
    guard justCompacted.lastContext == nil, compactedChat.contextText == "compacted", answered.lastContext == 28_000 else {
        fail("after a compaction the chat reads \(compactedChat.contextText), then \(String(describing: answered.lastContext))")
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
    // The turn ended while a subagent still works: they go on by themselves, unless they ask something first.
    let waitingLog = askingLog.replacingOccurrences(of: "Should I push this commit?", with: "Waiting for the last subagent.")
    let waitingStates = [(waitingLog, true), (waitingLog, false), (askingLog, true)].map { log, runs in
        GeminiSessionParser.parseAgyTranscriptBody(log).facts(now: now, waitsForOwnWork: runs)
    }
    guard waitingStates.map(\.status) == [.working, .idle, .idle], waitingStates.map(\.asksUser) == [false, false, true] else {
        fail("an agy chat that waits for its subagents reads \(waitingStates.map(\.status))")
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
              agy.shortBurn == "×1 · 50k (10%) ctx",
              let agyCache = agy.cache, agyCache.requests == 1, abs(agyCache.hitRatio - 0.9) < 0.0001,
              agyCache.misses == 0 else {
            fail("end-to-end agy discovery mismatch: \(cliOnly.sessions)")
        }

        // Only a file that a running agy has open is asked for its lock, however many old ones there are.
        // One that is open and not locked is no conversation either.
        for old in 0..<50 { try Data().write(to: gHome.presenceDirectory.appendingPathComponent("old-\(old).lock")) }
        let staleFD = Darwin.open(staleLock.path, O_RDONLY | O_CLOEXEC)
        var asked: [String] = []
        let few = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            isLockHeld: { asked.append($0.lastPathComponent); return GeminiSessionStore.fileIsFlocked($0) },
            lostTerminal: { _ in false }
        )
        close(staleFD)
        guard staleFD >= 0, few.sessions == cliOnly.sessions,
              asked.sorted() == [liveLock, staleLock, childLock].map(\.lastPathComponent).sorted() else {
            fail("agy lock files: asked \(asked), found \(few.sessions)")
        }
        guard GeminiSessionStore.load(home: gHome, browsers: [browser], agyPIDs: [], runningProcessNames: [], now: now).sessions.isEmpty else {
            fail("a conversation without a running agy")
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

        // A transcript above the 4 MiB of a first reading is read on as well, also across a line that
        // arrives in two halves. One that is written anew at a greater length is read from its tail.
        let growing = gHome.transcriptURL(for: liveID)
        let small = try Data(contentsOf: growing)
        func step(_ minute: Int, _ cached: Int, _ content: String) -> String {
            #"{"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:\#(minute):00Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":\#(cached),"content":"\#(content)"}"# + "\n"
        }
        let filler = #"{"type":"SYSTEM_MESSAGE","content":""# + String(repeating: "x", count: 1_000) + "\"}\n"
        try Data((String(repeating: filler, count: 5_000) + step(50, 45_000, "Done.")).utf8).write(to: growing)
        let cut = step(52, 50_000, "Half a line").utf8.count / 2
        let halves = (Data(step(52, 50_000, "Half a line").utf8.prefix(cut)), Data(step(52, 50_000, "Half a line").utf8.dropFirst(cut)))
        func read() -> [GeminiSession] {
            GeminiSessionStore.load(home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
                                    lostTerminal: { _ in false }).sessions
        }
        _ = read()
        let anew = Data((String(repeating: filler, count: 5_100) + step(58, 60_000, "Written anew?")).utf8)
        for (name, more, readsOn) in [("a line", Data(step(51, 50_000, "Next.").utf8), true), ("half a line", halves.0, true),
                                      ("its other half", halves.1 + Data(step(53, 55_000, "All done?").utf8), true), ("a new text", anew, false)] {
            let before = GeminiSessionStore.incrementalTranscriptReads.withLock { $0 }
            let writer = try FileHandle(forUpdating: growing)
            if readsOn { try writer.seekToEnd() }
            try writer.write(contentsOf: more)
            try writer.close()
            let warm = read()
            let readOn = GeminiSessionStore.incrementalTranscriptReads.withLock { $0 } - before
            GeminiSessionStore.clearCaches()
            let fresh = read()
            guard warm == fresh, readOn == (readsOn ? 1 : 0) else {
                fail("a long agy transcript after \(name): read on \(readOn) times, \(warm), a fresh reading says \(fresh)")
            }
        }
        try small.write(to: growing)
        GeminiSessionStore.clearCaches()

        // Transcripts larger than the 4 MiB initial tail window must still parse appended lines incrementally.
        let largeURL = gHome.transcriptURL(for: liveID)
        let fillerLine = #"{"step_index":0,"type":"GENERIC","status":"DONE","created_at":"2026-12-04T09:50:00Z","padding":""#
            + String(repeating: "x", count: 8_192) + "\"}\n"
        var largeBody = Data()
        largeBody.reserveCapacity(4_400_000)
        for _ in 0..<520 { largeBody.append(contentsOf: fillerLine.utf8) }
        largeBody.append(contentsOf: (#"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:58:00Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":45000,"tool_calls":[{"name":"read_file"}]}"# + "\n").utf8)
        try largeBody.write(to: largeURL, options: .atomic)
        let largeBefore = GeminiSessionStore.incrementalTranscriptReads.withLock { $0 }
        _ = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            lostTerminal: { _ in false }
        )
        let largeHandle = try FileHandle(forUpdating: largeURL)
        defer { try? largeHandle.close() }
        try largeHandle.seekToEnd()
        try largeHandle.write(contentsOf: Data(appendedLine.utf8))
        try largeHandle.synchronize()
        let largeInc = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            lostTerminal: { _ in false }
        )
        let largeAfter = GeminiSessionStore.incrementalTranscriptReads.withLock { $0 }
        GeminiSessionStore.clearCaches()
        let largeCold = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now,
            lostTerminal: { _ in false }
        )
        guard largeAfter == largeBefore + 1,
              largeInc.sessions == largeCold.sessions,
              largeInc.sessions.first?.recentCalls == 2,
              largeInc.sessions.first?.asksUser == true else {
            fail("large (>4 MiB) incremental agy transcript read mismatch: count \(largeBefore)->\(largeAfter)")
        }

        // Fast top-level JSON scanner edge cases: escaped quotes/newlines, nested fake keys inside content,
        // huge GENERIC payload, duplicate keys, truncated trailing line, and non-integer fallback numbers.
        let scannerLines = [
            #"{"step_index":1,"type":"GENERIC","status":"DONE","created_at":"2026-12-04T09:51:00Z","content":"fake \"type\":\"PLANNER_RESPONSE\" \"input_tokens\":999999 "# + String(repeating: "z", count: 10_000) + #""}"#,
            #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:52:00Z","model":"gemini-4-neon-xhigh","input_tokens":1000,"cache_read_tokens":9000,"tool_calls":[{"name":"run_command","args":{"cmd":"echo \"hi\""}}],"content":"Not a question?"}"#,
            #"{"step_index":3,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:53:00Z","model":"gemini-4-neon-xhigh","input_tokens":1200,"cache_read_tokens":10800,"content":"Line 1\nShould we \"ship\" now?"}"#,
            #"{"step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:54:00Z","input_tokens":500,"truncated"#
        ].joined(separator: "\n") + "\n"
        let scannedFacts = GeminiSessionParser.parseAgyTranscript(scannerLines, now: now)
        guard scannedFacts.status == .idle,
              scannedFacts.asksUser == true,
              scannedFacts.recentCalls == 2,
              scannedFacts.lastContext == 12_000,
              scannedFacts.cache?.requests == 2,
              scannedFacts.model == "gemini-4-neon-xhigh" else {
            fail("fast agy line scanner edge-case mismatch: \(scannedFacts)")
        }

        // Shared local CLI server: locked sessions owned by the server PID are tagged isSharedServer,
        // and detached running or agent-mail-tracked conversations stay visible without a presence flock.
        let detachedRunID = "44444444-4444-4444-8444-444444444444"
        let detachedIdleID = "55555555-5555-4555-8555-555555555555"
        let ancientStuckID = "66666666-6666-4666-8666-666666666666"
        try fm.createDirectory(at: gHome.daemonDirectory, withIntermediateDirectories: true)
        let serverStarted = now.addingTimeInterval(-600)
        let serverJSON = """
        {"schemaVersion":1,"protocolVersion":1,"pid":\(pid),"port":50555,"csrfToken":"tok","startedAt":\(Int(serverStarted.timeIntervalSince1970)),"version":"1.6.3","mode":"local"}
        """
        try Data(serverJSON.utf8).write(to: gHome.sharedServerURL)
        try Data().write(to: gHome.presenceDirectory.appendingPathComponent("\(detachedIdleID).lock"))
        let detRunDir = gHome.transcriptURL(for: detachedRunID).deletingLastPathComponent()
        try fm.createDirectory(at: detRunDir, withIntermediateDirectories: true)
        try (#"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:59:00Z","model":"gemini-4-neon-xhigh","input_tokens":5000,"cache_read_tokens":45000,"tool_calls":[{"name":"read_file"}]}"# + "\n")
            .write(to: gHome.transcriptURL(for: detachedRunID), atomically: true, encoding: .utf8)
        let detIdleDir = gHome.transcriptURL(for: detachedIdleID).deletingLastPathComponent()
        try fm.createDirectory(at: detIdleDir, withIntermediateDirectories: true)
        try (#"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T09:55:00Z","model":"gemini-4-neon-xhigh","input_tokens":2000,"cache_read_tokens":18000,"content":"Finished."}"# + "\n")
            .write(to: gHome.transcriptURL(for: detachedIdleID), atomically: true, encoding: .utf8)

        var db2: OpaquePointer?
        guard sqlite3_open(gHome.summariesDatabaseURL.path, &db2) == SQLITE_OK, let db2 else {
            fail("could not reopen fixture conversation_summaries.db")
        }
        let sharedRows = """
            INSERT INTO conversation_summaries VALUES
                ('\(detachedRunID)', 'Detached working', 'CASCADE_RUN_STATUS_RUNNING', '["file:///Users/example/repo"]', '2026-12-04 09:59:00+00:00', '', 0, 0),
                ('\(detachedIdleID)', 'Detached idle', 'CASCADE_RUN_STATUS_IDLE', '["file:///Users/example/repo"]', '2026-12-04 09:55:00+00:00', '', 0, 0),
                ('\(ancientStuckID)', 'Ancient stuck', 'CASCADE_RUN_STATUS_RUNNING', '["file:///Users/example/repo"]', '2026-12-01 00:00:00+00:00', '', 0, 0);
            PRAGMA wal_checkpoint(TRUNCATE);
            """
        guard sqlite3_exec(db2, sharedRows, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db2)
            fail("could not insert shared-server rows into fixture DB")
        }
        sqlite3_close(db2)

        let sharedSnap = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"],
            detachedSharedIDs: [detachedIdleID], now: now, lostTerminal: { _ in true }
        )
        let byID = Dictionary(uniqueKeysWithValues: sharedSnap.sessions.map { ($0.sessionId, $0) })
        guard byID.count == 3,
              byID[ancientStuckID] == nil,
              let attached = byID[liveID], attached.isSharedServer, !attached.isDetached, !attached.terminalClosed,
              let detRun = byID[detachedRunID], detRun.isSharedServer, detRun.isDetached, detRun.status == .working, !detRun.terminalClosed,
              let detIdle = byID[detachedIdleID], detIdle.isSharedServer, detIdle.isDetached, detIdle.status == .idle, !detIdle.terminalClosed else {
            fail("shared-server discovery mismatch: \(sharedSnap.sessions)")
        }

        // agy calls a chat idle between two turns and says in a column of its own that a subagent of it still works.
        var db3: OpaquePointer?
        guard sqlite3_open(gHome.summariesDatabaseURL.path, &db3) == SQLITE_OK,
              sqlite3_exec(db3, """
                  ALTER TABLE conversation_summaries ADD not_fully_idle INTEGER DEFAULT 0;
                  UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', not_fully_idle = 1
                  WHERE conversation_id IN ('\(detachedIdleID)', '\(childID)');
                  """, nil, nil, nil) == SQLITE_OK, sqlite3_close(db3) == SQLITE_OK else {
            fail("could not say in the fixture that subagents work")
        }
        let waiting = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"], now: now, lostTerminal: { _ in true }
        ).sessions
        guard waiting.first(where: { $0.sessionId == detachedIdleID })?.status == .working,
              waiting.first(where: { $0.sessionId == liveID })?.subagents.map(\.status) == ["working"] else {
            fail("a chat that waits for its subagents is called done: \(waiting)")
        }

        // Stopping the shared server drops detached conversations immediately.
        try fm.removeItem(at: gHome.sharedServerURL)
        let afterStop = GeminiSessionStore.load(
            home: gHome, browsers: [browser], agyPIDs: [pid], runningProcessNames: ["agy"],
            detachedSharedIDs: [detachedIdleID], now: now, lostTerminal: { _ in false }
        )
        guard afterStop.sessions.map(\.sessionId) == [liveID],
              afterStop.sessions.first?.isSharedServer == false else {
            fail("stopping shared server did not clear detached sessions: \(afterStop.sessions)")
        }
        GeminiSessionStore.clearCaches()
    } catch {
        fail("gemini session store fixture error: \(error)")
    }
}
