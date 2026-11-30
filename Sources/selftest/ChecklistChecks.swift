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
