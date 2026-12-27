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
        let helper = ChecklistActor(name: "Helper agent", human: false)
        try single.add("Run smoke", actor: helper)
        let helperItem = single.items[1].id
        expect(single.waiting.first?.createdBy == agent, "waiting entry did not carry the checklist creator")
        expect(single.itemAdder(for: single.items[0].id) == agent && single.itemAdder(for: helperItem) == helper,
               "itemAdder did not return each item's author")
        let one = WaitingWatch.notice(for: single.waiting)
        expect(one?.title == "If you like" && one?.message == "Choose · Test agent · Release",
               "the banner for one item is wrong: \(one?.message ?? "nil")")
        let anonymous = ChecklistWaiting(list: single.id, title: "Release", workspace: "", item: single.items[0].id,
                                         text: "Human: choose", createdBy: nil)
        expect(WaitingWatch.notice(for: [anonymous])?.message == "Choose · Release",
               "the banner without a creator fell back wrongly")
        try single.add("Human: sign", actor: agent)
        try single.add("Human: read", actor: agent)
        let three = WaitingWatch.notice(for: single.waiting)
        expect(three?.title == "3 new under I have time" && three?.message == "Choose, and 2 more",
               "the banner for several items is wrong")
        expect(WaitingWatch.notice(for: []) == nil, "an empty change made a banner")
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
        let titled = WorkChecklist.otherNames(of: agent, peers: [renamedPeer], titles: ["claude-orig-1234": "px-example"])
        let labelled = WorkChecklist.otherNames(of: agent, peers: [renamedPeer])
        let unknown = WorkChecklist.otherNames(of: agent, peers: [])
        if titled.title != "px-example" || titled.former != ["Test agent"] || labelled.title != "orig"
            || unknown.title != nil || !unknown.former.isEmpty {
            fail("an agent's other names: \(titled), \(labelled), \(unknown)")
        }
        // The archive folder's name strips the Human: prefix, ends in the item's short ID and tells a second one apart.
        let sampleItem = list.items.first!
        let fixed = Date(timeIntervalSince1970: 1_796_342_400) // 2026-12-04T00:00:00Z
        let name1 = ChecklistArchive.folderName(for: sampleItem, date: fixed)
        let name2 = ChecklistArchive.folderName(for: sampleItem, date: fixed, suffix: 2)
        if name1 != "2026-12-04-choose-the-release-day-" + sampleItem.id.prefix(8) || name2 != name1 + "-2" {
            fail("checklist archive folder name unexpected: \(name1) / \(name2)")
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

// An agent rewords or takes away an item from the shell. The item must stay the same item for
// whoever holds its ID, the person must hear about a line that only now addresses them, and the
// lines the person agrees to with a tick on the agent-mail lists must stay out of an agent's reach.
func runChecklistEditChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist edit: \(message)") }
    }
    func refused(_ expected: ChecklistError, _ body: () throws -> Void) -> Bool {
        do { try body() } catch let error as ChecklistError { return error == expected } catch { return false }
        return false
    }
    do {
        var list = try WorkChecklist(title: "Release", workspace: "", actor: agent)
        try list.add("Run the biuld", actor: agent)
        try list.add("Human: choose the day", actor: agent)
        try list.add("Sign the form", forHuman: true, actor: agent)
        try list.add("Deploy", actor: agent)
        let build = list.items[0].id, day = list.items[1].id, form = list.items[2].id, deploy = list.items[3].id
        try list.set(true, item: build, actor: agent)
        var watch = WaitingWatch()
        _ = watch.update([list])

        var revision = list.revision
        try list.edit(item: build, text: "  Run the build\n", actor: agent)
        let fixed = list.items[0]
        expect(fixed.id == build && fixed.text == "Run the build" && fixed.done && !fixed.forHuman,
               "a corrected item lost its ID, its tick or its owner: \(fixed)")
        expect(list.revision == revision + 1 && list.audit.last?.action == "edited"
               && list.audit.last?.itemID == build && list.audit.last?.text == "Run the build"
               && list.audit.last?.actor == agent, "the edit was not recorded once, with the new text and its author")
        expect(list.items.map(\.id) == [build, day, form, deploy], "an edit moved the item in the list")
        try list.edit(item: build, text: "Run the build ", actor: agent)
        expect(list.revision == revision + 1, "an edit to the same text made a new revision")
        let nobody = ChecklistActor(name: " ", human: false)
        expect(refused(.emptyText) { try list.edit(item: build, text: " \n", actor: agent) }, "an empty text was accepted")
        expect(refused(.missingItem) { try list.edit(item: "no such item", text: "Other", actor: agent) },
               "an unknown item was edited")
        expect(refused(.emptyActor) { try list.edit(item: build, text: "Other", actor: nobody) },
               "an edit without an author was accepted")
        expect(list.revision == revision + 1 && list.items[0].text == "Run the build", "a refused edit changed the list")

        // Rewording keeps whose item it is, with the prefix and without it.
        try list.edit(item: day, text: "Human: choose the release day", actor: agent)
        try list.edit(item: form, text: "Sign the form on page 2", actor: agent)
        expect(list.items[1].forHuman && list.items[2].forHuman && list.revision == revision + 3,
               "rewording an item of the person's moved it or recorded more than the edit")
        expect(watch.update([list]).isEmpty, "a reworded item was announced a second time")
        try list.assign(item: day, toHuman: false, actor: .user)
        try list.edit(item: day, text: "Human: choose the release day, not a Sunday", actor: agent)
        expect(!list.items[1].forHuman && list.audit.last?.action == "edited",
               "rewording a line the person handed back put it in front of them again")
        _ = watch.update([list])

        // The prefix decides only when the edit adds it or takes it away.
        revision = list.revision
        try list.edit(item: deploy, text: "Human: deploy by hand", actor: agent)
        expect(list.items[3].forHuman && list.revision == revision + 2
               && list.audit.suffix(2).map(\.action) == ["edited", "assigned to human"]
               && list.audit.last?.text == "Human: deploy by hand" && list.audit.last?.actor == agent,
               "an edit that addresses the person did not hand them the item as a step of its own")
        expect(watch.update([list]).map(\.item) == [deploy], "a line an agent turned towards the person stayed silent")
        try list.edit(item: deploy, text: "Deploy", actor: agent)
        expect(!list.items[3].forHuman && list.audit.last?.action == "assigned to agents",
               "an edit that drops the prefix left the item in front of the person")
        try list.edit(item: form, text: "Human: sign the form", actor: agent)
        expect(list.items[2].forHuman && list.audit.last?.action == "edited",
               "an item that already waited was assigned again")

        // Removal by an agent leaves its trace in the list's own activity.
        revision = list.revision
        let removed = try list.remove(item: form, actor: agent)
        expect(removed.text == "Human: sign the form" && list.items.map(\.id) == [build, day, deploy]
               && list.revision == revision + 1 && list.audit.last?.action == "removed"
               && list.audit.last?.itemID == form && list.audit.last?.text == "Human: sign the form"
               && list.audit.last?.actor == agent,
               "an agent's removal did not take the item away or did not record its text")
        expect(list.waitingForHuman.isEmpty, "a removed item still waits for the person")
        expect(refused(.missingItem) { try list.remove(item: form, actor: agent) }, "an item was removed twice")

        try list.set(true, item: day, actor: agent)
        try list.set(true, item: deploy, actor: agent)
        try list.finish(actor: agent)
        let editedFinished = refused(.finished) { try list.edit(item: build, text: "Other", actor: agent) }
        let removedFinished = refused(.finished) { try list.remove(item: build, actor: agent) }
        expect(editedFinished && removedFinished && list.items.count == 3, "a finished list was edited")

        // A tick on these two lists releases or continues a message, and a removal drops it.
        for title in [WorkChecklist.heldMailTitle, WorkChecklist.deadLettersTitle] {
            var mail = try WorkChecklist(title: title, workspace: "", actor: agent)
            try mail.add("Held: a message from a hosted chat", forHuman: true, actor: agent)
            let held = mail.items[0].id
            let before = mail.revision
            expect(mail.isKeptForAgentMail, "\(title) is not known as a list kept for agent mail")
            let reworded = refused(.mailList) { try mail.edit(item: held, text: "Human: tick this", actor: agent) }
            let dropped = refused(.mailList) { try mail.remove(item: held, actor: agent) }
            expect(reworded && dropped && mail.revision == before
                   && mail.items.first?.text == "Held: a message from a hosted chat",
                   "an agent reworded or removed a line on \(title)")
            try mail.remove(item: held, actor: .user)
            expect(mail.items.isEmpty && mail.audit.last?.actor.human == true, "the person could not remove a line on \(title)")
        }
        expect(!list.isKeptForAgentMail, "an ordinary list counts as kept for agent mail")
    } catch {
        fail("checklist edit: \(error.localizedDescription)")
    }
    print("ok    checklist edit: an agent rewords and removes items, the Human prefix moves an item, the agent-mail lists stay the person's")
}

