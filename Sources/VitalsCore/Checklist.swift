import Foundation

public struct ChecklistActor: Codable, Sendable, Equatable {
    /// Writes the lines about mail that is held or came back.
    public static let mailBridge = ChecklistActor(name: "vitals-mail-bridge", human: false)

    public let name: String
    /// True for the person's click in the app and for a web chat's write, because the chat asks the
    /// person first. Gemini promises that while the action stands on "Always ask", and on "Allow"
    /// only for what it considers sensitive (support.google.com/gemini/answer/18766567, read 2026-12-22).
    public let human: Bool
    /// The web platform a write came through, absent on every other write. Only ``hosted(chat:via:)``
    /// sets it, so a caller with a name of its own, such as the CLI, cannot claim one.
    public let via: String?

    public init(name: String, human: Bool) {
        self.init(name: name, human: human, via: nil)
    }

    private init(name: String, human: Bool, via: String?) {
        self.name = name
        self.human = human
        self.via = via
    }

    public static let user = ChecklistActor(name: "You", human: true)

    /// The platforms whose chats ask the person before a write, as far as ``human`` says.
    public static let webPlatforms: Set<String> = ["claude.ai", "gemini-web"]

    /// The author of a write from the hosted agents relay, which stamps `via` from the chat's
    /// sign-in. Any other platform, or none as from an older relay, is an agent.
    public static func hosted(chat: String, via: String?) -> ChecklistActor {
        let name = "cloud-" + chat
        guard let via, webPlatforms.contains(via) else { return ChecklistActor(name: name, human: false) }
        return ChecklistActor(name: name, human: true, via: via)
    }

    public enum Origin: Sendable, Equatable {
        /// The person, in the app.
        case click
        /// A web chat on this platform, for the person.
        case webChat(String)
        case agent
    }

    public var origin: Origin {
        guard human else { return .agent }
        return via.map(Origin.webChat) ?? .click
    }

    /// The name, with the platform of a web chat.
    public var label: String {
        if case .webChat(let platform) = origin { return "\(name) (\(platform))" }
        return name
    }

    /// Whether this actor's tick or removal of a line on an agent-mail list acts on the mail
    /// behind it. A web chat closes a dead letter, which only reports something. Every other kind
    /// releases, continues or drops mail and stays the person's click.
    public func settles(_ kind: AgentMailItemKind?) -> Bool {
        switch origin {
        case .click: true
        case .webChat: kind == .deadLetter
        case .agent: false
        }
    }
}

extension ChecklistActor.Origin {
    /// Says in words who made a change. An agent picks its own name, so the name alone does not tell.
    public var caption: String {
        switch self {
        case .click: "Click in Vitals"
        case .webChat(let platform): "Web chat on \(platform)"
        case .agent: "Agent"
        }
    }

    /// The SF Symbol beside the change.
    public var symbol: String {
        switch self {
        case .click: "person"
        case .webChat: "globe"
        case .agent: "terminal"
        }
    }
}

/// What a line on one of the two agent-mail lists stands for. Pigeon keeps it beside the lists
/// (`agent-mail-links.json`); the line's text never decides what a click does to the mail.
public enum AgentMailItemKind: String, Codable, Sendable, Equatable, CaseIterable {
    case held
    case hopLocal = "hop_local"
    case hopHosted = "hop_hosted"
    case deadLetter = "dead_letter"
}

/// One change a hosted chat asks for through the relay. Items are named by their ID.
public enum HostedChecklistChange: Sendable, Equatable {
    case add(String)
    case check(String)
    case uncheck(String)
    case edit(String, text: String)
    case remove(String)
    case assign(String, toHuman: Bool)
    case ask(String, ChecklistAsk)
}

/// One wording an item had: what it said, and who gave it that wording when. Date and author are nil
/// where nobody knows any more, as for a wording from before 2026-12-26 that the activity has forgotten.
public struct ChecklistWording: Codable, Sendable, Equatable {
    /// Counted from 1 for the oldest wording that is known. A gap after 1 means that wordings in
    /// between were let go (``WorkChecklist/wordingLimit``).
    public let number: Int
    public let text: String
    public let date: Date?
    public let actor: ChecklistActor?

    public init(number: Int, text: String, date: Date?, actor: ChecklistActor?) {
        self.number = number
        self.text = text
        self.date = date
        self.actor = actor
    }
}

