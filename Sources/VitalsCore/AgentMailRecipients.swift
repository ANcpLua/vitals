import Foundation

/// When each agent-mail inbox was last active, and which agy conversations run as subagents of
/// another chat, both by lowercased session or conversation ID. Pigeon fills it.
public struct AgentMailActivity: Equatable, Sendable {
    /// Lowercased conversation IDs of agy subagents. Such a child registers its own inbox.
    public var subagentSessions: Set<String>
    /// Last activity per lowercased session or conversation ID.
    public var lastActive: [String: Date]

    public init(subagentSessions: Set<String> = [], lastActive: [String: Date] = [:]) {
        self.subagentSessions = subagentSessions
        self.lastActive = lastActive
    }

    public func isSubagent(_ peer: AgentMailPeer) -> Bool {
        subagentSessions.contains(peer.session.lowercased())
    }

    public func lastActive(_ peer: AgentMailPeer) -> Date? {
        lastActive[peer.session.lowercased()]
    }
}

/// The two filters of "All agents" in Message agents (Alexander, 2026-12-04): leave out
/// subagents, and leave out agents on this Mac without a response for an hour or more.
public struct AgentMailRecipientFilter: Equatable, Sendable {
    public static let quietLimit: TimeInterval = 60 * 60

    public var skipSubagents: Bool
    public var skipQuiet: Bool
    /// Web and cloud chats, all of them (Alexander, 2026-12-29: 24 of them stood in the list).
    public var skipWeb: Bool
    /// Every chat that Alexander did not name (2026-12-31, "message only renamed agents ignore rest").
    public var onlyNamed: Bool
    /// The agents Alexander chose to write to, by their original addresses: no filter leaves them out.
    public var chosen: Set<String>

    public init(skipSubagents: Bool = true, skipQuiet: Bool = true, skipWeb: Bool = false, onlyNamed: Bool = false, chosen: Set<String> = []) {
        self.skipSubagents = skipSubagents
        self.skipQuiet = skipQuiet
        self.skipWeb = skipWeb
        self.onlyNamed = onlyNamed
        self.chosen = chosen
    }
}

/// How mail gets to an inbox, read from agent-mail's roster. Until 2026-12-26 the window offered an agent by its
/// transcript's last activity alone: that night it offered a session of Claude.app whose address agent-mail had
/// closed, and Alexander's mail to all agents was refused for it.
public enum AgentMailReach: Equatable, Sendable {
    /// In a turn: its next step shows the mail.
    case readsNow
    /// Idle, and the mail starts a turn for it.
    case wakes
    /// Idle and nothing wakes it: it reads the mail with its next turn. Every idle session of Claude.app.
    case nextTurn
    /// A web or cloud chat: the relay keeps the mail until the chat's next turn there.
    case hosted
    /// agent-mail takes no mail for it.
    case none(Unreachable)

    public enum Unreachable: Equatable, Sendable {
        /// The chat ended or signed out.
        case ended
        /// A one-shot run that is over; it reads nothing after its last turn.
        case oneShot
        /// Idle with its address closed: the state of an idle Claude.app session before agent-mail parked mail for it.
        case closed
    }

    public init(_ peer: AgentMailPeer) {
        switch peer.harnessKind {
        case .cloud:
            self = .hosted
        case .app:
            // An `@app-…` chat reads its mail only when Alexander asks it to.
            self = peer.live || peer.reachable ? .nextTurn : .none(.closed)
        default:
            if peer.signedOut != nil { self = .none(.ended) }
            else if peer.live { self = .readsNow }
            else if peer.oneshot { self = .none(.oneShot) }
            else if !peer.reachable { self = .none(.closed) }
            else { self = peer.parked ? .nextTurn : .wakes }
        }
    }

    public var takesMail: Bool {
        if case .none = self { false } else { true }
    }

    /// One short line under an agent's name. A working agent needs none: its row says that it works.
    public var phrase: String? {
        switch self {
        case .readsNow: nil
        case .wakes: "Mail wakes them"
        case .nextTurn: "Reads it with their next message"
        case .hosted: "Reads it at their next turn there"
        case .none(.ended): "Ended"
        case .none(.oneShot): "One-shot run, reads no mail"
        case .none(.closed): "Idle, and agent-mail has closed their address"
        }
    }

