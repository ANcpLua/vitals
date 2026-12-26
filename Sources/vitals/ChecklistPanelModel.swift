import Foundation
import VitalsCore
import VitalsKernel

/// Typed sidebar selection in ``ChecklistPanel``: either the cross-list "Waiting for you" view or one checklist ID.
enum ChecklistSelection: Hashable {
    case forYou
    case list(String)

    private static let forYouWireValue = "for-you"

    init?(persisted: String?) {
        guard let persisted, !persisted.isEmpty else { return nil }
        self = persisted == Self.forYouWireValue ? .forYou : .list(persisted)
    }

    var persistedValue: String {
        switch self {
        case .forYou: Self.forYouWireValue
        case .list(let id): id
        }
    }
}

/// Exhaustive detail pane rendered on the right side of ``ChecklistBrowser``.
enum ChecklistPane {
    case forYou
    case list(WorkChecklist)
    case newChecklist
    case unavailable
}

@MainActor
final class ChecklistPanelModel: ObservableObject {
    @Published private(set) var lists: [WorkChecklist] = []
    /// The open lists as stacks of blocks, one stack for each project.
    @Published private(set) var layout = ChecklistLayout()
    private var blocks = ChecklistBlocks()
    /// The project each open list belongs to, by the list's ID.
    var groups: [String: ChecklistGroups.Group] { layout.groups }

    /// Puts the blocks into a new arrangement and keeps it. Nil changes nothing.
    func arrange(_ arrangement: ChecklistBlocks?) {
        guard let arrangement else { return }
        do {
            try store.save(arrangement)
            blocks = arrangement
            layOut()
        } catch {
            editError = error.localizedDescription
        }
    }

    private func layOut() { layout = ChecklistLayout(lists.map { ChecklistSummary($0) }, blocks: blocks) }
    /// The width of the column with the blocks, once somebody has dragged its edge.
    @Published var sidebarWidth: Double?
    var keepSidebarWidth: (@MainActor (Double) -> Void)?
    /// Opens a message with the open lists of a project, or nil for a window that writes to nobody.
    var handOver: (@MainActor (ChecklistHandover) -> Void)?
    /// What goes to one agent together with this list.
    func handover(with list: WorkChecklist) -> ChecklistHandover? {
        guard handOver != nil, let project = groups[list.id] else { return nil }
        // Asked at every switch between lists, so only the project's own lists are read, not the finished ones.
        return ChecklistHandover(with: list.id, lists: lists.filter { groups[$0.id] == project }.map { ChecklistSummary($0) },
                                 groups: groups)
    }
    @Published private(set) var peers: [AgentMailPeer] = []
    /// What each agent's chat is called, by its inbox, as on the cards of the Agents board.
    @Published private(set) var titles: [String: String] = [:]
    @Published private(set) var loadError: String?
    @Published var editError: String?
    @Published var lastArchived: URL?
    @Published var selection: ChecklistSelection? {
        didSet {
            guard selection != oldValue else { return }
            if selection != .forYou, !tickedHere.isEmpty { tickedHere = [] }
            if selection != .forYou, handingBack != nil { handingBack = nil }
            selectionChanged?(selection)
        }
    }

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

    var activePane: ChecklistPane {
        if creating { return .newChecklist }
        switch selection {
        case .forYou:
            return .forYou
        case .list(let id):
            if let list = lists.first(where: { $0.id == id }) { return .list(list) }
        case nil:
            break
        }
        return loadError == nil ? .newChecklist : .unavailable
    }

    /// Selects an entry if it exists, and leaves the selection alone otherwise.
    func select(_ destination: ChecklistSelection) {
        let valid: Bool
        switch destination {
        case .forYou: valid = showsForYou
        case .list(let id): valid = lists.contains(where: { $0.id == id })
        }
        guard valid else { return }
        creating = false
        selection = destination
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

    /// Moves an item to the person's folder with every wording it had. The store does both under one
    /// lock, from the list as it stands in the file and not as this window last read it.
    func remove(item: ChecklistItem, from list: WorkChecklist) {
        guard list.finishedAt == nil else { return }
        let creatorLabel = list.creator.map { WorkChecklist.displayCreator($0, peers: peers).label }
        var folder: URL?
        let removed = save { store in
            let moved = try store.remove(item: item.id, in: list.id, actor: .user, movingTo: archive,
                                         creatorDisplay: creatorLabel)
            folder = moved.folder
            return moved.list
        }
        guard removed != nil else { return }
        tickedHere.remove(item.id)
        lastArchived = folder
    }

    func updatePeers(_ updated: [AgentMailPeer]) {
        if peers != updated { peers = updated }
    }

    func updateTitles(_ updated: [String: String]) {
        if titles != updated { titles = updated }
    }

    /// What came of telling the agents about clicks: the line under each item says whom Vitals told and whether
    /// that chat acts on it now, so Alexander knows before they wait for it.
    func noteTold(_ notices: [String: [ChecklistTickNotice]]) {
        guard !notices.isEmpty else { return }
        told.merge(notices) { _, new in new }
    }

    var selectionChanged: ((ChecklistSelection?) -> Void)?
    @Published var creating = false
    /// Items ticked in the block during this visit. They stay in view until the person moves on.
    @Published private(set) var tickedHere: Set<String> = []
    /// The item in "Waiting for you" whose reason for handing it back is being written.
    @Published var handingBack: String?
    /// By item: whom Vitals told about the last click on it, and how that got there.
    @Published private(set) var told: [String: [ChecklistTickNotice]] = [:]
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
        layout = ChecklistLayout()
        tickedHere.removeAll()
        told.removeAll()
        creating = false
        loadError = nil
        editError = nil
        lastArchived = nil
    }

    private func reload() {
        do {
            lists = try store.lists()
            blocks = try store.blocks()
            layOut()
            let valid: Bool
            switch selection {
            case .forYou: valid = showsForYou
            case .list(let id): valid = lists.contains(where: { $0.id == id })
            case nil: valid = false
            }
            if !valid { selection = lists.first.map { .list($0.id) } }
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
            layOut()
            editError = nil
            return result
        } catch {
            editError = error.localizedDescription
            reload()
            return nil
        }
    }
}
