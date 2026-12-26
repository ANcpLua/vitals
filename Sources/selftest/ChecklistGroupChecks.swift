import Foundation
import VitalsCore

/// Which invented lists belong together, and which have to stay without a group.
func runChecklistGroupChecks() {
    func expect(_ condition: Bool, _ message: String) { if !condition { fail("checklist groups: \(message)") } }
    func list(_ title: String, _ folder: String, by maker: String = "cli") -> ChecklistSummary {
        guard let made = try? WorkChecklist(title: title, workspace: "/Users/sample/" + folder,
                                            actor: ChecklistActor(name: maker, human: false)) else { fail("an invented list was refused") }
        return ChecklistSummary(made)
    }
    let lists = [
        list("Harbor: new pier", "Projects/harbor"),
        list("Paint the crane", "Projects/harbor"),
        list("Orchard map", "Projects/orchard", by: "lead"),
        list("Apple sorter", "Projects/orchard", by: "lead"),
        // Its own folder has one list, and the title names a project.
        list("harbor-signals skill: review", "Projects/signals"),
        // Folders that only collect others: by title, by maker, by neither, and by two titles.
        list("Follow-up on the harbor lights", ""),
        list("Rules for pruning", "", by: "lead"),
        list("Buy stamps", "Projects", by: "somebody"),
        list("Article for harbor and orchard", "Projects", by: "lead"),
        list("One of a kind", "Projects/lonely"),
    ]
    let groups = ChecklistGroups.of(lists)
    let names = lists.map { groups[$0.id]?.name }
    expect(names == ["harbor", "harbor", "orchard", "orchard", "harbor", "harbor", "orchard", nil, nil, nil], "\(names)")
    expect(groups[lists[0].id]?.shade != groups[lists[2].id]?.shade, "two projects have one colour")
    expect(ChecklistGroups.of(lists.reversed()) == groups, "the order of the lists changes the groups")
    expect(ChecklistGroups.of(Array(lists.prefix(2)))[lists[0].id] == groups[lists[0].id]
           && ChecklistGroups.of([]).isEmpty, "a project lost its colour with another project's lists")
    let many = (0..<20).flatMap { number in (0..<2).map { list("List \($0)", "Projects/p\(number)") } }
    expect(ChecklistGroups.of(many).values.allSatisfy { (0..<ChecklistGroups.shades).contains($0.shade) }, "a colour that does not exist")

    // One message for a project's open lists, and the agent it is suggested for.
    let orchard = ChecklistHandover(with: lists[2].id, lists: lists, groups: groups)
    expect(orchard?.lists.map(\.title) == ["Orchard map", "Apple sorter", "Rules for pruning"]
           && ChecklistHandover(with: lists[7].id, lists: lists, groups: groups) == nil, "the lists that go to one agent")
    expect(lists.filter { orchard?.message.contains($0.id) == true }.count == 3 && (orchard?.message.utf8.count ?? 0) < 1_500,
           "the message lacks a list or is long: \(orchard?.message ?? "")")
    func peer(_ name: String, _ folder: String = "") -> AgentMailPeer {
        AgentMailPeer(name: name, label: name, harness: "claude", session: name, live: false, cwd: folder, reachable: true)
    }
    let maker = peer("lead"), neighbour = peer("near", "/Users/sample/Projects/orchard"), stranger = peer("far", "/elsewhere")
    let cold = MailContact.cold(idle: 9_000, tokens: 900_000)
    expect(orchard?.agent(among: [(stranger, .works), (neighbour, .works), (maker, .wakes)])?.name == "lead"
           && orchard?.agent(among: [(stranger, .works), (neighbour, .works), (maker, cold)])?.name == "near"
           && orchard?.agent(among: [(stranger, .works), (neighbour, .nextTurn), (maker, cold)]) == nil,
           "a cold agent, or one that knows nothing of the lists, is suggested")

    let agent = ChecklistActor(name: "lead", human: false)
    if var work = try? WorkChecklist(title: "Work", workspace: "/w", actor: agent) {
        expect(!work.allTicked, "a list without items counts as done")
        try? work.add("One", actor: agent)
        expect(!work.allTicked, "an open item counts as done")
        try? work.set(true, item: work.items[0].id, actor: agent)
        expect(work.allTicked, "a list with every item ticked does not count as done")
        try? work.finish(actor: agent)
        expect(!work.allTicked, "a finished list stands among those to be finished")
    }
    print("ok    checklist groups: lists of one project by folder, title and maker, none on a guess, and what is all ticked")
}