public struct ChecklistItem: Codable, Sendable, Equatable {
    public let id: String
    public fileprivate(set) var text: String
    public fileprivate(set) var done: Bool
    /// True while the item waits for the person, false while it is an agent's.
    public fileprivate(set) var forHuman: Bool
    /// When the item was added and by whom, and when its text, its tick or whose it is last changed
    /// (since 2026-12-23). They stand on the item because the list's activity forgets an event once
    /// ``WorkChecklist/auditLimit`` newer ones exist. Nil where nobody knows any more.
    public fileprivate(set) var addedAt: Date?
    public fileprivate(set) var addedBy: ChecklistActor?
    public fileprivate(set) var changedAt: Date?
    /// Every wording the item had, the current one last, once it was reworded (since 2026-12-26). Empty
    /// while the item still says what it was added with, and nil on an item from before, whose earlier
    /// wordings only the activity may still tell. They stand on the item for the same reason as the
    /// dates and leave the list with it; ``WorkChecklist/wordings(of:)`` reads them.
    public fileprivate(set) var wordings: [ChecklistWording]?
    /// What Alexander reads in place of the text, what it is good for, and about how long it takes.
    public fileprivate(set) var short: String?
    public fileprivate(set) var why: String?
    public fileprivate(set) var minutes: Int?
    /// How much it needs them (``ChecklistBoard`` says when red still holds), and what stands still until it is done.
    public fileprivate(set) var light: ChecklistLight?
    public fileprivate(set) var blocks: [String]?
    /// Who is changing it now.
    public fileprivate(set) var draft: ChecklistDraft?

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
    private enum CodingKeys: String, CodingKey {
        case id, text, done, forHuman, addedAt, addedBy, changedAt, wordings
        case short, why, minutes, light, blocks, draft
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        text = try values.decode(String.self, forKey: .text)
        done = try values.decode(Bool.self, forKey: .done)
        // A list written before the field existed marks the person's items only in their text.
        forHuman = try values.decodeIfPresent(Bool.self, forKey: .forHuman) ?? Self.addressesHuman(text)
        // The rest is only shown. A value in another form counts as unknown, because one list that
        // cannot be read keeps the window and the relay from all of them.
        addedAt = try? values.decodeIfPresent(Date.self, forKey: .addedAt)
        addedBy = try? values.decodeIfPresent(ChecklistActor.self, forKey: .addedBy)
        changedAt = try? values.decodeIfPresent(Date.self, forKey: .changedAt)
        wordings = try? values.decodeIfPresent([ChecklistWording].self, forKey: .wordings)
        short = try? values.decodeIfPresent(String.self, forKey: .short)
        why = try? values.decodeIfPresent(String.self, forKey: .why)
        minutes = try? values.decodeIfPresent(Int.self, forKey: .minutes)
        light = try? values.decodeIfPresent(ChecklistLight.self, forKey: .light)
        blocks = try? values.decodeIfPresent([String].self, forKey: .blocks)
        draft = try? values.decodeIfPresent(ChecklistDraft.self, forKey: .draft)
    }

    /// Keeps what an event of the list's activity says about this item.
    fileprivate mutating func note(_ event: ChecklistEvent) {
        switch event.action {
        case "added":
            addedAt = event.date
            addedBy = event.actor
        case "edited", "checked", "unchecked", "assigned to human", "assigned to agents":
            changedAt = event.date
        default:
            break
        }
    }

    /// What stands under the item in the window: when and by whom it was added, and when it last
    /// changed, in local time. A part nobody knows is left out, and so is a change in the minute
    /// the item was added, which would say the same time twice.
    /// - Parameter adder: The name to show for ``addedBy``; the agent-mail roster may know a newer one.
    public func history(adder: String?, now: Date = Date(), locale: Locale = .autoupdatingCurrent,
                        timeZone: TimeZone = .autoupdatingCurrent) -> [String] {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        let toTheMinute = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
            .day().month(.abbreviated).hour().minute()
        func stamp(_ date: Date) -> String {
            let thisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            return (thisYear ? toTheMinute : toTheMinute.year()).format(date)
        }
        let added = addedAt.map(stamp), changed = changedAt.map(stamp)
        var parts: [String] = []
        if added != nil || adder != nil {
            parts.append(["Added", added, adder.map { "by \($0)" }].compactMap(\.self).joined(separator: " "))
        }
        if let changed, changed != added { parts.append("Changed \(changed)") }
        return parts
    }
}

/// One open item that waits for the person, with the list it belongs to.
public struct ChecklistWaiting: Encodable, Sendable, Equatable {
    public let list: String
    public let title: String
    public let workspace: String
    public let item: String
    public let text: String
    /// The sentence the item has for the person, where it has one.
    public let short: String?
    /// The list's creator.
    public let createdBy: ChecklistActor?
    /// Who put the item in front of the person, while the list's activity still tells.
    public let waitingBy: ChecklistActor?
    /// The colour the item has now. Only a reading of every list knows it (``ChecklistBoard/waiting(_:)``).
    public internal(set) var colour: ChecklistColour?

    public init(list: String, title: String, workspace: String, item: String, text: String, short: String? = nil,
                createdBy: ChecklistActor? = nil, waitingBy: ChecklistActor? = nil) {
        self.list = list
        self.title = title
        self.workspace = workspace
        self.item = item
        self.text = text
        self.short = short
        self.createdBy = createdBy
        self.waitingBy = waitingBy
    }
}

public struct ChecklistEvent: Codable, Sendable, Equatable {
    public let revision: Int
    public let date: Date
    public let actor: ChecklistActor
    public let action: String
    public let itemID: String?
    /// What the item said, or the list's title. Nil on every event of an item that the person removed
    /// in the window: its wording went to their folder (``WorkChecklist/remove(item:actor:date:keepingText:)``).
    public let text: String?

    fileprivate var withoutText: ChecklistEvent {
        ChecklistEvent(revision: revision, date: date, actor: actor, action: action, itemID: itemID, text: nil)
    }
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
    public let createdBy: ChecklistActor?
    /// The project whose colour an open list has in the window. Left out for a list without one.
    public var group: String?
    /// Its place among the blocks in the window, from 1. Left out for a finished list and one that is all ticked.
    public var place: Int?

