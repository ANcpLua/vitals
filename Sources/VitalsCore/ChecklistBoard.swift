import Foundation

/// How much an open item needs Alexander. Green is what an item says without anybody setting it.
public enum ChecklistColour: String, Codable, Sendable, CaseIterable {
    case red, yellow, green

    public var title: String {
        switch self {
        case .red: "We are stuck"
        case .yellow: "Ready"
        case .green: "If you like"
        }
    }

    /// A form of its own for each colour, so that the colour never says it alone.
    public var symbol: String {
        switch self {
        case .red: "exclamationmark.octagon.fill"
        case .yellow: "hand.raised.fill"
        case .green: "leaf.fill"
        }
    }
}

/// The colour somebody gave an item, and who. Anybody may change it.
public struct ChecklistLight: Codable, Sendable, Equatable {
    public let colour: ChecklistColour
    public let by: ChecklistActor
    public let at: Date

    public init(colour: ChecklistColour, by: ChecklistActor, at: Date) {
        self.colour = colour
        self.by = by
        self.at = at
    }
}

/// An agent is rewording or splitting the item, as in a draft pull request. The item says its last finished wording
/// until the next one is there, and a draft that nobody ends runs out by itself.
public struct ChecklistDraft: Codable, Sendable, Equatable {
    public static let longest = 60
    public let by: ChecklistActor
    public let doing: String
    public let until: Date

    public init(by: ChecklistActor, doing: String, until: Date) {
        self.by = by
        self.doing = doing
        self.until = until
    }

    public func holds(at date: Date) -> Bool { date < until }
}

/// What an agent says about an item beside its text. Nil leaves a part as it is, and an empty one takes it away.
public struct ChecklistAsk: Sendable, Equatable {
    public var short: String?
    public var why: String?
    public var minutes: Int?
    public var colour: ChecklistColour?
    /// The open items, on any list, that cannot go on before this one is done.
    public var blocks: [String]?

    public init(short: String? = nil, why: String? = nil, minutes: Int? = nil, colour: ChecklistColour? = nil,
                blocks: [String]? = nil) {
        self.short = short
        self.why = why
        self.minutes = minutes
        self.colour = colour
        self.blocks = blocks
    }

    public var isEmpty: Bool { self == ChecklistAsk() }
    /// Whether the store has to know which items are open to answer it.
    public var namesOthers: Bool { colour == .red || blocks?.isEmpty == false }
}

/// An item as Alexander reads it. Agents read the text as it is written; this is the same item without what only
/// helps them: the `Human:` in front, commits, pull requests and rule tags.
public struct ChecklistWords: Encodable, Sendable, Equatable {
    public let headline: String
    /// The numbered steps of the text, to be shown one after the other.
    public let steps: [String]
    /// What the text says beside the headline when it has no steps.
    public let rest: String?
    /// What still stands in the headline that means nothing to Alexander.
    public let hints: [String]

    private static let commit = #"\b(?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b"#
    private static let technical = #"(?:"# + commit + #"|\bPR\s*#?\d+|(?<!\w)#\d{2,}|\bcommit\b|@[\w-]*\d)"#

    public init(_ item: ChecklistItem) { self.init(text: item.text, short: item.short) }

    public init(text: String, short: String? = nil) {
        let plain = Self.plain(ChecklistArchive.stripHumanPrefix(text))
        let (start, steps) = Self.steps(in: plain)
        let before = Self.unmarked(start)
        let first = Self.firstSentence(of: before.isEmpty ? Self.unmarked(steps.first ?? plain) : before)
        let headline = short.map(Self.unmarked) ?? Self.cut(first)
        // Behind "Human:" agents go on in lower case.
        self.headline = headline.prefix(1).uppercased() + headline.dropFirst()
        self.steps = steps
        // What the headline says already is not said again below it.
        let left = before.hasPrefix(headline) ? before.dropFirst(headline.count).drop { ".:".contains($0) } : before[...]
        let rest = left.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rest = rest.isEmpty ? nil : rest
        var found: [String] = []
        for word in Self.matches(Self.technical, in: ([headline] + steps + [rest]).joined(separator: "\n"))
            where !found.contains(word) { found.append(word) }
        hints = found.map { "\"\($0)\" means nothing to Alexander" }
    }

    /// The text as it stands, for a line whose every word counts.
    private init(asWritten text: String) {
        headline = text
        steps = []
        rest = nil
        hints = []
    }

