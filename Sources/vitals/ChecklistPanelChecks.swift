import AppKit
import SwiftUI
import VitalsCore
import VitalsKernel

@MainActor
extension ChecklistPanel {
    static func selectionSelftest() throws {
        guard ChecklistSelection(persisted: nil) == nil,
              ChecklistSelection(persisted: "") == nil,
              ChecklistSelection(persisted: "for-you") == .board,
              ChecklistSelection.board.persistedValue == "for-you",
              ChecklistSelection(persisted: "abc-123") == .list("abc-123"),
              ChecklistSelection.list("abc-123").persistedValue == "abc-123" else {
            throw CommandError.failure("ChecklistSelection persistence round-trip failed.")
        }
        try historyColorSelftest()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChecklistStore(directory: directory.appendingPathComponent("store"))
        let archiveDir = directory.appendingPathComponent("vitalschecklist")
        let model = ChecklistPanelModel(store: store, archive: ChecklistArchiveWriter(directory: archiveDir))
        model.startObserving()
        defer { model.stopObserving() }

        func createAndObserve(_ title: String) throws -> String {
            let list = try store.create(title: title, workspace: "",
                                        actor: ChecklistActor(name: "Test agent", human: false))
            let deadline = Date(timeIntervalSinceNow: 10)
            while !model.lists.contains(where: { $0.id == list.id }), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: deadline)
            }
            guard model.lists.contains(where: { $0.id == list.id }) else {
                throw CommandError.failure(model.loadError ?? "The panel did not receive the new checklist.")
            }
            return list.id
        }

        model.didEditDraftTitle("")
        let first = try createAndObserve("First agent list")
        guard !model.creating, model.selection == .list(first),
              case .list(let shownFirst) = model.activePane, shownFirst.id == first else {
            throw CommandError.failure("The empty panel did not select the first agent checklist.")
        }
        model.didEditDraftTitle("Human draft")
        let second = try createAndObserve("Another agent list")
        guard model.creating, model.selection == .list(first),
              case .newChecklist = model.activePane else {
            throw CommandError.failure("An agent update interrupted the new checklist draft.")
        }
        try boardSelftest(store: store, model: model, list: first)
        try removeArchiveSelftest(store: store, model: model, archiveDir: archiveDir, list: second)
        try restartSelftest(store: store, selecting: second)
    }

    /// The small line under an item stays readable on a list's dark ground and on a card, and looks like
    /// neither the text nor a link. 4.5:1 is what WCAG 2 asks of small text.
    private static func historyColorSelftest() throws {
        func channels(_ color: NSColor) -> [Double] {
            guard let color = color.usingColorSpace(.sRGB) else { return [0, 0, 0] }
            return [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
        }
        func luminance(_ color: NSColor) -> Double {
            zip(channels(color), [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                sum + part.1 * (part.0 <= 0.04045 ? part.0 / 12.92 : pow((part.0 + 0.055) / 1.055, 2.4))
            }
        }
        let color = Palette.history, grounds = [NSColor.controlBackgroundColor, NSColor(ChecklistBoardPane.card)]
        for name in [NSAppearance.Name.darkAqua, .accessibilityHighContrastDarkAqua] {
            var ratio = 0.0, apart = 0.0
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                ratio = grounds.map { ground in
                    let pair = [luminance(color), luminance(ground)].sorted()
                    return (pair[1] + 0.05) / (pair[0] + 0.05)
                }.min() ?? 0
                apart = zip(channels(color), channels(.linkColor)).map { abs($0 - $1) }.max() ?? 0
            }
            guard ratio >= 4.5, apart >= 0.2 else {
                throw CommandError.failure("The line under an item has a contrast of \(ratio):1 in \(name.rawValue), or looks like a link.")
            }
        }
    }

    private static func removeArchiveSelftest(
        store: ChecklistStore,
        model: ChecklistPanelModel,
        archiveDir: URL,
        list id: String
    ) throws {
        let agent = ChecklistActor(name: "claude-release-agent", human: false)
        let added = try store.add("Human: prüfen ob alles passt", to: id, actor: agent)
        let item = added.items.last!
        let second = try store.add("Second item to archive", to: id, actor: agent).items.last!
        guard !FileManager.default.fileExists(atPath: archiveDir.path) else {
            throw CommandError.failure("Archive folder existed before the first removal.")
        }
        let current = try store.load(id)
        model.remove(item: item, from: current)
        let after = try store.load(id)
        guard let saved = model.lastArchived,
              saved.deletingLastPathComponent().standardizedFileURL == archiveDir.standardizedFileURL,
              saved.hasDirectoryPath || (try? saved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              saved.lastPathComponent.contains("-pruefen-ob-alles-passt-"),
              let markdown = try? String(contentsOf: saved.appendingPathComponent(ChecklistArchive.recordName), encoding: .utf8),
              markdown.contains(current.title),
              markdown.contains("Test agent"),
              markdown.contains(item.text),
              !after.items.contains(where: { $0.id == item.id }),
              after.audit.last?.action == "removed" else {
            throw CommandError.failure("Removing a checklist item did not move it to a folder of its own cleanly.")
        }
        // The folder has the text now, and the list's activity only who did what to the item and when.
        guard after.audit.filter({ $0.itemID == item.id }).allSatisfy({ $0.text == nil }),
              after.audit.last?.actor == .user,
              after.audit.contains(where: { $0.itemID == second.id && $0.text == second.text }) else {
            throw CommandError.failure("The list's activity kept the text of an item the person removed, or lost another item's.")
        }
        // The agent that wrote the item hears that it was removed, and not what it said.
        var cursors = ChecklistHumanEventStore.State(initialized: true, notifiedRevisions: [id: current.revision])
        let told = ChecklistHumanEventDispatcher.planDispatches(for: [after], state: &cursors)
        guard told.map(\.recipient) == [agent.name],
              told.first?.text == "[vitals] \(id.prefix(8)) rev \(after.revision): You removed \(item.id.prefix(8))" else {
            throw CommandError.failure("The line about a removed item reads: \(told.map(\.text)).")
        }
        // An existing file in the archive folder must remain untouched on subsequent removals.
        let sentinel = archiveDir.appendingPathComponent("keep.txt")
        try "keep".write(to: sentinel, atomically: true, encoding: .utf8)
        // The window still shows the list as it last read it, and an agent rewords the item before the click.
        let reworded = "Second item, reworded before the click"
        _ = try store.edit(item: second.id, text: reworded, in: id, actor: agent)
        model.remove(item: second, from: after)
        guard let secondSaved = model.lastArchived,
              secondSaved != saved,
              FileManager.default.fileExists(atPath: saved.path),
              (try? String(contentsOf: sentinel, encoding: .utf8)) == "keep",
              (try? FileManager.default.contentsOfDirectory(atPath: secondSaved.path))?.count == 3,
              (try? String(contentsOf: secondSaved.appendingPathComponent(ChecklistArchive.recordName), encoding: .utf8))?
                  .contains("- [ ] \(reworded)\n") == true,
              !(try store.load(id).items.contains(where: { $0.id == second.id })) else {
            throw CommandError.failure("A second removal touched what was in the archive folder, or missed a wording written before the click.")
        }
    }

    /// One saved choice decides the notification; an unknown or missing value falls back to the standard sound.
    private static func alertSelftest() throws {
        guard let scratch = ScratchDefaults() else {
            throw CommandError.failure("The self-test could not create its settings.")
        }
        defer { scratch.remove() }
        let defaults = scratch.defaults
        guard WaitingAlert.sounds.contains(WaitingAlert.standard), WaitingAlert.choice(defaults) == WaitingAlert.standard else {
            throw CommandError.failure("The standard notification sound is not one of the system's sounds.")
        }
        for (saved, expected) in [(WaitingAlert.off, WaitingAlert.off), (WaitingAlert.silent, WaitingAlert.silent),
                                  ("Ping", "Ping"), ("No such sound", WaitingAlert.standard)] {
            defaults.set(saved, forKey: WaitingAlert.key)
            guard WaitingAlert.choice(defaults) == expected else {
                throw CommandError.failure("The saved notification choice \(saved) was read as \(WaitingAlert.choice(defaults)).")
            }
        }
        // The banner carries the sound, so a Focus silences both. A sound played by Vitals itself would ring through.
        guard WaitingAlert.sound("Ping") == "Ping", WaitingAlert.sound(WaitingAlert.silent) == nil,
              WaitingAlert.sound(WaitingAlert.off) == nil else {
            throw CommandError.failure("The banner does not carry the chosen sound.")
        }
        // macOS finds a banner's sound by file name, so every offered sound must exist under that name.
        for sound in WaitingAlert.sounds {
            let file = "/System/Library/Sounds/" + AppNotifications.soundFile(sound)
            guard FileManager.default.fileExists(atPath: file) else {
                throw CommandError.failure("The sound \(sound) has no file \(file).")
            }
        }
        // A click on a banner opens what the banner said it is about, and the menu when it says nothing.
        guard AppNotifications.target(of: ["target": "waiting"]) == .waiting,
              AppNotifications.target(of: ["target": "menu"]) == .menu,
              AppNotifications.target(of: [:]) == .menu, AppNotifications.target(of: ["target": "other"]) == .menu,
              !AppNotifications.shared.active else {
            throw CommandError.failure("A click on a banner would open the wrong place, or the self-test sends real banners.")
        }
        guard WaitingAlert.label(WaitingAlert.off).hasSuffix("no notification"),
              WaitingAlert.label("Ping").hasSuffix("Ping when we are stuck") else {
            throw CommandError.failure("The notification choice is labelled wrongly.")
        }
    }

    /// The board collects Alexander's open items from every list and keeps an item in view after its tick, so a slip
    /// can be undone. It can always be opened, and it does not move what is being read.
    private static func boardSelftest(store: ChecklistStore, model: ChecklistPanelModel, list: String) throws {
        let agent = ChecklistActor(name: "Test agent", human: false)
        func observe(_ what: String, _ condition: () -> Bool) throws {
            let deadline = Date(timeIntervalSinceNow: 10)
            while !condition(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
            guard condition() else { throw CommandError.failure("The panel did not show \(what).") }
        }
        func expect(_ condition: Bool, _ message: String) throws {
            guard condition else { throw CommandError.failure(message) }
        }

        try expect(model.board.entries.isEmpty, "The board shows something although nothing waits for the person.")
        model.selection = .board
        _ = try store.add("Run the build", to: list, actor: agent)
        try observe("the agent's item") { model.lists.first { $0.id == list }?.items.count == 1 }
        try expect(model.selection == .board, "An agent's item turned an empty board away.")

        let decide = try store.add("Human: choose the release day", to: list, actor: agent).items.last!.id
        let other = try store.create(title: "Second list for the board", workspace: "", actor: agent)
        let sign = try store.add("Sign the form", to: other.id, forHuman: true, actor: agent).items.last!.id
        try observe("both items that wait for the person") { model.board.entries.count == 2 }
        try expect(model.board.entries.map(\.list.id).sorted() == [list, other.id].sorted()
                   && model.board.entries.map(\.id).sorted() == [decide, sign].sorted(),
                   "The block did not collect exactly the person's open items from both lists.")
        let readings = NumberFormatChecks.statusTitle()
        try expect(readings.hasSuffix("G") && !readings.contains("YOU"),
                   "The menu bar readings are \"\(readings)\"; they count nothing else.")
        try NumberFormatChecks.checkStatusBarDisk()
        try ForYouItem.selftest()
        try alertSelftest()

        model.selection = .board
        model.setFromBoard(true, item: decide, in: list)
        model.setFromBoard(true, item: sign, in: other.id)
        try expect(try store.load(list).items.last?.done == true
                   && store.load(list).audit.last?.actor == .user,
                   "A tick in the board did not reach the item's own list as the person's edit.")
        try expect(model.board.entries.allSatisfy(\.item.done) && model.selection == .board
                   && model.board.entries.map(\.id).sorted() == [decide, sign].sorted(),
                   "Ticked items left the board before the person moved on.")
        model.setFromBoard(false, item: sign, in: other.id)
        try expect(model.board.entries.filter { !$0.item.done }.map(\.id) == [sign], "Taking a tick back in the board did not reopen the item.")
        model.setFromBoard(true, item: sign, in: other.id)

        model.selection = .list(list)
        try expect(model.board.entries.isEmpty, "Ticked items stayed on the board after the person moved on.")
        model.setFromBoard(false, item: sign, in: other.id)
        model.creating = true
        model.select(.board)
        try expect(model.selection == .board && !model.creating,
                   "A click on a banner did not show the board.")
        guard case .board = model.activePane else {
            throw CommandError.failure("activePane did not switch to .board after selecting it.")
        }
        model.setFromBoard(true, item: sign, in: other.id)
        model.selection = .list(list)
        try expect(model.board.entries.isEmpty, "The board kept an item although nothing waits and the person moved on.")
        model.assign(item: decide, toHuman: false, in: list)
        try expect(try store.load(list).items.last?.forHuman == false
                   && store.load(list).audit.last?.action == "assigned to agents",
                   "Handing an item back to agents was not saved.")

        // "Hand back" with a reason: the reason becomes an item for the agents on the same list,
        // and the item stops waiting for the person. Without a reason only the item moves.
        let press = try store.add("Human: press the new button", to: list, actor: agent).items.last!
        try observe("the item to hand back") { model.board.entries.map(\.id) == [press.id] }
        model.handBack(item: press, in: list, reason: "  It opened nothing ")
        var after = try store.load(list)
        try expect(after.items.first { $0.id == press.id }?.forHuman == false
                   && after.items.last?.text == "Handed back \"press the new button\": It opened nothing"
                   && after.items.last?.forHuman == false && after.audit.last?.actor == .user && model.board.entries.isEmpty,
                   "Handing an item back with a reason did not leave the reason on its list for the agents: \(after.items.last?.text ?? "nothing").")
        // Two more items: an agent makes the younger one yellow and Alexander the older one, by the menu on the card.
        // While the window is read the order in an area stays, and a new look at the board sorts it.
        let early = try store.add("Human: water the beds", to: list, actor: agent).items.last!.id
        usleep(2000) // The file keeps milliseconds.
        let late = try store.add("Human: buy stamps", to: list, actor: agent).items.last!.id
        try observe("two items for the board") { model.board.entries.map(\.id) == [early, late] }
        model.isBeingRead = { true }
        _ = try store.ask(ChecklistAsk(colour: .yellow), item: late, in: list, actor: agent)
        try observe("the agent's yellow item on top") { model.board.entries.map(\.id) == [late, early] }
        model.light(.yellow, item: early, in: list)
        try expect(try store.load(list).items.first { $0.id == early }?.light?.by == .user, "A colour chosen on a card was not saved.")
        try expect(model.board.entries.map(\.id) == [late, early], "A card jumped over another one while the board was being read.")
        model.sortBoard()
        try expect(model.board.entries.map(\.id) == [early, late], "A new look at the board did not sort it.")
        model.isBeingRead = { false }
        // Raw is one switch for every text in the window.
        guard let shownList = model.lists.first(where: { $0.id == list }), let item = shownList.items.first(where: { $0.id == early }) else {
            throw CommandError.failure("The panel lost the item for the board.")
        }
        try expect(model.text(item, in: shownList) == "Water the beds", "Alexander reads \(model.text(item, in: shownList)).")
        model.raw = true
        try expect(model.text(item, in: shownList) == "Human: water the beds", "Raw does not show the text as it is written.")
        model.raw = false
        for id in [early, late] { model.assign(item: id, toHuman: false, in: list) }
        let quiet = try store.add("Human: look at the colours", to: list, actor: agent).items.last!
        try observe("the second item to hand back") { model.board.entries.map(\.id) == [quiet.id] }
        let count = try store.load(list).items.count
        model.handBack(item: quiet, in: list, reason: "   ")
        after = try store.load(list)
        try expect(after.items.count == count && after.items.last?.forHuman == false && model.board.entries.isEmpty,
                   "Handing an item back without a reason added an item or left it with the person.")
    }

    /// Going from one list to another costs the same however often it was done. Measured in the time this thread
    /// computed, and once more in a new view when it looks slower, because the Mac can move the check to its slow
    /// cores halfway. Both lists are of one project, so each switch also draws its tag and the button that hands
    /// its lists to an agent.
    private static func switchingSelftest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChecklistStore(directory: directory)
        let agent = ChecklistActor(name: "Test agent", human: false)
        let lists = try ["First list", "Second list"].map {
            try store.create(title: $0, workspace: "/Users/sample/Projects/example", actor: agent).id
        }
        let panel = ChecklistPanel(store: store)
        panel.model.handOver = { _ in }
        panel.open()
        defer { panel.close() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        guard panel.model.lists.count == 2,
              panel.model.lists.allSatisfy({ panel.model.handover(with: $0)?.lists.count == 2 }) else {
            throw CommandError.failure("Two open lists of one project can't be handed to an agent together.")
        }
        // The second block goes above the first, and another reader of the folder sees it there.
        let before = panel.model.layout.lists
        panel.model.arrange(panel.model.layout.moving(from: 2, to: 1))
        guard panel.model.layout.lists == before.reversed(), try store.blocks().order == before.reversed(),
              try store.lists().count == 2 else {
            throw CommandError.failure("A moved block did not stay where it was put.")
        }
        // Without a readable arrangement every list is still there, in the store's order.
        let file = store.directory.appendingPathComponent("blocks")
        try Data("no arrangement".utf8).write(to: file)
        guard try store.blocks() == ChecklistBlocks(), try store.lists().count == 2 else {
            throw CommandError.failure("A broken arrangement took lists away.")
        }
        try FileManager.default.removeItem(at: file)
        guard try store.blocks() == ChecklistBlocks(), try store.lists().count == 2 else {
            throw CommandError.failure("A missing arrangement took lists away.")
        }
        /// The quickest of ten switches.
        func quickest() -> UInt64 {
            (0..<10).map { turn in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                panel.model.select(.list(lists[turn % 2]))
                panel.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
                return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
            }.min() ?? 0
        }
        var slower = 0.0
        for _ in 0..<2 {
            panel.contentView = nil
            panel.attachContentIfNeeded()
            _ = quickest()
            let first = quickest()
            for _ in 0..<8 { _ = quickest() }
            slower = Double(quickest()) / Double(max(first, 1))
            if slower < 2 { return }
        }
        throw CommandError.failure(String(format: "After a hundred switches between checklists, one takes %.1f times as long.", slower))
    }

    /// A restart of the menu app must bring back an open panel with its selection, and leave a closed one closed.
    private static func restartSelftest(store: ChecklistStore, selecting id: String) throws {
        guard let scratch = ScratchDefaults() else {
            throw CommandError.failure("The self-test could not create its settings.")
        }
        defer { scratch.remove() }
        let defaults = scratch.defaults
        func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }

        final class VisibilityLog { var events: [Bool] = [] }
        let visibility = VisibilityLog()
        let before = ChecklistPanel(store: store, remembering: defaults)
        before.onVisibilityChange = { visibility.events.append($0) }
        before.restoreIfLeftOpen()
        guard !before.isVisible, visibility.events.isEmpty else {
            throw CommandError.failure("A panel that was never opened appeared on start.")
        }
        before.open()
        settle()
        before.model.selection = .list(id)
        // The process ends here in a real restart: no close() runs.
        before.model.stopObserving()
        before.orderOut(nil)

        let after = ChecklistPanel(store: store, remembering: defaults)
        after.onVisibilityChange = { visibility.events.append($0) }
        after.restoreIfLeftOpen()
        settle()
        guard after.isVisible, after.model.selection == .list(id),
              after.contentView is NSHostingView<ChecklistBrowser> else {
            throw CommandError.failure("The panel that was open before the restart did not return with its checklist.")
        }
        after.close()
        settle()
        after.open()
        settle()
        guard after.contentView is NSHostingView<ChecklistBrowser> else {
            throw CommandError.failure("Reopening the checklist panel did not reattach its SwiftUI view.")
        }
        try switchingSelftest()
        after.close()
        guard visibility.events == [true, true, false, true, false] else {
            throw CommandError.failure("Checklist visibility callbacks fired unexpectedly: \(visibility.events).")
        }

        let closed = ChecklistPanel(store: store, remembering: defaults)
        closed.restoreIfLeftOpen()
        guard !closed.isVisible else { throw CommandError.failure("A panel the human closed returned after a restart.") }
    }

    /// "I have time" and one list from invented lists, drawn without showing the window: at rest, and with
    /// the reason field of an item open. Each in two widths, so that the line under an item shows in both its
    /// forms. For previews, since the real window holds Alexander's own lists.
    static func previewImages() throws -> [(name: String, image: NSBitmapImageRep)] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChecklistStore(directory: directory.appendingPathComponent("store"))
        let (first, pressed) = try writePreviewLists(to: store.directory)

        let panel = ChecklistPanel(store: store,
                                   archive: ChecklistArchiveWriter(directory: directory.appendingPathComponent("archive")))
        panel.updatePeers([
            AgentMailPeer(name: "claude-example-1234", label: "example", harness: "claude", session: "s1",
                          live: true, cwd: "/work", address: "example-lead", aliases: ["claude-example-1234"]),
            AgentMailPeer(name: "neon-example-5678", label: "px-example", harness: "agy", session: "s2",
                          live: false, cwd: "/work", address: "localOrchestrator-282", aliases: ["garden-agent", "first-gardener"])
        ])
        panel.alphaValue = 0
        panel.attachContentIfNeeded()
        panel.model.startObserving()
        defer {
            panel.model.stopObserving()
            panel.close()
        }
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        let deadline = Date(timeIntervalSinceNow: 10)
        panel.model.getHelp = { _ in }
        while panel.model.lists.count < 14, Date() < deadline { settle(0.05) }
        panel.model.select(.board)
        panel.orderFront(nil)
        func shot(_ panel: ChecklistPanel) throws -> NSBitmapImageRep {
            settle(0.8)
            guard let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { throw CocoaError(.fileWriteUnknown) }
            // The window's ground does not draw off screen; its colour is laid down first.
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(origin: .zero, size: rep.size).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            content.cacheDisplay(in: content.bounds, to: rep)
            return rep
        }
        // What stands under a clicked item: one agent that was woken, one chat that nothing wakes.
        let waiting = panel.model.board.entries.map(\.id)
        var notices: [String: [ChecklistTickNotice]] = [:]
        if let item = waiting.first {
            notices[item] = [ChecklistTickNotice(recipient: "cloud-07", reach: .hostedNextTurn),
                             ChecklistTickNotice(recipient: "example-lead", reach: .woken)]
        }
        if waiting.count > 1 { notices[waiting[1]] = [ChecklistTickNotice(recipient: "helper-agent", reach: .unreachable)] }
        panel.model.noteTold(notices)
        var images: [(name: String, image: NSBitmapImageRep)] = []
        for (suffix, width) in [("", 1120.0), ("-wide", 1360)] {
            panel.setContentSize(NSSize(width: width, height: 1000))
            panel.model.select(.board)
            images.append(("board" + suffix, try shot(panel)))
            panel.model.handingBack = pressed
            images.append(("board-hand-back" + suffix, try shot(panel)))
            panel.model.handingBack = nil
            panel.model.raw = true
            images.append(("board-raw" + suffix, try shot(panel)))
            panel.model.raw = false
            panel.model.select(.list(first))
            // Tall enough for the last block and the finished list.
            panel.setContentSize(NSSize(width: width, height: 900))
            images.append(("checklist" + suffix, try shot(panel)))
        }
        let empty = ChecklistPanel(store: ChecklistStore(directory: directory.appendingPathComponent("empty")))
        empty.alphaValue = 0
        empty.attachContentIfNeeded()
        empty.model.select(.board)
        empty.orderFront(nil)
        defer { empty.close() }
        images.append(("board-empty", try shot(empty)))
        images.append(("checklist-colours", try colours()))
        return images
    }

    /// A block in every colour, with something left and done, on a dark and on a light sidebar.
    private static func colours() throws -> NSBitmapImageRep {
        let agent = ChecklistActor(name: "garden-agent", human: false)
        var left = try WorkChecklist(title: "Example: water the beds", workspace: "", actor: agent)
        for number in 1...4 { try left.add("Bed \(number)", actor: agent) }
        var done = try WorkChecklist(title: "Example: mend the fence", workspace: "", actor: agent)
        try done.add("Do the work", actor: agent)
        try done.set(true, item: done.items[0].id, actor: agent)
        func column(_ ground: Color) -> some View {
            VStack(spacing: 6) {
                ForEach(0...ChecklistShade.all.count, id: \.self) { number in
                    HStack(spacing: 6) {
                        ForEach([left, done], id: \.id) { list in
                            ChecklistRow(list: list, title: list.title, creator: "@localOrchestrator-282", otherNames: "px-example · formerly garden-agent",
                                         live: list.id == left.id, selected: false, isBlock: true, shade: .of(number))
                        }
                    }
                }
            }
            .padding(12).frame(width: 800).background(ground)
        }
        let renderer = ImageRenderer(content: HStack(spacing: 0) { column(Color(white: 0.15)); column(Color(white: 0.95)) })
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return NSBitmapImageRep(cgImage: image)
    }

    /// Invented lists as files. The third is as a Vitals from before 2026-12-23 left it: no dates
    /// on the items, and an activity that no longer goes back to when they were added.
    /// - Returns: The first list, and the item in it to hand back.
    private static func writePreviewLists(to directory: URL) throws -> (list: String, item: String) {
        let lead = ChecklistActor(name: "claude-example-1234", human: false)
        let helper = ChecklistActor(name: "helper-agent", human: false)
        let web = ChecklistActor.hosted(chat: "example-4q7m", via: "claude.ai")
        let now = Date()
        func ago(days: Double = 0, hours: Double = 0) -> Date { now.addingTimeInterval(-(days * 24 + hours) * 3600) }

        var first = try WorkChecklist(
            title: "Commission from @cloud-example-4q7m: eight measured changes to the working agreement, skills and tgc",
            workspace: "~/Projects/example", actor: lead, date: ago(days: 2)
        )
        try first.add("Run the build", actor: lead, date: ago(days: 2))
        try first.set(true, item: first.items[0].id, actor: lead, date: ago(days: 1, hours: 3))
        try first.add("Compare both drafts and write down which one reads better aloud", actor: web, date: ago(days: 1))
        try first.add("Bring the old photos", actor: .user, date: ago(hours: 5))
        try first.add("Human: press the new button", actor: lead, date: ago(hours: 3))
        let pressed = first.items[3].id
        try first.edit(item: pressed, text: "Human: press the new button and say whether its window opens",
                       actor: lead, date: ago(hours: 1))

        try first.add("Human: Say which of the two gardens gets the shed (PR 12). Both are drawn. 1. Open **both drawings**. "
                      + "2. Look at the path to the gate. 3. Tell the agent the one you like. Rule: CLAUDE.md:58", actor: lead, date: ago(hours: 2))
        let shed = first.items[4].id
        let open = Set(first.items.filter { !$0.done }.map(\.id))
        try first.ask(ChecklistAsk(why: "The wood is ordered for one of them", minutes: 5, colour: .red, blocks: [first.items[1].id]),
                      item: shed, open: open, actor: helper, date: ago(hours: 1))
        try first.ask(ChecklistAsk(short: "Press the new button and say if a window opens", colour: .yellow), item: pressed,
                      open: open, actor: web, date: ago(hours: 1))

        var second = try WorkChecklist(title: "Example: tidy the notes", workspace: "~/Projects/example", actor: lead,
                                       date: ago(days: 380))
        try second.add("Human: choose the release day", actor: helper, date: ago(days: 379))

        var third = try WorkChecklist(title: "Example: a list from before the dates", workspace: "", actor: lead,
                                      date: ago(days: 60))
        try third.add("Human: read the notes", actor: helper, date: ago(days: 60))
        try third.add("Human: sign the form", actor: helper, date: ago(days: 60))
        try third.add("Watch the build", actor: lead, date: ago(days: 60))
        try third.draft(item: third.items[1].id, doing: "splitting it into two", minutes: 60, actor: helper, date: now)
        for turn in 0..<WorkChecklist.auditLimit {
            try third.set(turn % 2 == 0, item: third.items[2].id, actor: lead, date: ago(days: 30))
        }
        try third.edit(item: third.items[0].id, text: "Human: read the notes on page 2", actor: helper, date: ago(days: 20))

        // A second project, a list without one, one that is all ticked and one that is finished.
        let gardener = ChecklistActor(name: "garden-agent", human: false)
        var gardens = [("Example: water the beds", "~/Projects/garden"), ("Example: order the seeds", "~/Projects/garden"),
                          ("Buy stamps", ""), ("Example: mend the fence", "~/Projects/garden"),
                          ("Example: last year's harvest", "~/Projects/garden")]
        // Enough blocks of one colour under each other to see where one ends.
        for number in 1...6 { gardens.append(("Example: a longer title that needs a second line, bed \(number)", "~/Projects/garden")) }
        var others = try gardens.enumerated().map { number, list -> WorkChecklist in
            var made = try WorkChecklist(title: list.0, workspace: list.1, actor: list.1.isEmpty ? helper : gardener,
                                         date: ago(days: Double(400 + number)))
            try made.add("Do the work", actor: gardener, date: ago(days: 399))
            return made
        }
        for index in 3...4 { try others[index].set(true, item: others[index].items[0].id, actor: gardener, date: ago(days: 398)) }
        try others[4].finish(actor: gardener, date: ago(days: 397))

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        for list in [first, second, third] + others {
            var file = try JSONSerialization.jsonObject(with: encoder.encode(list)) as? [String: Any] ?? [:]
            if list.id == third.id, let items = file["items"] as? [[String: Any]] {
                file["items"] = items.map { $0.filter { !["addedAt", "addedBy", "changedAt"].contains($0.key) } }
            }
            let path = directory.appendingPathComponent(list.id + ".json").path
            guard FileManager.default.createFile(atPath: path, contents: try JSONSerialization.data(withJSONObject: file),
                                                 attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        }
        return (first.id, pressed)
    }
}