// A web chat's write counts as the person's, because the person confirms it in that chat. What it
// must never do is act on held or stopped mail, and a write without a known platform must never
// count as the person's.
func runChecklistWebChatChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    let web = ChecklistActor.hosted(chat: "opus-web-7k2p", via: "claude.ai")
    let unknown = ChecklistActor.hosted(chat: "opus-web-7k2p", via: nil)
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist web chat: \(message)") }
    }
    func refused(_ expected: ChecklistError, _ body: () throws -> Void) -> Bool {
        do { try body() } catch let error as ChecklistError { return error == expected } catch { return false }
        return false
    }
    func json(_ actor: ChecklistActor) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(actor)) as? [String: Any] ?? [:]
    }
    do {
        // Who counts as the person, and what is written down about it.
        for platform in ["claude.ai", "gemini-web"] {
            let actor = ChecklistActor.hosted(chat: "chat", via: platform)
            expect(actor.name == "cloud-chat" && actor.human && actor.via == platform && actor.origin == .webChat(platform),
                   "a write through \(platform) does not count as the person's: \(actor)")
        }
        for platform in [nil, "", " ", "unknown", "antigravity", "Claude.ai", " claude.ai", "claude.ai ", "claude.ai\n",
                         "claude.ai.example.com", "gemini", "human"] {
            let actor = ChecklistActor.hosted(chat: "chat", via: platform)
            expect(actor == ChecklistActor(name: "cloud-chat", human: false) && actor.via == nil && actor.origin == .agent,
                   "a write with the platform \(platform ?? "none") counts as the person's or keeps its platform: \(actor)")
        }
        expect(ChecklistActor(name: "cloud-chat (claude.ai)", human: false).origin == .agent && agent.via == nil
               && ChecklistActor.user.via == nil && ChecklistActor.user.origin == .click, "a plain author has a platform")
        expect(try Set(json(web).keys) == ["name", "human", "via"] && Set(json(agent).keys) == ["name", "human"]
               && Set(json(.user).keys) == ["name", "human"], "via is written when it is not set, or missing when it is")
        let old = try JSONDecoder().decode(ChecklistActor.self, from: Data(#"{"name":"You","human":true}"#.utf8))
        let kept = try JSONDecoder().decode(ChecklistActor.self, from: JSONEncoder().encode(web))
        expect(old == .user && kept == web, "an author written without via did not load, or one with via changed on the way")

        // The activity names a web chat with its platform and tells the three kinds apart.
        let authors = [ChecklistActor.user, web, agent]
        expect(authors.map(\.label) == ["You", "cloud-opus-web-7k2p (claude.ai)", "Test agent"],
               "the labels read \(authors.map(\.label))")
        expect(authors.map(\.origin.caption) == ["Click in Vitals", "Web chat on claude.ai", "Agent"]
               && Set(authors.map(\.origin.symbol)).count == 3, "the activity does not tell a click, a web chat and an agent apart")
        expect(WorkChecklist.displayCreator(web).label == "cloud-opus-web-7k2p (claude.ai)", "an item's author hides its platform")
        // agent-mail shows a web chat by its number. A local agent that takes its name is not it.
        let numbered = AgentMailPeer(name: "cloud-opus-web-7k2p", label: "opus-web-7k2p", harness: "cloud", session: "opus-web-7k2p",
                                     live: true, cwd: "", address: "cloud-07")
        let taken = AgentMailPeer(name: "claude-example-1", label: "x", harness: "claude", session: "s1", live: true, cwd: "/work",
                                  address: "local-08", aliases: ["cloud-opus-web-7k2p"])
        let byNumber = WorkChecklist.displayCreator(web, peers: [taken, numbered])
        expect(byNumber.label == "@cloud-07 (claude.ai)" && byNumber.detail == "created as cloud-opus-web-7k2p" && byNumber.isLive,
               "a web chat's number is missing: \(byNumber)")
        expect(WorkChecklist.displayCreator(web, peers: [taken]).label == "cloud-opus-web-7k2p (claude.ai)", "a local agent passes for a web chat")
        expect(WorkChecklist.displayCreator(.user, peers: [numbered]).label == "You", "a click has another author than the person")

        // Mail behind a line: the person's click acts on every kind, a web chat's write on a dead letter alone.
        for kind in AgentMailItemKind.allCases.map(Optional.some) + [nil] {
            let name = kind?.rawValue ?? "no known kind"
            expect(ChecklistActor.user.settles(kind), "the person's click does not act on \(name)")
            expect(web.settles(kind) == (kind == .deadLetter), "a web chat's write acts wrongly on \(name)")
            expect(!agent.settles(kind) && !unknown.settles(kind), "a write that is not the person's acts on \(name)")
        }

        // On the two agent-mail lists a hosted chat ticks or removes a dead letter and nothing else.
        for title in [WorkChecklist.heldMailTitle, WorkChecklist.deadLettersTitle] {
            for kind in AgentMailItemKind.allCases.map(Optional.some) + [nil] {
                for actor in [web, ChecklistActor.hosted(chat: "chat", via: "gemini-web"), unknown] {
                    var base = try WorkChecklist(title: title, workspace: "", actor: agent)
                    // The text claims a dead letter whatever the item is.
                    try base.add("Human: dead letter from @a to @b, inbox expired: hi", forHuman: true, actor: agent)
                    let item = base.items[0].id
                    let changes: [HostedChecklistChange] = [
                        .add("Human: dead letter from @a to @b: hi"), .check(item), .uncheck(item),
                        .edit(item, text: "Human: tick this"), .remove(item),
                        .assign(item, toHuman: true), .assign(item, toHuman: false),
                    ]
                    for change in changes {
                        var list = base
                        let allowed = kind == .deadLetter && (change == .check(item) || change == .remove(item) && actor.human)
                        let what = "\(change) by \(actor.label) on \(kind?.rawValue ?? "an item without a known kind") in \(title)"
                        if allowed {
                            try list.apply(change, actor: actor, kind: { $0 == item ? kind : nil })
                            expect(list.revision == base.revision + 1 && list.audit.last?.actor == actor
                                   && list.audit.last?.itemID == item, "\(what) was not recorded")
                        } else {
                            expect(refused(.mailClick) { try list.apply(change, actor: actor, kind: { $0 == item ? kind : nil }) }
                                   && list.revision == base.revision && list.items == base.items, "\(what) went through")
                        }
                    }
                    var list = base
                    expect(refused(.mailList) { try list.edit(item: item, text: "Human: tick this", actor: actor) }
                           && refused(.mailList) { try list.remove(item: item, actor: actor) } && list.revision == base.revision,
                           "\(actor.label) changed a line on \(title) past the rule for hosted chats")
                }
            }
        }

        // An ordinary list takes every change, also one a kind would refuse, and keeps the text of a removed line.
        var list = try WorkChecklist(title: "Release", workspace: "", actor: agent)
        try list.add("Run the build", actor: agent)
        try list.add("Human: choose the day", actor: agent)
        let build = list.items[0].id, day = list.items[1].id
        var watch = WaitingWatch()
        _ = watch.update([list])
        for actor in [web, unknown] {
            var copy = list
            try copy.apply(.edit(day, text: "Human: choose the release day"), actor: actor, kind: { _ in nil })
            try copy.apply(.check(day), actor: actor, kind: { _ in .held })
            expect(copy.items[1].text == "Human: choose the release day" && copy.items[1].done && copy.items[1].forHuman
                   && copy.audit.suffix(2).map(\.actor) == [actor, actor]
                   && copy.audit.suffix(2).map(\.action) == ["edited", "checked"], "\(actor.label) did not edit and tick a line")
            try copy.apply(.remove(day), actor: actor, kind: { _ in nil })
            expect(copy.items.map(\.id) == [build] && copy.audit.last?.action == "removed"
                   && copy.audit.last?.text == "Human: choose the release day" && copy.audit.last?.actor == actor,
                   "a removed line left no trace with its text")
            let human = try copy.changes(since: list.revision, humanOnly: true).events
            expect(human.map(\.actor) == (actor.human ? [web, web, web] : []),
                   "the person's changes list \(human.count) writes by \(actor.label)")
            expect(refused(.missingItem) { try copy.apply(.remove(day), actor: actor, kind: { _ in nil }) }, "a line was removed twice")
        }

        // A line a web chat puts in front of the person is news to them; their own click is not.
        try list.apply(.add("Human: read the notes"), actor: web, kind: { _ in nil })
        expect(watch.update([list]).map(\.text) == ["Human: read the notes"], "a web chat's new line stayed silent")
        try list.apply(.edit(build, text: "Human: run the build"), actor: web, kind: { _ in nil })
        expect(watch.update([list]).map(\.item) == [build], "a line a web chat turned towards the person stayed silent")
        try list.apply(.check(day), actor: web, kind: { _ in nil })
        expect(watch.update([list]).isEmpty, "a web chat's tick was announced")
        try list.apply(.uncheck(day), actor: web, kind: { _ in nil })
        expect(watch.update([list]).map(\.item) == [day], "a line a web chat reopened stayed silent")
        try list.assign(item: day, toHuman: false, actor: .user)
        _ = watch.update([list])
        try list.apply(.assign(day, toHuman: true), actor: web, kind: { _ in nil })
        expect(watch.update([list]).map(\.item) == [day], "a line a web chat assigned to the person stayed silent")
        try list.set(true, item: day, actor: .user)
        _ = watch.update([list])
        try list.set(false, item: day, actor: .user)
        expect(watch.update([list]).isEmpty, "the person's own click was announced to them")

        // The banner names who put the line there, also on a list the person made.
        for (author, name) in [(web, "cloud-opus-web-7k2p (claude.ai)"), (unknown, "cloud-opus-web-7k2p"), (agent, "Test agent")] {
            var own = try WorkChecklist(title: "Trip", workspace: "", actor: .user)
            try own.add("Pack", actor: .user)
            var bell = WaitingWatch()
            _ = bell.update([own])
            try own.apply(.add("Human: approve the deploy"), actor: author, kind: { _ in nil })
            let added = WaitingWatch.notice(for: bell.update([own]))?.message
            try own.apply(.assign(own.items[0].id, toHuman: true), actor: author, kind: { _ in nil })
            let assigned = WaitingWatch.notice(for: bell.update([own]))?.message
            expect(added == "Approve the deploy · \(name) · Trip" && assigned == "Pack · \(name) · Trip",
                   "the banner reads \(added ?? "nothing") and \(assigned ?? "nothing")")
        }
    } catch {
        fail("checklist web chat: \(error.localizedDescription)")
    }
    print("ok    checklist web chat: counts as the person's only with a known platform, closes dead letters alone, and is announced")
}

// The window says under every item when and by whom it was added and when it last changed, so that no
// agent has to write it into the text. A date that nobody knows must stay away, and a list with a long
// activity must not forget one.
func runChecklistItemHistoryChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    let web = ChecklistActor.hosted(chat: "opus-web-7k2p", via: "claude.ai")
    let start = Date(timeIntervalSince1970: 1_798_030_000) // 2026-12-23T12:46:40Z
    func at(_ minutes: Int) -> Date { start.addingTimeInterval(Double(minutes) * 60) }
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist item history: \(message)") }
    }
    /// The list as the store writes it, `older` as a Vitals wrote it that kept no dates on the items.
    func file(_ list: WorkChecklist, older: Bool = false, change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard var json = try JSONSerialization.jsonObject(with: encoder.encode(list)) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { fail("checklist item history: a list is no JSON object") }
        if older { json["items"] = items.map { $0.filter { !["addedAt", "addedBy", "changedAt", "wordings"].contains($0.key) } } }
        change(&json)
        return try JSONSerialization.data(withJSONObject: json)
    }
    func read(_ data: Data) throws -> WorkChecklist {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(WorkChecklist.self, from: data)
    }
    do {
        var list = try WorkChecklist(title: "Release", workspace: "", actor: agent, date: start)
        try list.add("Run the build", actor: agent, date: at(1))
        try list.add("Human: choose the day", actor: web, date: at(2))
        let build = list.items[0].id, day = list.items[1].id
        expect(list.items.map(\.addedAt) == [at(1), at(2)] && list.items.map(\.addedBy) == [agent, web]
               && list.items.allSatisfy { $0.changedAt == nil }, "a new item does not say when and by whom it was added")

        let changes: [(what: String, make: (inout WorkChecklist, Date) throws -> Void)] = [
            ("a tick", { try $0.set(true, item: day, actor: .user, date: $1) }),
            ("a tick taken back", { try $0.set(false, item: day, actor: .user, date: $1) }),
            ("an edit", { try $0.edit(item: day, text: "Human: choose the release day", actor: agent, date: $1) }),
            ("handing it to the agents", { try $0.assign(item: day, toHuman: false, actor: .user, date: $1) }),
            ("handing it to the person", { try $0.assign(item: day, toHuman: true, actor: agent, date: $1) }),
        ]
        for (index, change) in changes.enumerated() {
            try change.make(&list, at(10 + index))
            expect(list.items[1].changedAt == at(10 + index) && list.items[1].addedAt == at(2) && list.items[1].addedBy == web
                   && list.items[0].changedAt == nil, "\(change.what) is not the item's last change, or touched another date")
        }
        let settled = list.items
        try list.set(false, item: day, actor: agent, date: at(20))
        try list.edit(item: day, text: " Human: choose the release day ", actor: agent, date: at(21))
        try list.assign(item: day, toHuman: true, actor: agent, date: at(22))
        try list.add("Later", actor: agent, date: at(23))
        try list.remove(item: list.items[2].id, actor: agent, date: at(24))
        expect(list.items == settled, "a write that changes nothing on an item moved its dates")

        // As many events on another item as the activity keeps.
        for turn in 0..<WorkChecklist.auditLimit {
            try list.set(turn % 2 == 0, item: build, actor: agent, date: at(100 + turn))
        }
        expect(!list.audit.contains { $0.itemID == day } && list.items[1] == settled[1] && list.items[0].addedAt == at(1),
               "an item forgot its dates together with the activity")
        expect(try read(file(list)).items == list.items, "the dates did not survive the file")

        // A file from before: the activity fills in what it still tells, and nothing is made up.
        let older = try read(file(list, older: true)).items
        expect(older[1].addedAt == nil && older[1].addedBy == nil && older[1].changedAt == nil
               && older[1].history(adder: nil).isEmpty, "an item nobody knows a date of got one: \(older[1])")
        expect(older[0].addedAt == nil && older[0].addedBy == nil && older[0].changedAt == at(99 + WorkChecklist.auditLimit),
               "an item whose last change is known, and its beginning not, says something else: \(older[0])")
        // Another program's own form of a date or a name counts as unknown and leaves the list readable.
        let foreign = try read(file(list) { json in
            guard var items = json["items"] as? [[String: Any]] else { return }
            items[1].merge(["addedAt": "2026-12-23T12:48:40Z", "addedBy": "some-agent", "changedAt": ["at": 1],
                            "wordings": "none"]) { $1 }
            json["items"] = items
        }).items
        expect(foreign[1] == older[1] && foreign[0] == list.items[0], "a badly written date is not simply unknown: \(foreign[1])")
        try list.add("Write the notes", actor: web, date: at(400))
        try list.edit(item: list.items[2].id, text: "Write the release notes", actor: agent, date: at(401))
        let refilled = try read(file(list, older: true))
        expect(refilled.items[2].addedAt == at(400) && refilled.items[2].addedBy == web && refilled.items[2].changedAt == at(401)
               && refilled.wordings(of: refilled.items[2]) == list.items[2].wordings,
               "the activity did not fill in a whole item")

        // A program that writes the file itself records an event and leaves the dates as they were. A
        // move within the list, which one did, is no change of the item.
        let later = try read(file(list) { json in
            var events = json["audit"] as? [[String: Any]] ?? []
            for (action, minute) in [("checked", 500), ("reordered", 600)] {
                var event = events[events.count - 1]
                event["action"] = action
                event["date"] = at(minute).timeIntervalSince1970 * 1000
                event["itemID"] = day
                events.append(event)
            }
            json["audit"] = events
        }).items[1]
        expect(later.changedAt == at(500) && later.addedAt == at(2) && later.addedBy == web,
               "the activity's later change did not count, or a move did: \(later)")

        // The words, in local time and with the year only when it is another one.
        guard let vienna = TimeZone(identifier: "Europe/Vienna"), let auckland = TimeZone(identifier: "Pacific/Auckland") else {
            fail("checklist item history: a time zone is missing")
        }
        func words(_ item: ChecklistItem, by name: String? = "helper", now: Date = at(600), in zone: TimeZone = vienna) -> [String] {
            item.history(adder: name, now: now, locale: Locale(identifier: "en_GB"), timeZone: zone)
        }
        func reads(_ part: String, _ start: String, _ pieces: String..., without absent: String = "2026") -> Bool {
            part.hasPrefix(start) && pieces.allSatisfy(part.contains) && !part.contains(absent)
        }
        let line = words(list.items[1])
        expect(line.count == 2 && reads(line[0], "Added 23 Dec", "13:48", " by helper") && reads(line[1], "Changed 23 Dec", "14:00"),
               "the line reads \(line)")
        let abroad = words(list.items[1], in: auckland)
        expect(abroad.count == 2 && reads(abroad[0], "Added 24 Dec", "01:48"), "the line is not in local time: \(abroad)")
        // 2027-01-01 00:30 in Vienna, still 2026 in UTC.
        let newYear = Date(timeIntervalSince1970: 1_798_759_800)
        let lastYear = words(list.items[1], now: newYear)
        expect(lastYear.count == 2 && lastYear.allSatisfy { $0.contains("23 Dec 2026") }, "last year's line hides its year: \(lastYear)")
        var fresh = try WorkChecklist(title: "Fresh", workspace: "", actor: agent, date: newYear)
        try fresh.add("Sweep the floor", actor: agent, date: newYear)
        let firstMinutes = words(fresh.items[0], now: newYear.addingTimeInterval(3600))
        expect(firstMinutes.count == 1 && reads(firstMinutes[0], "Added 1 Jan", "00:30", without: "2027"),
               "an item of the current local year names its year: \(firstMinutes)")
        try fresh.set(true, item: fresh.items[0].id, actor: agent, date: newYear.addingTimeInterval(59))
        expect(words(fresh.items[0], now: newYear) == firstMinutes, "a change in the minute of the adding says the same time twice")
        try fresh.set(false, item: fresh.items[0].id, actor: agent, date: newYear.addingTimeInterval(60))
        expect(words(fresh.items[0], now: newYear).count == 2, "a change a minute after the adding is left out")
        let half = words(older[0], by: nil)
        expect(half.count == 1 && reads(half[0], "Changed 23 Dec"), "an item with a forgotten beginning reads \(half)")
    } catch {
        fail("checklist item history: \(error.localizedDescription)")
    }
    print("ok    checklist item history: an item keeps when and by whom it was added and its last change, older files say only what is known")
}

