import Foundation
import SQLite3
import VitalsCore
import VitalsKernel

extension HostedAgentsChecks {
    /// Mail to a hosted chat that Alexander took back. The link asks only a relay that names
    /// `retract` in its roster, once per connection, and again with the same key after a lost
    /// link. The relay's answer is recorded in agent-mail before the question is forgotten. The
    /// link runs against a relay on 127.0.0.1 and an agent-mail stand-in, with invented keys.
    static func checkRetract(directory: URL) async throws {
        let root = directory.appendingPathComponent("retract")
        let state = root.appendingPathComponent("mail-state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let checklists = root.appendingPathComponent("checklists")
        let database = state.appendingPathComponent("mail.sqlite")
        var connection: OpaquePointer?
        guard sqlite3_open(database.path, &connection) == SQLITE_OK, sqlite3_exec(connection, """
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, state TEXT, msg_id TEXT, tag TEXT);
            """, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            throw CommandError.failure("The retract fixture database could not be written.")
        }
        sqlite3_close(connection)

        // agent-mail records the relay's answer, except while the file `refuse` exists.
        let refuse = root.appendingPathComponent("refuse")
        let calls = root.appendingPathComponent("calls.log")
        let helper = root.appendingPathComponent("agent-mail")
        try Data("""
        #!/bin/sh
        printf '%s\\n' "$*" >> "\(calls.path)"
        case "$1" in
        _queue-drop)
            if [ -e "\(refuse.path)" ]; then exit 1; fi
            printf '{"key":"%s","status":"%s","found":true}' "$2" "$4" ;;
        _notices-pop) printf '{"notices":[],"cancellations":[]}' ;;
        *) printf '[]' ;;
        esac
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        func recorded() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "")
                .split(separator: "\n").filter { $0.hasPrefix("_queue-drop") }.map(String.init)
        }

        let waiting = MailRetractionStore(url: root.appendingPathComponent("mail-retractions.json"))
        let center = MailRetractCenter(store: waiting)
        let relay = try LoopbackRelay()
        defer { relay.stop() }
        let port = try await relay.start()
        let link = HostedAgentsLink(
            configuration: HostedAgentsConfiguration(url: URL(string: "ws://127.0.0.1:\(port)/link")!, token: "test-only-token"),
            store: ChecklistStore(directory: checklists),
            mail: AgentMailClient(executable: helper),
            database: MailDatabase(url: database),
            linkStore: AgentMailLinkStore(url: root.appendingPathComponent("links.json")),
            rosterPause: ScanPace.burst,
            retracts: center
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
        func retracts() -> [String] {
            relay.received.filter { $0.contains("\"retract\"") }
        }
        func snapshots() -> Int {
            relay.received.filter { $0.contains("\"snapshot\"") }.count
        }
        guard await until(20, { snapshots() == 1 }) else {
            throw CommandError.failure("The link sent no snapshot to the loopback relay.")
        }

        // A relay that does not name `retract` drops the link on the frame, so none is sent to it.
        let first = "550e8400-e29b-41d4-a716-446655440101"
        let second = "550e8400-e29b-41d4-a716-446655440102"
        center.ask(MailRetraction(key: first, chat: "sample-web-7k2p", recipient: "@cloud-07", askedAt: Date()))
        relay.send(#"{"type":"hosted_roster","inboxes":[],"blob_max":262144}"#)
        try await Task.sleep(for: .milliseconds(900))
        guard retracts().isEmpty, !center.relayTakesRetract, center.underwayKeys == [first] else {
            throw CommandError.failure("A retract went to a relay that does not take it: \(retracts())")
        }

        // The relay names it: the question leaves once, and a later one leaves without repeating the first.
        relay.send(#"{"type":"hosted_roster","inboxes":[],"blob_max":262144,"retract":true}"#)
        guard await until(15, { retracts().count == 1 }), center.relayTakesRetract,
              retracts()[0].contains(first), retracts()[0].contains("\"to_chat\":\"sample-web-7k2p\"") else {
            throw CommandError.failure("The link did not ask a relay that takes mail back: \(retracts())")
        }
        center.ask(MailRetraction(key: second, chat: "sample-web-9m4x", recipient: "@cloud-09", askedAt: Date()))
        guard await until(15, { retracts().count == 2 }), retracts()[1].contains(second) else {
            throw CommandError.failure("A second mail that was taken back did not reach the relay: \(retracts())")
        }
        try await Task.sleep(for: .milliseconds(600))
        guard retracts().count == 2 else {
            throw CommandError.failure("The link repeated a retract on the same connection: \(retracts())")
        }

        // The link is lost before any answer: what waits is asked again with the same keys.
        relay.drop()
        guard await until(15, { !center.relayTakesRetract }), center.underwayKeys == [first, second] else {
            throw CommandError.failure("A lost link forgot what waits for the relay, or still counts on its relay.")
        }
        guard await until(15, { snapshots() == 2 }) else {
            throw CommandError.failure("The link did not come back to the loopback relay.")
        }
        try await Task.sleep(for: .milliseconds(500))
        guard retracts().count == 2 else {
            throw CommandError.failure("A retract went out before the new relay named it: \(retracts())")
        }
        relay.send(#"{"type":"hosted_roster","inboxes":[],"blob_max":262144,"retract":true}"#)
        guard await until(15, { retracts().count == 4 }),
              retracts()[2...].contains(where: { $0.contains(first) }), retracts()[2...].contains(where: { $0.contains(second) }) else {
            throw CommandError.failure("After a lost link the open retracts were not asked again: \(retracts())")
        }

        // agent-mail cannot record the answer: the question stays and is asked again.
        try Data().write(to: refuse)
        relay.send(#"{"type":"retract_ack","key":"\#(first)","status":"removed"}"#)
        guard await until(15, { recorded().contains("_queue-drop \(first) --relay-removed removed") }) else {
            throw CommandError.failure("The relay's answer was not handed to agent-mail: \(recorded())")
        }
        try await Task.sleep(for: .milliseconds(300))
        guard center.underwayKeys == [first, second], center.records.isEmpty else {
            throw CommandError.failure("An answer agent-mail did not record ended the removal.")
        }
        try FileManager.default.removeItem(at: refuse)
        guard await until(20, { retracts().count == 5 }), retracts()[4].contains(first) else {
            throw CommandError.failure("A retract whose answer was not recorded was not asked again: \(retracts())")
        }

        // The answers end it: removed for one, already read for the other.
        relay.send(#"{"type":"retract_ack","key":"\#(first)","status":"removed"}"#)
        guard await until(15, { center.underwayKeys == [second] }), center.records.first?.outcome == .removed,
              center.records.first?.recipient == "@cloud-07" else {
            throw CommandError.failure("The relay's `removed` did not end the removal: \(center.records)")
        }
        relay.send(#"{"type":"retract_ack","key":"\#(second)","status":"read"}"#)
        guard await until(15, { center.underway.isEmpty }), center.records.first?.outcome == .readAtRelay,
              waiting.load().isEmpty, recorded().contains("_queue-drop \(second) --relay-removed read") else {
            throw CommandError.failure("The relay's `read` did not end the removal as already read: \(center.records)")
        }
        // agent-mail keeps refusing: after the third answer this connection stops asking, the
        // question stays on record, and the outcome says that the answer is not recorded.
        let third = "550e8400-e29b-41d4-a716-446655440103"
        center.ask(MailRetraction(key: third, chat: "sample-web-7k2p", recipient: "@cloud-07", askedAt: Date()))
        guard await until(15, { retracts().count == 6 }), retracts()[5].contains(third) else {
            throw CommandError.failure("A third mail that was taken back did not reach the relay: \(retracts())")
        }
        try Data().write(to: refuse)
        for attempt in 1...HostedAgentsLink.retractRecordAttempts {
            relay.send(#"{"type":"retract_ack","key":"\#(third)","status":"removed"}"#)
            let handed = "_queue-drop \(third) --relay-removed removed"
            guard await until(15, { recorded().filter { $0 == handed }.count == attempt }) else {
                throw CommandError.failure("Answer \(attempt) about the third mail was not handed to agent-mail: \(recorded())")
            }
            if attempt < HostedAgentsLink.retractRecordAttempts {
                guard await until(20, { retracts().count == 6 + attempt }) else {
                    throw CommandError.failure("After failure \(attempt) the relay was not asked again: \(retracts())")
                }
            }
        }
        guard await until(15, { center.records.first?.outcome == .unrecorded(.removed, "agent-mail exited with status 1.") }),
              center.underwayKeys == [third], waiting.load().map(\.key) == [third] else {
            throw CommandError.failure("An answer agent-mail keeps refusing did not end as not recorded: \(center.records)")
        }
        try await Task.sleep(for: .seconds(5))
        guard retracts().count == 5 + HostedAgentsLink.retractRecordAttempts else {
            throw CommandError.failure("The link kept asking the relay after agent-mail refused three times: \(retracts())")
        }
        try FileManager.default.removeItem(at: refuse)

        // A status this Vitals does not know changes nothing and keeps the link.
        relay.send(#"{"type":"retract_ack","key":"\#(second)","status":"a later status"}"#)
        relay.send(#"{"type":"heartbeat"}"#)
        try await Task.sleep(for: .milliseconds(400))
        guard center.underwayKeys == [third], center.records.count == 3, snapshots() == 2 else {
            throw CommandError.failure("An unknown retract status changed the outcome or dropped the link.")
        }
    }
}
