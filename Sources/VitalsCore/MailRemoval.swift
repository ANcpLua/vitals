import Foundation

/// What `agent-mail _queue-drop MSG_ID RECIPIENT_ID` answered. agent-mail decides inside the
/// transaction that deletes, so it never says `removed` of a mail its chat was shown.
public enum QueueDropAnswer: Equatable, Sendable {
    /// Deleted unread. agent-mail tells the sender and closes a request in it.
    case removed
    /// The chat has it. A prompt that is taken back makes the mail unread again, so this can change.
    case delivered
    /// That inbox no longer holds such a mail.
    case gone
    /// Mail to a web chat: only the relay knows whether it was read. agent-mail holds it back,
    /// and Vitals asks the relay with the frame `retract`.
    case atRelay(chat: String, key: String)

    public init?(json data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = object["state"] as? String else { return nil }
        switch state {
        case "removed": self = .removed
        case "delivered": self = .delivered
        case "gone": self = .gone
        case "atRelay":
            guard let chat = object["chat"] as? String, !chat.isEmpty,
                  let key = object["key"] as? String, !key.isEmpty else { return nil }
            self = .atRelay(chat: chat, key: key)
        default: return nil
        }
    }
}

/// What the relay's `retract_ack` said about a mail to a web chat.
public enum RelayRetractStatus: String, Sendable, CaseIterable {
    /// Deleted before the chat fetched it, or the relay never saw it and refuses it when it comes.
    case removed
    /// The chat fetched it.
    case read
    /// It was at the relay and expired unread, or that chat does not hold it. A mail the chat read
    /// long ago can answer like this too, so the words must not claim that it never arrived.
    case gone
}

/// A mail to a web chat that Alexander took back while the relay's answer is still out. Vitals
/// keeps it across a lost link and a restart and repeats the question with the same key.
public struct MailRetraction: Codable, Equatable, Sendable {
    /// The mail's message ID, which is also the key the relay knows it by.
    public let key: String
    /// The chat as the link names it.
    public let chat: String
    /// The recipient as the window showed it.
    public let recipient: String
    public let askedAt: Date

    public init(key: String, chat: String, recipient: String, askedAt: Date) {
        self.key = key
        self.chat = chat
        self.recipient = recipient
        self.askedAt = askedAt
    }
}

/// Whether a mail can be taken back, and what became of an attempt, in words that stay true when
/// the chat was faster.
public enum MailRemoval {
    public enum Offer: Equatable, Sendable {
        case offered
        /// Asked for, and the relay has not answered yet.
        case underway
        /// Not possible, with the sentence that says why.
        case refused(String)
    }

    /// - Parameters:
    ///   - relayTakesRetract: The relay link is on and its relay named `retract` in its roster.
    ///   - underway: The keys of mail to web chats whose answer from the relay is out.
    public static func offer(for mail: QueuedMail, relayTakesRetract: Bool, underway: Set<String> = []) -> Offer {
        if mail.isHosted && underway.contains(mail.messageID) { return .underway }
        guard mail.kind.isPeerMail else {
            return .refused("agent-mail wrote this record itself. Only a chat's own mail can be taken back.")
        }
        guard !mail.messageID.isEmpty else {
            return .refused("This mail has no ID, so agent-mail cannot be told which one to remove.")
        }
        switch mail.place {
        case .removing:
            // agent-mail holds the mail back and no question to the relay is on record: the file
            // that remembers it was lost or could not be written. Removing it again asks anew.
            guard mail.isHosted else { return .offered }
            return relayTakesRetract ? .offered
                : .refused("agent-mail holds this mail back and the relay has not been asked. "
                    + "It can be asked once the relay link is on and its relay knows how.")
        case .held:
            return .refused("Held mail is dropped in Waiting for you.")
        case .stopped:
            return .refused("Stopped mail is dismissed in Waiting for you.")
        case .shown:
            return .refused("\(mail.recipient) was shown this mail already. If its prompt is taken back, "
                + "the mail counts as unread again and can be removed.")
        case .unanswered:
            return .refused("\(mail.recipient) has read it.")
        case .waiting, .parked, .leaving, .atRelay:
            guard mail.isHosted else { return .offered }
            return relayTakesRetract ? .offered
                : .refused("Mail to a web chat can be taken back only while the relay link is on and its relay knows how.")
        }
    }