    /// Every item is ticked, and nobody has finished the list yet.
    public var allTicked: Bool { finishedAt == nil && itemCount > 0 && completedCount == itemCount }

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
        createdBy = list.creator
    }

    /// Selects open (or all) summaries, optionally narrowed to one standardized workspace path.
    public static func filter(
        _ summaries: [ChecklistSummary],
        includeFinished: Bool,
        workspace: String? = nil
    ) -> [ChecklistSummary] {
        summaries.filter { summary in
            (includeFinished || summary.finishedAt == nil)
                && (workspace == nil || summary.workspace == workspace)
        }
    }
}

/// A checklist as agents read it: `vitals checklist show` prints it by default, without the activity.
/// The hosted agents relay gets it with the activity, and hands every item field on to each web chat
/// that opens the list. Agents pay for each field, so the items leave out when and by whom they were
/// added and when they changed; `--audit` and `--full` print the whole ``WorkChecklist``.
public struct ChecklistView: Encodable, Sendable, Equatable {
    public struct Item: Encodable, Sendable, Equatable {
        public let id: String
        public let text: String
        public let done: Bool
        public let forHuman: Bool
        // Left out where nobody set them.
        public let short: String?
        public let why: String?
        public let minutes: Int?
        public let light: ChecklistLight?
        public let blocks: [String]?
        public let draft: ChecklistDraft?

        init(_ item: ChecklistItem) {
            id = item.id
            text = item.text
            done = item.done
            forHuman = item.forHuman
            short = item.short
            why = item.why
            minutes = item.minutes
            light = item.light
            blocks = item.blocks
            draft = item.draft
        }
    }

    public let formatVersion: Int
    public let id: String
    public let title: String
    public let short: String?
    public let workspace: String
    public let createdAt: Date
    public let createdBy: ChecklistActor?
    public let updatedAt: Date
    public let finishedAt: Date?
    public let revision: Int
    public internal(set) var items: [Item]
    public let audit: [ChecklistEvent]?

    public init(_ list: WorkChecklist, withActivity: Bool = false) {
        formatVersion = list.formatVersion
        id = list.id
        title = list.title
        short = list.short
        workspace = list.workspace
        createdAt = list.createdAt
        createdBy = list.creator
        updatedAt = list.updatedAt
        finishedAt = list.finishedAt
        revision = list.revision
        items = list.items.map(Item.init)
        audit = withActivity ? list.audit : nil
    }
}

/// Compact CLI confirmation emitted by checklist mutations unless `--full` is requested.
public struct ChecklistReceipt: Encodable, Sendable, Equatable {
    public let id: String
    public let revision: Int
    public let itemID: String?
    public let done: Bool?
    public let forHuman: Bool?
    public let finishedAt: Date?
    public let title: String?
    public let workspace: String?
    /// How Alexander reads an open item that waits for them.
    public let words: ChecklistWords?

    public init(
        id: String,
        revision: Int,
        itemID: String? = nil,
        done: Bool? = nil,
        forHuman: Bool? = nil,
        finishedAt: Date? = nil,
        title: String? = nil,
        workspace: String? = nil,
        words: ChecklistWords? = nil
    ) {
        self.id = id
        self.revision = revision
        self.itemID = itemID
        self.done = done
        self.forHuman = forHuman
        self.finishedAt = finishedAt
        self.title = title
        self.workspace = workspace
        self.words = words
    }

    public static func created(_ list: WorkChecklist) -> Self {
        Self(id: list.id, revision: list.revision, title: list.title, workspace: list.workspace)
    }

    public static func item(_ item: ChecklistItem, in list: WorkChecklist) -> Self {
        Self(id: list.id, revision: list.revision, itemID: item.id, done: item.done,
             forHuman: item.forHuman, finishedAt: list.finishedAt,
             words: item.forHuman && !item.done ? ChecklistWords.of(item, in: list) : nil)
    }

    public static func removed(itemID: String, in list: WorkChecklist) -> Self {
        Self(id: list.id, revision: list.revision, itemID: itemID, finishedAt: list.finishedAt)
    }

    public static func list(_ list: WorkChecklist) -> Self {
        Self(id: list.id, revision: list.revision, finishedAt: list.finishedAt)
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
    case mailList = "Vitals keeps this list for agent mail. Tick or remove its items in the app."
    case mailClick = "On the agent-mail lists a chat can only tick or remove a dead letter. Held mail and hop-limit mail wait for Alexander's click in Vitals."
    case redWithoutReason = "Red names in blocks at least one open item that cannot go on before this one is done. Without one, use yellow."
    case unknownBlocks = "Every item in blocks must be another open item. Give the whole IDs, as `vitals checklist show` prints them."
    case notWaiting = "Only an open item that waits for Alexander has a colour or holds up others."
    case invalidMinutes = "Give the minutes as a whole number of 1 or more."
    case drafted = "Another agent is changing this item now. Its draft says until when."
    case privateDirectory = "The checklist directory must be owned by you with permissions 0700."

    public var errorDescription: String? { rawValue }
}

public struct WorkChecklist: Codable, Sendable {
    public static let auditLimit = 128
    /// An item keeps its first wording and its newest ones, this many in all. An agent that rewords a
    /// status line in a loop would otherwise grow the file with every turn.
    public static let wordingLimit = 32

