import AppKit
import SQLite3
import VitalsClaude
import VitalsKernel

@MainActor
enum AgentMailPanelChecks {
    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("agent-mail-fixture")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        args = sys.argv[1:]
        root = pathlib.Path(__file__).parent
        if args == ["list", "--json", "--snapshot"]:
            out = [dict(name=n, label=n.upper(), harness="claude", session=n, cwd="/work", live=n!="idle")
                   for n in ("first","second","idle","human")]
            if (root/"instruction-mode").exists():
                for name, kind, session in [
                    ("claude-code","claude","10000000-0000-0000-0000-000000000001"),
                    ("desktop","app","sample-chat"),
                    ("queue-one","codex","10000000-0000-0000-0000-000000000002"),
                    ("queue-two","codex","10000000-0000-0000-0000-000000000003"),
                    ("malformed","codex","invalid")]:
                    out.append(dict(name=name, label=name, harness=kind, session=session, cwd="/work", live=True))
        elif args == ["--human", "read", "--retain-replies"]:
            out = [{"from":"first","text":"Verify this result","reply_id":"request"}]
        elif args[:2] in (["--human","all"],["--human","send"],["--human","reply"]):
            assert sys.stdin.read() == "Test body"
            with (root/"sends").open("a") as f: f.write(json.dumps(args)+"\n")
            if args[-1] == "@second" and not (root/"retry").exists():
                print("fixture recipient became unavailable",file=sys.stderr)
                sys.exit(1)
            peers = ["first","second"] if args[1]=="all" else ["first" if args[1]=="reply" else args[-1].lstrip("@")]
            out = {"acceptedByLocalInbox":peers}
            if args[1]=="reply": out["inReplyTo"]=args[-1]
        else:
            sys.exit(2)
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let codex = directory.appendingPathComponent("codex-fixture")
        try #"""
        #!/usr/bin/python3
        import pathlib, sys, json
        root = pathlib.Path(__file__).parent
        args = sys.argv[1:]
        assert sys.stdin.read() == ""
        with (root/"queues").open("a") as f: f.write(json.dumps(args)+"\n")
        if args[2].endswith("3") and not (root/"queue-retry").exists():
            sys.exit("synthetic queue failure")
        """#.write(to: codex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
        let home = ClaudeHome(root: directory.appendingPathComponent("claude"))
        let model = AgentQuestionChecks.model(client: AgentMailClient(executable: executable), directory: directory,
                                   database: MailDatabase(url: directory.appendingPathComponent("mail.sqlite")),
                                   codex: codex, claudeHome: home)
        let panel = AgentMailPanel(model: model)
        guard panel.canBecomeKey, panel.contentView != nil else { throw CommandError.failure("Mail panel cannot accept input.") }
        model.refreshRoster()
        try wait { !model.listing }
        guard model.working.map(\.name) == ["first", "second"] else { throw CommandError.failure("Unexpected selectable addresses.") }
        model.draft = "Test body"
        model.selection = ["first", "second"]
        model.requestReply = true
        model.send()
        try wait { !model.sending }
        guard model.selection == ["second"], model.draft == "Test body",
              model.delivery?.contains("@first") == true, model.delivery?.contains("unavailable") == true else {
            throw CommandError.failure("Partial delivery lost the draft or retained an already accepted recipient.")
        }
        try Data().write(to: directory.appendingPathComponent("retry"))
        model.send()
        try wait { !model.sending }
        model.toAll = true
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        model.readInbox()
        try wait { !model.reading }
        model.readInbox()
        try wait { !model.reading }
        guard model.inbox.count == 1 else { throw CommandError.failure("Tracked request duplicated on refresh.") }
        model.beginReply(model.inbox[0])
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        let lines = try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8)
            .split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        guard lines == [
            ["--human", "send", "--request-reply", "--", "@first"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "all", "--request-reply"],
            ["--human", "reply", "--", "request"]
        ], model.inbox[0].answered, model.replyingTo == nil, model.draft.isEmpty else {
            throw CommandError.failure("Unexpected send, broadcast or reply behavior.")
        }
        // A live pid paired with synthetic registry data verifies the exact
        // session link. No real session metadata or executable is consulted.
        let pid = ProcessInfo.processInfo.processIdentifier
        let record: [String: Any] = ["sessionId": "10000000-0000-0000-0000-000000000001",
                                     "pid": pid, "cwd": "/work", "startedAt": Date().timeIntervalSince1970.rounded() * 1000,
                                     "remoteControlUrl": "https://claude.ai/code/session_fixture"]
        try FileManager.default.createDirectory(at: home.sessionsDirectory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: record).write(to: home.sessionsDirectory.appendingPathComponent("\(pid).json"))
        try Data().write(to: directory.appendingPathComponent("instruction-mode"))
        model.refreshRoster()
        try wait { !model.listing }
        model.mode = .instruction
        model.toAll = true
        model.showChatRoutes()
        guard model.routes.count == 4, model.draft.isEmpty, !model.canSend,
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("queues").path) else {
            throw CommandError.failure("Looking up chats required a draft or queued an instruction.")
        }
        let text = "-option 'quoted' $(fixture) 📡\nsecond line"
        model.draft = text
        model.send()
        model.send()
        try wait { !model.sending }
        guard model.delivery?.contains("next turn") == true, model.delivery?.contains("Steer") == true,
              model.delivery?.contains("invalid Codex thread") == true,
              model.delivery?.contains("synthetic queue failure") == true,
              model.draft == text, !model.toAll, !model.selection.contains("queue-one"),
              model.selection.contains("queue-two"), model.routes.count == 4,
              model.routes.first(where: { $0.name == "claude-code" })?.url?.absoluteString == "https://claude.ai/code/session_fixture",
              model.routes.first(where: { $0.name == "first" })?.url?.absoluteString == "https://claude.ai/code",
              model.routes.first(where: { $0.name == "first" })?.guidance.contains("/remote-control") == true,
              model.routes.first(where: { $0.name == "desktop" })?.guidance.contains("Claude.app") == true,
              AgentInstructionRoute.remoteURL("https://claude.ai.evil.test/code/session_x") == nil
        else { throw CommandError.failure("Mixed instruction routing or partial failure feedback changed.") }
        try Data().write(to: directory.appendingPathComponent("queue-retry"))
        model.send()
        try wait { !model.sending }
        let attempts = try String(contentsOf: directory.appendingPathComponent("queues"), encoding: .utf8)
            .split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        let threads = ["2", "3", "3"].map { "10000000-0000-0000-0000-00000000000" + $0 }
        guard attempts == threads.map({ ["queue", "--thread", $0, "--message=" + text] }),
              try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8).split(separator: "\n").count == lines.count
        else { throw CommandError.failure("Instruction retry changed argv, repeated a success or sent peer mail.") }
        model.beginReply(model.inbox[0])
        guard model.mode == .mail, model.draft.isEmpty else { throw CommandError.failure("Peer reply entered instruction mode.") }
        panel.close()
        try checkObservation(in: directory)
        try AgentQuestionChecks.run(directory: directory)
        try IdleAdviceChecks.run(directory: directory)
    }

    private static func checkObservation(in directory: URL) throws {
        let executable = directory.appendingPathComponent("observer-fixture")
        let db = directory.appendingPathComponent("state/mail.sqlite")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sqlite3, sys, time
        root = pathlib.Path(__file__).parent
        file = root / "state/mail.sqlite"
        args = sys.argv[1:]
        with (root/"calls").open("a") as f: f.write(json.dumps(args)+"\n")
        assert args in (["list","--json","--snapshot"], ["--human","read","--retain-replies"])
        out = []
        if file.exists():
            with sqlite3.connect(file) as conn:
                if args[0] == "list":
                    out = [dict(name=n,label=n,harness="app",session=n,live=bool(active and until>time.time()),cwd="/work")
                           for n, active, until in conn.execute("SELECT name,active,until FROM peers ORDER BY name")]
                else:
                    conn.execute("UPDATE peers SET heartbeat=heartbeat+1")
                    for n, sender, body, tag, reply in conn.execute(
                        "SELECT n,sender,body,tag,reply_to FROM mail WHERE recipient='human:local' ORDER BY seen,n"
                    ).fetchall():
                        msg = {"from":sender, "text":body}
                        if reply:
                            msg["reply_id"] = tag
                            conn.execute("UPDATE mail SET seen=1 WHERE n=?", (n,))
                        else:
                            conn.execute("DELETE FROM mail WHERE n=?", (n,))
                        out.append(msg)
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let model = AgentQuestionChecks.model(client: AgentMailClient(executable: executable), directory: directory, database: MailDatabase(url: db),
                                   codex: directory.appendingPathComponent("codex-fixture"), claudeHome: ClaudeHome(root: directory))
        let log = directory.appendingPathComponent("calls")
        func calls() -> Int { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count }
        func settle() throws {
            let until = Date().addingTimeInterval(0.45)
            try wait { Date() >= until }
        }
        func execute(_ path: URL, _ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(path.path, &connection) == SQLITE_OK else { throw CommandError.failure("Fixture open failed.") }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Fixture SQL failed: " + String(cString: sqlite3_errmsg(connection)))
            }
        }
        let schema = """
            CREATE TABLE peers(id TEXT, name TEXT, label TEXT, cwd TEXT, active, until, heartbeat INTEGER);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, sender TEXT, body TEXT, tag TEXT, reply_to TEXT, seen, timestamp);
            INSERT INTO peers VALUES('app:a','original','sample','/work',1,4000000000,0);
            """
        model.setMenuOpen(true)
        defer { model.setMenuOpen(false); model.setPanelOpen(false) }
        try wait { calls() >= 2 && !model.reading && !model.listing }
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute(db, schema + """
            WITH RECURSIVE records(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM records WHERE i<14)
            INSERT INTO mail SELECT i,'human:local','sample','text-'||i,'t-'||i,
              CASE WHEN i<=10 THEN 'sender-id' END,i<=6,strftime('%s','now')+0 FROM records;
            """)
        try wait { model.inbox.count == 14 && model.peers.first?.name == "original" && !model.reading }
        guard Set(model.inbox.map { $0.message.text }).count == 14 else { throw CommandError.failure("Lost or duplicated a batch.") }

        model.setPanelOpen(true)
        model.setMenuOpen(false)
        try settle()
        let baseline = calls()
        try execute(db, "UPDATE peers SET heartbeat=heartbeat+1")
        try settle()
        guard calls() == baseline, model.inbox.count == 14 else {
            throw CommandError.failure("Heartbeat or inbox consumption launched helpers or duplicated pending requests.")
        }

        // First shorten the distant lease, then renew it while it is still live.
        // From the renewal through expiry there are no database writes.
        let originalExpiry = Date().addingTimeInterval(1.6)
        try execute(db, "UPDATE peers SET until=\(originalExpiry.timeIntervalSince1970)")
        try settle()
        let renewedExpiry = originalExpiry.addingTimeInterval(1.5)
        try execute(db, "UPDATE peers SET until=\(renewedExpiry.timeIntervalSince1970)")
        try wait { Date() >= originalExpiry.addingTimeInterval(0.2) }
        guard model.working.map(\.name) == ["original"], calls() == baseline else {
            throw CommandError.failure("Renewal of a live peer caused a helper call or an early disappearance.")
        }
        try wait { model.working.isEmpty && !model.listing }
        guard Date() >= renewedExpiry, calls() == baseline + 1, model.peers.first?.live == false else {
            throw CommandError.failure("Quiet lease expiry did not trigger one passive roster refresh.")
        }

        let replacement = directory.appendingPathComponent("replacement.sqlite")
        try execute(replacement, schema + "UPDATE peers SET name='replacement';")
        _ = try FileManager.default.replaceItemAt(db, withItemAt: replacement)
        try wait { model.peers.first?.name == "replacement" }
        try execute(db, """
            INSERT INTO mail VALUES(15,'human:local','sample','after replace','new-tag',NULL,0,strftime('%s','now')+0)
            """)
        try wait { model.inbox.last?.message.text == "after replace" && !model.reading }
        // Hold the writer open so the committed changes stay in the WAL.
        var writer: OpaquePointer?
        defer { sqlite3_close(writer) }
        guard sqlite3_open(db.path, &writer) == SQLITE_OK,
              sqlite3_exec(writer, "PRAGMA journal_mode=WAL", nil, nil, nil) == SQLITE_OK else {
            throw CommandError.failure("Could not start WAL fixture.")
        }
        try execute(db, "UPDATE peers SET name='wal'")
        try wait { model.peers.first?.name == "wal" && !model.listing }
        let closingExpiry = Date().addingTimeInterval(1.2)
        try execute(db, "UPDATE peers SET name='second-wal', until=\(closingExpiry.timeIntervalSince1970)")
        try wait { model.peers.first?.name == "second-wal" && !model.listing }
        model.setPanelOpen(false)
        try settle()
        let stopped = calls()
        try execute(db, "UPDATE peers SET name='closed'")
        try wait { Date() >= closingExpiry.addingTimeInterval(0.3) }
        guard calls() == stopped else { throw CommandError.failure("Mail observer outlived both surfaces.") }
    }

    private static func wait(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(6)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03)) }
        if !done() { throw CommandError.failure("Mail panel fixture timed out.") }
    }
}