    public enum Outcome: Equatable, Sendable {
        case removed
        case delivered
        case gone
        /// agent-mail holds the mail back and the relay is asked.
        case underway
        case readAtRelay
        case goneAtRelay
        /// The relay answered, and agent-mail could not record the answer. The question stays.
        case unrecorded(RelayRetractStatus, String)
        case failed(String)

        public var word: String {
            switch self {
            case .removed: "removed"
            case .delivered: "already delivered"
            case .gone: "no longer there"
            case .underway: "being removed"
            case .readAtRelay: "already read"
            case .goneAtRelay: "no longer at the relay"
            case .unrecorded: "answer not recorded"
            case .failed: "not removed"
            }
        }

        public func sentence(recipient: String) -> String {
            switch self {
            case .removed:
                "Removed before \(recipient) read it. agent-mail tells the sender, and a request in it is closed."
            case .delivered:
                "Too late: \(recipient) already has this mail. Nothing was removed."
            case .gone:
                "This mail is no longer in the inbox of \(recipient): it was read, answered, expired or removed meanwhile. "
                    + "Nothing was removed now."
            case .underway:
                "Being removed: agent-mail holds it back, and the relay is asked whether \(recipient) has fetched it. "
                    + "Vitals asks again after a lost link until the relay answers."
            case .readAtRelay:
                "Too late: \(recipient) fetched this mail from the relay. Nothing was removed."
            case .goneAtRelay:
                "The relay no longer holds this mail for \(recipient): it expired there, or the chat read it before. "
                    + "Nothing was removed now."
            case .unrecorded(let status, let detail):
                "The relay answered \"\(MailRemoval.outcome(of: status).word)\" for \(recipient), and agent-mail could not "
                    + "record it: \(detail) Vitals asks again when the relay link connects anew."
            case .failed(let detail):
                "Not removed: \(detail)"
            }
        }

        /// Whether the mail is out of every inbox because of this attempt.
        public var took: Bool { self == .removed }
        /// Whether nothing more will come for this attempt.
        public var isFinal: Bool {
            switch self {
            case .underway, .unrecorded: false
            default: true
            }
        }

        /// The words on the strip over the text of a mail that this attempt took out and that is
        /// still open. Few expect to read once more what they just removed, so the window puts a
        /// frame around that text and says until when it stays.
        public var stillShown: String? {
            took ? "Removed. Still here to read until you select another mail or close the window." : nil
        }
    }

    /// What the window says of an opened mail that is no longer in the queue. Vitals knows why
    /// only where its own removal took the mail out.
    public static func departure(after outcome: Outcome?) -> (word: String, symbol: String, sentence: String) {
        outcome?.took == true
            ? ("removed", "trash", "No longer in the queue: you removed it.")
            : ("left the queue", "checkmark.circle",
               "No longer in the queue: its chat has read it, or it was answered or taken back. "
                   + "This is the text as Vitals last saw it.")
    }

    public static func outcome(of answer: QueueDropAnswer) -> Outcome {
        switch answer {
        case .removed: .removed
        case .delivered: .delivered
        case .gone: .gone
        case .atRelay: .underway
        }
    }

    public static func outcome(of status: RelayRetractStatus) -> Outcome {
        switch status {
        case .removed: .removed
        case .read: .readAtRelay
        case .gone: .goneAtRelay
        }
    }

    /// What to say when agent-mail refused or could not be run. An agent-mail from before
    /// 2026-12-24 does not know the command and names it as an invalid choice.
    public static func failure(_ detail: String) -> Outcome {
        .failed(reason(detail))
    }

    /// agent-mail's reason in one sentence: the last line of what it wrote.
    public static func reason(_ detail: String) -> String {
        if detail.contains("_queue-drop") && detail.contains("invalid choice") {
            return "agent-mail on this Mac cannot take mail back yet."
        }
        let line = detail.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? "agent-mail gave no reason." : line
    }
}