    /// An SF Symbol, so the state has a shape beside its words.
    public var symbol: String {
        switch self {
        case .readsNow: "play.fill"
        case .wakes: "bell"
        case .nextTurn: "moon.zzz"
        case .hosted: "cloud"
        case .none: "nosign"
        }
    }
}

/// Who a message from the window can go to, and who is left out and why. "All agents" writes to `members`.
public struct AgentMailAudience: Equatable, Sendable {
    public struct Member: Equatable, Sendable, Identifiable {
        public let peer: AgentMailPeer
        public let reach: AgentMailReach
        public var id: String { peer.name }
    }

    public enum Omission: Equatable, Sendable {
        case subagent
        /// No response since `since`, or none that Vitals can see.
        case quiet(since: Date?)
        case unreachable(AgentMailReach.Unreachable)
    }

    public struct LeftOut: Equatable, Sendable, Identifiable {
        public let peer: AgentMailPeer
        public let why: Omission
        public var id: String { peer.name }

        /// "quiet for 2 h", as the list and the receipt say it.
        public func reason(now: Date) -> String {
            switch why {
            case .subagent: "subagent"
            case .quiet(let since?): "quiet for " + AgentMailAudience.span(now.timeIntervalSince(since))
            case .quiet(nil): "no response seen"
            case .unreachable(let state): (AgentMailReach.none(state).phrase ?? "not reachable").lowercased()
            }
        }
    }

    public let members: [Member]
    public let leftOut: [LeftOut]

    public init(members: [Member], leftOut: [LeftOut]) {
        self.members = members
        self.leftOut = leftOut
    }

    public static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 120 { return "\(minutes) min" }
        if minutes < 48 * 60 { return "\(minutes / 60) h" }
        return "\(minutes / (24 * 60)) d"
    }
}

public enum AgentMailRecipients {
    /// Every inbox except `@human` that agent-mail can deliver to and that passes the filter: live inboxes first,
    /// then the most recently active, then by name. An inbox on this Mac whose activity Vitals cannot see counts as
    /// quiet unless agent-mail reports it live. A hosted chat is never quiet: how long ago it called the relay says
    /// nothing about whether it works, and its mail waits at the relay (2026-12-26, when the project's coordinator,
    /// 90 minutes after its last call, got nothing of a message to all).
    ///
    /// Left out, with the reason: a reachable agent that a filter drops, and one that can't be reached although it
    /// showed activity within the hour and has not ended. Agents that ended are left out without a word, and so is whoever
    /// `skipWeb` and `onlyNamed` drop: a list of them is what those two spare.
    public static func audience(_ peers: [AgentMailPeer], activity: AgentMailActivity,
                                filter: AgentMailRecipientFilter, now: Date) -> AgentMailAudience {
        var members: [AgentMailAudience.Member] = []
        var leftOut: [AgentMailAudience.LeftOut] = []
        for peer in peers where !peer.name.isEmpty && peer.name != "human" {
            if filter.onlyNamed, !peer.isNamed, !filter.chosen.contains(peer.name) { continue }
            let reach = AgentMailReach(peer)
            let last = activity.lastActive(peer)
            let recent = last.map { now.timeIntervalSince($0) < AgentMailRecipientFilter.quietLimit }
            guard reach.takesMail else {
                // A subagent that the filter hides is not named for being out of reach either.
                if case .none(.closed) = reach, recent == true, !(filter.skipSubagents && activity.isSubagent(peer)) {
                    leftOut.append(.init(peer: peer, why: .unreachable(.closed)))
                }
                continue
            }
            if filter.chosen.contains(peer.name) {
                members.append(.init(peer: peer, reach: reach))
            } else if filter.skipWeb, reach == .hosted {
                continue
            } else if filter.skipSubagents, activity.isSubagent(peer) {
                leftOut.append(.init(peer: peer, why: .subagent))
            } else if filter.skipQuiet, reach != .hosted, !(recent ?? peer.live) {
                leftOut.append(.init(peer: peer, why: .quiet(since: last)))
            } else {
                members.append(.init(peer: peer, reach: reach))
            }
        }
        func before(_ a: AgentMailPeer, _ b: AgentMailPeer) -> Bool {
            if a.live != b.live { return a.live }
            let left = activity.lastActive(a) ?? .distantPast
            let right = activity.lastActive(b) ?? .distantPast
            if left != right { return left > right }
            return a.messagingName < b.messagingName
        }
        return AgentMailAudience(members: members.sorted { before($0.peer, $1.peer) },
                                 leftOut: leftOut.sorted { before($0.peer, $1.peer) })
    }
}

