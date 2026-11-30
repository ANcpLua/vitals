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
    /// True while the item waits for the person, false while it is an agent's.
    public fileprivate(set) var forHuman: Bool

    /// The text convention agents use on every channel, the hosted connector included:
    /// `Human: …`, `Human (optional): …`, `Human, tomorrow: …`, and the same with `Mensch`.
    public static func addressesHuman(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard let word = ["human", "mensch"].first(where: lower.hasPrefix) else { return false }
        var rest = lower.dropFirst(word.count).drop(while: { $0 == " " })
        if rest.first == "(" {
            guard let close = rest.firstIndex(of: ")") else { return false }
            rest = rest[rest.index(after: close)...].drop(while: { $0 == " " })
        } else if rest.first == "," {
            guard let colon = rest.firstIndex(of: ":"),
                  rest.distance(from: rest.startIndex, to: colon) <= 40 else { return false }
            rest = rest[colon...]
        }
        return rest.first == ":"
    }
}

extension ChecklistItem {
    private enum CodingKeys: String, CodingKey { case id, text, done, forHuman }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        text = try values.decode(String.self, forKey: .text)
        done = try values.decode(Bool.self, forKey: .done)
        // A list written before the field existed marks the person's items only in their text.
        forHuman = try values.decodeIfPresent(Bool.self, forKey: .forHuman) ?? Self.addressesHuman(text)
    }
}

/// One open item that waits for the person, with the list it belongs to.
public struct ChecklistWaiting: Encodable, Sendable, Equatable {
    public let list: String
    public let title: String
    public let workspace: String
    public let item: String
    public let text: String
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
    public let waitingForHuman: Int

    public init(_ list: WorkChecklist) {
        id = list.id
        title = list.title
        workspace = list.workspace
        revision = list.revision
        updatedAt = list.updatedAt
        finishedAt = list.finishedAt
        itemCount = list.items.count
        completedCount = list.items.lazy.filter(\.done).count
        waitingForHuman = list.waitingForHuman.count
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

    /// Open items the person has to act on. A finished list has none, because finishing needs every item done.
    public var waitingForHuman: [ChecklistItem] { items.filter { $0.forHuman && !$0.done } }

    public var waiting: [ChecklistWaiting] {
        waitingForHuman.map {
            ChecklistWaiting(list: id, title: title, workspace: workspace, item: $0.id, text: $0.text)
        }
    }

    /// Without `forHuman` the text decides: a line that starts with `Human:` waits for the person.
    public mutating func add(_ text: String, forHuman: Bool? = nil, actor: ChecklistActor,
                             date: Date = Date()) throws {
        try requireOpen(actor)
        let clean = try Self.cleaned(text)
        let item = ChecklistItem(id: UUID().uuidString.lowercased(), text: clean, done: false,
                                 forHuman: forHuman ?? ChecklistItem.addressesHuman(clean))
        items.append(item)
        record("added", text: item.text, itemID: item.id, actor: actor, date: date)
    }

    public mutating func assign(item itemID: String, toHuman: Bool, actor: ChecklistActor,
                                date: Date = Date()) throws {
        try requireOpen(actor)
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        guard items[index].forHuman != toHuman else { return }
        items[index].forHuman = toHuman
        record(toHuman ? "assigned to human" : "assigned to agents", text: items[index].text,
               itemID: itemID, actor: actor, date: date)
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

/// Tells which items newly wait for the person, so the app can announce each one once.
public struct WaitingWatch: Sendable {
    /// Items already seen waiting. Nil until the first reading, which only sets the baseline.
    public private(set) var known: Set<String>?

    public init(known: Set<String>? = nil) {
        self.known = known
    }

    /// The items that started waiting since the last reading. An item the person put in front
    /// of themself, by adding, assigning or unticking it, is not news to them.
    public mutating func update(_ lists: [WorkChecklist]) -> [ChecklistWaiting] {
        let waiting = lists.flatMap(\.waiting)
        let before = known
        known = Set(waiting.map(\.item))
        guard let before else { return [] }
        return waiting.filter { entry in
            guard !before.contains(entry.item) else { return false }
            let cause = lists.first { $0.id == entry.list }?.audit.last {
                $0.itemID == entry.item && ["added", "assigned to human", "unchecked"].contains($0.action)
            }
            return cause?.actor.human != true
        }
    }

    public static func notice(for items: [ChecklistWaiting]) -> (title: String, message: String)? {
        guard let first = items.first else { return nil }
        let text = first.text.count > 160 ? first.text.prefix(159) + "…" : first.text
        if items.count == 1 { return ("Waiting for you", "\(text) · \(first.title)") }
        return ("\(items.count) new items wait for you", "\(text), and \(items.count - 1) more")
    }
}
