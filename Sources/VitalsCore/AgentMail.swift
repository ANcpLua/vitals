import Foundation

/// An inbox that reads mail now, in agent-mail's short form (`agent-mail list --json --reachable`).
/// The relay mirrors this list for hosted chats: on 2026-12-05 the long form held 65 inboxes
/// (26,375 bytes in claude.ai's `mail_roster`), of which 9 were reachable.
public struct AgentMailReachablePeer: Codable, Equatable, Sendable {
    public let address: String
    public let harness: String
    /// `working` while the chat is in a turn, `waiting` while mail wakes it, `parked` while it reads mail
    /// with its next turn.
    public let state: String
    public let name: String?
    public let aliases: [String]?
    public let folder: String?
    public let title: String?

    public init(
        address: String,
        harness: String,
        state: String,
        name: String? = nil,
        aliases: [String]? = nil,
        folder: String? = nil,
        title: String? = nil
    ) {
        self.address = address
        self.harness = harness
        self.state = state
        self.name = name
        self.aliases = aliases
        self.folder = folder
        self.title = title
    }
}

/// Typed harness identity behind `AgentMailPeer.harness`, keeping unknown strings lossless.
public enum AgentHarness: Equatable, Hashable, Sendable {
    case claude
    case agy
    case cloud
    case app
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "claude": self = .claude
        case "agy": self = .agy
        case "cloud": self = .cloud
        case "app": self = .app
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .claude: "claude"
        case .agy: "agy"
        case .cloud: "cloud"
        case .app: "app"
        case .other(let name): name
        }
    }
}

public struct AgentMailPeer: Codable, Equatable, Identifiable, Sendable {
    /// The inbox's original address. It never changes, so polls and selections key by it.
    public let name: String
    public let label: String
    public let harness: String
    public let session: String
    public let live: Bool
    public let cwd: String
    /// The name chats send to: a Claude Code session's name as agent-mail writes it. Empty in
    /// rosters and saved ballots from before agent-mail reported it.
    public let address: String
    public let ref: String
    /// Earlier names that still reach this inbox.
    public let aliases: [String]
    /// OAuth-bound platform for hosted relay peers (`claude.ai`, `gemini-web`, `unknown`).
    public let via: String?
    /// Most recent MCP call timestamp for hosted relay peers (`lastCallAt` in `agent-mail list --json`).
    public let lastCallAt: Date?
    /// Whether mail to this inbox gets read: by a chat in a turn, by one that mail wakes, or by one that reads it
    /// with its next turn (`parked`).
    public let reachable: Bool
    /// A reachable chat that nothing wakes: mail to it waits for its next turn. agent-mail reports it since
    /// 2026-12-26, for every idle session of Claude.app; an older agent-mail refuses mail to such a chat.
    public let parked: Bool
    /// A one-shot run (`claude -p`, `agy -p`, the SDK), which reads no mail after its last turn.
    public let oneshot: Bool
    /// When the local session explicitly signed out (`SessionEnd`, `agent-mail leave`, or released agy lock).
    public let signedOut: Date?
    /// Unread messages queued on the relay for hosted peers (`unreadCount` from `_sync-hosted`).
    public let unreadCount: Int
    /// Open unanswered requests owned by hosted peers (`openRequests` from `_sync-hosted`).
    public let openRequests: Int
    /// The address of the chat its work order reports to, as `@name`.
    public let reportTo: String?
    /// Whether everyone its work order reports to has the report. Nil without an order, or when the order asks for none.
    public let reported: Bool?
    /// Who gave whom the order down to this agent, itself last (`@local-45`, `@localWorker-47`). Empty before
    /// agent-mail knew it.
    public let chain: [String]

    /// Every name that reaches this inbox, in lower case. The checklist window looks up the author of each list
    /// among some 200 inboxes with every drawing.
    private let keys: [String]