/// What became of one send from the window, recipient by recipient, in the names the list shows.
public struct AgentMailDeliveryReport: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// agent-mail took it: the receipt's `state`, and for a hosted chat its `nudge`.
        case accepted(state: String?, nudge: String?)
        /// agent-mail refused it, in its own words, or sent no acceptance.
        case refused(String)
    }

    public struct Entry: Equatable, Sendable {
        public let name: String
        /// A web or cloud chat: whatever the receipt says, its mail goes through the relay and carries no proof.
        public let hosted: Bool
        public let outcome: Outcome

        public init(name: String, hosted: Bool = false, outcome: Outcome) {
            self.name = name
            self.hosted = hosted
            self.outcome = outcome
        }
    }

    public var entries: [Entry]
    /// The message went out as Alexander's signed word.
    public var signed: Bool
    /// For "All agents": whom the filters or agent-mail left out, as (shown name, reason).
    public var leftOut: [(name: String, reason: String)]

    public init(entries: [Entry] = [], signed: Bool = false, leftOut: [(name: String, reason: String)] = []) {
        self.entries = entries
        self.signed = signed
        self.leftOut = leftOut
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.entries == b.entries && a.signed == b.signed && a.leftOut.map(\.name) == b.leftOut.map(\.name)
            && a.leftOut.map(\.reason) == b.leftOut.map(\.reason)
    }

    public var accepted: [Entry] {
        entries.filter { if case .accepted = $0.outcome { true } else { false } }
    }

    /// The first sentence of agent-mail's refusal, which is the reason; what follows is advice for an agent.
    public static func reason(_ refusal: String) -> String {
        let line = refusal.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("agent-mail: ") { text.removeFirst("agent-mail: ".count) }
        if let end = text.range(of: ". ") ?? text.range(of: "; ") { text = String(text[..<end.lowerBound]) }
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? "no reason given" : text
    }

    /// The receipt under the composer: one sentence per result, and every recipient in exactly one of them.
    public var text: String {
        func list(_ names: [String]) -> String { names.map { "@" + $0 }.joined(separator: ", ") }
        var groups: [(key: Int, names: [String])] = []
        func add(_ key: Int, _ name: String) {
            if let index = groups.firstIndex(where: { $0.key == key }) { groups[index].names.append(name) }
            else { groups.append((key, [name])) }
        }
        var refused: [String] = []
        for entry in entries {
            switch entry.outcome {
            case .refused(let why):
                refused.append("@\(entry.name) (\(Self.reason(why)))")
            case .accepted(let state, let nudge):
                if entry.hosted || state == "queuedForRelay" {
                    // agent-mail's `nudge`: `none: …`, the session it wakes, or that session with how the last try failed.
                    let wakes = nudge.map { !$0.hasPrefix("none") } ?? false
                    add(!wakes ? 3 : nudge?.contains("The last one failed") == true ? 5 : 4, entry.name)
                } else {
                    switch state {
                    case "delivered": add(0, entry.name)
                    case "woke": add(1, entry.name)
                    case "parked": add(2, entry.name)
                    default: add(6, entry.name)
                    }
                }
            }
        }
        // A hosted chat gets no proof with the mail, so a signed message is peer mail there.
        let unproven = signed ? ", as peer mail only because the relay carries no signature" : ""
        let titles = [
            0: "Reads it now", 1: "Woken for it", 2: "Waits for their next message",
            3: "Waits at the relay for their next turn there" + unproven,
            4: "At the relay, and agent-mail wakes their cloud session" + unproven,
            5: "At the relay; agent-mail tries to wake their cloud session, which failed the last time" + unproven,
            6: "Accepted",
        ]
        var lines: [String] = []
        if entries.isEmpty || accepted.isEmpty {
            lines.append("No inbox accepted the message.")
        } else if entries.count > 1 {
            lines.append("Sent to \(accepted.count) of \(entries.count).")
        }
        for group in groups.sorted(by: { $0.key < $1.key }) {
            lines.append("\(titles[group.key] ?? "Accepted"): \(list(group.names)).")
        }
        if !refused.isEmpty { lines.append("Not sent: " + refused.joined(separator: ", ") + ".") }
        if !leftOut.isEmpty {
            lines.append("Left out: " + leftOut.map { "@\($0.name) (\($0.reason))" }.joined(separator: ", ") + ".")
        }
        return lines.joined(separator: "\n")
    }
}
