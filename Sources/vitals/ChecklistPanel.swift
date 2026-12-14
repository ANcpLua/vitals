import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VitalsCore
import VitalsKernel

// The standalone Command Line Tools omit the macOS 27 SDK's State macro plugin.
// Naming the property wrapper explicitly keeps the panel buildable with those tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class ChecklistPanel: NSPanel {
    private let model: ChecklistPanelModel
    // The menu app remembers an open panel across its own restarts. Self-tests pass no defaults.
    private let defaults: UserDefaults?
    private static let openKey = "ChecklistPanelOpen"
    private static let selectionKey = "ChecklistPanelSelection"

    static func wasLeftOpen(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: openKey)
    }

    /// The launcher button: its badge counts what waits for the person.
    static func slice(waiting: @escaping @MainActor () -> Int, open: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "checklists") {
            LauncherEntry(id: "checklists", name: "Progress checklists", caption: "Checklists", face: .symbol("checklist"),
                          status: .checklists(waiting: waiting()), open: open)
        }
    }

    static func menuTitle(waiting: Int) -> String {
        waiting == 0 ? "Progress checklists…" : "Progress checklists… · \(waiting) for you"
    }

    static func menuItem(target: AnyObject, action: Selector, waiting: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: menuTitle(waiting: waiting), action: action, keyEquivalent: "")
        item.target = target
        if waiting > 0 { item.toolTip = "Open items that wait for you, collected from every checklist." }
        item.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
        return item
    }

    /// What decides the click on "YOU n": the item is there exactly while something waits, and its
    /// button's own action opens the person's items. The click itself is proven on the installed app.
    private static func waitingItemSelftest() throws {
        final class Opened { var count = 0 }
        let opened = Opened()
        // A status bar of its own keeps the check out of the menu bar on screen.
        let waiting = WaitingStatusItem(statusBar: NSStatusBar()) { opened.count += 1 }
        guard waiting.button == nil else {
            throw CommandError.failure("The menu bar had a waiting button with nothing waiting.")
        }
        waiting.update(waiting: 2)
        guard let button = waiting.button else {
            throw CommandError.failure("Two waiting items made no button in the menu bar.")
        }
        guard button.image?.isTemplate == true, button.title.isEmpty, button.toolTip == nil,
              button.accessibilityLabel() == "2 items waiting for you" else {
            throw CommandError.failure("The waiting button is not a template capsule with its count as the accessibility label and no tooltip.")
        }
        guard button.target === waiting, let action = button.action, button.sendAction(action, to: button.target),
              opened.count == 1 else {
            throw CommandError.failure("The waiting button's own action did not open the person's items.")
        }
        waiting.update(waiting: 1)
        guard waiting.button === button, button.accessibilityLabel() == "1 item waiting for you" else {
            throw CommandError.failure("A changed count replaced the waiting button or kept the old label.")
        }
        waiting.update(waiting: 0)
        guard waiting.button == nil else {
            throw CommandError.failure("The waiting button stayed in the menu bar with nothing waiting.")
        }
    }

    static func selectionSelftest() throws {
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
        guard !model.creating, model.selection == first else {
            throw CommandError.failure("The empty panel did not select the first agent checklist.")
        }
        model.didEditDraftTitle("Human draft")
        let second = try createAndObserve("Another agent list")
        guard model.creating, model.selection == first else {
            throw CommandError.failure("An agent update interrupted the new checklist draft.")
        }
        try forYouSelftest(store: store, model: model, list: first)
        try removeArchiveSelftest(store: store, model: model, archiveDir: archiveDir, list: second)
        try restartSelftest(store: store, selecting: second)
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
        guard let saved = model.lastArchived,
              saved.deletingLastPathComponent().standardizedFileURL == archiveDir.standardizedFileURL,
              saved.pathExtension == "md",
              saved.lastPathComponent.contains("-pruefen-ob-alles-passt-"),
              let markdown = try? String(contentsOf: saved, encoding: .utf8),
              markdown.contains(current.title),
              markdown.contains("Test agent"),
              markdown.contains(item.text),
              !(try store.load(id).items.contains(where: { $0.id == item.id })),
              try store.load(id).audit.last?.action == "removed" else {
            throw CommandError.failure("Removing a checklist item did not create its Markdown archive cleanly.")
        }
        // An existing file in the archive folder must remain untouched on subsequent removals.
        let sentinel = archiveDir.appendingPathComponent("keep.txt")
        try "keep".write(to: sentinel, atomically: true, encoding: .utf8)
        let next = try store.load(id)
        model.remove(item: second, from: next)
        guard let secondSaved = model.lastArchived,
              secondSaved != saved,
              FileManager.default.fileExists(atPath: saved.path),
              (try? String(contentsOf: sentinel, encoding: .utf8)) == "keep",
              !(try store.load(id).items.contains(where: { $0.id == second.id })) else {
            throw CommandError.failure("Subsequent removal overwrote existing files in the archive folder.")
        }
        // Writing the exact same item on the same fixed UTC day must get -2 and -3 suffixes without overwriting.
        let fixed = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z, distinct from today's removal above.
        let writer = ChecklistArchiveWriter(directory: archiveDir)
        let firstCopy = try writer.save(item: second, from: next, removedBy: .user, at: fixed)
        let secondCopy = try writer.save(item: second, from: next, removedBy: .user, at: fixed)
        let thirdCopy = try writer.save(item: second, from: next, removedBy: .user, at: fixed)
        guard firstCopy != secondCopy,
              secondCopy != thirdCopy,
              !firstCopy.lastPathComponent.hasSuffix("-2.md"),
              secondCopy.lastPathComponent.hasSuffix("-2.md"),
              thirdCopy.lastPathComponent.hasSuffix("-3.md") else {
            throw CommandError.failure(
                "Colliding Markdown archive name was not disambiguated: \(firstCopy.lastPathComponent), \(secondCopy.lastPathComponent), \(thirdCopy.lastPathComponent)"
            )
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
              WaitingAlert.label("Ping").hasSuffix("banner and Ping") else {
            throw CommandError.failure("The notification choice is labelled wrongly.")
        }
    }

    /// The block collects the person's open items from every list, keeps an item in view after
    /// its tick so a slip can be undone, and disappears once nothing waits.
    private static func forYouSelftest(store: ChecklistStore, model: ChecklistPanelModel, list: String) throws {
        let agent = ChecklistActor(name: "Test agent", human: false)
        func observe(_ what: String, _ condition: () -> Bool) throws {
            let deadline = Date(timeIntervalSinceNow: 10)
            while !condition(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
            guard condition() else { throw CommandError.failure("The panel did not show \(what).") }
        }
        func expect(_ condition: Bool, _ message: String) throws {
            guard condition else { throw CommandError.failure(message) }
        }

        try expect(model.waitingCount == 0 && model.forYouGroups.isEmpty && !model.showsForYou,
                   "The block appeared although nothing waits for the person.")
        model.selection = ChecklistPanelModel.forYou
        _ = try store.add("Run the build", to: list, actor: agent)
        try observe("the agent's item") { model.lists.first { $0.id == list }?.items.count == 1 }
        try expect(model.selection == list, "An empty block stayed selected.")

        let decide = try store.add("Human: choose the release day", to: list, actor: agent).items.last!.id
        let other = try store.create(title: "Second list for the block", workspace: "", actor: agent)
        let sign = try store.add("Sign the form", to: other.id, forHuman: true, actor: agent).items.last!.id
        try observe("both items that wait for the person") { model.waitingCount == 2 }
        try expect(model.forYouGroups.map(\.list.id).sorted() == [list, other.id].sorted()
                   && model.forYouGroups.flatMap(\.items).map(\.id).sorted() == [decide, sign].sorted(),
                   "The block did not collect exactly the person's open items from both lists.")
        try expect(menuTitle(waiting: 2) == "Progress checklists… · 2 for you"
                   && menuTitle(waiting: 0) == "Progress checklists…", "The menu title counts wrongly.")
        let readings = NumberFormatChecks.statusTitle()
        try expect(readings.hasSuffix("G") && !readings.contains("YOU"),
                   "The menu bar readings are \"\(readings)\"; the count has an item of its own.")
        try NumberFormatChecks.checkStatusBarDisk()
        try waitingItemSelftest()
        try alertSelftest()

        model.selection = ChecklistPanelModel.forYou
        model.setFromForYou(true, item: decide, in: list)
        model.setFromForYou(true, item: sign, in: other.id)
        try expect(try store.load(list).items.last?.done == true
                   && store.load(list).audit.last?.actor == .user,
                   "A tick in the block did not reach the item's own list as the person's edit.")
        try expect(model.waitingCount == 0 && model.selection == ChecklistPanelModel.forYou
                   && model.forYouGroups.flatMap(\.items).map(\.id).sorted() == [decide, sign].sorted(),
                   "Ticked items left the block before the person moved on.")
        model.setFromForYou(false, item: sign, in: other.id)
        try expect(model.waitingCount == 1, "Taking a tick back in the block did not reopen the item.")
        model.setFromForYou(true, item: sign, in: other.id)

        model.selection = list
        model.select(ChecklistPanelModel.forYou)
        try expect(model.selection == list, "A click on a banner selected the block although nothing waits.")
        model.setFromForYou(false, item: sign, in: other.id)
        model.creating = true
        model.select(ChecklistPanelModel.forYou)
        try expect(model.selection == ChecklistPanelModel.forYou && !model.creating,
                   "A click on a banner did not show the block.")
        model.setFromForYou(true, item: sign, in: other.id)
        model.selection = list
        try expect(!model.showsForYou && model.forYouGroups.isEmpty,
                   "The block stayed although nothing waits and the person moved on.")
        model.assign(item: decide, toHuman: false, in: list)
        try expect(try store.load(list).items.last?.forHuman == false
                   && store.load(list).audit.last?.action == "assigned to agents",
                   "Handing an item back to agents was not saved.")

        // "Hand back" with a reason: the reason becomes an item for the agents on the same list,
        // and the item stops waiting for the person. Without a reason only the item moves.
        let press = try store.add("Human: press the new button", to: list, actor: agent).items.last!
        try observe("the item to hand back") { model.waitingCount == 1 }
        model.handBack(item: press, in: list, reason: "  It opened nothing ")
        var after = try store.load(list)
        try expect(after.items.first { $0.id == press.id }?.forHuman == false
                   && after.items.last?.text == "Handed back \"press the new button\": It opened nothing"
                   && after.items.last?.forHuman == false && after.audit.last?.actor == .user && model.waitingCount == 0,
                   "Handing an item back with a reason did not leave the reason on its list for the agents: \(after.items.last?.text ?? "nothing").")
        let quiet = try store.add("Human: look at the colours", to: list, actor: agent).items.last!
        try observe("the second item to hand back") { model.waitingCount == 1 }
        let count = try store.load(list).items.count
        model.handBack(item: quiet, in: list, reason: "   ")
        after = try store.load(list)
        try expect(after.items.count == count && after.items.last?.forHuman == false && model.waitingCount == 0,
                   "Handing an item back without a reason added an item or left it with the person.")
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
        before.model.selection = id
        // The process ends here in a real restart: no close() runs.
        before.model.stopObserving()
        before.orderOut(nil)

        let after = ChecklistPanel(store: store, remembering: defaults)
        after.onVisibilityChange = { visibility.events.append($0) }
        after.restoreIfLeftOpen()
        settle()
        guard after.isVisible, after.model.selection == id,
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
        after.close()
        guard visibility.events == [true, true, false, true, false] else {
            throw CommandError.failure("Checklist visibility callbacks fired unexpectedly: \(visibility.events).")
        }

        let closed = ChecklistPanel(store: store, remembering: defaults)
        closed.restoreIfLeftOpen()
        guard !closed.isVisible else { throw CommandError.failure("A panel the human closed returned after a restart.") }
    }

    init(store: ChecklistStore = ChecklistStore(),
         archive: ChecklistArchiveWriter = ChecklistArchiveWriter(),
         remembering defaults: UserDefaults? = nil) {
        self.defaults = defaults
        model = ChecklistPanelModel(store: store, archive: archive)
        model.selection = defaults?.string(forKey: Self.selectionKey)
        model.selectionChanged = { [defaults] id in defaults?.set(id, forKey: Self.selectionKey) }
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 470),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "Progress checklists"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 560, height: 360)
        center()
        // In the menu app the panel keeps its place and size across restarts.
        if defaults != nil { setFrameAutosaveName("ChecklistPanel") }
    }

    /// "Waiting for you" from invented lists, drawn without showing the window: at rest, and with
    /// the reason field of the first item open. For previews, since the real window holds
    /// Alexander's own lists.
    static func previewImages() throws -> [(name: String, image: NSBitmapImageRep)] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChecklistStore(directory: directory.appendingPathComponent("store"))
        let lead = ChecklistActor(name: "claude-example-1234", human: false)
        let helper = ChecklistActor(name: "helper-agent", human: false)
        let first = try store.create(
            title: "Commission from @cloud-example-4q7m: eight measured changes to the working agreement, skills and tgc",
            workspace: "~/Projects/example", actor: lead
        )
        _ = try store.add("Run the build", to: first.id, actor: lead)
        let pressed = try store.add("Human: press the new button and say whether its window opens", to: first.id,
                                    actor: lead).items.last!
        let second = try store.create(title: "Example: tidy the notes", workspace: "~/Projects/notes", actor: lead)
        _ = try store.add("Human: choose the release day", to: second.id, actor: helper)

        let panel = ChecklistPanel(store: store,
                                   archive: ChecklistArchiveWriter(directory: directory.appendingPathComponent("archive")))
        panel.updatePeers([
            AgentMailPeer(name: "claude-example-1234", label: "example", harness: "claude", session: "s1",
                          live: true, cwd: "/work", address: "example-lead", aliases: ["claude-example-1234"])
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
        while panel.model.waitingCount < 2, Date() < deadline { settle(0.05) }
        panel.model.select(ChecklistPanelModel.forYou)
        panel.orderFront(nil)
        panel.appearance = NSAppearance(named: .darkAqua)
        func shot() throws -> NSBitmapImageRep {
            guard let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { throw CocoaError(.fileWriteUnknown) }
            // The window's ground does not draw off screen; a plain dark one is laid down first.
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1).setFill()
                NSRect(origin: .zero, size: rep.size).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            content.cacheDisplay(in: content.bounds, to: rep)
            return rep
        }
        settle(0.8)
        let rest = try shot()
        panel.model.handingBack = pressed.id
        settle(0.8)
        return [("waiting-for-you", rest), ("waiting-for-you-hand-back", try shot())]
    }

    private func attachContentIfNeeded() {
        if !(contentView is NSHostingView<ChecklistBrowser>) {
            contentView = NSHostingView(rootView: ChecklistBrowser(model: model))
        }
    }

    var onVisibilityChange: ((Bool) -> Void)?

    func updatePeers(_ peers: [AgentMailPeer]) {
        model.updatePeers(peers)
    }

    override var canBecomeKey: Bool { true }

    func open() {
        attachContentIfNeeded()
        if !isVisible {
            model.startObserving()
            onVisibilityChange?(true)
        }
        defaults?.set(true, forKey: Self.openKey)
        makeKeyAndOrderFront(nil)
        // A status-menu selection can leave the other application active, and this panel
        // sits at the normal level. Raise it once above the other application's windows.
        orderFrontRegardless()
    }

    /// A click on the banner for a new item lands on the block, or on the first list once nothing waits.
    func openForYou() {
        open()
        model.select(ChecklistPanelModel.forYou)
    }

    /// An update restarts Vitals, which closes every window. Show the panel again
    /// where it was, behind the application the human is working in.
    func restoreIfLeftOpen() {
        guard defaults?.bool(forKey: Self.openKey) == true, !isVisible else { return }
        attachContentIfNeeded()
        model.startObserving()
        onVisibilityChange?(true)
        orderFront(nil)
    }

    override func close() {
        let wasVisible = isVisible
        defaults?.set(false, forKey: Self.openKey)
        model.stopObserving()
        model.releaseData()
        super.close()
        if wasVisible { onVisibilityChange?(false) }
        // Release the SwiftUI hosting graph after AppKit unwinds the closing event.
        Task { @MainActor [weak self] in
            guard let self, !self.isVisible else { return }
            self.contentView = nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    // An accessory app has no Edit menu to forward these shortcuts to the field editor.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let key = event.charactersIgnoringModifiers
            if key == "w" {
                close()
                return true
            }
            if let editor = firstResponder as? NSTextView {
                switch key {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class ChecklistPanelModel: ObservableObject {
    @Published private(set) var lists: [WorkChecklist] = []
    @Published private(set) var peers: [AgentMailPeer] = []
    @Published private(set) var loadError: String?
    @Published var editError: String?
    @Published var lastArchived: URL?
    @Published var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            if selection != Self.forYou, !tickedHere.isEmpty { tickedHere = [] }
            if selection != Self.forYou, handingBack != nil { handingBack = nil }
            selectionChanged?(selection)
        }
    }
    /// The sidebar entry that collects the person's open items. A list ID is a UUID, so it cannot collide.
    static let forYou = "for-you"

    struct ForYouGroup: Identifiable {
        let list: WorkChecklist
        let items: [ChecklistItem]
        var id: String { list.id }
    }

    var waitingCount: Int { lists.reduce(0) { $0 + $1.waitingForHuman.count } }
    var showsForYou: Bool { waitingCount > 0 || !tickedHere.isEmpty }
    var forYouGroups: [ForYouGroup] {
        lists.compactMap { list in
            let items = list.items.filter { $0.forHuman && (!$0.done || tickedHere.contains($0.id)) }
            return items.isEmpty ? nil : ForYouGroup(list: list, items: items)
        }
    }

    /// Selects an entry if it exists, and leaves the selection alone otherwise.
    func select(_ id: String) {
        guard id == Self.forYou ? showsForYou : lists.contains(where: { $0.id == id }) else { return }
        creating = false
        selection = id
    }

    func setFromForYou(_ done: Bool, item: String, in list: String) {
        if done { tickedHere.insert(item) }
        save { try $0.set(done, item: item, in: list, actor: .user) }
    }

    func assign(item: String, toHuman: Bool, in list: String) {
        save { try $0.assign(item: item, toHuman: toHuman, in: list, actor: .user) }
    }

    /// Hands an item that waits for the person back to the agents. What the person wrote goes
    /// onto the same list as an item for the agents, so that they read why.
    func handBack(item: ChecklistItem, in list: String, reason: String) {
        if let note = ChecklistHandBack.note(reason: reason, item: item.text),
           save({ try $0.add(note, to: list, actor: .user) }) == nil { return }
        assign(item: item.id, toHuman: false, in: list)
    }

    func remove(item: ChecklistItem, from list: WorkChecklist) {
        guard list.finishedAt == nil else { return }
        let creatorLabel = list.creator.map { WorkChecklist.displayCreator($0, peers: peers).label }
        do {
            let exported = try archive.save(
                item: item, from: list, removedBy: .user, creatorDisplay: creatorLabel
            )
            if save({ try $0.remove(item: item.id, in: list.id, actor: .user) }) != nil {
                tickedHere.remove(item.id)
                lastArchived = exported
            } else {
                try? FileManager.default.removeItem(at: exported)
            }
        } catch {
            editError = "Could not save item to \(archive.directory.path): \(error.localizedDescription)"
        }
    }

    func updatePeers(_ updated: [AgentMailPeer]) {
        if peers != updated { peers = updated }
    }

    var selectionChanged: ((String?) -> Void)?
    @Published var creating = false
    /// Items ticked in the block during this visit. They stay in view until the person moves on.
    @Published private(set) var tickedHere: Set<String> = []
    /// The item in "Waiting for you" whose reason for handing it back is being written.
    @Published var handingBack: String?
    let store: ChecklistStore
    private let archive: ChecklistArchiveWriter
    private var watcher: DispatchSourceFileSystemObject?

    init(store: ChecklistStore, archive: ChecklistArchiveWriter = ChecklistArchiveWriter()) {
        self.store = store
        self.archive = archive
    }

    func didEditDraftTitle(_ title: String) {
        // AppKit also writes an empty string when it first focuses the field.
        if !title.isEmpty, !creating { creating = true }
    }

    func startObserving() {
        stopObserving()
        do {
            watcher = try store.observe(on: .main) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.watcher != nil else { return }
                    self.reload()
                }
            }
            reload()
        } catch {
            loadError = error.localizedDescription
        }
    }

    func stopObserving() {
        watcher?.cancel()
        watcher = nil
    }

    func releaseData() {
        lists.removeAll()
        tickedHere.removeAll()
        creating = false
        loadError = nil
        editError = nil
        lastArchived = nil
    }

    private func reload() {
        do {
            lists = try store.lists()
            let valid = selection == Self.forYou ? showsForYou : lists.contains(where: { $0.id == selection })
            if !valid { selection = lists.first?.id }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func save(_ operation: (ChecklistStore) throws -> WorkChecklist) -> WorkChecklist? {
        do {
            let result = try operation(store)
            if let index = lists.firstIndex(where: { $0.id == result.id }) {
                lists[index] = result
            } else {
                lists.insert(result, at: 0)
            }
            editError = nil
            return result
        } catch {
            editError = error.localizedDescription
            reload()
            return nil
        }
    }
}

private struct ChecklistBrowser: View {
    @ObservedObject var model: ChecklistPanelModel
    @ViewState private var alert = WaitingAlert.choice()

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        model.creating = true
                    } label: {
                        Label("New checklist", systemImage: "plus")
                    }
                    .keyboardShortcut("n")
                    .padding(12)

                    List(selection: Binding(
                        get: { model.creating ? nil : model.selection },
                        set: { id in
                            if let id {
                                model.creating = false
                                model.selection = id
                            }
                        }
                    )) {
                        if model.showsForYou {
                            Section("For you") {
                                Label("Waiting for you", systemImage: "person")
                                    .badge(model.waitingCount)
                                    .help("Open items that wait for you, collected from every checklist.")
                                    .tag(ChecklistPanelModel.forYou)
                            }
                        }
                        section("In progress", lists: model.lists.filter { $0.finishedAt == nil })
                        section("Finished", lists: model.lists.filter { $0.finishedAt != nil })
                    }
                    .listStyle(.sidebar)

                    Menu {
                        Picker("Notification", selection: Binding(
                            get: { alert },
                            set: { choice in
                                alert = choice
                                UserDefaults.standard.set(choice, forKey: WaitingAlert.key)
                                WaitingAlert.preview(choice)
                            }
                        )) {
                            Text("No notification").tag(WaitingAlert.off)
                            Text("Banner, no sound").tag(WaitingAlert.silent)
                            Divider()
                            ForEach(WaitingAlert.sounds, id: \.self) { Text("Banner and \($0)").tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        Divider()
                        Button("Notification settings for Vitals…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } label: {
                        Label(WaitingAlert.label(alert), systemImage: alert == WaitingAlert.off ? "bell.slash" : "bell")
                            .lineLimit(2)
                    }
                    .menuStyle(.borderlessButton)
                    .help("How Vitals tells you when an agent puts a new item in front of you. Choosing a sound plays it.")
                    .padding(12)
                }
                .frame(minWidth: 150, idealWidth: 190, maxWidth: 290)
                Group {
                    if model.selection == ChecklistPanelModel.forYou, !model.creating {
                        ForYouDetail(model: model)
                    } else if let list = model.lists.first(where: { $0.id == model.selection }),
                       !model.creating {
                        ChecklistDetail(model: model, list: list)
                            .id(list.id)
                    } else if model.loadError == nil || model.creating {
                        NewChecklistForm(model: model) { id in
                            if let id { model.selection = id }
                            model.creating = false
                        }
                    } else {
                        Spacer()
                    }
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            if let saved = model.lastArchived {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(.secondary)
                    Text("Saved \(saved.lastPathComponent) to Downloads/vitalschecklist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    Button {
                        model.lastArchived = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            if let error = model.loadError {
                Divider()
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { model.startObserving() }
                }
                .padding(10)
            }
        }
        .alert("Checklist change failed", isPresented: Binding(
            get: { model.editError != nil },
            set: { if !$0 { model.editError = nil } }
        )) {
            Button("OK") { model.editError = nil }
        } message: {
            Text(model.editError ?? "")
        }
    }

    @ViewBuilder
    private func section(_ heading: String, lists: [WorkChecklist]) -> some View {
        if !lists.isEmpty {
            Section(heading) {
                ForEach(lists, id: \.id) { list in
                    let shown = list.creator.map { WorkChecklist.displayCreator($0, peers: model.peers) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(list.title)
                            .lineLimit(2)
                        if let shown {
                            HStack(spacing: 4) {
                                if shown.isLive {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 5, height: 5)
                                }
                                Text(shown.label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .help(shown.map { "\(list.title)\nCreated by \($0.label)" + ($0.detail.map { " (\($0))" } ?? "") } ?? list.title)
                    .accessibilityLabel(shown.map { "\(list.title), created by \($0.label)" } ?? list.title)
                    .tag(list.id)
                }
            }
        }
    }
}

private struct NewChecklistForm: View {
    @ObservedObject var model: ChecklistPanelModel
    var complete: (String?) -> Void
    @ViewState private var title = ""
    @ViewState private var folder: URL?
    @ViewState private var choosingFolder = false
    @FocusState private var focusesTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Start a checklist").font(.title2.weight(.semibold))
            TextField("Checklist name", text: Binding(
                get: { title },
                set: { value in
                    model.didEditDraftTitle(value)
                    title = value
                }
            ))
                .textFieldStyle(.roundedBorder)
                .focused($focusesTitle)
                .onSubmit(start)
            HStack {
                Button {
                    model.creating = true
                    choosingFolder = true
                } label: {
                    Label(folder?.lastPathComponent ?? "Choose work folder…", systemImage: "folder")
                        .lineLimit(1)
                }
                .help(folder?.path ?? "Associate this checklist with a folder so agents working there can find it.")
                if folder == nil {
                    Text("Optional").foregroundStyle(.secondary)
                } else {
                    Button("Remove") { folder = nil }.buttonStyle(.link)
                }
            }
            HStack {
                Button("Start checklist", action: start)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !model.lists.isEmpty {
                    Button("Cancel") { complete(nil) }
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { focusesTitle = true }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do { folder = try result.get() }
            catch { model.editError = error.localizedDescription }
        }
    }

    private func start() {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let result = model.save({
            try $0.create(title: title, workspace: folder?.path ?? "", actor: .user)
        }) {
            complete(result.id)
        }
    }
}

private struct ChecklistDetail: View {
    @ObservedObject var model: ChecklistPanelModel
    var list: WorkChecklist
    @ViewState private var newItem = ""
    @ViewState private var showsActivity = false
    @FocusState private var focusesItem: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(list.title)
                .font(.title2.weight(.semibold))
                .lineLimit(3)
                .textSelection(.enabled)
                .help(list.title)
            if let creator = list.creator {
                let shown = WorkChecklist.displayCreator(creator, peers: model.peers)
                CreatorBadge(creator: creator, shown: shown, prefix: "Created by", selectable: true)
            }
            if !list.workspace.isEmpty {
                Label(list.workspace, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(list.workspace)
            }
            let done = list.items.filter(\.done).count
            HStack {
                Text("\(done) of \(list.items.count) complete")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if list.finishedAt == nil {
                    Button("Finish") { model.save { try $0.finish(list.id, actor: .user) } }
                        .disabled(done < list.items.count)
                        .help("Finish the checklist when every item is complete.")
                } else {
                    Button("Reopen") { model.save { try $0.reopen(list.id, actor: .user) } }
                }
            }
            let mine = list.items.filter(\.forHuman)
            let others = list.items.filter { !$0.forHuman }
            List {
                if list.items.isEmpty {
                    Section("Items") { Text("No items yet").foregroundStyle(.secondary) }
                }
                if !mine.isEmpty { Section("For you") { rows(mine) } }
                if !others.isEmpty { Section(mine.isEmpty ? "Items" : "For agents") { rows(others) } }
                DisclosureGroup("Activity", isExpanded: $showsActivity) {
                    if list.audit.isEmpty {
                        Text("No recent activity").foregroundStyle(.secondary)
                    } else {
                        activity
                    }
                }
            }
            .listStyle(.inset)

            if list.finishedAt == nil {
                HStack {
                    TextField("Add an item", text: $newItem)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusesItem)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rows(_ items: [ChecklistItem]) -> some View {
        ForEach(items, id: \.id) { item in
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Toggle(item.text, isOn: Binding(
                        get: { item.done },
                        set: { done in model.save { try $0.set(done, item: item.id, in: list.id, actor: .user) } }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(list.finishedAt != nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if list.finishedAt == nil {
                        Button {
                            model.remove(item: item, from: list)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove item and save as Markdown to ~/Downloads/vitalschecklist")
                        .accessibilityLabel("Remove \(item.text)")
                    }
                }
                if let adder = list.itemAdder(for: item.id), adder != list.creator {
                    let shown = WorkChecklist.displayCreator(adder, peers: model.peers)
                    Text("Added by \(shown.label)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 22)
                }
            }
            .contextMenu {
                Button("Copy") { copyChecklistText(item.text) }
                Button(item.forHuman ? "Hand to agents" : "Assign to me") {
                    model.assign(item: item.id, toHuman: !item.forHuman, in: list.id)
                }
                .disabled(list.finishedAt != nil)
                Divider()
                Button("Remove (save to Downloads)", role: .destructive) {
                    model.remove(item: item, from: list)
                }
                .disabled(list.finishedAt != nil)
            }
        }
    }

    private var activity: some View {
        ForEach(list.audit.reversed(), id: \.revision) { event in
            VStack(alignment: .leading, spacing: 3) {
                Label("\(event.actor.name) · \(event.action.capitalized)",
                      systemImage: event.actor.human ? "person" : "terminal")
                    .fontWeight(.medium)
                if let text = event.text { Text(text).textSelection(.enabled) }
                Text(event.date, format: .dateTime.year().month().day().hour().minute().second())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func add() {
        guard !newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if model.save({ try $0.add(newItem, to: list.id, actor: .user) }) != nil {
            newItem = ""
            focusesItem = true
        }
    }
}

/// The person's open items from every list in one place. A tick is saved in the item's own list.
private struct ForYouDetail: View {
    @ObservedObject var model: ChecklistPanelModel
    @ViewState private var reason = ""
    @FocusState private var focusesReason: Bool

    private func handBack(_ item: ChecklistItem, in list: String) {
        model.handBack(item: item, in: list, reason: reason)
        model.handingBack = nil
        reason = ""
    }

    var body: some View {
        let groups = model.forYouGroups
        let open = model.waitingCount
        VStack(alignment: .leading, spacing: 12) {
            Text("Waiting for you").font(.title2.weight(.semibold))
            Text(open == 0 ? "Nothing is waiting for you"
                 : "\(open) open \(open == 1 ? "item" : "items") in \(groups.count) \(groups.count == 1 ? "checklist" : "checklists")")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items, id: \.id) { item in
                          VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Toggle(item.text, isOn: Binding(
                                    get: { item.done },
                                    set: { done in model.setFromForYou(done, item: item.id, in: group.list.id) }
                                ))
                                .toggleStyle(.checkbox)
                                .disabled(group.list.finishedAt != nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if group.list.finishedAt == nil, !item.done, model.handingBack != item.id {
                                    // The way to say "this did not work" sits on the row, not in a
                                    // menu behind a right-click.
                                    Button("Hand back") {
                                        reason = ""
                                        model.handingBack = item.id
                                        focusesReason = true
                                    }
                                    .buttonStyle(.link)
                                    .accessibilityLabel("Hand back \(item.text)")
                                }
                                if group.list.finishedAt == nil {
                                    Button {
                                        model.remove(item: item, from: group.list)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(3)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Remove item and save as Markdown to ~/Downloads/vitalschecklist")
                                    .accessibilityLabel("Remove \(item.text)")
                                }
                            }
                            if let adder = group.list.itemAdder(for: item.id), adder != group.list.creator {
                                let shown = WorkChecklist.displayCreator(adder, peers: model.peers)
                                Text("Added by \(shown.label)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 22)
                            }
                            if model.handingBack == item.id {
                                HStack(spacing: 8) {
                                    TextField("What did not work?", text: $reason)
                                        .textFieldStyle(.roundedBorder)
                                        .focused($focusesReason)
                                        .onSubmit { handBack(item, in: group.list.id) }
                                        .accessibilityLabel("Reason for handing back, read by the agents")
                                    Button("Hand back") { handBack(item, in: group.list.id) }
                                    Button("Cancel") {
                                        model.handingBack = nil
                                        reason = ""
                                    }
                                    .keyboardShortcut(.cancelAction)
                                }
                                .padding(.leading, 22)
                            }
                          }
                            .contextMenu {
                                Button("Copy") { copyChecklistText(item.text) }
                                Button("Hand to agents") {
                                    model.assign(item: item.id, toHuman: false, in: group.list.id)
                                }
                                .disabled(group.list.finishedAt != nil)
                                Divider()
                                Button("Remove (save to Downloads)", role: .destructive) {
                                    model.remove(item: item, from: group.list)
                                }
                                .disabled(group.list.finishedAt != nil)
                            }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 3) {
                            Button(group.list.title) { model.selection = group.list.id }
                                .buttonStyle(.link)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .help("Show this checklist")
                            if let creator = group.list.creator {
                                let shown = WorkChecklist.displayCreator(creator, peers: model.peers)
                                CreatorBadge(creator: creator, shown: shown, prefix: "Created by")
                            }
                        }
                        .padding(.bottom, 2)
                    }
                }
            }
            .listStyle(.inset)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct CreatorBadge: View {
    let creator: ChecklistActor
    let shown: (label: String, detail: String?, isLive: Bool)
    var prefix = "Created by"
    var selectable = false

    var body: some View {
        HStack(spacing: 5) {
            if shown.isLive {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                    .help("Agent is currently live")
            }
            if selectable {
                Label("\(prefix) \(shown.label)", systemImage: creator.human ? "person" : "terminal")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } else {
                Label("\(prefix) \(shown.label)", systemImage: creator.human ? "person" : "terminal")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let detail = shown.detail {
                Text("· \(detail)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help("\(prefix) \(shown.label)" + (shown.detail.map { " (\($0))" } ?? ""))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(prefix) \(shown.label)" + (shown.detail.map { ", \($0)" } ?? ""))
    }
}

/// Puts an item's text on the clipboard. A checkbox label can't be selected, so the item's
/// context menu offers Copy, which lets the person paste an item into a chat or a message.
private func copyChecklistText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