    public let formatVersion: Int
    public let id: String
    public let title: String
    /// The title Alexander reads, where the list has one for them.
    public private(set) var short: String?
    public let workspace: String
    public let createdAt: Date
    public let createdBy: ChecklistActor?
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
        createdBy = actor
        updatedAt = date
        revision = 0
        items = []
        audit = []
        record("created", text: self.title, actor: actor, date: date)
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, id, title, short, workspace, createdAt, createdBy, updatedAt, finishedAt, revision, items, audit
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try values.decode(Int.self, forKey: .formatVersion)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        short = try? values.decodeIfPresent(String.self, forKey: .short)
        workspace = try values.decode(String.self, forKey: .workspace)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        finishedAt = try values.decodeIfPresent(Date.self, forKey: .finishedAt)
        revision = try values.decode(Int.self, forKey: .revision)
        items = try values.decode([ChecklistItem].self, forKey: .items)
        audit = try values.decode([ChecklistEvent].self, forKey: .audit)
        // Lists created before createdBy existed keep their creator in the first audit entry until pruned.
        createdBy = try values.decodeIfPresent(ChecklistActor.self, forKey: .createdBy)
            ?? audit.first(where: { $0.action == "created" })?.actor
        // An item written by a Vitals that kept no dates on it gets them from the activity, as far
        // back as that still goes.
        let places = Dictionary(items.indices.map { (items[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        for event in audit {
            if let itemID = event.itemID, let place = places[itemID] { items[place].note(event) }
        }
    }

    /// Creator stored on the list, or recovered from the unpruned creation audit entry.
    public var creator: ChecklistActor? {
        createdBy ?? audit.first(where: { $0.action == "created" })?.actor
    }

    /// Actor who added the given item, when its creation event is still inside the audit window. It
    /// decides whom the person's edit wakes, and past that window the list's creator is woken. What
    /// the item itself remembers is ``ChecklistItem/addedBy``.
    public func itemAdder(for itemID: String) -> ChecklistActor? {
        audit.first(where: { $0.itemID == itemID && $0.action == "added" })?.actor
    }

    /// The author of a list, a line or a change, by the address agent-mail shows for it now. A web chat keeps its
    /// platform, and only a hosted inbox can be one, because a local agent picks its own names.
    public static func displayCreator(
        _ actor: ChecklistActor,
        peers: [AgentMailPeer] = []
    ) -> (label: String, detail: String?, isLive: Bool) {
        var platform = ""
        switch actor.origin {
        case .click: return (actor.label, nil, false)
        case .webChat(let name): platform = " (\(name))"
        case .agent: break
        }
        if let peer = peer(of: actor, among: peers) {
            let bare = actor.name.trimmingCharacters(in: .whitespaces)
            let stripped = bare.hasPrefix("@") ? String(bare.dropFirst()) : bare
            let renamed = peer.messagingName.lowercased() != stripped.lowercased()
            return ("@" + peer.messagingName + platform, renamed ? "created as \(actor.name)" : nil, peer.live)
        }
        return (actor.label, nil, false)
    }

    static func peer(of actor: ChecklistActor, among peers: [AgentMailPeer]) -> AgentMailPeer? {
        let target = AgentMailPeer.target(actor.name)
        let onWeb = if case .webChat = actor.origin { true } else { false }
        return peers.first { (!onWeb || $0.harnessKind == .cloud) && $0.answers(to: target) }
    }

    /// What else the author goes by: the chat's title, then the names it had before. The list keeps the one it was
    /// made under, and agent-mail the others. The inbox's own ID is no name anybody gave.
    public static func otherNames(
        of actor: ChecklistActor, peers: [AgentMailPeer], titles: [String: String] = [:], forAgents: Bool = true
    ) -> (title: String?, former: [String]) {
        guard actor.origin != .click, let peer = peer(of: actor, among: peers) else { return (nil, []) }
        var known: Set = [peer.messagingName.lowercased(), peer.name.lowercased(), ""]
        func fresh(_ name: String) -> String? {
            let bare = name.trimmingCharacters(in: .whitespaces)
            let plain = bare.hasPrefix("@") ? String(bare.dropFirst()) : bare
            // A hosted chat's label is its address without the prefix.
            guard !known.contains("cloud-" + plain.lowercased()), known.insert(plain.lowercased()).inserted else { return nil }
            return plain
        }
        let title = fresh(titles[peer.name] ?? peer.label)
        let former = ([actor.name] + peer.aliases).compactMap(fresh)
        if forAgents { return (title, former) }
        return (title.flatMap { isGenerated($0) ? nil : $0 }, former.filter { !isGenerated($0) })
    }

    /// Whether a program made the name up: an address with a number, or a name out of many pieces with one. In doubt
    /// it was a person, because a real old name that is missing costs more than a made-up one that shows.
    private static func isGenerated(_ name: String) -> Bool {
        let made = #"^@?(local|localWorker|localOrchestrator|cloud|cloudOrchestrator|claude|agy)-.*\d|-(?=[a-z]*\d)(?=\d*[a-z])[a-z\d]{4}$"#
        return name.hasPrefix("Local session") || name.range(of: made, options: .regularExpression) != nil
    }

    /// The two lists the app keeps for agent mail. Each item there stands for a held or an
    /// undelivered message, and the person's tick or removal releases, continues or drops it.
    public static let heldMailTitle = "Agent mail: held"
    public static let deadLettersTitle = "Agent mail: dead letters"
    /// Pigeon writes these lines (its `AgentMailBridge.deadLetterLine`).
    private static let deadLetterStart = "Human: dead letter from "

    /// What such an item says is what the person agrees to with a tick, so `edit` there is the
    /// person's click alone, and so is `remove`, except for a dead letter in ``apply(_:actor:kind:date:)``.
    public var isKeptForAgentMail: Bool {
        title == Self.heldMailTitle || title == Self.deadLettersTitle
    }

    /// Mail that stopped at the hop limit stands on the same list and waits for a click. Only the text tells them apart
    /// here: Pigeon notes an item's ``AgentMailItemKind`` after it wrote the line, and in no file of the lists' folder.
    func isDeadLetter(_ item: ChecklistItem) -> Bool {
        title == Self.deadLettersTitle && item.text.hasPrefix(Self.deadLetterStart)
    }

    /// Open items the person has to act on. A finished list has none, because finishing needs every item done.
    public var waitingForHuman: [ChecklistItem] { items.filter { $0.forHuman && !$0.done } }

    /// What is announced, and what the board shows: no dead letters.
    public var waiting: [ChecklistWaiting] {
        let owner = creator
        return waitingForHuman.filter { !isDeadLetter($0) }.map {
            ChecklistWaiting(list: id, title: title, workspace: workspace, item: $0.id, text: $0.text, short: $0.short,
                             createdBy: owner, waitingBy: waitingCause(of: $0.id))
        }
    }

    /// Who last added the item, assigned it to the person or took its tick back.
    private func waitingCause(of itemID: String) -> ChecklistActor? {
        audit.last { $0.itemID == itemID && ["added", "assigned to human", "unchecked"].contains($0.action) }?.actor
    }

    /// Without `forHuman` the text decides: a line that starts with `Human:` waits for the person.
    /// - Parameter open: The open items of every list, where `ask` names some.
    public mutating func add(_ text: String, forHuman: Bool? = nil, ask: ChecklistAsk = ChecklistAsk(),
                             open: Set<String> = [], actor: ChecklistActor, date: Date = Date()) throws {
        try requireOpen(actor)
        let clean = try Self.cleaned(text)
        let item = ChecklistItem(id: UUID().uuidString.lowercased(), text: clean, done: false,
                                 forHuman: forHuman ?? ChecklistItem.addressesHuman(clean), wordings: [])
        items.append(item)
        record("added", text: item.text, itemID: item.id, actor: actor, date: date)
        try self.ask(ask, item: item.id, open: open, actor: actor, date: date)
    }

    /// Says how Alexander reads an item, how much it needs them and what stands still until it is done. Anybody may
    /// set the colour. An agent's red names something that waits, a web chat's too; Alexander's click needs no reason.
    /// - Parameter open: The open items of every list, where `ask` names some.
    public mutating func ask(_ ask: ChecklistAsk, item itemID: String, open: Set<String> = [], actor: ChecklistActor,
                             date: Date = Date()) throws {
        guard !ask.isEmpty else { return }
        try requireOpen(actor)
        try requireOwnItems(actor)
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        var item = items[index]
        guard !item.done, item.forHuman || (ask.colour == nil && ask.blocks == nil) else { throw ChecklistError.notWaiting }
        func given(_ new: String?, else old: String?) -> String? {
            guard let new = new?.trimmingCharacters(in: .whitespacesAndNewlines) else { return old }
            return new.isEmpty ? nil : new
        }
        item.short = given(ask.short, else: item.short)
        item.why = given(ask.why, else: item.why)
        if let minutes = ask.minutes {
            guard minutes > 0 else { throw ChecklistError.invalidMinutes }
            item.minutes = minutes
        }
        if let blocks = ask.blocks {
            var named: [String] = []
            for id in blocks.map({ $0.lowercased() }) where !named.contains(id) { named.append(id) }
            guard named.allSatisfy({ $0 != itemID && open.contains($0) }) else { throw ChecklistError.unknownBlocks }
            item.blocks = named.isEmpty ? nil : named
        }
        if ask.colour == .red, item.blocks?.contains(where: { $0 != itemID && open.contains($0) }) != true {
            guard actor.origin == .click else { throw ChecklistError.redWithoutReason }
            // What it once held up is done, so that is no longer why Alexander makes it red.
            item.blocks = nil
        }
        if item != items[index] {
            items[index] = item
            record("described", text: item.text, itemID: itemID, actor: actor, date: date)
        }
        if let colour = ask.colour,
           colour != item.light?.colour || (colour == .red && actor.origin == .click && item.light?.by.origin != .click) {
            items[index].light = ChecklistLight(colour: colour, by: actor, at: date)
            record("set to \(colour.rawValue)", text: item.text, itemID: itemID, actor: actor, date: date)
        }
    }

    /// Marks an item as being changed. The next `edit` of the same agent ends it, `ready` does so without a change, and
    /// after `minutes` it ends by itself.
    public mutating func draft(item itemID: String, doing: String, minutes: Int = 10, actor: ChecklistActor,
                               date: Date = Date()) throws {
        try requireOpen(actor)
        try requireOwnItems(actor)
        guard minutes > 0 else { throw ChecklistError.invalidMinutes }
        let clean = try Self.cleaned(doing)
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        guard !items[index].done else { throw ChecklistError.notWaiting }
        try requireNoDraft(of: items[index], but: actor, date: date)
        let until = date.addingTimeInterval(Double(min(minutes, ChecklistDraft.longest)) * 60)
        items[index].draft = ChecklistDraft(by: actor, doing: clean, until: until)
        record("drafted", text: clean, itemID: itemID, actor: actor, date: date)
    }

    public mutating func ready(item itemID: String, actor: ChecklistActor, date: Date = Date()) throws {
        try requireOpen(actor)
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        try requireNoDraft(of: items[index], but: actor, date: date)
        guard items[index].draft != nil else { return }
        items[index].draft = nil
        record("ready", text: items[index].text, itemID: itemID, actor: actor, date: date)
    }

    private func requireNoDraft(of item: ChecklistItem, but actor: ChecklistActor, date: Date) throws {
        guard actor.origin != .click, let draft = item.draft, draft.holds(at: date), draft.by != actor else { return }
        throw ChecklistError.drafted
    }

    /// The title Alexander reads in place of the list's own. An empty one takes it away.
    public mutating func describe(short: String, actor: ChecklistActor, date: Date = Date()) throws {
        try requireOpen(actor)
        let clean = short.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = clean.isEmpty ? nil : clean
        guard new != self.short else { return }
        self.short = new
        record("described", text: new, actor: actor, date: date)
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
        items[index].draft = nil
        record(done ? "checked" : "unchecked", text: items[index].text, itemID: itemID, actor: actor, date: date)
    }

    /// Replaces an item's text. Whose item it is stays as it was, unless the edit puts the
    /// `Human:` prefix there or takes it away: then the text decides, as it does in `add`, and
    /// the move is recorded as an assignment of its own. A new wording ends the agent's draft.
    public mutating func edit(item itemID: String, text: String, actor: ChecklistActor,
                              date: Date = Date()) throws {
        try requireOpen(actor)
        try requireOwnItems(actor)
        let clean = try Self.cleaned(text)
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        try requireNoDraft(of: items[index], but: actor, date: date)
        let before = items[index].text
        guard before != clean else {
            // Nothing had to change after all.
            if items[index].draft != nil { try ready(item: itemID, actor: actor, date: date) }
            return
        }
        items[index].draft = nil
        // The sentence for Alexander told of the wording before. Without a new one it comes from the text again.
        items[index].short = nil
        var kept = wordings(of: items[index])
        kept.append(ChecklistWording(number: (kept.last?.number ?? 0) + 1, text: clean, date: date, actor: actor))
        if kept.count > Self.wordingLimit { kept.removeSubrange(1...(kept.count - Self.wordingLimit)) }
        items[index].wordings = kept
        items[index].text = clean
        record("edited", text: clean, itemID: itemID, actor: actor, date: date)
        let addressed = ChecklistItem.addressesHuman(clean)
        if addressed != ChecklistItem.addressesHuman(before) {
            try assign(item: itemID, toHuman: addressed, actor: actor, date: date)
        }
    }

    /// Takes an item off the list. The activity records it with what the item said, unless
    /// `keepingText` is false: that is the person's removal in the window, which has moved the item
    /// with every wording to their folder first. The activity then keeps who did what to the item
    /// and when, on this event and on the earlier ones, and no longer what it said (since
    /// 2026-12-26: text that should never have stood on a list is not kept in the shared history).
    @discardableResult
    public mutating func remove(item itemID: String, actor: ChecklistActor, date: Date = Date(),
                                keepingText: Bool = true) throws -> ChecklistItem {
        try requireOpen(actor)
        try requireOwnItems(actor)
        return try take(item: itemID, actor: actor, date: date, keepingText: keepingText)
    }

    /// Every wording of an item that is still known, oldest first and the current one last. An item
    /// from before 2026-12-26 kept none itself: the activity fills in what it still tells, and a
    /// wording nobody can date or name any more stands there without date and author.
    public func wordings(of item: ChecklistItem) -> [ChecklistWording] {
        var known = item.wordings ?? []
        if item.wordings == nil {
            known = audit.filter { $0.itemID == item.id && ["added", "edited"].contains($0.action) }
                .compactMap { event in event.text.map { (text: $0, date: event.date, actor: event.actor) } }
                .enumerated()
                .map { ChecklistWording(number: $0.offset + 1, text: $0.element.text, date: $0.element.date,
                                        actor: $0.element.actor) }
        }
        // Nothing reworded it, or nothing but a tick or a new owner ever changed it: it says what it was added with.
        if known.isEmpty, item.wordings != nil || item.changedAt == nil {
            known = [ChecklistWording(number: 1, text: item.text, date: item.addedAt, actor: item.addedBy)]
        }
        // A program that wrote the file itself may have changed the text without a word about it.
        if known.last?.text != item.text {
            known.append(ChecklistWording(number: (known.last?.number ?? 0) + 1, text: item.text, date: nil, actor: nil))
        }
        return known
    }

    /// A hosted chat's change. On the two agent-mail lists it may only tick or remove a dead
    /// letter; `kind` names what an item stands for, and an item without a known kind is refused.
    public mutating func apply(_ change: HostedChecklistChange, actor: ChecklistActor,
                               kind: (String) -> AgentMailItemKind?, open: Set<String> = [], date: Date = Date()) throws {
        if isKeptForAgentMail {
            switch change {
            case .check(let itemID):
                guard kind(itemID) == .deadLetter else { throw ChecklistError.mailClick }
            case .remove(let itemID):
                // As a local agent, a chat without a known platform removes nothing here.
                guard actor.settles(kind(itemID)) else { throw ChecklistError.mailClick }
            case .add, .uncheck, .edit, .assign, .ask:
                throw ChecklistError.mailClick
            }
        }
        switch change {
        case .add(let text): try add(text, actor: actor, date: date)
        case .check(let itemID): try set(true, item: itemID, actor: actor, date: date)
        case .uncheck(let itemID): try set(false, item: itemID, actor: actor, date: date)
        case .edit(let itemID, let text): try edit(item: itemID, text: text, actor: actor, date: date)
        case .assign(let itemID, let toHuman): try assign(item: itemID, toHuman: toHuman, actor: actor, date: date)
        case .ask(let itemID, let ask): try self.ask(ask, item: itemID, open: open, actor: actor, date: date)
        case .remove(let itemID):
            try requireOpen(actor)
            try take(item: itemID, actor: actor, date: date, keepingText: true)
        }
    }

    @discardableResult
    private mutating func take(item itemID: String, actor: ChecklistActor, date: Date,
                               keepingText: Bool) throws -> ChecklistItem {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { throw ChecklistError.missingItem }
        let removed = items.remove(at: index)
        if !keepingText {
            for place in audit.indices where audit[place].itemID == itemID { audit[place] = audit[place].withoutText }
        }
        record("removed", text: keepingText ? removed.text : nil, itemID: itemID, actor: actor, date: date)
        return removed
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

    private func requireOwnItems(_ actor: ChecklistActor) throws {
        guard actor.origin == .click || !isKeptForAgentMail else { throw ChecklistError.mailList }
    }

    private mutating func record(_ action: String, text: String?, itemID: String? = nil,
                                 actor: ChecklistActor, date: Date) {
        revision += 1
        updatedAt = date
        let event = ChecklistEvent(revision: revision, date: date, actor: actor, action: action,
                                   itemID: itemID, text: text)
        audit.append(event)
        if audit.count > Self.auditLimit { audit.removeFirst(audit.count - Self.auditLimit) }
        if let index = items.firstIndex(where: { $0.id == itemID }) { items[index].note(event) }
    }
}

/// Tells which items newly wait for the person, so the app can announce each one once.
public struct WaitingWatch: Sendable {
    /// Items already seen waiting. Nil until the first reading, which only sets the baseline.
    public private(set) var known: Set<String>?

    public init(known: Set<String>? = nil) {
        self.known = known
    }

    /// The items that started waiting since the last reading. An item the person put in front of
    /// themself in the app, by adding, assigning or unticking it, is not news to them. A web
    /// chat's line is: the chat wrote it, so it is announced like an agent's.
    /// An item that turns red is news once more, unless the person made it red.
    public mutating func update(_ lists: [WorkChecklist]) -> [ChecklistWaiting] {
        let waiting = ChecklistBoard.waiting(lists)
        let before = known
        known = Set(waiting.map(\.item) + waiting.filter { $0.colour == .red }.map(Self.red))
        guard let before else { return [] }
        let open = ChecklistBoard.openItems(lists)
        return waiting.filter { entry in
            if !before.contains(entry.item), entry.waitingBy?.origin != .click { return true }
            return entry.colour == .red && !before.contains(Self.red(entry))
                && open[entry.item]?.light?.by.origin != .click
        }
    }

    private static func red(_ entry: ChecklistWaiting) -> String { entry.item + " red" }

    /// - Returns: The banner, which rings only for red, so that the sound always means that somebody is stuck.
    public static func notice(for items: [ChecklistWaiting]) -> (title: String, message: String, rings: Bool)? {
        let red = items.first { $0.colour == .red }
        guard let first = red ?? items.first else { return nil }
        let text = first.short ?? ChecklistWords(text: first.text).headline
        let more = items.count > 1 ? ", and \(items.count - 1) more" : ""
        if items.count > 1, red == nil { return ("\(items.count) new under I have time", text + more, false) }
        // Not the list's creator: on a list of the person's own that would put their name to
        // a line somebody else wrote.
        let author = first.waitingBy?.label ?? ""
        let message = [text, author, first.title].filter { !$0.isEmpty }.joined(separator: " · ") + more
        return ((first.colour ?? .green).title, message, red != nil)
    }
}

/// What the person writes when they hand an item back: an item for the agents on the same list
/// that names the item and says why, so that the reason reaches whoever reads the list.
public enum ChecklistHandBack {
    /// - Returns: The note, or nil when the person gave no reason.
    public static func note(reason: String, item: String) -> String? {
        let words = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let subject = ChecklistArchive.stripHumanPrefix(item)
        let excerpt = subject.count > 40 ? subject.prefix(40).trimmingCharacters(in: .whitespaces) + "…" : subject
        return "Handed back \"\(excerpt)\": \(words)"
    }
}

/// What the person's folder gets when they remove an item in the window: one subfolder per item,
/// with every wording the item had as a file of its own and `removed.md`, which says where the item
/// stood, who removed it and when. Names and Markdown only; ``ChecklistArchiveWriter`` writes them.
public enum ChecklistArchive {
    public struct File: Sendable, Equatable {
        public let name: String
        public let content: String
    }

    /// The file that says where the item stood and who removed it.
    public static let recordName = "removed.md"

    public static func folderName(for item: ChecklistItem, date: Date = Date(), suffix: Int = 0) -> String {
        let day = utcDateString(date)
        let slug = makeSlug(from: stripHumanPrefix(item.text))
        let shortID = String(item.id.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))
        let idPart = shortID.isEmpty ? "" : "-\(shortID)"
        let extra = suffix > 1 ? "-\(suffix)" : ""
        return "\(day)-\(slug)\(idPart)\(extra)"
    }

    /// A wording's file: its number, then the day it was written and who wrote it, as far as known.
    /// The number alone tells the files apart, so the folder lists them oldest first.
    public static func wordingName(_ wording: ChecklistWording) -> String {
        let day = wording.date.map(utcDateString)
        let author = wording.actor.map { makeSlug(from: $0.name, maxLength: 24) }
        return ([String(wording.number), day, author].compactMap(\.self)).joined(separator: "-") + ".md"
    }

    /// Every file of the item's folder: the wordings, oldest first, then the record.
    public static func files(
        item: ChecklistItem,
        in list: WorkChecklist,
        removedBy actor: ChecklistActor,
        at date: Date = Date(),
        creatorDisplay: String? = nil
    ) -> [File] {
        let wordings = list.wordings(of: item)
        let last = wordings.last?.number ?? 1
        return wordings.map { File(name: wordingName($0), content: markdown(wording: $0, of: last, item: item, in: list)) }
            + [File(name: recordName, content: markdown(item: item, in: list, removedBy: actor, at: date,
                                                        creatorDisplay: creatorDisplay))]
    }

    static func markdown(wording: ChecklistWording, of last: Int, item: ChecklistItem, in list: WorkChecklist) -> String {
        [
            "# Wording \(wording.number) of \(last)",
            "",
            "- **Checklist:** \(list.title) (`\(list.id)`)",
            "- **Item ID:** `\(item.id)`",
            "- **Written at:** \(wording.date.map(utcTimestampString) ?? "not known")",
            "- **Written by:** \(wording.actor.map(author) ?? "not known")",
            "",
            "## Text",
            "",
            wording.text,
            "",
        ].joined(separator: "\n")
    }

    public static func markdown(
        item: ChecklistItem,
        in list: WorkChecklist,
        removedBy actor: ChecklistActor,
        at date: Date = Date(),
        creatorDisplay: String? = nil
    ) -> String {
        var lines: [String] = [
            "# \(list.title)",
            "",
            "- **Checklist ID:** `\(list.id)`",
        ]
        if let creator = list.creator {
            let shown = creatorDisplay ?? creator.name
            let kind = creator.human ? "human" : "agent"
            lines.append("- **Created by:** \(shown) (\(kind))")
        }
        if !list.workspace.isEmpty {
            lines.append("- **Workspace:** `\(list.workspace)`")
        }
        lines.append(contentsOf: [
            "- **Item ID:** `\(item.id)`",
            "- **Assigned to:** \(item.forHuman ? "human" : "agents")",
            "- **Status when removed:** \(item.done ? "done" : "open")",
        ])
        if let added = item.addedAt { lines.append("- **Added at:** \(utcTimestampString(added))") }
        if let adder = item.addedBy { lines.append("- **Added by:** \(author(adder))") }
        lines.append(contentsOf: [
            "- **Removed at:** \(utcTimestampString(date))",
            "- **Removed by:** \(actor.name)",
            "",
            "## Item",
            "",
            "- [\(item.done ? "x" : " ")] \(item.text)",
            "",
            "## Wordings",
            "",
        ])
        let wordings = list.wordings(of: item)
        for (place, wording) in wordings.enumerated() {
            if place > 0, wording.number > wordings[place - 1].number + 1 {
                lines.append("- \(wordings[place - 1].number + 1) to \(wording.number - 1): not kept. "
                             + "An item keeps its first wording and its newest \(WorkChecklist.wordingLimit - 1).")
            }
            let name = wordingName(wording)
            let facts = [wording.date.map(utcTimestampString), wording.actor.map(author)].compactMap(\.self)
            lines.append("- \(wording.number): [\(name)](\(name))" + facts.map { ", " + $0 }.joined())
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// The name as it was written down, and whether that was a click, a web chat or an agent.
    private static func author(_ actor: ChecklistActor) -> String {
        "\(actor.name) · \(actor.origin.caption)"
    }

    static func stripHumanPrefix(_ text: String) -> String {
        guard ChecklistItem.addressesHuman(text), let colon = text.firstIndex(of: ":") else { return text }
        let rest = text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? text : rest
    }

    private static func makeSlug(from text: String, maxLength: Int = 48) -> String {
        var out = ""
        out.reserveCapacity(min(text.count, maxLength))
        var pendingDash = false
        for ch in text.lowercased() {
            let mapped: String
            switch ch {
            case "ä": mapped = "ae"
            case "ö": mapped = "oe"
            case "ü": mapped = "ue"
            case "ß": mapped = "ss"
            default:
                if ch.isASCII, ch.isLetter || ch.isNumber {
                    mapped = String(ch)
                } else {
                    if !out.isEmpty { pendingDash = true }
                    continue
                }
            }
            if pendingDash, out.count + 1 < maxLength {
                out.append("-")
                pendingDash = false
            }
            if out.count + mapped.count > maxLength { break }
            out.append(mapped)
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "item" : out
    }

    private static func utcParts(_ date: Date) -> tm {
        var raw = time_t(date.timeIntervalSince1970.rounded(.towardZero))
        var parts = tm()
        gmtime_r(&raw, &parts)
        return parts
    }

    private static func utcDateString(_ date: Date) -> String {
        let p = utcParts(date)
        return String(format: "%04d-%02d-%02d", Int(p.tm_year) + 1900, Int(p.tm_mon) + 1, Int(p.tm_mday))
    }

    private static func utcTimestampString(_ date: Date) -> String {
        let p = utcParts(date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
            Int(p.tm_year) + 1900, Int(p.tm_mon) + 1, Int(p.tm_mday),
            Int(p.tm_hour), Int(p.tm_min), Int(p.tm_sec)
        )
    }
}
