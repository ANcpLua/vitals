import Foundation

public struct ChecklistActor: Codable, Sendable, Equatable {
    public let name: String
    public let human: Bool

    public init(name: String, human: Bool) {
        self.name = name
        self.human = human
    }

    public static let user = ChecklistActor(name: "You", human: true)
}

public struct ChecklistItem: Codable, Sendable, Equatable {
    public let id: String
    public let text: String
    public fileprivate(set) var done: Bool
}

public struct ChecklistEvent: Codable, Sendable, Equatable {
    public let revision: Int
    public let date: Date
    public let actor: ChecklistActor
    public let action: String
    public let itemID: String?
    public let text: String?
}

public struct ChecklistChanges: Codable, Sendable {
    public let revision: Int
    public let historyPruned: Bool
    public let events: [ChecklistEvent]
}

/// Discovery metadata for agents choosing a list by workspace and title.
public struct ChecklistSummary: Encodable, Sendable {
    public let id: String
    public let title: String
    public let workspace: String
    public let revision: Int
    public let updatedAt: Date
    public let finishedAt: Date?
    public let itemCount: Int
    public let completedCount: Int

    public init(_ list: WorkChecklist) {
        id = list.id
        title = list.title
        workspace = list.workspace
        revision = list.revision
        updatedAt = list.updatedAt
        finishedAt = list.finishedAt
        itemCount = list.items.count
        completedCount = list.items.lazy.filter(\.done).count
    }
}

public enum ChecklistError: String, LocalizedError, Sendable {
    case invalidID = "The checklist ID must be a UUID."
    case missingList = "The checklist could not be found."
    case missingItem = "The item could not be found in this checklist."
    case emptyText = "Enter a title or item text."
    case emptyActor = "Enter the name of the person or agent making this change."
    case finished = "Reopen the finished checklist before editing it."
    case incomplete = "Check the remaining items before finishing this checklist."
    case invalidRevision = "The revision must be between zero and the current checklist revision."
    case invalidFile = "The checklist file has an unsupported format or inconsistent identity."
    case privateDirectory = "The checklist directory must be owned by you with permissions 0700."

    public var errorDescription: String? { rawValue }
}

public struct WorkChecklist: Codable, Sendable {
    public static let auditLimit = 128

    public let formatVersion: Int
    public let id: String
    public let title: String
    public let workspace: String
    public let createdAt: Date
    public private(set) var updatedAt: Date
    public private(set) var finishedAt: Date?
    public private(set) var revision: Int
    public private(set) var items: [ChecklistItem]
    public private(set) var audit: [ChecklistEvent]

    public init(title: String, workspace: String, actor: ChecklistActor, date: Date = Date()) throws {
        self.title = try Self.cleaned(title)
        try Self.validate(actor)
        self.workspace = workspace
        formatVersion = 1
        id = UUID().uuidString.lowercased()
        createdAt = date
        updatedAt = date
        revision = 0
        items = []
        audit = []
        record("created", text: self.title, actor: actor, date: date)
    }

    public mutating func add(_ text: String, actor: ChecklistActor, date: Date = Date()) throws {
        try requireOpen(actor)
        let item = ChecklistItem(id: UUID().uuidString.lowercased(), text: try Self.cleaned(text), done: false)
        items.append(item)
        record("added", text: item.text, itemID: item.id, actor: actor, date: date)
    }

    public mutating func set(_ done: Bool, item itemID: String, actor: ChecklistActor, date: Date = Date()) throws {
        try requireOpen(actor)
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        guard items[index].done != done else { return }
        items[index].done = done
        record(done ? "checked" : "unchecked", text: items[index].text, itemID: itemID, actor: actor, date: date)
    }

    public mutating func finish(actor: ChecklistActor, date: Date = Date()) throws {
        try Self.validate(actor)
        guard finishedAt == nil else { return }
        guard items.allSatisfy(\.done) else { throw ChecklistError.incomplete }
        finishedAt = date
        record("finished", text: title, actor: actor, date: date)
    }

    public mutating func reopen(actor: ChecklistActor, date: Date = Date()) throws {
        try Self.validate(actor)
        guard finishedAt != nil else { return }
        finishedAt = nil
        record("reopened", text: title, actor: actor, date: date)
    }

    /// The returned revision acknowledges agent changes too, even with a human-only filter.
    public func changes(since cursor: Int, humanOnly: Bool) throws -> ChecklistChanges {
        guard cursor >= 0, cursor <= revision else { throw ChecklistError.invalidRevision }
        let pruned = audit.first.map { cursor < $0.revision - 1 } ?? (cursor < revision)
        return ChecklistChanges(
            revision: revision,
            historyPruned: pruned,
            events: audit.filter { $0.revision > cursor && (!humanOnly || $0.actor.human) }
        )
    }

    private static func cleaned(_ text: String) throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw ChecklistError.emptyText }
        return clean
    }

    private static func validate(_ actor: ChecklistActor) throws {
        guard !actor.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChecklistError.emptyActor
        }
    }

    private func requireOpen(_ actor: ChecklistActor) throws {
        try Self.validate(actor)
        guard finishedAt == nil else { throw ChecklistError.finished }
    }

    private mutating func record(_ action: String, text: String, itemID: String? = nil,
                                 actor: ChecklistActor, date: Date) {
        revision += 1
        updatedAt = date
        audit.append(ChecklistEvent(revision: revision, date: date, actor: actor, action: action,
                                    itemID: itemID, text: text))
        if audit.count > Self.auditLimit { audit.removeFirst(audit.count - Self.auditLimit) }
    }
}