    public var id: String { name }
    /// Whether this is the same chat, whatever its turn, its mail or its name changed since.
    public func isSameChat(as other: AgentMailPeer) -> Bool {
        name == other.name && harness == other.harness && session == other.session && cwd == other.cwd
    }
    /// The one name to show for this inbox.
    public var messagingName: String { address.isEmpty ? name : address }
    public var harnessKind: AgentHarness { AgentHarness(rawValue: harness) }
    /// Whether a person named this chat of this Mac. agent-mail decides it (`chosen_name` in `mail_peers.py`): it writes
    /// such a name as the address, and the number for every other chat.
    public var isNamed: Bool {
        guard harnessKind == .claude || harnessKind == .agy, signedOut == nil else { return false }
        let shown = Self.target(address).key
        return !shown.isEmpty && shown != name.lowercased() && AgentPlace.number(shown) == nil
    }
    /// What stays behind when this chat is ended now, for the question between the two clicks of **Exit**. Short,
    /// because a narrow card says it in one button.
    public func leftBehind(unread: Int) -> String? {
        let mails = unread > 0 ? "\(unread) unread \(unread == 1 ? "mail" : "mails")" : nil
        let parts = [mails, reported == false ? "a report owed" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    /// Hosted relay mailboxes carry `name = "cloud-<label>"`; repeating `label` beneath `@name` is noise.
    public var hasRedundantCloudLabel: Bool {
        harnessKind == .cloud && name.lowercased() == "cloud-\(label.lowercased())"
    }

    public init(name: String, label: String, harness: String, session: String, live: Bool, cwd: String,
                address: String = "", ref: String = "", aliases: [String] = [],
                via: String? = nil, lastCallAt: Date? = nil,
                reachable: Bool? = nil, signedOut: Date? = nil,
                unreadCount: Int = 0, openRequests: Int = 0, reportTo: String? = nil, reported: Bool? = nil, chain: [String] = [],
                parked: Bool = false, oneshot: Bool = false) {
        self.name = name
        self.label = label
        self.harness = harness
        self.session = session
        self.live = live
        self.cwd = cwd
        self.address = address
        self.ref = ref
        self.aliases = aliases
        let trimmedVia = via?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.via = (trimmedVia?.isEmpty == false) ? trimmedVia : nil
        self.lastCallAt = lastCallAt
        self.reachable = reachable ?? live
        self.parked = parked
        self.oneshot = oneshot
        self.signedOut = signedOut
        self.unreadCount = max(0, unreadCount)
        self.openRequests = max(0, openRequests)
        self.reportTo = reportTo
        self.reported = reported
        self.chain = chain
        keys = ([name, address] + aliases).filter { !$0.isEmpty }.map { $0.lowercased() }
    }

    enum CodingKeys: String, CodingKey {
        case name, label, harness, session, live, cwd, address, ref, aliases, via, lastCallAt
        case reachable, signedOut, unreadCount, openRequests, reportTo, reported, chain, parked, oneshot
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rawLastCall = try values.decodeIfPresent(String.self, forKey: .lastCallAt)
        let parsedLastCall = rawLastCall.flatMap(GeminiSessionParser.parseTimestamp)
        let rawSignedOut = try values.decodeIfPresent(String.self, forKey: .signedOut)
        let parsedSignedOut = rawSignedOut.flatMap(GeminiSessionParser.parseTimestamp)
        self.init(name: try values.decode(String.self, forKey: .name),
                  label: try values.decode(String.self, forKey: .label),
                  harness: try values.decode(String.self, forKey: .harness),
                  session: try values.decode(String.self, forKey: .session),
                  live: try values.decode(Bool.self, forKey: .live),
                  cwd: try values.decode(String.self, forKey: .cwd),
                  address: try values.decodeIfPresent(String.self, forKey: .address) ?? "",
                  ref: try values.decodeIfPresent(String.self, forKey: .ref) ?? "",
                  aliases: try values.decodeIfPresent([String].self, forKey: .aliases) ?? [],
                  via: try values.decodeIfPresent(String.self, forKey: .via),
                  lastCallAt: parsedLastCall,
                  reachable: try values.decodeIfPresent(Bool.self, forKey: .reachable),
                  signedOut: parsedSignedOut,
                  unreadCount: try values.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0,
                  openRequests: try values.decodeIfPresent(Int.self, forKey: .openRequests) ?? 0,
                  reportTo: try values.decodeIfPresent(String.self, forKey: .reportTo),
                  reported: try values.decodeIfPresent(Bool.self, forKey: .reported),
                  chain: try values.decodeIfPresent([String].self, forKey: .chain) ?? [],
                  parked: try values.decodeIfPresent(Bool.self, forKey: .parked) ?? false,
                  oneshot: try values.decodeIfPresent(Bool.self, forKey: .oneshot) ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(label, forKey: .label)
        try container.encode(harness, forKey: .harness)
        try container.encode(session, forKey: .session)
        try container.encode(live, forKey: .live)
        try container.encode(cwd, forKey: .cwd)
        try container.encode(address, forKey: .address)
        try container.encode(ref, forKey: .ref)
        try container.encode(aliases, forKey: .aliases)
        try container.encodeIfPresent(via, forKey: .via)
        if let lastCallAt {
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(lastCallAt), forKey: .lastCallAt)
        }
        try container.encode(reachable, forKey: .reachable)
        if let signedOut {
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(signedOut), forKey: .signedOut)
        }
        if unreadCount > 0 { try container.encode(unreadCount, forKey: .unreadCount) }
        if openRequests > 0 { try container.encode(openRequests, forKey: .openRequests) }
        try container.encodeIfPresent(reportTo, forKey: .reportTo)
        try container.encodeIfPresent(reported, forKey: .reported)
        if !chain.isEmpty { try container.encode(chain, forKey: .chain) }
        if parked { try container.encode(parked, forKey: .parked) }
        if oneshot { try container.encode(oneshot, forKey: .oneshot) }
    }

    /// Whether a name such as a message's `from` (`@name`, `name [ref]`) names this inbox.
    public func answers(to address: String) -> Bool { answers(to: Self.target(address)) }

    /// For a search among many inboxes: the address is read once, and each inbox has its names ready.
    public func answers(to target: (key: String, ref: String)) -> Bool {
        guard target.ref.isEmpty || ref.isEmpty || ref.hasPrefix(target.ref) || target.ref.hasPrefix(ref) else { return false }
        return !target.key.isEmpty && keys.contains(target.key)
    }

    /// What `@name` or `name [ref]` names, in lower case.
    public static func target(_ address: String) -> (key: String, ref: String) {
        var text = address.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("@") { text.removeFirst() }
        guard text.hasSuffix("]"), let open = text.range(of: " [", options: .backwards) else { return (text.lowercased(), "") }
        return (text[..<open.lowerBound].lowercased(), String(text[open.upperBound..<text.index(before: text.endIndex)]))
    }
}

/// Availability belongs to an exact mailbox session. A reused display name
/// or a different session cannot take over its outstanding vote.
public enum AgentAvailability: String, Codable, Sendable {
    case working, idle, unknown

