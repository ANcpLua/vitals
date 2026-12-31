/// What a launcher button says about its feature while the feature's window is closed.
///
/// The menu holds buttons instead of text rows, and a button must not hide what the row said
/// ("2 for you", "3 missing · 6 need attention", "In sync"). The tone picks the colour, the badge
/// puts a count or a mark beside it so that colour is never the only sign, and the text is the
/// full state for the accessibility value and the window behind the button.
public struct LauncherStatus: Equatable, Sendable {
    public enum Tone: String, Sendable, CaseIterable {
        /// Nothing to report.
        case neutral
        /// Checked and fine, or switched on and working.
        case good
        /// Works, and something wants a look.
        case attention
        /// Broken or refused.
        case bad
        /// Switched off or not set up.
        case off

        /// Drawn with the colour.
        public var mark: String? {
            switch self {
            case .neutral: nil
            case .good: "✓"
            case .attention: "!"
            case .bad: "×"
            case .off: "–"
            }
        }
    }

    public let tone: Tone
    public let text: String
    public let count: Int?
    /// A sign of the feature's own in place of the tone's.
    public let mark: String?

    public init(_ tone: Tone, _ text: String, count: Int? = nil, mark: String? = nil) {
        self.mark = mark
        self.tone = tone
        self.text = text
        self.count = count.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The corner of the button: the count when there is one, else the tone's mark.
    public var badge: String? {
        if let count { return count > 99 ? "99+" : String(count) }
        return mark ?? tone.mark
    }
}

/// The two pages of the launcher. The menu opens on the first, and one button leads to the other.
public enum LauncherPage: Int, Sendable, CaseIterable {
    case first = 1, second

    /// Alexander marked these in a sketch on 2026-12-27, all but the hotkeys, which are set once, and the owners, for which the first page would have
    /// grown by a row (2026-12-31). Every other feature, a new one and an adapter too, stands on the first page, where it is seen.
    static let onSecond: Set<String> = ["relay", "placement", "keys", "dotfiles", "awake", "mcp", "hotkeys", "adapter.owners"]

    public init(of feature: String) { self = Self.onSecond.contains(feature) ? .second : .first }

    public var other: LauncherPage { self == .first ? .second : .first }
    public var name: String { "Page \(rawValue)" }
}

extension LauncherStatus {
    /// What the button to the other page says about the features there, so that none of them is broken unseen.
    /// It has a mark and no count: a number beside "Page 2" would read as the page's.
    public static func page(_ features: [(name: String, status: LauncherStatus)]) -> LauncherStatus {
        let broken = features.filter { $0.status.tone == .bad }.map(\.name)
        let looks = features.filter { $0.status.tone == .attention }.map(\.name)
        let parts = (broken.isEmpty ? [] : ["broken: " + broken.joined(separator: ", ")])
            + (looks.isEmpty ? [] : ["wants a look: " + looks.joined(separator: ", ")])
        if parts.isEmpty { return LauncherStatus(.neutral, "nothing there wants a look") }
        return LauncherStatus(broken.isEmpty ? .attention : .bad, parts.joined(separator: " · "))
    }

    public static func checklists(open: Int) -> LauncherStatus {
        LauncherStatus(.neutral, open == 1 ? "1 open list" : "\(open) open lists")
    }

    /// No count: something that Alexander could do is no debt. Only a standstill marks the button.
    public static func board(stuck: Bool) -> LauncherStatus {
        stuck ? LauncherStatus(.bad, "we are stuck on something", mark: "!") : LauncherStatus(.neutral, "nothing is stuck")
    }

    /// The clipboard row's words without its name: counts, the hotkey, then what is wrong.
    public static func clipboard(_ summary: ClipboardSummary, hotkey: String?, access: ClipboardAccess,
                                 error: String?, testHistory: Bool = false) -> LauncherStatus {
        let title = summary.menuTitle(hotkey: hotkey, access: access, error: error, testHistory: testHistory)
        let text = title.hasPrefix("Clipboard · ") ? String(title.dropFirst("Clipboard · ".count)) : title
        let tone: Tone = error != nil || access.stopsHistory ? .bad : access.isAllowed ? .neutral : .attention
        return LauncherStatus(tone, text)
    }

