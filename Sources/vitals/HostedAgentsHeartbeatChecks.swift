import Foundation
import Network
import SQLite3
import VitalsKernel

extension HostedAgentsChecks {
    /// A row queued for a hosted chat leaves on the relay's next heartbeat, with no hosted call
    /// and no file event to wake the drain, and a second heartbeat over the same rows starts no
    /// agent-mail process. The link runs against a relay on 127.0.0.1 and an agent-mail stand-in.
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
        func listCalls() -> Int {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "")
                .split(separator: "\n").filter { $0.hasPrefix("_outbound-list") }.count
        }

        let relay = try LoopbackRelay()
        defer { relay.stop() }
        let port = try await relay.start()
        let link = HostedAgentsLink(
            configuration: HostedAgentsConfiguration(url: URL(string: "ws://127.0.0.1:\(port)/link")!, token: "test-only-token"),
            store: ChecklistStore(directory: checklists),
            mail: AgentMailClient(executable: helper),
            database: MailDatabase(url: database),
            linkStore: AgentMailLinkStore(url: root.appendingPathComponent("links.json"))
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
    }
}

/// A WebSocket relay on 127.0.0.1 that records the link's frames and sends the given ones.
@MainActor
private final class LoopbackRelay {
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