    public init(address: String, harness: String, session: String, roster: [AgentMailPeer]) {
        if let peer = roster.first(where: { $0.name == address && $0.harness == harness && $0.session == session }) {
            self = peer.live ? .working : .idle
        } else {
            self = .unknown
        }
    }
}

public struct AgentMailMessage: Codable, Equatable, Sendable {
    /// The sender of a line that agent-mail wrote itself, such as a dead letter. No inbox has this name.
    public static let agentMail = "agent-mail"

    public let from: String
    public let text: String
    public let replyID: String?
    public let inReplyTo: String?

    /// Whether agent-mail wrote this line itself: there is nobody to answer.
    public var isRecord: Bool { from == Self.agentMail }

    /// A record of agent-mail's own as it stands in Alexander's mailbox, or nil for one that says nothing to them.
    /// A dead letter tells that mail of theirs reached nobody: a request nobody answered within a day, or one
    /// that its recipient closed, for which Vitals gets no other notice.
    public static func record(kind: String?, recipient: String?, dead: String?, preview: String?) -> AgentMailMessage? {
        guard kind == "dead_letter" else { return nil }
        let to = (recipient ?? "").isEmpty ? "its recipient" : "@" + (recipient ?? "")
        let why = (dead ?? "").isEmpty ? "no reason given" : dead ?? ""
        let start = (preview ?? "").isEmpty ? "" : " It began: “\(preview ?? "")”"
        return AgentMailMessage(from: agentMail, text: "Your mail to \(to) reached nobody: \(why).\(start)")
    }

