import Foundation
import VitalsCore
import VitalsKernel

extension HostedAgentsChecks {
    /// What travels of the checklists: names and tags first, then what the relay lacks, then each change alone. A relay
    /// from before 2026-12-27 gets all of them. The link runs against a relay on 127.0.0.1.
    static func checkChecklistMirror(directory: URL) async throws {
        typealias Wire = HostedAgentsProtocol
        func object(_ text: String) throws -> [String: Any] {
            guard let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw CommandError.failure("A frame is no object.") }
            return value
        }
        let agent = ChecklistActor(name: "Test agent", human: false)

        // The frames themselves: they say what encoding all of them says, and only a new revision is encoded again.
        var lists = try (1...4).map { try WorkChecklist(title: "List \($0) \"ä/b\"", workspace: "/example", actor: agent) }
        let mirror = Wire.ChecklistMirror()
        let tags = try await mirror.tags(lists)
        guard try await Wire.ChecklistMirror().tags(lists) == tags else { throw CommandError.failure("The same lists have other tags after a restart.") }
        try lists[1].add("Step", actor: agent)
        let changed = lists[1], gone = lists.remove(at: 0)
        let (frames, now) = try await mirror.changes(lists, relayHas: tags)
        let frame = try object(frames.first ?? "{}"), set = frame["set"] as? [[String: Any]]
        guard frames.count == 1, set?.count == 1, frame["removed"] as? [String] == [gone.id], set?.first?["tag"] as? String == now[changed.id],
              now[changed.id] != tags[changed.id], await mirror.encodings == 5,
              set?.first?["checklist"] as? NSDictionary == (try Wire.json(Wire.mirror(changed))) as? NSDictionary else {
            throw CommandError.failure("One change and one removal are not one frame with both: \(frames)")
        }
        guard try await mirror.changes(lists, relayHas: now).frames.isEmpty else { throw CommandError.failure("Lists that did not change were sent.") }
        let whole = try object(Wire.encode("checklists", fields: ["checklists": Wire.json(lists.map(Wire.mirror))]))
        guard try await object(mirror.whole(lists)) as NSDictionary == whole as NSDictionary, try await object(mirror.whole([]))["checklists"] as? [String] == [] else {
            throw CommandError.failure("The frame for an older relay differs from its lists.")
        }
        // Many lists go out in several frames, each list once.
        let long = try (1...6).map { number in
            var list = try WorkChecklist(title: "Long \(number)", workspace: "", actor: agent)
            for step in 0..<25 { try list.add("\(step) " + String(repeating: "x", count: 1_900), actor: agent) }
            return list
        }
        let pieces = try await mirror.changes(long, relayHas: [:]).frames.map(object)
        guard pieces.count > 1, pieces.flatMap({ $0["set"] as? [[String: Any]] ?? [] }).count == long.count else {
            throw CommandError.failure("600 KB of lists came in \(pieces.count) frame.")
        }

