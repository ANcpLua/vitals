import Foundation
import Network
import SQLite3
import VitalsCore
import VitalsKernel

extension HostedAgentsChecks {
    /// A row queued for a hosted chat leaves on the relay's next heartbeat, with no hosted call
    /// and no file event to wake the drain, and a second heartbeat over the same rows starts no
    /// agent-mail process. Nor does a changed inbox when the store holds nothing for the relay. The link runs
    /// against a relay on 127.0.0.1 and an agent-mail stand-in.
    static func checkHeartbeatDrain(directory: URL) async throws {
        let root = directory.appendingPathComponent("heartbeat")
        let state = root.appendingPathComponent("mail-state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        // ChecklistStore makes its own folder, private to the user.
        let checklists = root.appendingPathComponent("checklists")

        // The row waits in the mailbox database from the start, as the long message did on
        // 2026-12-11, so no later write can wake the drain through the file watch.
        let database = state.appendingPathComponent("mail.sqlite")
        var connection: OpaquePointer?
        guard sqlite3_open(database.path, &connection) == SQLITE_OK, sqlite3_exec(connection, """
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL);
            CREATE TABLE notices(id TEXT PRIMARY KEY, synced INTEGER);
            CREATE TABLE cancellations(request_id TEXT PRIMARY KEY);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, state TEXT, msg_id TEXT, tag TEXT);
            INSERT INTO mail VALUES(1, 'cloud:blobtest', 'outbound_blob', 'heartbeat-key', 'tag-1');
            """, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            throw CommandError.failure("The heartbeat fixture database could not be written.")
        }
        sqlite3_close(connection)

        // agent-mail lists the row only once the gate exists, so drains before it send nothing.
        let gate = root.appendingPathComponent("gate")
        let calls = root.appendingPathComponent("calls.log")
        let helper = root.appendingPathComponent("agent-mail")
        try Data("""
        #!/bin/sh
        printf '%s\\n' "$*" >> "\(calls.path)"
        case "$1" in
        _outbound-list)
            if [ -e "\(gate.path)" ]; then
                printf '[{"key":"heartbeat-key","kind":"message","sender":"alice","to_chat":"blobtest","text":"short","thread":"","hop":0,"blob":{"sha256":"%s","text":"long"}}]' "\(String(repeating: "b", count: 64))"
            else
                printf '[]'
            fi ;;
        _notices-pop) printf '{"notices":[],"cancellations":[]}' ;;
        *) printf '[]' ;;
        esac
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        func count(_ command: String) -> Int {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.hasPrefix(command) }.count
        }
        func listCalls() -> Int { count("_outbound-list") }

        let relay = try LoopbackRelay()
        defer { relay.stop() }
        let port = try await relay.start()
        let link = HostedAgentsLink(
            configuration: HostedAgentsConfiguration(url: URL(string: "ws://127.0.0.1:\(port)/link")!, token: "test-only-token"),
            store: ChecklistStore(directory: checklists),
            mail: AgentMailClient(executable: helper),
            database: MailDatabase(url: database),
            linkStore: AgentMailLinkStore(url: root.appendingPathComponent("links.json")),
            rosterPause: ScanPace.burst
        )
        link.start { _ in }
        defer { link.stop() }

        func until(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }
        func delivered() -> [String] {
            relay.received.filter { $0.contains("\"outbound_deliver\"") }
        }
        guard await until(10, { relay.received.contains { $0.contains("\"snapshot\"") } }) else {
            throw CommandError.failure("The link sent no snapshot to the loopback relay.")
        }
        // The relay names its blob size, as agents.otel.cc does after connect.
        relay.send(#"{"type":"hosted_roster","inboxes":[],"blob_max":262144}"#)
        guard await until(5, { listCalls() >= 2 }) else {
            throw CommandError.failure("hosted_roster did not drain the outbound queue.")
        }
        // Let the file watch's first inspection and the connect drains finish.
        try await Task.sleep(for: .milliseconds(800))

        try Data().write(to: gate)
        let gated = listCalls()
        try await Task.sleep(for: .milliseconds(1_000))
        guard delivered().isEmpty, listCalls() == gated else {
            throw CommandError.failure("The outbound queue drained without a heartbeat or a hosted call.")
        }

        relay.send(#"{"type":"heartbeat"}"#)
        guard await until(5, { !delivered().isEmpty }) else {
            throw CommandError.failure("A row queued for a hosted chat did not leave on the relay's heartbeat.")
        }
        guard delivered().count == 1, let frame = delivered().first,
              frame.contains("\"heartbeat-key\""), frame.contains("\"blob\""), listCalls() == gated + 1 else {
            throw CommandError.failure("The heartbeat drain sent the wrong frames: \(delivered())")
        }

        // Same rows on the next heartbeat: no agent-mail process.
        relay.send(#"{"type":"heartbeat"}"#)
        try await Task.sleep(for: .milliseconds(600))
        guard listCalls() == gated + 1, delivered().count == 1 else {
            throw CommandError.failure("A heartbeat over unchanged outbound rows started agent-mail again.")
        }

        // The relay took the row. A web chat that reads its mail changes the inboxes, and nothing waits here.
        func change(_ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(database.path, &connection) == SQLITE_OK, sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("The heartbeat fixture database could not be changed.")
            }
        }
        func hostedChatReads() async throws {
            let synced = count("_sync-hosted")
            relay.send(#"{"type":"hosted_roster","inboxes":[],"blob_max":262144}"#)
            guard await until(5, { count("_sync-hosted") > synced }) else {
                throw CommandError.failure("hosted_roster did not reach agent-mail.")
            }
            try await Task.sleep(for: .milliseconds(1_500))
        }
        try change("DELETE FROM mail")
        try await Task.sleep(for: .milliseconds(1_500))
        let (listed, popped) = (listCalls(), count("_notices-pop"))
        try await hostedChatReads()
        guard listCalls() == listed, count("_notices-pop") == popped, popped == 0 else {
            throw CommandError.failure("A drain with nothing in the store started agent-mail.")
        }
        // A notice asks for the notices alone, a row for the rows alone.
        try change("INSERT INTO notices VALUES('notice-1', 0)")
        guard await until(5, { count("_notices-pop") > 0 }), listCalls() == listed else {
            throw CommandError.failure("A notice in the store did not start the notices drain alone.")
        }
        try change("DELETE FROM notices")
        try await Task.sleep(for: .milliseconds(1_500))
        let done = count("_notices-pop")
        try change("INSERT INTO mail VALUES(2, 'cloud:blobtest', 'outbound', 'second-key', 'tag-2')")
        guard await until(5, { listCalls() > listed }), count("_notices-pop") == done else {
            throw CommandError.failure("A row in the store did not start the outbound drain alone.")
        }
    }

    /// Lazy sign-out (`until <= now, signed_out > 0`) and quiet lease expiry on already-idle agy
    /// peers must promptly push an updated `"roster"` frame to the relay without polling, while
    /// lease renewals on idle peers must push nothing.
    static func checkRosterMirrorOnLazySignOut(directory: URL) async throws {
        let root = directory.appendingPathComponent("roster-signout")
        let state = root.appendingPathComponent("mail-state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let checklists = root.appendingPathComponent("checklists")
        let database = state.appendingPathComponent("mail.sqlite")

        func execSQL(_ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(database.path, &connection) == SQLITE_OK else {
                throw CommandError.failure("Could not open roster-signout fixture database.")
            }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Roster-signout fixture SQL failed: " + String(cString: sqlite3_errmsg(connection)))
            }
        }

        let now = Date().timeIntervalSince1970
        try execSQL("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE peers(
                id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT,
                active INTEGER, until REAL, address TEXT DEFAULT '', ref TEXT DEFAULT '',
                oneshot INTEGER DEFAULT 0, signed_out REAL DEFAULT 0
            );
            CREATE TABLE waiters(id TEXT PRIMARY KEY, token TEXT, armed REAL, transcript TEXT DEFAULT '', pid INTEGER DEFAULT 0);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, state TEXT, msg_id TEXT, tag TEXT);
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('human:local', 'human', 'human', '/work', 1, \(now + 86400), 0, 0);
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('agy:idle-signout', 'neon-nami-dead0001', 'neon-nami-dead0001', '/work/nami', 0, \(now + 3600), 0, 0);
            """)

        let asked = root.appendingPathComponent("asked.log")
        func timesAsked() -> Int { ((try? String(contentsOf: asked, encoding: .utf8)) ?? "").split(separator: "\n").count }
        let helper = root.appendingPathComponent("agent-mail")
        try Data("""
        #!/usr/bin/python3
        import json, sqlite3, sys, time
        args = sys.argv[1:]
        if args == ["list", "--json", "--snapshot", "--reachable"]:
            with open("\(asked.path)", "a") as log: log.write("list\\n")
            conn = sqlite3.connect("\(database.path)")
            conn.row_factory = sqlite3.Row
            now = time.time()
            waiters = {r["id"] for r in conn.execute("SELECT id FROM waiters")}
            out = []
            for r in conn.execute("SELECT * FROM peers ORDER BY active DESC, name"):
                if r["id"].startswith("cloud:") or r["until"] <= now or r["oneshot"]:
                    continue
                if not (r["active"] or r["id"].startswith("agy:") or (r["id"].startswith("claude:") and r["id"] in waiters)):
                    continue
                out.append({
                    "address": r["address"] or r["name"],
                    "harness": r["id"].split(":", 1)[0],
                    "state": "working" if r["active"] else "waiting" if r["id"] in waiters else "parked",
                })
            print(json.dumps(out))
        elif args[0] == "_notices-pop":
            print('{"notices":[],"cancellations":[]}')
        else:
            print('[]')
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let relay = try LoopbackRelay()
        defer { relay.stop() }
        let port = try await relay.start()
        let link = HostedAgentsLink(
            configuration: HostedAgentsConfiguration(url: URL(string: "ws://127.0.0.1:\(port)/link")!, token: "test-only-token"),
            store: ChecklistStore(directory: checklists),
            mail: AgentMailClient(executable: helper),
            database: MailDatabase(url: database),
            linkStore: AgentMailLinkStore(url: root.appendingPathComponent("links.json")),
            rosterPause: ScanPace.burst
        )
        link.start { _ in }
        defer { link.stop() }

        func until(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return condition()
        }
        func rosterFrames() -> [String] {
            relay.received.filter { $0.contains("\"type\":\"roster\"") }
        }

        guard await until(10, { relay.received.contains { $0.contains("\"type\":\"snapshot\"") } }) else {
            throw CommandError.failure("The link sent no initial snapshot in roster-signout check.")
        }
        let snapshot = relay.received.first { $0.contains("\"type\":\"snapshot\"") } ?? ""
        guard snapshot.contains("\"neon-nami-dead0001\""), snapshot.contains("\"parked\"") else {
            throw CommandError.failure("Initial snapshot missed the idle agy peer: \(snapshot)")
        }
        try await Task.sleep(for: .milliseconds(450))
        var baselineFrames = rosterFrames().count

        // Renewing the idle peer's lease must not push a redundant roster frame.
        try execSQL("UPDATE peers SET until = \(now + 3660) WHERE id = 'agy:idle-signout'")
        try await Task.sleep(for: .milliseconds(550))
        guard rosterFrames().count == baselineFrames else {
            throw CommandError.failure("Renewing an idle peer's lease pushed a redundant roster frame.")
        }

        // A turn that starts and ends reaches the relay without a run of agent-mail.
        let askedBefore = timesAsked()
        for (active, state) in [(1, "working"), (0, "parked")] {
            let frames = rosterFrames().count
            try execSQL("UPDATE peers SET active = \(active) WHERE id = 'agy:idle-signout'")
            guard await until(30, { rosterFrames().count == frames + 1 }),
                  let frame = rosterFrames().last, frame.contains("neon-nami-dead0001"), frame.contains("\"human\""),
                  frame.components(separatedBy: "\"\(state)\"").count == (active == 1 ? 3 : 2) else {
                throw CommandError.failure("A peer that is \(state) now was not pushed as that: \(rosterFrames().last ?? "")")
            }
        }
        guard askedBefore > 0, timesAsked() == askedBefore else {
            throw CommandError.failure("A turn ran agent-mail \(timesAsked() - askedBefore) times.")
        }
        baselineFrames = rosterFrames().count

        // Lazy sign-out on the idle peer must push a roster frame removing it promptly.
        let signOutAt = Date().timeIntervalSince1970
        try execSQL("UPDATE peers SET until = \(signOutAt - 1), signed_out = \(signOutAt) WHERE id = 'agy:idle-signout'")
        guard await until(30, { rosterFrames().count == baselineFrames + 1 }) else {
            throw CommandError.failure("Lazy sign-out on an idle agy peer did not push an updated roster frame.")
        }
        let afterSignOut = rosterFrames().last ?? ""
        guard !afterSignOut.contains("neon-nami-dead0001"), afterSignOut.contains("\"human\"") else {
            throw CommandError.failure("Updated roster frame after lazy sign-out still contained the signed-out peer: \(afterSignOut)")
        }

        // Quiet lease expiry on an idle peer (no DB writes at expiry) must also push a roster frame.
        // The row has to be read before it expires, so its lease is several times what the frame above took: a hot
        // Mac runs this on its efficiency cores.
        let expiring = Date().timeIntervalSince1970 + max(0.8, 4 * (Date().timeIntervalSince1970 - signOutAt))
        try execSQL("""
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('agy:idle-expire', 'neon-expire-0002', 'neon-expire-0002', '/work', 0, \(expiring), 0, 0)
            """)
        guard await until(30, { rosterFrames().count == baselineFrames + 2 }),
              rosterFrames().last?.contains("neon-expire-0002") == true else {
            throw CommandError.failure("Inserting an idle agy peer did not push a roster frame.")
        }
        guard await until(60, { rosterFrames().count == baselineFrames + 3 }),
              rosterFrames().last?.contains("neon-expire-0002") == false else {
            throw CommandError.failure("Quiet lease expiry on an idle agy peer did not push a roster frame removing it.")
        }
    }
}

/// A WebSocket relay on 127.0.0.1 that records the link's frames and sends the given ones.
@MainActor
final class LoopbackRelay {
    private let listener: NWListener
    private var connection: NWConnection?
    private(set) var received: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
        let end = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < end {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CommandError.failure("The loopback relay did not start listening.")
    }

    func send(_ text: String) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
        connection?.send(content: Data(text.utf8), contentContext: context, isComplete: true,
                         completion: .idempotent)
    }

    func stop() {
        connection?.cancel()
        listener.cancel()
    }

    /// Ends the present connection and keeps listening, as a relay that restarts does.
    func drop() {
        connection?.cancel()
        connection = nil
    }

    private func accept(_ connection: NWConnection) {
        self.connection?.cancel()
        self.connection = connection
        connection.start(queue: .main)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, error == nil else { return }
                if let data, !data.isEmpty { self.received.append(String(decoding: data, as: UTF8.self)) }
                self.receive(on: connection)
            }
        }
    }
}
