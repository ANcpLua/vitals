import Foundation
import VitalsCore
import VitalsKernel

// The watch decides when the person hears about an item. A missed case stays silent and a
// wrong one rings for something the person did themself, so each step names what it guards.

func runChecklistChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist watch: \(message)") }
    }
    do {
        var list = try WorkChecklist(title: "Release", workspace: "", actor: agent)
        try list.add("Human: old decision", actor: agent)
        var other = try WorkChecklist(title: "Second", workspace: "", actor: agent)
        var watch = WaitingWatch()
        expect(watch.update([list, other]).isEmpty, "the first reading announced what was already waiting")

        try list.add("Run the build", actor: agent)
        let build = list.items[1].id
        expect(watch.update([list, other]).isEmpty, "an agent's own item was announced")

        try list.add("Human: choose the day", actor: agent)
        try other.add("Sign the form", forHuman: true, actor: agent)
        let new = watch.update([list, other])
        expect(new.map(\.text) == ["Human: choose the day", "Sign the form"], "two new items were not both announced, in list order")
        expect(new.map(\.title) == ["Release", "Second"], "an item was announced under the wrong list")
        expect(watch.update([list, other]).isEmpty, "an item was announced twice")

        try list.assign(item: build, toHuman: true, actor: agent)
        expect(watch.update([list, other]).map(\.item) == [build], "an agent handing over an item was not announced")
        try list.assign(item: build, toHuman: false, actor: .user)
        _ = watch.update([list, other])
        try list.assign(item: build, toHuman: true, actor: .user)
        expect(watch.update([list, other]).isEmpty, "the person assigning an item to themself was announced to them")

        let day = list.items[2].id
        try list.set(true, item: day, actor: .user)
        _ = watch.update([list, other])
        try list.set(false, item: day, actor: .user)
        expect(watch.update([list, other]).isEmpty, "the person taking their own tick back was announced to them")
        try list.set(true, item: day, actor: .user)
        _ = watch.update([list, other])
        try list.set(false, item: day, actor: agent)
        expect(watch.update([list, other]).map(\.item) == [day], "an agent reopening the person's item was not announced")

        // After a restart the saved baseline announces what arrived while Vitals was not running.
        var restarted = WaitingWatch(known: watch.known)
        try other.add("Human: read the notes", actor: agent)
        expect(restarted.update([list, other]).map(\.text) == ["Human: read the notes"],
               "an item added while Vitals was not running stayed silent")

        var single = try WorkChecklist(title: "Release", workspace: "", actor: agent)
        try single.add("Human: choose", actor: agent)
        let one = WaitingWatch.notice(for: single.waiting)
        expect(one?.title == "Waiting for you" && one?.message == "Human: choose · Release", "the banner for one item is wrong")
        try single.add("Human: sign", actor: agent)
        try single.add("Human: read", actor: agent)
        let three = WaitingWatch.notice(for: single.waiting)
        expect(three?.title == "3 new items wait for you" && three?.message == "Human: choose, and 2 more",
               "the banner for several items is wrong")
        expect(WaitingWatch.notice(for: []) == nil, "an empty change made a banner")

        expect(WaitingBadge(waiting: 0) == nil && WaitingBadge(waiting: -1) == nil,
               "the menu bar got a waiting button with nothing waiting")
        let two = WaitingBadge(waiting: 2)
        expect(two?.title == "YOU 2" && two?.accessibilityLabel == "2 items waiting for you",
               "the waiting button for two items reads \(two?.title ?? "nothing") and \(two?.accessibilityLabel ?? "nothing")")
        expect(WaitingBadge(waiting: 1)?.accessibilityLabel == "1 item waiting for you",
               "the waiting button counts one item in the plural")
    } catch {
        fail("checklist watch: \(error.localizedDescription)")
    }
    print("ok    checklist watch: announces what an agent puts in front of the person, once, also after a restart")
}

// The menu app and the hosted-agents link read every list whenever one changes. Unchanged files
// must not be decoded again, and a changed, added or removed file must never be served stale.

func runChecklistStoreCacheChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-checklist-cache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func decodes() -> Int { ChecklistStore.decodes.withLock { $0 } }
    do {
        let store = ChecklistStore(directory: directory)
        let first = try store.create(title: "First", workspace: "", actor: agent)
        let second = try store.create(title: "Second", workspace: "", actor: agent)
        _ = try store.lists()
        let warm = decodes()
        let again = try store.lists()
        if decodes() != warm || again.count != 2 { fail("checklist store: a second read decoded \(decodes() - warm) unchanged files") }
        let changed = try store.add("Human: decide", to: first.id, actor: agent)
        // Another store value for the same folder stands for the menu and the link reading after a CLI write.
        let reread = try ChecklistStore(directory: directory).lists()
        guard decodes() == warm + 1, reread.first(where: { $0.id == first.id })?.revision == changed.revision,
              reread.first(where: { $0.id == first.id })?.waitingForHuman.count == 1,
              reread.first(where: { $0.id == second.id })?.revision == second.revision else {
            fail("checklist store: after one list changed, \(decodes() - warm) files were decoded or a stale list came back")
        }
        try FileManager.default.removeItem(at: directory.appendingPathComponent(second.id + ".json"))
        let remaining = try store.lists()
        if remaining.map(\.id) != [first.id] { fail("checklist store: a removed list was still served") }
        if (try? store.load(second.id)) != nil { fail("checklist store: a removed list could still be loaded") }
    } catch {
        fail("checklist store: \(error.localizedDescription)")
    }
    print("ok    checklist store: unchanged lists are not decoded again, a changed or removed one is never served stale")
}

