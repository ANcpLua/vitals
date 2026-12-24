import Foundation

/// An inbox that reads mail now, in agent-mail's short form (`agent-mail list --json --reachable`).
/// The relay mirrors this list for hosted chats: on 2026-12-05 the long form held 65 inboxes
/// (26,375 bytes in claude.ai's `mail_roster`), of which 9 were reachable.
public struct AgentMailReachablePeer: Codable, Equatable, Sendable {
    public let address: String
    public let harness: String
    /// `working` while the chat is in a turn, `waiting` while it waits and still reads its mail.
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
    /// Whether this inbox reads mail now (working, or idle with a waiter / active agy lease).
    public let reachable: Bool
    /// When the local session explicitly signed out (`SessionEnd`, `agent-mail leave`, or released agy lock).
    public let signedOut: Date?
    /// Unread messages queued on the relay for hosted peers (`unreadCount` from `_sync-hosted`).
    public let unreadCount: Int
    /// Open unanswered requests owned by hosted peers (`openRequests` from `_sync-hosted`).
    public let openRequests: Int

    public var id: String { name }
    /// Whether this is the same chat, whatever its turn, its mail or its name changed since.
    public func isSameChat(as other: AgentMailPeer) -> Bool {
        name == other.name && harness == other.harness && session == other.session && cwd == other.cwd
    }
    /// The one name to show for this inbox.
    public var messagingName: String { address.isEmpty ? name : address }
    public var harnessKind: AgentHarness { AgentHarness(rawValue: harness) }
    /// Hosted relay mailboxes carry `name = "cloud-<label>"`; repeating `label` beneath `@name` is noise.
    public var hasRedundantCloudLabel: Bool {
        harnessKind == .cloud && name.lowercased() == "cloud-\(label.lowercased())"
    }

    public init(name: String, label: String, harness: String, session: String, live: Bool, cwd: String,
                address: String = "", ref: String = "", aliases: [String] = [],
                via: String? = nil, lastCallAt: Date? = nil,
                reachable: Bool? = nil, signedOut: Date? = nil,
                unreadCount: Int = 0, openRequests: Int = 0) {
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
        self.signedOut = signedOut
        self.unreadCount = max(0, unreadCount)
        self.openRequests = max(0, openRequests)
    }

    enum CodingKeys: String, CodingKey {
        case name, label, harness, session, live, cwd, address, ref, aliases, via, lastCallAt
        case reachable, signedOut, unreadCount, openRequests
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
                  openRequests: try values.decodeIfPresent(Int.self, forKey: .openRequests) ?? 0)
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
    }

    /// Whether a name such as a message's `from` (`@name`, `name [ref]`) names this inbox.
    public func answers(to address: String) -> Bool {
        let (key, ref) = Self.target(address)
        guard ref.isEmpty || self.ref.isEmpty || self.ref.hasPrefix(ref) || ref.hasPrefix(self.ref) else { return false }
        return !key.isEmpty && ([name, messagingName] + aliases).contains { $0.lowercased() == key || Self.folded($0) == key }
    }

    /// What an address names, read as agent-mail reads it: `@name`, `name [ref]`, `name[ref]`, `@"name with spaces"`.
    public static func target(_ address: String) -> (key: String, ref: String) {
        var text = address.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("@") { text.removeFirst() }
        var ref = ""
        if text.hasSuffix("]"), let open = text.lastIndex(of: "[") {
            ref = String(text[text.index(after: open)..<text.index(before: text.endIndex)]).lowercased()
            text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return (folded(text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))), ref)
    }

    /// `fold` of agent-mail (`mail_addressing.py`), in lower case: spaces become `-`, accents drop, each other run
    /// of characters becomes one `-`.
    static func folded(_ name: String) -> String {
        var text = String(String.UnicodeScalarView(name.precomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            $0.properties.isWhitespace || ![.control, .format, .surrogate].contains($0.properties.generalCategory)
        })).split(whereSeparator: \.isWhitespace).joined(separator: "-")
        func isPlain(_ scalar: Unicode.Scalar) -> Bool {
            scalar == "_" || scalar == "-" || (scalar.isASCII && scalar.properties.isAlphabetic) || ("0"..."9").contains(scalar)
        }
        if !text.unicodeScalars.allSatisfy(isPlain) {
            let bare = text.decomposedStringWithCompatibilityMapping.unicodeScalars.filter { $0.properties.canonicalCombiningClass == .notReordered }
            text = String(String.UnicodeScalarView(bare.map { isPlain($0) ? $0 : "-" })).split(separator: "-").joined(separator: "-")
        }
        return String(text.prefix(64)).lowercased()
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
    public let from: String
    public let text: String
    public let replyID: String?
    public let inReplyTo: String?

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
}