        // The link.
        let root = directory.appendingPathComponent("mirror")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let helper = root.appendingPathComponent("agent-mail")
        try Data("""
        #!/bin/sh
        case "$1" in _notices-pop) printf '{"notices":[],"cancellations":[]}' ;; *) printf '[]' ;; esac
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let store = ChecklistStore(directory: root.appendingPathComponent("checklists"))
        let first = try store.create(title: "First", workspace: "", actor: agent).id, second = try store.create(title: "Second", workspace: "", actor: agent).id
        let relay = try LoopbackRelay()
        defer { relay.stop() }
        let port = try await relay.start()
        let link = HostedAgentsLink(
            configuration: HostedAgentsConfiguration(url: URL(string: "ws://127.0.0.1:\(port)/link")!, token: "test-only-token"),
            store: store, mail: AgentMailClient(executable: helper), database: MailDatabase(url: root.appendingPathComponent("mail.sqlite")),
            linkStore: AgentMailLinkStore(url: root.appendingPathComponent("links.json")), rosterPause: ScanPace.burst
        )
        link.start { _ in }
        defer { link.stop() }
        var seen = 0
        /// The next frame of one of these kinds, or nil when none comes.
        func next(_ kinds: String..., within seconds: Double = 10) async throws -> [String: Any]? {
            let end = ContinuousClock.now + .seconds(seconds)
            repeat {
                while seen < relay.received.count {
                    let frame = try object(relay.received[seen])
                    seen += 1
                    if kinds.contains(frame["type"] as? String ?? "") { return frame }
                }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < end
            return nil
        }
        func ids(_ frame: [String: Any]?) -> [String] {
            (frame?["set"] as? [[String: Any]] ?? []).compactMap { ($0["checklist"] as? [String: Any])?["id"] as? String }
        }
        func snapshotNames(_ expected: [String]) async throws {
            let snapshot = try await next("snapshot")
            guard (snapshot?["checklist_tags"] as? [String: String])?.keys.sorted() == expected.sorted(), (snapshot?["checklists"] as? [Any])?.isEmpty == true else {
                throw CommandError.failure("The snapshot must name every list and hold none: \(String(describing: snapshot))")
            }
        }
        let roster = #"{"type":"hosted_roster","inboxes":[],"blob_max":262144,"checklist_changes":true}"#

        try await snapshotNames([first, second])
        // A change before the relay has answered goes out with the answer.
        _ = try store.add("Early", to: second, actor: agent)
        guard try await next("checklists", "checklist_changes", within: 0.7) == nil else { throw CommandError.failure("Lists went out before the relay asked.") }
        relay.send(#"{"type":"checklists_wanted","ids":["\#(first)"]}"#)
        relay.send(roster)
        let asked = try await next("checklists", "checklist_changes")
        guard ids(asked).sorted() == [first, second].sorted() else { throw CommandError.failure("The relay did not get what it lacks and what changed: \(ids(asked))") }
        _ = try store.add("Later", to: first, actor: agent)
        let one = try await next("checklists", "checklist_changes")
        guard ids(one) == [first], one?["removed"] as? [String] == [] else { throw CommandError.failure("One change sent \(ids(one).count) lists.") }

        // The link breaks and a list is deleted meanwhile. The relay has the rest.
        relay.drop()
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent("\(second).json"))
        try await snapshotNames([first])
        relay.send(#"{"type":"checklists_wanted","ids":[]}"#)
        relay.send(roster)
        guard try await next("checklists", "checklist_changes", within: 0.7) == nil else { throw CommandError.failure("A relay that has every list got some again.") }
        let third = try store.create(title: "Third", workspace: "", actor: agent).id
        guard try await ids(next("checklists", "checklist_changes")) == [third] else { throw CommandError.failure("A new list did not reach the relay alone.") }
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent("\(third).json"))
        guard try await next("checklists", "checklist_changes")?["removed"] as? [String] == [third] else { throw CommandError.failure("A deleted list was not taken back.") }

        // A relay that restarted has nothing. It gets all lists again and the answer it waits for meanwhile.
        for number in 1...6 {
            let id = try store.create(title: "Long \(number)", workspace: "", actor: agent).id
            for step in 0..<25 { _ = try store.add("\(step) " + String(repeating: "x", count: 1_900), to: id, actor: agent) }
        }
        relay.drop()
        let named = try store.lists().map(\.id)
        try await snapshotNames(named)
        relay.send(#"{"type":"checklists_wanted","ids":\#(named)}"#)
        relay.send(#"{"type":"call","id":"\#(UUID().uuidString)","deadline_ms":\#(Int64((Date().timeIntervalSince1970 + 10) * 1_000)),"operation":{"name":"mail_read","arguments":{"chat":"alpha"}}}"#)
        relay.send(roster)
        var order: [String] = []
        while order.filter({ $0 == "checklist_changes" }).count < 2 || !order.contains("result"), let frame = try await next("checklist_changes", "result") {
            order.append(frame["type"] as? String ?? "")
        }
        guard order.contains("result"), order.count > 2 else { throw CommandError.failure("The lists or the answer did not come: \(order)") }
        for id in named where id != first { try FileManager.default.removeItem(at: store.directory.appendingPathComponent("\(id).json")) }

        // A relay from before 2026-12-27 does not ask, and gets all lists, with each change again.
        relay.drop()
        try await snapshotNames([first])
        relay.send(#"{"type":"hosted_roster","inboxes":[],"blob_max":262144}"#)
        for step in 1...2 {
            let all = try await next("checklists", "checklist_changes")
            guard all?["type"] as? String == "checklists", (all?["checklists"] as? [[String: Any]])?.compactMap({ $0["id"] as? String }) == [first] else {
                throw CommandError.failure("An older relay did not get all lists: \(String(describing: all?["type"]))")
            }
            if step == 1 { _ = try store.add("Again", to: first, actor: agent) }
        }
    }
}
