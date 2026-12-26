import Foundation
import VitalsCore
import VitalsKernel

// What an item said before it was reworded went with the list's activity: after 128 newer changes
// nobody could say what a line first said or who had written it (2026-12-26, a Human: line an agent
// wrote and a web chat reworded). The item keeps its wordings now. A wrong author on an old wording
// would be worse than none, so each case says what may be claimed.
func runChecklistWordingChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    let web = ChecklistActor.hosted(chat: "opus-web-7k2p", via: "claude.ai")
    let start = Date(timeIntervalSince1970: 1_798_250_000) // 2026-12-26T01:53:20Z
    func at(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes) * 60) }
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist wordings: \(message)") }
    }
    func wording(_ number: Int, _ text: String, _ date: Date?, _ actor: ChecklistActor?) -> ChecklistWording {
        ChecklistWording(number: number, text: text, date: date, actor: actor)
    }
    /// The list as the store writes it, with the first item changed.
    func file(_ list: WorkChecklist, item change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard var json = try JSONSerialization.jsonObject(with: encoder.encode(list)) as? [String: Any],
              var items = json["items"] as? [[String: Any]] else { fail("checklist wordings: a list is no JSON object") }
        change(&items[0])
        json["items"] = items
        return try JSONSerialization.data(withJSONObject: json)
    }
    func read(_ data: Data) throws -> WorkChecklist {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(WorkChecklist.self, from: data)
    }
    func json(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
    }
    do {
        var list = try WorkChecklist(title: "Release", workspace: "/work", actor: agent, date: start)
        try list.add("Human: choose the day", actor: agent, date: at(1))
        try list.add("Run the build", actor: agent, date: at(2))
        let day = list.items[0].id, build = list.items[1].id
        expect(list.items[0].wordings == []
               && list.wordings(of: list.items[0]) == [wording(1, "Human: choose the day", at(1), agent)],
               "a new item does not say what it was added with, by whom and when")
        try list.set(true, item: day, actor: .user, date: at(3))
        try list.set(false, item: day, actor: .user, date: at(4))
        expect(list.items[0].wordings == [], "a tick counts as a wording")

        try list.edit(item: day, text: "Human: choose the release day", actor: web, date: at(5))
        try list.edit(item: day, text: " Human: choose the release day ", actor: agent, date: at(6))
        try list.edit(item: day, text: "Human: choose the release day, not a Sunday", actor: .user, date: at(7))
        let three = [wording(1, "Human: choose the day", at(1), agent),
                     wording(2, "Human: choose the release day", at(5), web),
                     wording(3, "Human: choose the release day, not a Sunday", at(7), .user)]
        expect(list.items[0].wordings == three && list.wordings(of: list.items[0]) == three,
               "three wordings by an agent, a web chat and the person read \(list.items[0].wordings ?? [])")
        expect(list.items[1].wordings == [], "an edit touched another item's wordings")

        // The case of 2026-12-26: as many newer changes as the activity keeps.
        for turn in 0..<WorkChecklist.auditLimit {
            try list.set(turn % 2 == 0, item: build, actor: agent, date: at(10 + turn))
        }
        expect(!list.audit.contains { $0.itemID == day } && list.wordings(of: list.items[0]) == three,
               "an item forgot its wordings together with the activity")
        expect(try read(file(list)).items == list.items, "the wordings did not survive the file")
        // Agents pay for every field on every item, and the relay hands each one on to web chats.
        let mirrored = try json(ChecklistView(list, withActivity: true))["items"] as? [[String: Any]]
        expect(mirrored?.map { Set($0.keys) } == [["done", "forHuman", "id", "text"], ["done", "forHuman", "id", "text"]],
               "show and the relay got the wordings")

        // A file from before 2026-12-26 has none. The item was added by one and reworded by another, and
        // the activity has forgotten both: the text stands without an author, and never under the adder's name.
        let forgotten = try read(file(list) { $0["wordings"] = nil })
        expect(forgotten.items[0].wordings == nil && forgotten.items[0].addedBy == agent
               && forgotten.wordings(of: forgotten.items[0]) == [wording(1, three[2].text, nil, nil)],
               "an old item's text got an author nobody knows: \(forgotten.wordings(of: forgotten.items[0]))")
        // One that nothing ever changed says what it was added with.
        var plain = try WorkChecklist(title: "Plain", workspace: "", actor: agent, date: start)
        try plain.add("Sweep", actor: agent, date: at(1))
        let sweep = plain.items[0].id
        let untouched = try read(file(plain) { $0["wordings"] = nil })
        expect(untouched.wordings(of: untouched.items[0]) == [wording(1, "Sweep", at(1), agent)],
               "an old item nobody changed lost who wrote it")
        // While the activity still tells, it fills the wordings in, and the next edit writes them down.
        try plain.edit(item: sweep, text: "Sweep the floor", actor: web, date: at(2))
        var told = try read(file(plain) { $0["wordings"] = nil })
        expect(told.wordings(of: told.items[0]) == plain.items[0].wordings, "the activity did not fill in an old item's wordings")
        try told.edit(item: sweep, text: "Sweep the hall", actor: agent, date: at(3))
        expect(told.items[0].wordings == (plain.items[0].wordings ?? []) + [wording(3, "Sweep the hall", at(3), agent)],
               "the first edit of an old item did not write down what the activity told")
        // A program that wrote the file itself changed the text without a word: a wording nobody can name.
        let foreign = try read(file(plain) { $0["text"] = "Mop" })
        expect(foreign.wordings(of: foreign.items[0]) == (plain.items[0].wordings ?? []) + [wording(3, "Mop", nil, nil)],
               "a text changed in the file is not a wording of its own")
        // Wordings in another form count as unknown and leave the list readable.
        let bad = try read(file(plain) { $0["wordings"] = [["text": 1]] })
        expect(bad.items[0].wordings == nil && bad.items[0].text == "Sweep the floor", "badly written wordings are not simply unknown")

        // An agent that rewords a status line in a loop: the first wording stays, and the newest ones.
        var busy = try WorkChecklist(title: "Busy", workspace: "", actor: agent, date: start)
        try busy.add("Step 0", actor: agent, date: at(0))
        for turn in 1...40 { try busy.edit(item: busy.items[0].id, text: "Step \(turn)", actor: agent, date: at(turn)) }
        let kept = busy.items[0].wordings ?? []
        expect(kept.count == WorkChecklist.wordingLimit && kept.map(\.number) == [1] + Array(11...41)
               && kept.first?.text == "Step 0" && kept.last?.text == "Step 40",
               "40 edits keep the wordings \(kept.map(\.number))")

        // The person's removal in the window: the activity keeps who did what and when, and no text of that item.
        try list.assign(item: day, toHuman: false, actor: .user, date: at(200))
        try list.edit(item: build, text: "Run the release build", actor: agent, date: at(201))
        let before = list
        let removed = try list.remove(item: day, actor: .user, date: at(202), keepingText: false)
        expect(removed.text == three[2].text && removed.wordings == three, "the removed item came back without its wordings")
        let traces = list.audit.filter { $0.itemID == day }
        expect(traces.map(\.action) == ["assigned to agents", "removed"] && traces.allSatisfy { $0.text == nil }
               && traces.map(\.date) == [at(200), at(202)] && traces.allSatisfy { $0.actor == .user },
               "the activity kept the removed item's text, or lost who did what: \(traces)")
        expect(list.revision == before.revision + 1 && list.items.map(\.id) == [build]
               && list.audit.filter { $0.itemID == build }.allSatisfy { $0.text != nil }
               && list.audit.first { $0.action == "edited" }?.text == "Run the release build",
               "the removal took the text of another item's events too")
        let events = try json(list.changes(since: before.revision - 2, humanOnly: false))["events"] as? [[String: Any]] ?? []
        expect(events.map { $0["action"] as? String } == ["assigned to agents", "edited", "removed"]
               && events[0]["text"] == nil && events[1]["text"] as? String == "Run the release build"
               && events[2]["text"] == nil && events[2]["itemID"] as? String == day,
               "changes prints the removed item's events as \(events)")
        // An agent's removal moves nothing to a folder, so the activity keeps the text as before.
        var byAgent = before
        try byAgent.remove(item: day, actor: agent, date: at(202))
        expect(byAgent.audit.filter { $0.itemID == day }.allSatisfy { $0.text == three[2].text },
               "an agent's removal lost the item's text")

        // The folder: one file per wording, oldest first, then the record.
        let files = ChecklistArchive.files(item: before.items[0], in: before, removedBy: .user, at: at(202),
                                           creatorDisplay: "@release-lead")
        expect(files.map(\.name) == ["1-2026-12-26-test-agent.md", "2-2026-12-26-cloud-opus-web-7k2p.md",
                                     "3-2026-12-26-you.md", ChecklistArchive.recordName],
               "the folder's files are named \(files.map(\.name))")
        let first = "# Wording 1 of 3\n\n- **Checklist:** Release (`\(before.id)`)\n- **Item ID:** `\(day)`\n"
            + "- **Written at:** 2026-12-26T01:54:20Z\n- **Written by:** Test agent · Agent\n\n## Text\n\nHuman: choose the day\n"
        expect(files[0].content == first, "the first wording's file reads:\n\(files[0].content)")
        expect(files[1].content.contains("- **Written by:** cloud-opus-web-7k2p · Web chat on claude.ai\n")
               && files[2].content.contains("- **Written by:** You · Click in Vitals\n")
               && files[2].content.hasSuffix("## Text\n\n\(three[2].text)\n"),
               "a wording's file does not say whether a web chat or a click wrote it")
        let record = files[3].content
        let parts = ["# Release\n", "- **Created by:** @release-lead (agent)\n", "- **Workspace:** `/work`\n",
                     "- **Assigned to:** agents\n", "- **Status when removed:** open\n",
                     "- **Added at:** 2026-12-26T01:54:20Z\n", "- **Added by:** Test agent · Agent\n",
                     "- **Removed at:** 2026-12-26T05:15:20Z\n", "- **Removed by:** You\n",
                     "## Item\n\n- [ ] \(three[2].text)\n",
                     "## Wordings\n\n- 1: [1-2026-12-26-test-agent.md](1-2026-12-26-test-agent.md), 2026-12-26T01:54:20Z, Test agent · Agent\n",
                     "- 3: [3-2026-12-26-you.md](3-2026-12-26-you.md), 2026-12-26T02:00:20Z, You · Click in Vitals\n"]
        for part in parts where !record.contains(part) { fail("checklist wordings: the record lacks \(part)in:\n\(record)") }
        // What nobody knows is said so, and a wording that was let go is named as missing.
        let unknown = ChecklistArchive.files(item: forgotten.items[0], in: forgotten, removedBy: .user, at: at(202))
        expect(unknown.map(\.name) == ["1.md", ChecklistArchive.recordName]
               && unknown[0].content.contains("- **Written at:** not known\n- **Written by:** not known\n")
               && unknown[1].content.contains("- 1: [1.md](1.md)\n"),
               "a wording nobody can date or name reads:\n\(unknown[0].content)")
        let many = ChecklistArchive.files(item: busy.items[0], in: busy, removedBy: .user, at: at(202))
        expect(many.count == WorkChecklist.wordingLimit + 1 && many[1].name == "11-2026-12-26-test-agent.md"
               && many[1].content.hasPrefix("# Wording 11 of 41\n")
               && many.last?.content.contains("- 2 to 10: not kept. An item keeps its first wording and its newest 31.\n") == true,
               "the record hides that wordings were let go")
    } catch {
        fail("checklist wordings: \(error.localizedDescription)")
    }
    print("ok    checklist wordings: an item keeps what it said past the activity, an old one claims no author, and the person's removal leaves no text behind")
}

