import Foundation

/// What one adapter said, as `adapters/README.md` describes it: a line of JSON of which only `text`
/// is required.
public struct AdapterAnswer: Equatable, Sendable, Decodable {
    public struct Row: Equatable, Sendable, Decodable {
        public let text: String
        public let detail: String?

        public init(text: String, detail: String? = nil) {
            self.text = text
            self.detail = detail
        }
    }

    public let text: String
    public let state: String?
    public let count: Int?
    public let rows: [Row]

    private enum Key: String, CodingKey { case text, state, badge, rows }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        text = try values.decode(String.self, forKey: .text)
        state = try? values.decode(String.self, forKey: .state)
        // A script prints a count as a number or in quotes.
        count = (try? values.decode(Int.self, forKey: .badge))
            ?? (try? values.decode(String.self, forKey: .badge)).flatMap { Int($0) }
        rows = (try? values.decode([Row].self, forKey: .rows)) ?? []
    }
}

/// What the adapter host has said so far. It writes `<name> TAB <answer>`, and a word that begins
/// with `!` where an adapter did not answer.
public struct AdapterBoard: Equatable, Sendable {
    public enum Trouble: String, Sendable, CaseIterable {
        case late = "!late"
        case costly = "!costly"
        case memory = "!memory"
        case failing = "!failing"
        case unreadable
        case stopped

        public var text: String {
            switch self {
            case .late: "took longer than 5 seconds"
            case .costly: "uses too much CPU and is asked less often"
            case .memory: "used too much memory and was ended"
            case .failing: "does not answer and is asked once a minute"
            case .unreadable: "gave an answer that is not the JSON of adapters/README.md"
            case .stopped: "is not running at the moment"
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        public fileprivate(set) var answer: AdapterAnswer?
        public fileprivate(set) var trouble: Trouble?
    }

    public private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// - Returns: The adapter the line is about, nil when nothing changed.
    @discardableResult
    public mutating func take(_ line: String) -> String? {
        guard let tab = line.firstIndex(of: "\t") else { return nil }
        let name = String(line[..<tab])
        let said = String(line[line.index(after: tab)...])
        guard !name.isEmpty else { return nil }
        let before = entries[name]
        var entry = before ?? Entry()
        if said.hasPrefix("!") {
            entry.trouble = Trouble(rawValue: said) ?? .failing
        } else if let answer = try? JSONDecoder().decode(AdapterAnswer.self, from: Data(said.utf8)) {
            entry = Entry(answer: answer, trouble: nil)
        } else {
            entry.trouble = .unreadable
        }
        guard entry != before else { return nil }
        entries[name] = entry
        return name
    }

    /// The host ended: what was said stays readable and is marked as no longer current.
    public mutating func hostStopped(_ names: [String]) {
        for name in names { entries[name, default: Entry()].trouble = .stopped }
    }
}

extension LauncherStatus {
    /// The last answer stays on the button while the adapter is in trouble, with the reason behind it.
    public static func adapter(_ entry: AdapterBoard.Entry?) -> LauncherStatus {
        guard let entry else { return LauncherStatus(.neutral, "not asked yet") }
        if let trouble = entry.trouble {
            let text = entry.answer.map { "\($0.text) · \(trouble.text)" } ?? trouble.text
            return LauncherStatus(trouble == .failing || trouble == .unreadable ? .bad : .attention, text)
        }
        guard let answer = entry.answer else { return LauncherStatus(.neutral, "not asked yet") }
        let tone: Tone = switch answer.state {
        case "fine": .good
        case "look": .attention
        case "broken": .bad
        case "off": .off
        default: .neutral
        }
        return LauncherStatus(tone, answer.text, count: answer.count)
    }
}