    /// The agent that mail of Alexander's did not reach, where this is agent-mail's word about it.
    public var unreached: String? {
        guard isRecord, text.hasPrefix("Your mail to @"), let end = text.range(of: " reached nobody") else { return nil }
        return String(text[text.index(text.startIndex, offsetBy: 14)..<end.lowerBound])
    }

    enum CodingKeys: String, CodingKey {
        case from, text
        case replyID = "reply_id"
        case inReplyTo = "in_reply_to"
    }

    public init(from: String, text: String, replyID: String? = nil, inReplyTo: String? = nil) {
        self.from = from
        self.text = text
        self.replyID = replyID
        self.inReplyTo = inReplyTo
    }
}

public struct AgentMailReceipt: Codable, Equatable, Sendable {
    public let acceptedByLocalInbox: [String]
    public let inReplyTo: String?
    public let requestID: String?
    /// `delivered`, `woke`, `parked`, `queuedForRelay` and the other states agent-mail's sending.md lists; nil in a
    /// receipt replayed from before agent-mail stored them.
    public let state: String?
    /// For mail to a hosted chat: the cloud session agent-mail wakes once the relay has the mail, or `none: …`.
    public let nudge: String?
    /// The mail's message ID, by which agent-mail's store has it until it is read.
    public let id: String?

    public init(acceptedByLocalInbox: [String], inReplyTo: String? = nil, requestID: String? = nil,
                state: String? = nil, nudge: String? = nil, id: String? = nil) {
        self.acceptedByLocalInbox = acceptedByLocalInbox
        self.inReplyTo = inReplyTo
        self.requestID = requestID
        self.state = state
        self.nudge = nudge
        self.id = id
    }
}

/// An inbox with what agent-mail's list says about its chat beside the address: enough to show an agent without
/// reading its transcript.
public struct AgentMailListing: Decodable, Equatable, Sendable {
    public struct Cache: Decodable, Equatable, Sendable {
        public let warm: Bool
        /// Prompt size of the last request: what a wake reads again once the cache is cold.
        public let recacheTokens: Int
        public let remainingSeconds: Double?
    }

    public let peer: AgentMailPeer
    public let title: String?
    public let model: String?
    /// Seconds since the chat's last turn, or nil while it works and where agent-mail does not know.
    public let idleSeconds: Double?
    public let cache: Cache?

    public init(peer: AgentMailPeer, title: String? = nil, model: String? = nil, idleSeconds: Double? = nil, cache: Cache? = nil) {
        self.peer = peer
        self.title = title
        self.model = model
        self.idleSeconds = idleSeconds
        self.cache = cache
    }

    private enum CodingKeys: String, CodingKey { case title, model, idleSeconds, cache }

    public init(from decoder: Decoder) throws {
        peer = try AgentMailPeer(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        idleSeconds = try values.decodeIfPresent(Double.self, forKey: .idleSeconds)
        cache = try? values.decodeIfPresent(Cache.self, forKey: .cache)
    }
}
