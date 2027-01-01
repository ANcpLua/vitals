import Foundation

/// What a message to a mail's recipient would meet now, said before anything is sent. **Mail queue** says it
/// beside its button and **Message agents** above **Send**.
public enum MailContact: Equatable, Sendable {
    /// In a turn: its next step shows the message.
    case works
    /// Idle, and the message wakes it.
    case wakes
    /// Idle with an expired prompt cache: the wake reads its whole context again at full price.
    case cold(idle: TimeInterval, tokens: Int)
    /// Idle and nothing wakes it: it reads the message with its next turn.
    case nextTurn
    /// A web or cloud chat, whose mail waits at the relay.
    case hosted
    /// It ended. `reopen` is the command that opens its conversation again, where this Mac still has it.
    case ended(reopen: String?)
    /// agent-mail takes no mail for it, and Vitals knows no command that opens it again.
    case closed
    /// agent-mail lists no such inbox any more.
    case gone

    /// - Parameters:
    ///   - peer: The recipient in agent-mail's present list, or nil when it is not there.
    ///   - cold: How long it has been idle and how much a wake reads again, or nil while its cache is warm or unknown.
    ///   - reopen: The command that opens an ended conversation again.
    public init(_ peer: AgentMailPeer?, cold: (idle: TimeInterval, tokens: Int)? = nil, reopen: String? = nil) {
        guard let peer else { self = .gone; return }
        switch AgentMailReach(peer) {
        case .readsNow: self = .works
        case .wakes: self = cold.map { MailContact.cold(idle: $0.idle, tokens: $0.tokens) } ?? .wakes
        case .nextTurn: self = .nextTurn
        case .hosted: self = .hosted
        case .none(.ended): self = .ended(reopen: reopen)
        case .none(.oneShot): self = .ended(reopen: nil)
        // agent-mail looked for a process that has the session open and found none.
        case .none(.closed): self = reopen.map { MailContact.ended(reopen: $0) } ?? .closed
        }
    }

    public var takesMail: Bool {
        switch self {
        case .works, .wakes, .cold, .nextTurn, .hosted: true
        case .ended, .closed, .gone: false
        }
    }

    public var reopen: String? {
        if case .ended(let command) = self { command } else { nil }
    }

    public var sentence: String {
        switch self {
        case .works: "Working: reads it with their next step."
        case .wakes: "Idle: your message wakes them."
        case .cold(let idle, let tokens):
            "Cold, idle for \(AgentMailAudience.span(idle)): your message wakes them, and they read about "
                + "\(max(1, Int((Double(tokens) / 1_000).rounded())))k tokens again at full price."
        case .nextTurn: "Idle, and nothing wakes them: reads it with their next turn."
        case .hosted: "Web or cloud chat: reads it at their next turn there."
        case .ended(.some): "Ended. Reopen the chat in a terminal, then you can message them."
        case .ended(nil): "Ended: takes no mail."
        case .closed: "Not reachable: agent-mail takes no mail for them now."
        case .gone: "No longer there: agent-mail has no inbox for them."
        }
    }

    /// An SF Symbol, so the state has a shape beside its words.
    public var symbol: String {
        switch self {
        case .works: "play.fill"
        case .wakes: "bell"
        case .cold: "snowflake"
        case .nextTurn: "moon.zzz"
        case .hosted: "cloud"
        case .ended: "stop.circle"
        case .closed, .gone: "nosign"
        }
    }

    /// The line a message about this mail begins with. It names the mail and quotes nothing: under Alexander's
    /// signature another agent's words would read as theirs.
    public static func reference(to mail: QueuedMail, timeZone: TimeZone = .current) -> String {
        let sent = mail.sentAt.formatted(Date.ISO8601FormatStyle(timeZone: timeZone))
        let id = mail.messageID.isEmpty ? "" : ", ID \(mail.messageID)"
        return "About the mail from \(mail.sender) to you, sent \(sent)\(id):\n\n"
    }
}