    /// Keys that are missing or whose authentication wants a look are counted on the button.
    public static func keys(_ statuses: [KeyStatus], registerError: String? = nil, hasRegister: Bool = true,
                            checking: Bool = false) -> LauncherStatus {
        if let registerError { return LauncherStatus(.bad, registerError) }
        guard hasRegister else { return LauncherStatus(.off, "no keys.json yet") }
        let open = statuses.filter { $0.presence == .missing || $0.authentication.contains { $0.needsAttention } }.count
        let text = Keys.summary(statuses) + (checking ? " · checking" : "")
        if open > 0 { return LauncherStatus(.attention, text, count: open) }
        return LauncherStatus(statuses.isEmpty ? .neutral : .good, text)
    }

    public static func dotfiles(checks: Int, failed: Int, checking: Bool) -> LauncherStatus {
        if checks == 0 { return LauncherStatus(.neutral, checking ? "Checking" : "Not checked") }
        return failed > 0 ? LauncherStatus(.attention, "Needs attention", count: failed) : LauncherStatus(.good, "In sync")
    }

    /// On while anything is held; a mode that wants to hold and cannot is a warning, not off.
    public static func awake(mode: AwakeMode, decision: AwakeDecision, holding: Bool, error: String?) -> LauncherStatus {
        if let error { return LauncherStatus(.bad, "\(decision.reason) · \(error)") }
        if mode == .off { return LauncherStatus(.off, "off") }
        if decision.warning { return LauncherStatus(.attention, decision.reason) }
        return LauncherStatus(holding ? .good : .neutral, decision.reason)
    }

    /// Memory pressure decides the tone; the network column of the process table is a switch
    /// inside the same window, so its state is part of the words.
    public static func system(pressure: Pressure, networkPerProcess: Bool) -> LauncherStatus {
        let tone: Tone = switch pressure {
        case .green: .good
        case .yellow: .attention
        case .red: .bad
        }
        return LauncherStatus(tone, "memory pressure \(pressure.rawValue) · network per process \(networkPerProcess ? "on" : "off")")
    }

    public static func servers(_ count: Int, tools: Int, probing: Bool) -> LauncherStatus {
        guard count > 0 else { return LauncherStatus(.off, "no servers") }
        let text = "\(count) \(count == 1 ? "server" : "servers") · \(tools) \(tools == 1 ? "tool" : "tools")"
        return LauncherStatus(.neutral, probing ? text + " · checking" : text)
    }

    /// The link to the relay that serves hosted chats.
    public enum RelayLink: Sendable, CaseIterable {
        case off, connecting, connected, notSetUp
        /// The program that holds the link does not run.
        case notRunning

        /// The word on the pill.
        public var word: String {
            switch self {
            case .off: "RELAY OFF"
            case .connecting: "RELAY …"
            case .connected: "RELAY ON"
            case .notSetUp: "RELAY SETUP"
            case .notRunning: "RELAY DOWN"
            }
        }
    }

    public static func relay(_ link: RelayLink, label: String) -> LauncherStatus {
        switch link {
        case .off: LauncherStatus(.off, label)
        case .connecting: LauncherStatus(.attention, label)
        case .connected: LauncherStatus(.good, label)
        case .notSetUp: LauncherStatus(.bad, "\(label) · register the Agents Relay Link Token first")
        case .notRunning: LauncherStatus(.bad, "\(label) · no mail to or from the cloud")
        }
    }

    public static func transcripts(files: Int) -> LauncherStatus {
        files > 0 ? LauncherStatus(.neutral, "\(files) \(files == 1 ? "file" : "files")")
            : LauncherStatus(.off, "no live agents")
    }
}