// Compact CLI projections omit audit/items by default while keeping the fields callers act on.
func runChecklistProjectionChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist projection: \(message)") }
    }
    func encodeObject(_ value: some Encodable) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            fail("checklist projection: encoded value was not a JSON object")
        }
        return object
    }
    do {
        var openA = try WorkChecklist(title: "Open A", workspace: "/work/a", actor: agent)
        try openA.add("Build", actor: agent)
        let item = openA.items[0]

        var doneA = try WorkChecklist(title: "Done A", workspace: "/work/a", actor: agent)
        try doneA.add("Ship", actor: agent)
        try doneA.set(true, item: doneA.items[0].id, actor: agent)
        try doneA.finish(actor: agent)

        let openB = try WorkChecklist(title: "Open B", workspace: "/work/b", actor: agent)
        let summaries = [openA, openB, doneA].map(ChecklistSummary.init)

        expect(ChecklistSummary.filter(summaries, includeFinished: false).map(\.id) == [openA.id, openB.id],
               "open-only summary filter included a finished checklist")
        expect(ChecklistSummary.filter(summaries, includeFinished: true).map(\.id) == [openA.id, openB.id, doneA.id],
               "all-summaries filter dropped a checklist")
        expect(ChecklistSummary.filter(summaries, includeFinished: false, workspace: "/work/a").map(\.id) == [openA.id],
               "workspace + open-only filter did not match exactly the open list in /work/a")
        expect(ChecklistSummary.filter(summaries, includeFinished: true, workspace: "/work/a").map(\.id) == [openA.id, doneA.id],
               "workspace + includeFinished filter did not include both lists in /work/a")

        let viewObj = try encodeObject(ChecklistView(openA))
        expect(viewObj["audit"] == nil, "ChecklistView included audit")
        expect((viewObj["id"] as? String) == openA.id && (viewObj["revision"] as? Int) == openA.revision
               && (viewObj["title"] as? String) == "Open A" && (viewObj["workspace"] as? String) == "/work/a",
               "ChecklistView dropped core fields: \(viewObj)")
        // A long list keeps its open items and the newest done ones, in its own order; a short one is whole.
        var long = try WorkChecklist(title: "Long", workspace: "", actor: agent)
        for number in 0..<60 {
            try long.add("\(number) " + String(repeating: "x", count: 1000), actor: agent)
            if number % 10 != 0 { try long.set(true, item: long.items[number].id, actor: agent) }
        }
        let (cut, openLeft, doneLeft) = ChecklistView(long).limited()
        let numbers = cut.items.compactMap { $0.text.split(separator: " ").first.flatMap { Int($0) } }
        expect(openLeft == 0 && doneLeft == 60 - numbers.count && (20..<30).contains(numbers.count)
               && numbers == numbers.sorted() && Set(stride(from: 0, to: 60, by: 10)).isSubset(of: numbers)
               && numbers.last == 59 && !numbers.contains(1),
               "a long list is cut wrongly: \(numbers), \(openLeft) open and \(doneLeft) done left out")
        expect(ChecklistView(openA).limited().view == ChecklistView(openA), "a short list was cut")
        expect(AnswerLimit.fit(Array(repeating: "a", count: 50), rows: AnswerLimit.rows) == 20
               && AnswerLimit.fit([String(repeating: "a", count: 40_000), "b"]) == 1 && AnswerLimit.fit([String]()) == 0,
               "a limited answer holds the wrong number of rows")
        // Agents pay for every field on every item, and the relay hands each one on to web chats.
        let mirrorObj = try encodeObject(ChecklistView(openA, withActivity: true))
        for (what, object) in [("show", viewObj), ("the relay", mirrorObj)] {
            expect((object["items"] as? [[String: Any]])?.map { Set($0.keys) } == [["done", "forHuman", "id", "text"]],
                   "an item for \(what) has other fields: \(String(describing: object["items"]))")
        }
        expect((mirrorObj["audit"] as? [Any])?.count == openA.audit.count
               && Set(mirrorObj.keys).subtracting(viewObj.keys) == ["audit"], "the relay's list lacks the activity")

        let createdObj = try encodeObject(ChecklistReceipt.created(openB))
        expect(Set(createdObj.keys) == ["id", "revision", "title", "workspace"],
               "created receipt had unexpected keys: \(createdObj.keys)")

        let itemObj = try encodeObject(ChecklistReceipt.item(item, in: openA))
        expect(Set(itemObj.keys) == ["done", "forHuman", "id", "itemID", "revision"]
               && (itemObj["itemID"] as? String) == item.id && (itemObj["done"] as? Bool) == false
               && (itemObj["forHuman"] as? Bool) == false,
               "item receipt had unexpected payload: \(itemObj)")

        let removedObj = try encodeObject(ChecklistReceipt.removed(itemID: item.id, in: openA))
        expect(Set(removedObj.keys) == ["id", "itemID", "revision"] && (removedObj["itemID"] as? String) == item.id,
               "removed receipt had unexpected keys: \(removedObj.keys)")

        let finishedObj = try encodeObject(ChecklistReceipt.list(doneA))
        expect(Set(finishedObj.keys) == ["finishedAt", "id", "revision"],
               "finished receipt had unexpected keys: \(finishedObj.keys)")

        var reopened = doneA
        try reopened.reopen(actor: agent)
        let reopenedObj = try encodeObject(ChecklistReceipt.list(reopened))
        expect(Set(reopenedObj.keys) == ["id", "revision"],
               "reopened receipt had unexpected keys: \(reopenedObj.keys)")
    } catch {
        fail("checklist projection: \(error.localizedDescription)")
    }
    print("ok    checklist projection: open/workspace summary filter, audit-free view, and compact receipts omit bloat")
}
