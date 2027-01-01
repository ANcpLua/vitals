import Foundation
import SQLite3
import VitalsClaude
import VitalsCore
import VitalsKernel
import VitalsMail

/// The list of agents behind the menu, **Agents** and the checklists, on an invented agent-mail; the mark of the last
/// key; and what an agent's question costs to find.
@MainActor
enum AgentRosterChecks {
    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-roster-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try checkWorkingSubagents()
        try checkTypingMark(in: directory)
        try checkObservation(in: directory)
        try checkBridgeObservation(in: directory)
        try AgentQuestionChecks.run(directory: directory)
    }

    private static func roster(_ executable: URL, _ database: URL, _ directory: URL, pause: Duration = ScanPace.burst) -> AgentRoster {
        let client = AgentMailClient(executable: executable)
        return AgentRoster(client: client, database: MailDatabase(url: database), questions: AgentQuestionsModel(
            client: client, storage: directory.appendingPathComponent("polls-\(UUID().uuidString).json"),
            projects: directory.appendingPathComponent("projects")), pause: pause)
    }

    /// The small line of a card counts the subagents while one works, before the title, and without the sign for given work.
    /// A helper's line has the number right behind the name.
    private static func checkWorkingSubagents() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let chats = (1...4).map { ClaudeSession(pid: $0, sessionId: "s\($0)", name: "Sort the files", status: .busy, cwd: "/example", startedAt: now, updatedAt: now, version: nil) }
        let quiet = now.addingTimeInterval(-601)
        let helpers = ["working", "working", "idle", "stopped"].enumerated().map {
            SubagentTranscript(id: "h\($0)", label: "x", parentSessionId: "a", path: "/example/h\($0).jsonl", status: $1)
        }
        let model = ClaudeSectionModel(
            telemetry: ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .unavailable, label: "x", detail: ""), usage: .unavailable("x"), capturedAt: now),
            sessions: ClaudeSessionsSnapshot(sessions: chats, capturedAt: now), now: now,
            caches: [1: SessionCache(main: nil, unfinished: Array(repeating: now, count: 12) + [quiet]), 2: SessionCache(main: nil, unfinished: [now]),
                     3: SessionCache(main: nil, unfinished: [quiet]), 4: SessionCache(main: nil, unfinished: [now, now, now])],
            gemini: [GeminiSession(environment: .antigravity, sessionId: "a", pid: 90, title: "Sort the files", status: .working, subagents: helpers)],
            peers: [AgentMailPeer(name: "claude-example-4", label: "x", harness: "claude", session: "s4", live: true, cwd: "/example",
                                  address: "localWorker-04", chain: ["@river", "@localWorker-04"])])
        let lines = Set(model.rows.map { row in
            let line = model.place(row).isHelper ? model.helperSubtitle(row, below: nil) : model.cardSubtitle(row)
            return "\(row.session?.pid ?? 90): \(line ?? "")"
        })
        guard lines == ["1: 12 subagents working · Sort the files", "2: 1 subagent working · Sort the files", "3: Sort the files",
                        "4: 3 subagents · for @river · Sort the files", "90: 2 subagents working · Sort the files"] else {
            throw CommandError.failure("The agents count their subagents like this: \(lines.sorted()).")
        }
    }

    /// The mark of the last key moves every two seconds at most.
    private static func checkTypingMark(in directory: URL) throws {
        let mark = TypingMark(url: directory.appendingPathComponent("typing/last-key"))
        let watch = TypingWatch(mark: mark)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        func marked(_ seconds: TimeInterval) -> Bool {
            mark.last.map { abs($0.timeIntervalSince(first) - seconds) < 0.001 } == true
        }
        watch.keyWentDown(at: first)
        guard marked(0) else { throw CommandError.failure("A key left no mark.") }
        watch.keyWentDown(at: first.addingTimeInterval(1.9))
        guard marked(0) else { throw CommandError.failure("Two keys within two seconds wrote the mark twice.") }
        watch.keyWentDown(at: first.addingTimeInterval(2))
        guard marked(2) else { throw CommandError.failure("A later key did not move the mark.") }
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
        assert args == ["list","--json","--snapshot"]
        out = []
        if file.exists():
            with sqlite3.connect(file) as conn:
                role = conn.execute("SELECT role FROM names").fetchone()
                out = [dict(name=n,label=n,harness=i.split(":")[0],session=i.split(":")[1],cwd="/work",
                            live=bool(active and until>time.time()),address="local"+role[0]+"-45")
                       for i, n, active, until in conn.execute("SELECT id,name,active,until FROM peers ORDER BY name")]
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let model = roster(executable, db, directory)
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
            CREATE TABLE names(n INTEGER, id TEXT, role TEXT, boss TEXT DEFAULT '', held INTEGER DEFAULT 1);
            INSERT INTO peers VALUES('app:a','original','sample','/work',1,4000000000,0);
            INSERT INTO names(n,id,role) VALUES(45,'app:a','');
            """
        model.setMenuOpen(true)
        defer { model.setMenuOpen(false); model.setAgentsOpen(false); model.setChecklistOpen(false) }
        try wait { calls() >= 1 && !model.listing }
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute(db, schema + """
            WITH RECURSIVE records(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM records WHERE i<14)
            INSERT INTO mail SELECT i,'human:local','sample','text-'||i,'t-'||i,
              CASE WHEN i<=10 THEN 'sender-id' END,i<=6,strftime('%s','now')+0 FROM records;
            """)
        try wait { model.peers.first?.name == "original" && !model.listing }

        model.setAgentsOpen(true)
        model.setMenuOpen(false)
        try settle()
        let baseline = calls()
        try execute(db, "UPDATE peers SET heartbeat=heartbeat+1")
        try settle()
        guard calls() == baseline else {
            throw CommandError.failure("A heartbeat launched helpers.")
        }

        // Turns change who works with every prompt, and a subagent takes a number of its own: neither starts agent-mail.
        try execute(db, "UPDATE peers SET active=0")
        try wait { !model.peers.contains(where: \.live) }
        try execute(db, "UPDATE peers SET active=1")
        try wait { model.peers.filter(\.live).map(\.name) == ["original"] }
        try execute(db, "INSERT INTO names(n,id,role,boss) VALUES(46,'app:a/agent-1','Worker','app:a')")
        try settle()
        guard calls() == baseline else {
            throw CommandError.failure("A turn or a subagent launched agent-mail \(calls() - baseline) times.")
        }
        // A role stands in `names` alone, and only agent-mail knows what the chat is called with it.
        try execute(db, "UPDATE names SET role='Orchestrator' WHERE n=45")
        try wait { model.peers.first?.address == "localOrchestrator-45" && !model.listing }
        guard calls() == baseline + 1, model.peers.first?.live == true else {
            throw CommandError.failure("A new role launched agent-mail \(calls() - baseline) times, not once.")
        }
        let named = calls()

        // First shorten the distant lease, then renew it while it is still live.
        // From the renewal through expiry there are no database writes.
        let originalExpiry = Date().addingTimeInterval(1.6)
        try execute(db, "UPDATE peers SET until=\(originalExpiry.timeIntervalSince1970)")
        try settle()
        let renewedExpiry = originalExpiry.addingTimeInterval(1.5)
        try execute(db, "UPDATE peers SET until=\(renewedExpiry.timeIntervalSince1970)")
        try wait { Date() >= originalExpiry.addingTimeInterval(0.2) }
        guard model.peers.filter(\.live).map(\.name) == ["original"], calls() == named else {
            throw CommandError.failure("Renewal of a live peer caused a helper call or an early disappearance.")
        }
        try wait { !model.peers.contains(where: \.live) }
        guard Date() >= renewedExpiry, calls() == named, model.peers.first?.live == false else {
            throw CommandError.failure("Quiet lease expiry came early or launched agent-mail.")
        }

        let replacement = directory.appendingPathComponent("replacement.sqlite")
        try execute(replacement, schema + "UPDATE peers SET name='replacement';")
        _ = try FileManager.default.replaceItemAt(db, withItemAt: replacement)
        try wait { model.peers.first?.name == "replacement" }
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
        model.setChecklistOpen(true)
        model.setAgentsOpen(false)
        try settle()
        try execute(db, "UPDATE peers SET name='checklist-only'")
        try wait { model.peers.first?.name == "checklist-only" && !model.listing }
        model.setChecklistOpen(false)
        try settle()
        let stopped = calls()
        try execute(db, "UPDATE peers SET name='closed'")
        try wait { Date() >= closingExpiry.addingTimeInterval(0.3) }
        guard calls() == stopped else { throw CommandError.failure("Mail observer outlived all three surfaces.") }

        // At the pace of the app: a new name shows within 3 s, right after another, while turns alone
        // do not run agent-mail each time.
        // So long a pause that within a step only a changed name can be what asks agent-mail.
        let paced = roster(executable, db, directory, pause: .seconds(120))
        try execute(db, "UPDATE peers SET active=1,until=4000000000")
        paced.setAgentsOpen(true)
        defer { paced.setAgentsOpen(false) }
        try wait { !paced.peers.isEmpty && !paced.listing }
        for name in ["localWorker-02", "localWorker-03"] {
            let begun = Date()
            try execute(db, "UPDATE peers SET name='\(name)'")
            try wait { paced.peers.first?.name == name }
            guard Date().timeIntervalSince(begun) < 3 else { throw CommandError.failure("A new name took longer than 3 s to show.") }
        }
        // Many short helpers sign in and out: agent-mail is asked every 2 s at most.
        try settle()
        let beforeCrowd = calls()
        for number in 0..<20 {
            try execute(db, "UPDATE peers SET name='localWorker-\(number + 10)'")
            let until = Date().addingTimeInterval(0.1)
            try wait { Date() >= until }
        }
        guard calls() - beforeCrowd <= 2 else { throw CommandError.failure("20 names in 2 s ran agent-mail \(calls() - beforeCrowd) times.") }
        // Each of these changes the names and nothing else: a role that only
        // the table `names` knows, an order that gives the agent another orderer, a name that a person gave, and a sign-out. A number for a
        // subagent is no name in the mail list. A missing role hides nothing of the rest.
        try execute(db, "ALTER TABLE peers ADD COLUMN address TEXT NOT NULL DEFAULT ''; ALTER TABLE peers ADD COLUMN signed_out REAL NOT NULL DEFAULT 0; ALTER TABLE peers ADD COLUMN chosen INTEGER NOT NULL DEFAULT 0")
        for (change, counts) in [("UPDATE names SET role='Orchestrator'", true), ("UPDATE names SET boss='claude:other'", true),
                                 ("UPDATE names SET role=NULL", true), ("UPDATE names SET boss='claude:third'", true),
                                 ("INSERT INTO names(n,id,role) SELECT 47,id || '/sub','Worker' FROM peers LIMIT 1", false),
                                 ("UPDATE peers SET chosen=1", true), ("UPDATE peers SET signed_out=1", true)] {
            try settle()
            try wait { !paced.listing }
            let before = calls(), changed = Date()
            try execute(db, change)
            if counts {
                try wait { calls() > before }
                guard Date().timeIntervalSince(changed) < 3 else { throw CommandError.failure("'\(change)' took longer than 3 s to show.") }
            } else {
                let end = Date().addingTimeInterval(1.5)
                try wait { Date() >= end }
                guard calls() == before else { throw CommandError.failure("A subagent's number ran agent-mail.") }
            }
        }
        try settle()
        let beforeTurns = calls()
        for turn in 0..<8 {
            try execute(db, "UPDATE peers SET active=\(turn % 2)")
            let until = Date().addingTimeInterval(0.15)
            try wait { Date() >= until }
        }
        guard calls() == beforeTurns else {
            throw CommandError.failure("Eight turns in a second ran agent-mail \(calls() - beforeTurns) times.")
        }
    }

    private static func checkBridgeObservation(in directory: URL) throws {
        let db = directory.appendingPathComponent("bridge-state/mail.sqlite")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        func execute(_ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(db.path, &connection) == SQLITE_OK else { throw CommandError.failure("Bridge fixture open failed.") }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Bridge fixture SQL failed: " + String(cString: sqlite3_errmsg(connection))
                                           + " (\(sqlite3_extended_errcode(connection)))")
            }
        }
        // agent-mail keeps its store in WAL mode. With the default journal, which every write creates and deletes
        // beside the reader, GitHub's runner answered "disk I/O error" in two runs on 2026-12-23.
        try execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, state TEXT, msg_id TEXT, tag TEXT);
            CREATE TABLE notices(id TEXT PRIMARY KEY, synced INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE cancellations(request_id TEXT PRIMARY KEY);
            INSERT INTO peers VALUES('claude:a','a','a','/work',1,4000000000);
            """)

        var rosterCalls = 0
        var bridgeCalls = 0
        let observer = AgentMailObservation(
            database: MailDatabase(url: db),
            includeInbox: false,
            includeBridgeChanges: true,
            coalesce: .milliseconds(60),
            apart: .zero
        ) { roster, bridge in
            if roster != nil { rosterCalls += 1 }
            if bridge { bridgeCalls += 1 }
        }
        observer.start()
        defer { observer.stop() }
        try wait { rosterCalls == 1 }
        guard bridgeCalls == 0 else {
            throw CommandError.failure("Empty bridge state triggered a bridge drain on initial inspection.")
        }

        func settle() throws {
            let until = Date().addingTimeInterval(0.35)
            try wait { Date() >= until }
        }

        // Repeated waiter lease heartbeats must NOT trigger roster or bridge drains.
        for step in 1...4 {
            try execute("UPDATE peers SET until = 4000000000 + \(step * 2)")
            let pause = Date().addingTimeInterval(0.09)
            try wait { Date() >= pause }
        }
        try settle()
        guard rosterCalls == 1, bridgeCalls == 0 else {
            throw CommandError.failure("Peer lease heartbeats triggered bridge or roster drains (roster=\(rosterCalls), bridge=\(bridgeCalls)).")
        }

        // Unsynced notice wakes bridge; acking it back to empty must not trigger another drain.
        try execute("INSERT INTO notices(id, synced) VALUES('n1', 0)")
        try wait { bridgeCalls == 1 }
        try execute("UPDATE notices SET synced = 1 WHERE id = 'n1'")
        try settle()
        guard bridgeCalls == 1 else {
            throw CommandError.failure("Acking the last notice triggered a redundant bridge drain.")
        }

        // Outbound mail wakes bridge; promoting active -> outbound + msg_id and forwarding back
        // to empty must not trigger redundant drains.
        try execute("INSERT INTO mail(n, recipient, state, msg_id, tag) VALUES(1, 'cloud:opus', 'active', '', 'tag-1')")
        try wait { bridgeCalls == 2 }
        try execute("UPDATE mail SET state = 'outbound', msg_id = 'm1' WHERE n = 1")
        try settle()
        guard bridgeCalls == 2 else {
            throw CommandError.failure("Promoting a cloud mail row from active to outbound triggered a redundant bridge drain.")
        }
        try execute("UPDATE mail SET state = 'forwarded' WHERE n = 1")
        try settle()
        guard bridgeCalls == 2 else {
            throw CommandError.failure("Marking outbound mail forwarded triggered a redundant bridge drain.")
        }

        // Cancellation wakes bridge; subsequent lease heartbeats while non-empty must still be ignored.
        try execute("INSERT INTO cancellations(request_id) VALUES('req1')")
        try wait { bridgeCalls == 3 }
        try execute("UPDATE peers SET until = 4000000100")
        try settle()
        guard rosterCalls == 1, bridgeCalls == 3 else {
            throw CommandError.failure("Lease heartbeat while bridge was non-empty caused duplicate bridge drain.")
        }

        // A long message's row (state outbound_blob, 2026-12-11) wakes the bridge like any other.
        try execute("INSERT INTO mail(n, recipient, state, msg_id, tag) VALUES(2, 'cloud:opus', 'outbound_blob', 'm2', 'tag-2')")
        try wait { bridgeCalls == 4 }

        try checkIdlePeerLivenessObservation(in: directory)

        // Agents that write all the time: the readings keep their distance, and none is put off by the next write.
        var busy: [Date] = []
        let crowd = AgentMailObservation(database: MailDatabase(url: db), includeInbox: false, apart: .milliseconds(500)) { roster, _ in
            if roster != nil { busy.append(.now) }
        }
        crowd.start()
        defer { crowd.stop() }
        try wait { busy.count == 1 }
        let begun = Date()
        var turn = 0
        while Date().timeIntervalSince(begun) < 3 {
            turn += 1
            try execute("UPDATE peers SET name='turn-\(turn)'")
            let pause = Date().addingTimeInterval(0.03)
            try wait { Date() >= pause }
        }
        guard (3...7).contains(busy.count - 1) else {
            throw CommandError.failure("Three seconds of writes were read \(busy.count - 1) times, not about six times.")
        }
        // The last write is read as well.
        try execute("UPDATE peers SET name='last'")
        let count = busy.count
        try wait { busy.count > count }
    }

    private static func checkIdlePeerLivenessObservation(in directory: URL) throws {
        let db = directory.appendingPathComponent("idle-liveness/mail.sqlite")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        func execute(_ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(db.path, &connection) == SQLITE_OK else { throw CommandError.failure("Idle fixture open failed.") }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Idle fixture SQL failed: " + String(cString: sqlite3_errmsg(connection)))
            }
        }
        let now = Date().timeIntervalSince1970
        try execute("""
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL,
                               address TEXT DEFAULT '', ref TEXT DEFAULT '', oneshot INTEGER DEFAULT 0, signed_out REAL DEFAULT 0);
            CREATE TABLE waiters(id TEXT PRIMARY KEY, token TEXT, armed REAL, transcript TEXT DEFAULT '', pid INTEGER DEFAULT 0);
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('agy:idle-1', 'neon-nami-1', 'neon-nami-1', '/work', 0, \(now + 3600), 0, 0);
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('claude:idle-c', 'claude-work-1', 'claude-work-1', '/work', 0, \(now + 3600), 0, 0);
            """)

        var rosterCalls = 0
        var names = 0
        let observer = AgentMailObservation(
            database: MailDatabase(url: db),
            includeInbox: false,
            includeBridgeChanges: false,
            coalesce: .milliseconds(60),
            apart: .zero
        ) { roster, _ in
            if roster != nil { rosterCalls += 1 }
            if roster == .names { names += 1 }
        }
        func reachable(_ id: String) -> Bool? { observer.states?.first { $0.id == id }?.reachable }
        observer.start()
        defer { observer.stop() }
        try wait { rosterCalls == 1 }

        func settle() throws {
            let until = Date().addingTimeInterval(0.3)
            try wait { Date() >= until }
        }

        // Renewing an idle peer's lease must not cause spurious roster refreshes.
        try execute("UPDATE peers SET until = \(now + 3660) WHERE id = 'agy:idle-1'")
        try settle()
        guard rosterCalls == 1 else {
            throw CommandError.failure("Renewing an idle agy peer lease triggered a spurious roster refresh (\(rosterCalls)).")
        }

        // Lazy sign-out on an already-idle agy peer (active stays 0) must wake the roster watch.
        try execute("UPDATE peers SET until = \(now - 1), signed_out = \(now) WHERE id = 'agy:idle-1'")
        try wait { rosterCalls == 2 }

        // Waiter arm and release on an idle claude peer must each wake the roster watch.
        try execute("INSERT INTO waiters(id, token, armed) VALUES('claude:idle-c', 'tok-1', \(now))")
        try wait { rosterCalls == 3 }
        guard names == 2, reachable("claude:idle-c") == true, reachable("agy:idle-1") == false else {
            throw CommandError.failure("A chat that waits for mail counts as a new name, or does not count as reading mail.")
        }
        try execute("DELETE FROM waiters WHERE id = 'claude:idle-c'")
        try wait { rosterCalls == 4 }
        // A waiter whose process is gone reads nothing. No process has the highest number an Int32 holds.
        try execute("INSERT INTO waiters(id, token, armed, pid) VALUES('claude:idle-c', 'tok-2', \(now), \(Int32.max))")
        try settle()
        guard rosterCalls == 4, names == 2, reachable("claude:idle-c") == false else {
            throw CommandError.failure("A waiter without a process counts as reading mail.")
        }

        // Quiet lease expiry on an idle agy peer (no further writes) must wake the roster watch.
        let expiring = Date().timeIntervalSince1970 + 0.65
        try execute("""
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('agy:expiring', 'neon-exp', 'neon-exp', '/work', 0, \(expiring), 0, 0)
            """)
        try wait { rosterCalls == 5 }
        try wait { rosterCalls == 6 }
        guard Date().timeIntervalSince1970 >= expiring, names == 3, reachable("agy:expiring") == false else {
            throw CommandError.failure("Quiet idle lease expiry fired before the deadline or counts as a new name.")
        }
    }

    private static func wait(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(6)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03)) }
        if !done() { throw CommandError.failure("Mail panel fixture timed out.") }
    }
}
