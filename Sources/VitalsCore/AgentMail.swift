import Foundation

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

    public var id: String { name }
    /// The one name to show for this inbox.
    public var messagingName: String { address.isEmpty ? name : address }

    public init(name: String, label: String, harness: String, session: String, live: Bool, cwd: String,
                address: String = "", ref: String = "", aliases: [String] = []) {
        self.name = name
        self.label = label
        self.harness = harness
        self.session = session
        self.live = live
        self.cwd = cwd
        self.address = address
        self.ref = ref
        self.aliases = aliases
    }

    enum CodingKeys: String, CodingKey {
        case name, label, harness, session, live, cwd, address, ref, aliases
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try values.decode(String.self, forKey: .name),
                  label: try values.decode(String.self, forKey: .label),
                  harness: try values.decode(String.self, forKey: .harness),
                  session: try values.decode(String.self, forKey: .session),
                  live: try values.decode(Bool.self, forKey: .live),
                  cwd: try values.decode(String.self, forKey: .cwd),
                  address: try values.decodeIfPresent(String.self, forKey: .address) ?? "",
                  ref: try values.decodeIfPresent(String.self, forKey: .ref) ?? "",
                  aliases: try values.decodeIfPresent([String].self, forKey: .aliases) ?? [])
    }

    /// Whether a name such as a message's `from` (`@name`, `name [ref]`) names this inbox.
    public func answers(to address: String) -> Bool {
        var text = address.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("@") { text.removeFirst() }
        if let open = text.range(of: " [", options: .backwards), text.hasSuffix("]") {
            let ref = text[open.upperBound..<text.index(before: text.endIndex)]
            guard self.ref.isEmpty || self.ref.hasPrefix(ref) || ref.hasPrefix(self.ref) else { return false }
            text = String(text[..<open.lowerBound])
        }
        let key = text.lowercased()
        return ([name, messagingName] + aliases).contains { $0.lowercased() == key }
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
