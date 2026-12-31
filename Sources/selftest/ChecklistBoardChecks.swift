import Foundation
import VitalsCore
import VitalsKernel

// The board tells Alexander what needs them most. A wrong red costs their evening and a missed one costs an
// agent's, so each rule has an example that breaks when the rule goes.

func runChecklistBoardChecks() {
    let agent = ChecklistActor(name: "Test agent", human: false)
    let other = ChecklistActor(name: "Helper agent", human: false)
    let web = ChecklistActor.hosted(chat: "example-4q7m", via: "claude.ai")
    let start = Date(timeIntervalSince1970: 1_796_342_400)
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("checklist board: \(message)") }
    }
    func refused(_ expected: ChecklistError, _ body: () throws -> Void) -> Bool {
        do { try body() } catch let error as ChecklistError { return error == expected } catch { return false }
        return false
    }
    do {
        // Five things for Alexander, and agents' work in two lists: B waits for the old one, C for B, D for the young one.
        var list = try WorkChecklist(title: "Garden", workspace: "", actor: agent, date: start)
        var second = try WorkChecklist(title: "Fence", workspace: "", actor: other, date: start)
        for (minute, text) in ["Human: old", "Human: young", "Human: plain", "Build B"].enumerated() {
            try list.add(text, actor: agent, date: start + Double(minute) * 60)
        }
        try second.add("Build C", actor: other, date: start)
        try second.add("Build D", actor: other, date: start)
        let ids = list.items.map(\.id), far = second.items.map(\.id)
        func open() -> Set<String> { Set(ChecklistBoard.openItems([list, second]).keys) }
        func board(ticked: Set<String> = [], keeping: [String] = [], now: Date = start) -> ChecklistBoard {
            ChecklistBoard([list, second], ticked: ticked, keeping: keeping, now: now)
        }
        expect(board().entries.map(\.id) == Array(ids[0...2]) && board().entries.allSatisfy { $0.colour == .green },
               "without a word from anybody the items are not green, or not oldest first")

        // Red is for a standstill with a name, from a web chat too, and anybody may set a colour.
        for actor in [agent, web] {
            expect(refused(.redWithoutReason) { try list.ask(ChecklistAsk(colour: .red), item: ids[0], open: open(), actor: actor) },
                   "\(actor.label) made something red without a reason")
        }
        for wrong in [[ids[0]], ["no such item"], [ids[3], "no such item"]] {
            expect(refused(.unknownBlocks) { try list.ask(ChecklistAsk(blocks: wrong), item: ids[0], open: open(), actor: agent) },
                   "\(wrong) was taken as what waits")
        }
        expect(refused(.notWaiting) { try list.ask(ChecklistAsk(colour: .yellow), item: ids[3], actor: agent) }, "an agent's item got a colour")
        expect(list.items.allSatisfy { $0.light == nil && $0.blocks == nil }, "a refused colour left something behind")
        try list.ask(ChecklistAsk(colour: .yellow), item: ids[1], actor: other)
        expect(list.items[1].light?.by == other && list.audit.last?.action == "set to yellow", "nobody sees who set the colour")
        try list.ask(ChecklistAsk(colour: .red, blocks: [far[1]]), item: ids[1], open: open(), actor: web)
        try list.ask(ChecklistAsk(colour: .red, blocks: [ids[3].uppercased()]), item: ids[0], open: open(), actor: agent)
        expect(board().isStuck && board().entries(.red).map(\.id) == [ids[0], ids[1]], "two reds with the same weight do not stand oldest first")

        // C waits for B, which waits for nobody but the old one: that one counts two. A circle counts each once.
        try list.assign(item: ids[3], toHuman: true, actor: agent)
        try list.ask(ChecklistAsk(blocks: [far[0]]), item: ids[3], open: open(), actor: agent)
        try second.assign(item: far[0], toHuman: true, actor: other)
        try second.ask(ChecklistAsk(blocks: [ids[0], ids[3]]), item: far[0], open: open(), actor: other)
        let deep = board().entries.first { $0.id == ids[0] }
        expect(deep?.holdsUp == 2 && deep?.waiting == ["Build B"], "over two steps and a circle it holds up \(deep?.holdsUp ?? -1)")
        try list.ask(ChecklistAsk(blocks: [far[1], ids[2]]), item: ids[1], open: open(), actor: agent)
        try list.ask(ChecklistAsk(blocks: [far[1], ids[2], far[0]]), item: ids[1], open: open(), actor: agent)
        expect(board().entries(.red).map(\.id) == [ids[1], ids[0]], "what holds up more does not stand first")
        expect(board(keeping: [ids[0], ids[1]]).entries(.red).map(\.id) == [ids[0], ids[1]], "the order jumped while it was being read")

        // Red ends with its reason, in another list too.
        try second.set(true, item: far[0], actor: other)
        try second.set(true, item: far[1], actor: other)
        try list.set(true, item: ids[2], actor: agent)
        expect(board().entries.first { $0.id == ids[1] }?.colour == .yellow, "red stayed after what it held up was done")

        // A draft greys the item, refuses other agents and ends by itself. The text is the finished one all along.
        try list.draft(item: ids[0], doing: "splitting it", minutes: 500, actor: agent, date: start)
        let during = start + 59 * 60, after = start + 60 * 60
        expect(board(now: during).entries.first { $0.id == ids[0] }?.draft?.doing == "splitting it"
               && board(now: after).entries.first { $0.id == ids[0] }?.draft == nil, "a draft does not end after its hour")
        expect(!board(now: during).isStuck && board(now: after).isStuck, "an item that is being changed counts")
        expect(refused(.drafted) { try list.edit(item: ids[0], text: "Human: mine", actor: other, date: during) }
               && refused(.drafted) { try list.ready(item: ids[0], actor: other, date: during) }, "another agent wrote into a draft")
        try list.ask(ChecklistAsk(short: "Pick a tree", why: "The saw is here", minutes: 5), item: ids[0], actor: agent, date: during)
        expect(ChecklistWords(list.items[0]).headline == "Pick a tree", "the sentence for Alexander is not what they read")
        try list.edit(item: ids[0], text: "Human: choose the tree", actor: agent, date: during)
        expect(list.items[0].draft == nil && list.items[0].short == nil && list.items[0].why == "The saw is here"
               && ChecklistWords(list.items[0]).headline == "Choose the tree",
               "a new wording kept the draft or the old sentence, or lost what it is good for")
        try list.ask(ChecklistAsk(why: ""), item: ids[0], actor: agent)
        expect(list.items[0].why == nil && list.items[0].minutes == 5, "an empty text took nothing away, or too much")
        expect(refused(.invalidMinutes) { try list.ask(ChecklistAsk(minutes: 0), item: ids[0], actor: agent) }, "no time at all was accepted")

        // Alexander's own red needs no reason.
        try list.ask(ChecklistAsk(colour: .red), item: ids[1], open: open(), actor: .user)
        expect(board().entries.first { $0.id == ids[1] }?.colour == .red, "Alexander could not make it red again")

        // An older Vitals knows none of this, and a value in another form costs only itself.
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var file = try JSONSerialization.jsonObject(with: encoder.encode(list)) as? [String: Any] ?? [:]
        var items = file["items"] as? [[String: Any]] ?? []
        items[1]["light"] = "violet"
        file["items"] = items
        let read = try decoder.decode(WorkChecklist.self, from: JSONSerialization.data(withJSONObject: file))
        expect(read.items[1].light == nil && read.items[1].blocks == list.items[1].blocks && read.items[0] == list.items[0],
               "a colour nobody knows cost more than itself")

        // The bell: a line that is there already and turns red is news once more, and only red rings.
        var ring = try WorkChecklist(title: "Trip", workspace: "", actor: agent)
        try ring.add("Pack", actor: agent)
        var watch = WaitingWatch()
        _ = watch.update([ring])
        try ring.add("Human: sign. Then send it", actor: agent)
        let quiet = WaitingWatch.notice(for: watch.update([ring]))
        expect(quiet?.rings == false && quiet?.title == "If you like" && quiet?.message == "Sign · Test agent · Trip",
               "a green item rings, or reads \(quiet?.message ?? "nothing")")
        let pack = ring.items[0].id, sign = ring.items[1].id
        try ring.ask(ChecklistAsk(colour: .red, blocks: [pack]), item: sign, open: [pack, sign], actor: other)
        let loud = WaitingWatch.notice(for: watch.update([ring]))
        expect(loud?.rings == true && loud?.title == "We are stuck", "an item that turned red stayed silent")
        var restarted = WaitingWatch(known: watch.known)
        expect(restarted.update([ring]).isEmpty, "a red item rings again after a restart")
        try ring.ask(ChecklistAsk(colour: .green), item: sign, actor: other)
        _ = watch.update([ring])
        try ring.ask(ChecklistAsk(colour: .red, blocks: []), item: sign, open: [pack, sign], actor: .user)
        expect(watch.update([ring]).isEmpty, "Alexander's own red was announced to them")

        // Words: what only agents know goes, the steps come apart, and a date is no step.
        let words = ChecklistWords(text: "Human: Try the new button (commit 1a2b3c4, PR 60). It should be quick: 1. Open the menu. 2. Press Board, and look. Rule: CLAUDE.md:58")
        expect(words.headline == "Try the new button" && words.steps == ["Open the menu.", "Press Board, and look."]
               && words.rest == "It should be quick:" && words.hints.isEmpty, "the words are \(words)")
        let pages = ChecklistWords(text: "Human: Try the pages. 1. Open it. 2. Go to Page 1. 3. Go to Page 4. 4. Click it. 5. Come on 12. June.")
        expect(pages.steps == ["Open it.", "Go to Page 1.", "Go to Page 4.", "Click it.", "Come on 12. June."],
               "a number at the end of a step joined steps: \(pages.steps)")
        let dated = ChecklistWords(text: "Human: come on 12. June or 1. July")
        expect(dated.steps.isEmpty && dated.headline == "Come on 12. June or 1. July" && dated.rest == nil, "a date became a step: \(dated)")
        expect(ChecklistWords(text: "Human: merge PR 60 for @cloud-17 at 1a2b3c4").hints.count == 3, "a headline only agents can read gave no hint")
        expect(ChecklistWords(text: "Human: Rule: x").headline.isEmpty == false, "a text of a tag alone has no words")
        let marked = ChecklistWords(text: "Human: Try **Raw** in `Vitals`. It is new. 1. Press **Raw**. 2. Look.")
        expect(marked.headline == "Try Raw in Vitals" && marked.rest == "It is new.", "asterisks are left in \(marked)")
        expect(ChecklistWords.pieces(marked.steps[0]).map(\.text) == ["Press ", "Raw", "."]
               && ChecklistWords.pieces(marked.steps[0]).map(\.isBold) == [false, true, false], "a button's name is not bold in a step")
        expect(ChecklistWords.pieces("a/**/b").map(\.text) == ["a/**/b"], "a path lost its asterisks")
        var held = try WorkChecklist(title: WorkChecklist.heldMailTitle, workspace: "", actor: agent)
        try held.add("Release it. All of it (PR 60)", forHuman: true, actor: agent)
        expect(ChecklistBoard([held]).entries.first?.words.headline == held.items[0].text, "held mail is not shown as it is written")
        try list.describe(short: "The garden", actor: agent)
        expect(ChecklistWords.title(list) == "The garden" && list.title == "Garden", "a list has no title for Alexander")

        // Names that a program made up stay with the agents. Real ones are said.
        let peer = AgentMailPeer(name: "claude-example-1234", label: "Local session (from a project)", harness: "claude", session: "s",
                                 live: true, cwd: "/w", address: "localWorker-35", aliases: ["local-35", "garden-agent", "example-4q7m", "px-2"])
        let maker = ChecklistActor(name: "claude-example-1234", human: false)
        let human = WorkChecklist.otherNames(of: maker, peers: [peer], forAgents: false)
        expect(human.title == nil && human.former == ["garden-agent", "px-2"]
               && WorkChecklist.otherNames(of: maker, peers: [peer]).former.contains("local-35"),
               "Alexander reads \(human) as the agent's names")

        // Through the store: what one list names may stand in another.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-board-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChecklistStore(directory: directory)
        let one = try store.create(title: "One", workspace: "", actor: agent)
        let two = try store.create(title: "Two", workspace: "", actor: agent)
        let waits = try store.add("Build", to: two.id, actor: agent).items[0].id
        let asked = try store.add("Human: decide", to: one.id, ask: ChecklistAsk(colour: .red, blocks: [waits]), actor: agent).items[0].id
        expect(try store.waiting().map(\.colour) == [.red] && ChecklistBoardReport.rows(store.lists()).map(\.item) == [asked],
               "a list could not name an item of another one")
        _ = try store.finish(store.set(true, item: waits, in: two.id, actor: agent).id, actor: agent)
        expect(try store.waiting().map(\.colour) == [.yellow], "red outlived the list it waited for")
    } catch {
        fail("checklist board: \(error.localizedDescription)")
    }
    print("ok    checklist board: colours, what stands still behind an item, drafts, Alexander's words, and the bell for red alone")
}
