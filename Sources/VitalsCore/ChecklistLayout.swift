import Foundation

/// How Alexander arranged the open lists: their order, and the project of each list they moved to another one.
public struct ChecklistBlocks: Codable, Equatable, Sendable {
    public var order: [String]
    /// By list: the project it was moved to, or an empty name for none.
    public var projects: [String: String]

    public init(order: [String] = [], projects: [String: String] = [:]) {
        self.order = order
        self.projects = projects
    }
}

/// The open lists as the window shows them: each project is a stack of blocks under its name. A block that is
/// moved stays where it was put, and in another stack it belongs to that project.
public struct ChecklistLayout: Sendable {
    public enum Entry: Hashable, Sendable {
        /// The name above a stack, empty for the lists without a project.
        case project(String)
        case list(String)
    }

    public let groups: [String: ChecklistGroups.Group]
    /// Every stack's name, followed by its lists.
    public let entries: [Entry]
    private let blocks: ChecklistBlocks
    private let open: Set<String>

    /// - Parameter lists: Every list, in the store's order. New ones come first in their stack, and a new stack
    ///   above those that were arranged. Lists without a project stand last until they are moved.
    public init(_ lists: [ChecklistSummary] = [], blocks: ChecklistBlocks = ChecklistBlocks()) {
        self.blocks = blocks
        let groups = ChecklistGroups.of(lists, byHand: blocks.projects)
        self.groups = groups
        open = Set(lists.filter { $0.finishedAt == nil }.map(\.id))

        let rank = Dictionary(blocks.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var stacks: [(name: String, lists: [String])] = []
        for list in lists where list.finishedAt == nil && !list.allTicked {
            let name = groups[list.id]?.name ?? ""
            if let index = stacks.firstIndex(where: { $0.name == name }) {
                stacks[index].lists.append(list.id)
            } else {
                stacks.append((name, [list.id]))
            }
        }
        func place(_ stack: (name: String, lists: [String])) -> Int {
            stack.lists.compactMap { rank[$0] }.min() ?? (stack.name.isEmpty ? Int.max : -1)
        }
        // The offset keeps the store's order where the ranks are equal.
        var entries: [Entry] = []
        for (_, stack) in stacks.enumerated().sorted(by: { (place($0.element), $0.offset) < (place($1.element), $1.offset) }) {
            entries.append(.project(stack.name))
            for (_, id) in stack.lists.enumerated()
                .sorted(by: { (rank[$0.element] ?? -1, $0.offset) < (rank[$1.element] ?? -1, $1.offset) }) {
                entries.append(.list(id))
            }
        }
        self.entries = entries
    }

    /// The lists in the order of the window.
    public var lists: [String] { Self.lists(entries) }

    /// The names of the stacks, from top to bottom, without the one that has none.
    public var projects: [String] {
        entries.compactMap(Self.name).filter { !$0.isEmpty }
    }

    /// The arrangement after an entry was dropped before the one at `target`, or nil when nothing moves. A list
    /// joins the stack it lands in. A name takes its whole stack along and never lands inside another.
    public func moving(from source: Int, to target: Int) -> ChecklistBlocks? {
        guard entries.indices.contains(source), (0...entries.count).contains(target) else { return nil }
        var rest = entries
        switch entries[source] {
        case .list(let id):
            rest.remove(at: source)
            // Above the first name is the top of the first stack.
            let index = max(1, target > source ? target - 1 : target)
            let project = rest[..<index].compactMap(Self.name).last
            rest.insert(.list(id), at: index)
            return arranged(rest, moved: id, to: project ?? "")
        case .project:
            let end = stackEnd(after: source)
            guard !(source...end).contains(target) else { return nil }
            let cut = target == entries.count || isName(target) ? target : stackEnd(after: target)
            let stack = rest[source..<end]
            rest.removeSubrange(source..<end)
            rest.insert(contentsOf: stack, at: cut > source ? cut - stack.count : cut)
            return arranged(rest)
        }
    }

    /// One step up or down, for the keyboard, VoiceOver and the menu of a block.
    public func moving(_ entry: Entry, up: Bool) -> ChecklistBlocks? {
        guard let source = entries.firstIndex(of: entry) else { return nil }
        if case .project = entry {
            // Up: before the stack above. Down: after the stack below.
            if up { return source == 0 ? nil : moving(from: source, to: entries[..<source].lastIndex { Self.name($0) != nil } ?? 0) }
            let end = stackEnd(after: source)
            return end == entries.count ? nil : moving(from: source, to: stackEnd(after: end))
        }
        if up { return source < 2 ? nil : moving(from: source, to: source - 1) }
        return source + 1 == entries.count ? nil : moving(from: source, to: source + 2)
    }

    /// The list at the end of a project's stack, or with an empty name among those without one.
    public func moving(_ list: String, toProject name: String) -> ChecklistBlocks? {
        guard groups[list]?.name ?? "" != name, let source = entries.firstIndex(of: .list(list)) else { return nil }
        if let stack = entries.firstIndex(of: .project(name)) { return moving(from: source, to: stackEnd(after: stack)) }
        var rest = entries
        rest.remove(at: source)
        rest.append(.list(list))
        return arranged(rest, moved: list, to: name)
    }

    /// The list directly before or after another one, in that one's project.
    public func moving(_ list: String, before: Bool, _ other: String) -> ChecklistBlocks? {
        guard let source = entries.firstIndex(of: .list(list)), let target = entries.firstIndex(of: .list(other)) else { return nil }
        return moving(from: source, to: before ? target : target + 1)
    }

    private func arranged(_ entries: [Entry], moved: String? = nil, to project: String = "") -> ChecklistBlocks? {
        let shown = Self.lists(entries)
        let known = Set(shown)
        var projects = blocks.projects.filter { open.contains($0.key) }
        if let moved, groups[moved]?.name ?? "" != project { projects[moved] = project }
        // A list whose items are all ticked is not shown here, and keeps its place in case one is unticked.
        let result = ChecklistBlocks(order: shown + blocks.order.filter { open.contains($0) && !known.contains($0) },
                                     projects: projects)
        return shown == lists && projects == blocks.projects ? nil : result
    }

    private func stackEnd(after index: Int) -> Int {
        entries.indices.dropFirst(index + 1).first(where: isName) ?? entries.count
    }

    private func isName(_ index: Int) -> Bool { Self.name(entries[index]) != nil }

    private static func name(_ entry: Entry) -> String? {
        guard case .project(let name) = entry else { return nil }
        return name
    }

    private static func lists(_ entries: [Entry]) -> [String] {
        entries.compactMap { entry in
            guard case .list(let id) = entry else { return nil }
            return id
        }
    }
}
