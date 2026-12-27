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

    // The column with the blocks: half the window, at most the standard width, and a chosen one where it fits.
    for (chosen, window, width) in [(nil, 1120, 520), (nil, 800, 400), (nil, 600, 260), (700, 1120, 700), (700, 900, 560), (50, 900, 240)]
        as [(Double?, Double, Double)] {
        let shown = ChecklistSidebar.width(chosen: chosen, window: window)
        expect(shown == width, "the blocks are \(shown) wide in a window of \(window)")
    }
    expect(ChecklistShade.all.count == ChecklistGroups.shades, "a project without a colour of its own")
    for shade in ChecklistShade.all + [.none] {
        expect(shade.ground.contrast(to: shade.counter) >= 4.5 && shade.ground.contrast(to: ChecklistShade.white) >= 4.5,
               "words on a block are hard to read: \(shade)")
    }
    var counted = try? WorkChecklist(title: "Counted", workspace: "", actor: .user)
    expect(counted?.leftText == nil, "a list without items has something left")
    try? counted?.add("One", actor: .user)
    try? counted?.add("Two", actor: .user)
    expect(counted?.leftText == "2 left", "what is left: \(counted?.leftText ?? "")")
    for item in counted?.items ?? [] { try? counted?.set(true, item: item.id, actor: .user) }
    expect(counted?.leftText == "done", "a ticked list has something left")

    // The blocks: a stack for each project, and what a move does to them.
    func drawn(_ layout: ChecklistLayout) -> String {
        layout.entries.map { entry in
            switch entry {
            case .project(let name): "[\(name)]"
            case .list(let id): String(lists.first { $0.id == id }?.title.prefix(5) ?? "?")
            }
        }.joined(separator: " ")
    }
    let four = [lists[0], lists[2], lists[1], lists[3], lists[7]]
    let start = ChecklistLayout(four)
    expect(drawn(start) == "[harbor] Harbo Paint [orchard] Orcha Apple [] Buy s", "the stacks are \(drawn(start))")
    func after(_ blocks: ChecklistBlocks?) -> String { blocks.map { drawn(ChecklistLayout(four, blocks: $0)) } ?? "nothing" }
    for (from, to, wanted) in [
        (2, 1, "[harbor] Paint Harbo [orchard] Orcha Apple [] Buy s"),
        (5, 3, "[harbor] Harbo Paint Apple [orchard] Orcha [] Buy s"),
        (1, 4, "[harbor] Paint [orchard] Harbo Orcha Apple [] Buy s"),
        (7, 2, "[harbor] Harbo Buy s Paint [orchard] Orcha Apple"),
        (4, 0, "[harbor] Orcha Harbo Paint [orchard] Apple [] Buy s"),
        (1, 8, "[harbor] Paint [orchard] Orcha Apple [] Buy s Harbo"),
        (3, 0, "[orchard] Orcha Apple [harbor] Harbo Paint [] Buy s"),
        (0, 4, "[orchard] Orcha Apple [harbor] Harbo Paint [] Buy s"),
        (6, 1, "[harbor] Harbo Paint [] Buy s [orchard] Orcha Apple"),
        (2, 2, "nothing"), (2, 3, "nothing"), (0, 2, "nothing"), (9, 0, "nothing"),
    ] {
        expect(after(start.moving(from: from, to: to)) == wanted, "\(from) to \(to) gives \(after(start.moving(from: from, to: to)))")
    }
    expect(after(start.moving(.list(four[2].id), up: false)) == after(start.moving(from: 2, to: 4))
           && after(start.moving(.project("orchard"), up: true)) == after(start.moving(from: 3, to: 0))
           && after(start.moving(.project("harbor"), up: false)) == after(start.moving(from: 0, to: 6))
           && start.moving(.project("harbor"), up: true) == nil && start.moving(.project(""), up: false) == nil
           && start.moving(.list(four[0].id), up: true) == nil && start.moving(.list(four[4].id), up: false) == nil,
           "a step with the keyboard goes elsewhere than the same move with the mouse")
    if let arranged = start.moving(from: 3, to: 0) {
        let newer = list("Harbor bell", "Projects/harbor")
        let grown = ChecklistLayout([newer] + four, blocks: arranged)
        expect(grown.lists == [four[1].id, four[3].id, newer.id, four[0].id, four[2].id, four[4].id],
               "a new list moves the stacks that were arranged")
    }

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

    // "Do it with me": the item's writer, else the list's maker, else a warm neighbour, and never a cold agent.
    let writer = ChecklistActor(name: "writer", human: false)
    if var work = try? WorkChecklist(title: "Prune", workspace: "/Users/sample/Projects/orchard", actor: ChecklistActor(name: "lead", human: false)) {
        try? work.add("Human: choose the tree", actor: writer)
        try? work.add("Sharpen the saw", actor: writer)
        let help = ChecklistHelp(with: work.items[0], in: work)
        let wrote = peer("writer")
        expect(ChecklistHelp(with: work.items[1], in: work) == nil && help?.knows(wrote) == true && help?.knows(stranger) == false,
               "help is offered for an agent's item, or to an agent that knows nothing of it")
        expect(help?.agent(among: [(neighbour, .works), (maker, .wakes), (wrote, .nextTurn)])?.name == "writer"
               && help?.agent(among: [(neighbour, .works), (maker, .wakes), (wrote, cold)])?.name == "lead"
               && help?.agent(among: [(neighbour, .works), (maker, cold)])?.name == "near"
               && help?.agent(among: [(neighbour, .nextTurn), (maker, cold)]) == nil, "the wrong agent helps")
        expect(help?.message.contains("vitals checklist check \(work.id) \(work.items[0].id)") == true
               && help?.message.contains("vitals checklist edit \(work.id) \(work.items[0].id)") == true
               && help?.message.contains("Human: choose the tree") == true, "the message lacks the item, its tick or what to do with a part")
        try? work.set(true, item: work.items[0].id, actor: writer)
        expect(ChecklistHelp(with: work.items[0], in: work) == nil, "help is offered for a ticked item")
    }
    if var held = try? WorkChecklist(title: WorkChecklist.heldMailTitle, workspace: "", actor: writer) {
        try? held.add("Release it", forHuman: true, actor: writer)
        expect(held.items.first.map { ChecklistHelp(with: $0, in: held) == nil } == true, "an agent is asked to tick held mail")
    }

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
    print("ok    checklist groups: lists of one project by folder, title and maker, none on a guess, what is all ticked, and where a moved block goes")
}