    /// What a tick releases on agent-mail's lists is read as it is written.
    public static func of(_ item: ChecklistItem, in list: WorkChecklist) -> ChecklistWords {
        list.isKeptForAgentMail ? ChecklistWords(asWritten: item.text) : ChecklistWords(item)
    }

    /// A list's title for Alexander.
    public static func title(_ list: WorkChecklist) -> String {
        if let short = list.short { return short }
        let plain = unmarked(plain(list.title))
        return plain.isEmpty ? list.title : plain
    }

    /// The text without rule tags and without brackets that hold a commit, a pull request or an address.
    static func plain(_ text: String) -> String {
        var result = text
        for pattern in [#"[ \t]*[\[`(]?\bRule:\s*\S+"#, #"[ \t]*\([^()]*"# + technical + #"[^()]*\)"#] {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? text : clean
    }

    /// The text in pieces, without the marks of Markdown for bold and code. A `**` without its other half stays.
    public static func pieces(_ text: String) -> [(text: String, isBold: Bool)] {
        let parts = text.replacingOccurrences(of: "`", with: "").components(separatedBy: "**")
        guard !parts.count.isMultiple(of: 2) else { return [(parts.joined(separator: "**"), false)] }
        return parts.enumerated().map { ($1, !$0.isMultiple(of: 2)) }.filter { !$0.0.isEmpty }
    }

    private static func unmarked(_ text: String) -> String { pieces(text).map(\.text).joined() }

    /// `1. … 2. …`, also in one line. The numbers have to count up from 1, so a date makes no step.
    /// A step may end in a number: in `on Page 4. 4. Click` the second 4 begins the step.
    private static func steps(in text: String) -> (before: String, steps: [String]) {
        guard let pattern = try? NSRegularExpression(pattern: #"(?<!\S)(\d{1,2})[.)](?=\s)(?!\s+\1[.)]\s)"#) else { return (text, []) }
        let all = text as NSString
        var marks: [NSRange] = []
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: all.length))
            where Int(all.substring(with: match.range(at: 1))) == marks.count + 1 { marks.append(match.range) }
        guard marks.count > 1 else { return (text, []) }
        let steps = marks.indices.map { index -> String in
            let start = NSMaxRange(marks[index])
            let end = index + 1 < marks.count ? marks[index + 1].location : all.length
            return all.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (all.substring(to: marks[0].location).trimmingCharacters(in: .whitespacesAndNewlines), steps)
    }

    private static func firstSentence(of text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        // A full stop behind a number or a short piece such as "z. B." ends no sentence.
        let end = line.range(of: #"(?<=[^\s.\d]{3})[.!?](?=\s)"#, options: .regularExpression)
        let sentence = end.map { String(line[..<$0.upperBound]) } ?? line
        return sentence.trimmingCharacters(in: CharacterSet(charactersIn: ".:").union(.whitespaces))
    }

    private static func cut(_ text: String, limit: Int = 140) -> String {
        guard text.count > limit else { return text }
        let start = text.prefix(limit)
        let end = start.lastIndex(of: " ") ?? start.endIndex
        return start[..<end] + "…"
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}

/// Everything that waits for Alexander from all lists, sorted by how much it needs them: first the colour, then how
/// much open work stands still because of it, counted over any number of steps, then how long it has waited. Notices
/// stand last in green.
public struct ChecklistBoard: Sendable {
    public struct Entry: Sendable, Identifiable {
        public let list: WorkChecklist
        public let item: ChecklistItem
        public let words: ChecklistWords
        public let colour: ChecklistColour
        /// How many open items cannot go on before this one, through others too.
        public let holdsUp: Int
        /// The ones it holds up itself, in Alexander's words.
        public let waiting: [String]
        /// Somebody is changing the item now. It is grey and does not count until that ends.
        public let draft: ChecklistDraft?
        /// A dead letter tells of mail that reached nobody, and nothing waits behind it. One that Alexander made red or
        /// yellow is no mere notice any more.
        public let isNotice: Bool
        public var id: String { item.id }
        /// Whether it counts as something for Alexander.
        public var waits: Bool { !item.done && draft == nil && !isNotice }
    }

    public let entries: [Entry]

    /// - Parameters:
    ///   - ticked: Items ticked a moment ago, which stay in view.
    ///   - kept: The order that is on the screen. It does not change while Alexander reads; what is new comes last.
    public init(_ lists: [WorkChecklist] = [], ticked: Set<String> = [], keeping kept: [String] = [], now: Date = Date()) {
        let open = Self.openItems(lists)
        let place = Dictionary(kept.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var entries: [Entry] = []
        for list in lists {
            for item in list.items where item.forHuman && (!item.done || ticked.contains(item.id)) {
                let waiting = (item.blocks ?? []).compactMap { open[$0] }.filter { $0.id != item.id }
                let colour = Self.colour(of: item, open: open)
                entries.append(Entry(list: list, item: item, words: ChecklistWords.of(item, in: list), colour: colour,
                                     holdsUp: Self.holdsUp(item, open: open),
                                     waiting: waiting.map { ChecklistWords($0).headline },
                                     draft: item.done ? nil : item.draft.flatMap { $0.holds(at: now) ? $0 : nil },
                                     isNotice: colour == .green && list.isDeadLetter(item)))
            }
        }
        self.entries = entries.sorted { one, two in
            if one.colour != two.colour { return Self.rank(one.colour) < Self.rank(two.colour) }
            let (left, right) = (place[one.id] ?? Int.max, place[two.id] ?? Int.max)
            if left != right { return left < right }
            if one.isNotice != two.isNotice { return two.isNotice }
            if one.holdsUp != two.holdsUp { return one.holdsUp > two.holdsUp }
            let (since, other) = (one.item.addedAt ?? one.list.createdAt, two.item.addedAt ?? two.list.createdAt)
            return since != other ? since < other : one.id < two.id
        }
    }

    public func entries(_ colour: ChecklistColour) -> [Entry] { entries.filter { $0.colour == colour } }

    /// Whether something that Alexander can do holds others up.
    public var isStuck: Bool { entries(.red).contains(where: \.waits) }

    /// When the first draft runs out. It does so by itself, and no file changes then.
    public var nextDraftEnd: Date? { entries.compactMap(\.draft?.until).min() }

    /// The items that wait for Alexander in the lists' order, each with the colour it has now.
    public static func waiting(_ lists: [WorkChecklist]) -> [ChecklistWaiting] {
        let open = openItems(lists)
        return lists.flatMap(\.waiting).map { entry in
            var entry = entry
            entry.colour = open[entry.item].map { colour(of: $0, open: open) }
            return entry
        }
    }

    /// Every open item of an unfinished list, by its ID.
    public static func openItems(_ lists: [WorkChecklist]) -> [String: ChecklistItem] {
        Dictionary(lists.filter { $0.finishedAt == nil }.flatMap(\.items).filter { !$0.done }.map { ($0.id, $0) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// Red holds only while something named stands still, and is yellow after that. Alexander's own red needs no reason.
    static func colour(of item: ChecklistItem, open: [String: ChecklistItem]) -> ChecklistColour {
        guard let light = item.light else { return .green }
        guard light.colour == .red else { return light.colour }
        let blocks = item.blocks ?? []
        if blocks.contains(where: { $0 != item.id && open[$0] != nil }) { return .red }
        return blocks.isEmpty && light.by.origin == .click ? .red : .yellow
    }

    private static func holdsUp(_ item: ChecklistItem, open: [String: ChecklistItem]) -> Int {
        var seen: Set = [item.id]
        var next = item.blocks ?? []
        while let id = next.popLast() {
            guard let found = open[id], seen.insert(id).inserted else { continue }
            next += found.blocks ?? []
        }
        return seen.count - 1
    }

    private static func rank(_ colour: ChecklistColour) -> Int { ChecklistColour.allCases.firstIndex(of: colour) ?? 0 }
}

/// The board as `vitals checklist board` prints it, so that an agent sees what Alexander sees and in the same order.
public struct ChecklistBoardReport: Encodable, Sendable {
    public struct Row: Encodable, Sendable {
        public let item: String
        public let list: String
        public let title: String
        public let colour: ChecklistColour
        public let holdsUp: Int
        public let minutes: Int?
        public let why: String?
        public let words: ChecklistWords
        public let draft: ChecklistDraft?
        public let blocks: [String]?
        public let light: ChecklistLight?

        public init(_ entry: ChecklistBoard.Entry) {
            item = entry.item.id
            list = entry.list.id
            title = ChecklistWords.title(entry.list)
            colour = entry.colour
            holdsUp = entry.holdsUp
            minutes = entry.item.minutes
            why = entry.item.why
            words = entry.words
            draft = entry.draft
            blocks = entry.item.blocks
            light = entry.item.light
        }
    }

    public static func rows(_ lists: [WorkChecklist], now: Date = Date()) -> [Row] {
        ChecklistBoard(lists, now: now).entries.map(Row.init)
    }
}