// The window's removal is a move: the folder first, then the list, under one lock and from the file.
// A folder without the last wording, or a list that lost its text with no folder, would both lose it for good.
func runChecklistMoveChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    let web = ChecklistActor.hosted(chat: "opus-web-7k2p", via: "claude.ai")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-checklist-move-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist move: \(message)") }
    }
    func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
    func mode(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0
    }
    func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    do {
        let store = ChecklistStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let downloads = root.appendingPathComponent("vitalschecklist", isDirectory: true)
        let archive = ChecklistArchiveWriter(directory: downloads)
        let made = try store.create(title: "Release", workspace: "", actor: agent)
        let line = try store.add("Human: prüfen ob alles passt", to: made.id, actor: agent).items[0]
        let build = try store.add("Run the build", to: made.id, actor: agent).items[1]
        // The window read the list, and a web chat rewords the line before the click.
        _ = try store.edit(item: line.id, text: "Human: prüfen, ob wirklich alles passt", in: made.id, actor: web)
        expect(!FileManager.default.fileExists(atPath: downloads.path), "the folder was there before the first removal")

        let moved = try store.remove(item: line.id, in: made.id, actor: .user, movingTo: archive, creatorDisplay: "@release-lead")
        let files = names(moved.folder)
        expect(moved.folder.deletingLastPathComponent().standardizedFileURL == downloads.standardizedFileURL
               && moved.folder.lastPathComponent.hasSuffix("-pruefen-ob-wirklich-alles-passt-" + line.id.prefix(8)),
               "the item's folder is \(moved.folder.path)")
        expect(files.count == 3 && files[0].hasPrefix("1-") && files[0].hasSuffix("-test-agent.md")
               && files[1].hasPrefix("2-") && files[1].hasSuffix("-cloud-opus-web-7k2p.md") && files[2] == "removed.md",
               "the folder holds \(files)")
        expect(mode(moved.folder) == 0o700 && files.allSatisfy { mode(moved.folder.appendingPathComponent($0)) == 0o600 },
               "the folder or a file in it is readable by others")
        expect(text(moved.folder.appendingPathComponent(files[0])).hasSuffix("## Text\n\nHuman: prüfen ob alles passt\n")
               && text(moved.folder.appendingPathComponent(files[1])).hasSuffix("## Text\n\nHuman: prüfen, ob wirklich alles passt\n")
               && text(moved.folder.appendingPathComponent("removed.md")).contains("- **Created by:** @release-lead (agent)\n"),
               "the folder lacks the wording written just before the click")
        // The list on disk, read by another store value as the menu and the link do.
        let after = try ChecklistStore(directory: store.directory).load(made.id)
        let traces = after.audit.filter { $0.itemID == line.id }
        expect(after.revision == moved.list.revision && after.items.map(\.id) == [build.id]
               && traces.map(\.action) == ["added", "edited", "removed"] && traces.allSatisfy { $0.text == nil }
               && traces.last?.actor == .user && after.audit.first { $0.itemID == build.id }?.text == "Run the build",
               "the list on disk still tells the removed item's text, or lost another's: \(traces)")

        // A removal the list refuses writes nothing.
        let entries = names(downloads)
        var refused = 0
        do { _ = try store.remove(item: line.id, in: made.id, actor: .user, movingTo: archive) } catch ChecklistError.missingItem { refused += 1 }
        _ = try store.set(true, item: build.id, in: made.id, actor: agent)
        _ = try store.finish(made.id, actor: agent)
        do { _ = try store.remove(item: build.id, in: made.id, actor: .user, movingTo: archive) } catch ChecklistError.finished { refused += 1 }
        expect(refused == 2 && names(downloads) == entries, "a refused removal left a folder: \(names(downloads))")

        // A folder that cannot be made keeps the item on its list, text and all.
        _ = try store.reopen(made.id, actor: agent)
        let blocked = root.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: blocked)
        let revision = try store.load(made.id).revision
        var said = ""
        do {
            _ = try store.remove(item: build.id, in: made.id, actor: .user, movingTo: ChecklistArchiveWriter(directory: blocked))
        } catch let failure as ChecklistArchiveFailure {
            said = failure.localizedDescription
        }
        let kept = try store.load(made.id)
        expect(said.hasPrefix("Could not save item to \(blocked.path): ") && kept.revision == revision
               && kept.items.map(\.text) == ["Run the build"], "a folder that could not be written still took the item: \(said)")

        // A name that is taken is neither reused nor overwritten, and what else lies in the folder stays.
        let sentinel = downloads.appendingPathComponent("keep.txt")
        try "keep".write(to: sentinel, atomically: true, encoding: .utf8)
        let fixed = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z
        let copies = try (0..<3).map { _ in try archive.save(item: build, from: kept, removedBy: .user, at: fixed) }
        let stem = "2023-11-14-run-the-build-" + build.id.prefix(8)
        expect(copies.map(\.lastPathComponent) == [stem, stem + "-2", stem + "-3"]
               && copies.allSatisfy { names($0) == ["1-" + names($0)[0].dropFirst(2), "removed.md"] }
               && text(sentinel) == "keep" && names(moved.folder) == files,
               "a taken name was reused: \(copies.map(\.lastPathComponent))")
    } catch {
        fail("checklist move: \(error.localizedDescription)")
    }
    print("ok    checklist move: the window's removal writes the folder from the file, then the list, and a refusal or a failed write loses nothing")
}