// The person's reason for handing an item back is read by an agent that sees only the list, so the
// note names the item it is about.
func runChecklistHandBackChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist hand back: \(message)") }
    }
    expect(ChecklistHandBack.note(reason: "  \n ", item: "Human: choose the release day") == nil,
           "an empty reason still made a note")
    let short = ChecklistHandBack.note(reason: "  It was a Sunday ", item: "Human: choose the release day")
    expect(short == "Handed back \"choose the release day\": It was a Sunday", "the note reads: \(short ?? "nothing")")
    let long = ChecklistHandBack.note(reason: "The window opened in a corner",
                                      item: "Human: try the launcher, then tick this. 1) Click the readings")
    expect(long == "Handed back \"try the launcher, then tick this. 1) Cli…\": The window opened in a corner",
           "the note on a long item reads: \(long ?? "nothing")")
    let plain = ChecklistHandBack.note(reason: "Not mine", item: "Sign the form")
    expect(plain == "Handed back \"Sign the form\": Not mine", "the note on an item without the Human prefix reads: \(plain ?? "nothing")")
    expect(short.map { !ChecklistItem.addressesHuman($0) } == true, "the note would wait for the person instead of the agents")
    print("ok    checklist hand back: the note names the item, carries the reason, and is for the agents")
}

// The text alone decides whose an item is when an agent adds it without a flag, also from a
// hosted chat. A miss hides a step from the person; a false match puts an agent's work in front of them.
func runChecklistTextChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    // The colon may come at most 40 characters after the comma.
    let commaLimit = "Human," + String(repeating: "x", count: 39) + ": sign"
    let pastLimit = "Human," + String(repeating: "x", count: 40) + ": sign"
    let table: [(text: String, forHuman: Bool, what: String)] = [
        ("Human: choose the release day", true, "the plain form"),
        ("human: choose the release day", true, "the plain form in lower case"),
        ("Human (optional): read the notes", true, "the form with a note in parentheses"),
        ("Human, tomorrow: sign the form", true, "the form with a comma"),
        ("Mensch: unterschreiben", true, "the German plain form"),
        ("Mensch, morgen: unterschreiben", true, "the German form with a comma"),
        (commaLimit, true, "a colon 40 characters after the comma"),
        (pastLimit, false, "a colon 41 characters after the comma"),
        ("Human, after the build and the release notes are done: sign", false, "a long comma form"),
        ("Humane review of the copy", false, "a word that only starts with Human"),
        ("Human review: the copy", false, "Human followed by another word"),
        ("Human (optional: read the notes", false, "an unclosed parenthesis"),
        ("Run the build", false, "an agent's item"),
    ]
    for row in table where ChecklistItem.addressesHuman(row.text) != row.forHuman {
        fail("checklist text: \(row.what) should \(row.forHuman ? "" : "not ")wait for the person: \(row.text)")
    }
    do {
        var list = try WorkChecklist(title: "Release", workspace: "", actor: agent)
        for row in table { try list.add(row.text, actor: agent) }
        if list.items.map(\.forHuman) != table.map(\.forHuman) {
            fail("checklist text: add without a flag did not follow the text")
        }
        try list.add("Human: choose the day", forHuman: false, actor: agent)
        try list.add("Sign the form", forHuman: true, actor: agent)
        if list.items.suffix(2).map(\.forHuman) != [false, true] {
            fail("checklist text: an explicit flag did not override the text")
        }
        // Creator persists past the 128-event audit window and resolves renamed roster peers.
        for i in 0..<130 { try list.add("Step \(i)", actor: agent) }
        if list.audit.contains(where: { $0.action == "created" }) || list.creator != agent {
            fail("checklist creator did not survive audit pruning")
        }
        let renamedPeer = AgentMailPeer(
            name: "claude-orig-1234", label: "orig", harness: "claude", session: "s1",
            live: true, cwd: "/work", address: "release-lead", aliases: ["Test agent"]
        )
        let shown = WorkChecklist.displayCreator(agent, peers: [renamedPeer])
        if shown.label != "@release-lead" || shown.detail != "created as Test agent" || !shown.isLive {
            fail("checklist creator roster lookup failed: \(shown)")
        }
        // Archive filename folds German umlauts, strips Human: prefix and disambiguates suffixes.
        let sampleItem = list.items.first!
        let fixed = Date(timeIntervalSince1970: 1_796_342_400) // 2026-12-04T00:00:00Z
        let name1 = ChecklistArchive.filename(for: sampleItem, date: fixed)
        let name2 = ChecklistArchive.filename(for: sampleItem, date: fixed, suffix: 2)
        if !name1.hasPrefix("2026-12-04-choose-the-release-day-") || !name1.hasSuffix(".md")
            || !name2.hasSuffix("-2.md") {
            fail("checklist archive filename unexpected: \(name1) / \(name2)")
        }
        let removed = try list.remove(item: sampleItem.id, actor: .user, date: fixed)
        if removed.id != sampleItem.id || list.items.contains(where: { $0.id == sampleItem.id })
            || list.audit.last?.action != "removed" {
            fail("checklist remove did not drop the item or record an audit event")
        }
    } catch {
        fail("checklist text: \(error.localizedDescription)")
    }
    print("ok    checklist text: Human and Mensch forms wait for the person, Humane and a long comma form do not")
}
