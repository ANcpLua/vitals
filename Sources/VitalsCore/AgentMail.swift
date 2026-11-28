import Foundation

public struct AgentMailPeer: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let label: String
    public let harness: String
    public let session: String
    public let live: Bool
    public let cwd: String

    public var id: String { name }

    public init(name: String, label: String, harness: String, session: String, live: Bool, cwd: String) {
        self.name = name
        self.label = label
        self.harness = harness
        self.session = session
        self.live = live
        self.cwd = cwd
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
