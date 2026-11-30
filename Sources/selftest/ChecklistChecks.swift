import Foundation
import VitalsCore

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
    } catch {
        fail("checklist watch: \(error.localizedDescription)")
    }
    print("ok    checklist watch: announces what an agent puts in front of the person, once, also after a restart")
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
    } catch {
        fail("checklist text: \(error.localizedDescription)")
    }
    print("ok    checklist text: Human and Mensch forms wait for the person, Humane and a long comma form do not")
}
