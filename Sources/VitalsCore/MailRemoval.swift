import Foundation

/// What `agent-mail _queue-drop MSG_ID RECIPIENT_ID` answered. agent-mail decides inside the
/// transaction that removes, so it never says `removed` of a mail its chat was shown.
public enum QueueDropAnswer: Equatable, Sendable {
    /// Out of its inbox unread. Since 2026-12-26 agent-mail keeps the mail for 10 minutes, in which
    /// `_queue-restore` puts it back, and tells nobody at once (dotfiles 22d1dae). The answer names
    /// the end of that time as `undoUntil`; the window takes it from the store, where the row
    /// stays with the moment of the removal, so that it also knows after a restart.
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

/// What `agent-mail _queue-restore MSG_ID RECIPIENT_ID` answered (agent-mail since 2026-12-26,
/// dotfiles 22d1dae).
public enum QueueRestoreAnswer: Equatable, Sendable {
    /// Back where it was. `id` is the message ID it has from now on: mail to a web chat gets a new
    /// one, because the relay keeps refusing the one it retracted. `recipientID` is its inbox now,
    /// which is another one after its chat's `/clear`.
    case restored(id: String, recipientID: String)
    /// The time for it is over, or no such mail is there.
    case gone
    /// The relay has not said yet whether the web chat fetched the mail, so it is not removed yet.
    case atRelay
    /// The mail is there and not removed.
    case notRemoved

    public init?(json data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = object["state"] as? String else { return nil }
        switch state {
        case "restored":
            guard let id = object["id"] as? String, !id.isEmpty,
                  let recipient = object["recipient"] as? String, !recipient.isEmpty else { return nil }
            self = .restored(id: id, recipientID: recipient)
        case "gone": self = .gone
        case "atRelay": self = .atRelay
        case "notRemoved": self = .notRemoved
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
    /// The relay's answer, for whoever asked. The link and the window are two programs, so it travels with the question.
    public var answer: Answer?

    public struct Answer: Codable, Equatable, Sendable {
        /// A `RelayRetractStatus`.
        public let status: String
        /// Why agent-mail did not record the answer. The question stays open then, and the next link asks again.
        public let refusal: String?
        public let at: Date

        public init(status: RelayRetractStatus, refusal: String? = nil, at: Date) {
            self.status = status.rawValue
            self.refusal = refusal
            self.at = at
        }

        public var outcome: MailRemoval.Outcome? {
            RelayRetractStatus(rawValue: status).map { known in
                refusal.map { .unrecorded(known, MailRemoval.reason($0)) } ?? MailRemoval.outcome(of: known)
            }
        }
    }

    /// The relay has not answered, or its answer is not on record.
    public var isOpen: Bool { answer == nil || answer?.refusal != nil }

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
        // An old mail without an ID is named by its row (`QueuedMail.key`), which agent-mail takes
        // for an inbox on this Mac. The relay knows a mail by its ID alone.
        let nameless = mail.messageID.isEmpty && mail.isHosted
        let noID = "This mail to a web chat has no ID, so the relay cannot be told which one to remove."
        // The archive is Alexander's to clear: every mail in it can go, also a record that
        // agent-mail wrote itself (`queue_drop` in its `mail_bridge.py`, dotfiles c0f8e29).
        if mail.place == .neverRead || mail.place == .maybeRead {
            return nameless ? .refused(noID) : .offered
        }
        guard mail.kind.isPeerMail else {
            return .refused("agent-mail wrote this record itself. Only a chat's own mail can be taken back.")
        }
        guard !nameless else { return .refused(noID) }
        switch mail.place {
        case .removing:
            // agent-mail holds the mail back and no question to the relay is on record: the file
            // that remembers it was lost or could not be written. Removing it again asks anew.
            guard mail.isHosted else { return .offered }
            return relayTakesRetract ? .offered
                : .refused("agent-mail holds this mail back and the relay has not been asked. "
                    + "It can be asked once the relay link is on and its relay knows how.")
        case .removed:
            return .refused("You removed this mail already. Undo puts it back.")
        case .held:
            return .refused("Held mail is dropped under I have time.")
        case .stopped:
            return .refused("Stopped mail is dismissed under I have time.")
        case .shown:
            return .refused("\(mail.recipient) was shown this mail already. If their prompt is taken back, "
                + "the mail counts as unread again and can be removed.")
        case .unanswered:
            return .refused("\(mail.recipient) has read it.")
        case .waiting, .parked, .leaving, .atRelay:
            guard mail.isHosted else { return .offered }
            return relayTakesRetract ? .offered
                : .refused("Mail to a web chat can be taken back only while the relay link is on and its relay knows how.")
        case .neverRead, .maybeRead:
            return .offered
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
        /// Undo put the mail back where it was.
        case restored
        /// Undo came after the time agent-mail keeps a removed mail.
        case undoOver
        case undoFailed(String)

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
            case .restored: "put back"
            case .undoOver, .undoFailed: "not put back"
            }
        }

        public func sentence(recipient: String) -> String {
            switch self {
            case .removed:
                // Who is told, and when, depends on the mail and on agent-mail's version: the
                // opened mail says it while Undo can put it back.
                "Removed before \(recipient) read it."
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
            case .restored:
                "Put back: it is on its way to \(recipient) again, as before the removal."
            case .undoOver:
                "Too late to undo: the time for it is over, and agent-mail no longer keeps the mail."
            case .undoFailed(let detail):
                "Not put back: \(detail)"
            }
        }

        /// Whether the window writes the sentence out. A removal or an Undo that worked shows in
        /// the list and in the frame around the text, and the wait for the relay where the button
        /// was, so only VoiceOver is told those in words.
        public var needsWords: Bool { self != .removed && self != .restored && self != .underway }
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
            took ? MailRemoval.strip(undoUntil: nil) : nil
        }
    }

    /// How long agent-mail keeps a mail Alexander removed, in which `_queue-restore` puts it back:
    /// its `UNDO_TTL` (dotfiles `mail.py` at 22d1dae, read 2026-12-26). The store keeps the moment
    /// of the removal and not the end of this time, so the window adds it. If agent-mail changes
    /// it, Undo here ends too early or answers that the time is over, until this follows.
    public static let undoWindow: TimeInterval = 600
    public static var undoMinutes: Int { Int(undoWindow / 60) }

    /// Whether Undo can still put a removed mail back.
    public static func canUndo(_ mail: QueuedMail, now: Date) -> Bool {
        guard mail.place == .removed, let until = mail.undoUntil else { return false }
        return now < until
    }

    /// Whether Alexander removed the opened mail, as far as the window knows: the store says so
    /// while agent-mail keeps the mail, and after that only this window's own removal does.
    public static func wasRemoved(_ mail: QueuedMail, after outcome: Outcome?) -> Bool {
        mail.place == .removed || outcome?.took == true
    }

    /// The words on the strip over a removed mail's text.
    /// - Parameter clock: The time of day until which Undo puts the mail back, or nil when that
    ///   time is over or agent-mail kept no copy.
    public static func strip(undoUntil clock: String?) -> String {
        clock.map { "Removed. Undo puts it back until \($0)." }
            ?? "Removed. Still here to read until you select another mail or close the window."
    }

    /// Why Remove is not there on a store that keeps no removed mail: one press removes, and only
    /// Undo makes that safe. An agent-mail from before 2026-12-26 deletes the mail at once.
    public static let noCopy = "agent-mail on this Mac keeps no copy of a removed mail, so it could not be put back."

    /// Who hears of the removal once Undo is over. The strip over the text says the rest.
    public static func told(of mail: QueuedMail) -> String {
        // Nobody waits for mail in the archive: agent-mail told its asker when it archived it.
        // Alexander's own request tells nobody: they see the removal themselves.
        guard !mail.isArchived, mail.kind == .request, mail.senderID != "human:local" else { return "Nobody is told." }
        return "When the time for Undo is over, \(mail.sender), who asked for an answer, is told if their chat is still there."
    }

    /// What the window says of an opened mail that is no longer in the queue. Vitals knows why
    /// only where Alexander's removal took the mail out.
    /// - Parameters:
    ///   - removed: `wasRemoved` of that mail.
    ///   - archived: The mail was in the archive, which no chat reads and only Alexander clears.
    ///   - archives: agent-mail on this Mac keeps an archive. A mail then also leaves the queue
    ///     when its chat ended a day ago without reading it: unread, and not taken back.
    public static func departure(removed: Bool, archived: Bool = false, archives: Bool = false)
        -> (word: String, symbol: String, sentence: String) {
        if archived {
            return removed
                ? ("removed", "trash", "No longer in your archive: you removed it.")
                : ("not listed now", "ellipsis.circle",
                   "Not among the archived mail that is listed now. This is the text as Vitals last saw it.")
        }
        return removed
            ? ("removed", "trash", "No longer in the queue: you removed it.")
            : ("left the queue", "checkmark.circle",
               "No longer in the queue: its chat has read it, or it was answered or taken back"
                   + (archives ? ", or its chat ended and the mail is in your archive" : "")
                   + ". This is the text as Vitals last saw it.")
    }

    /// What the window says after an attempt on this mail. Mail in the archive has no chat that
    /// could still read it, so its sentences name the archive.
    public static func sentence(of outcome: Outcome, for mail: QueuedMail) -> String {
        guard mail.isArchived else { return outcome.sentence(recipient: mail.recipient) }
        switch outcome {
        case .removed: return "Removed from your archive."
        case .restored: return "Put back into your archive."
        case .gone: return "This mail is no longer in your archive. Nothing was removed now."
        default: return outcome.sentence(recipient: mail.recipient)
        }
    }

    public static func departure(after outcome: Outcome?) -> (word: String, symbol: String, sentence: String) {
        departure(removed: outcome?.took == true)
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

    public static func outcome(of answer: QueueRestoreAnswer) -> Outcome {
        switch answer {
        case .restored: .restored
        case .gone: .undoOver
        case .atRelay: .undoFailed("the relay has not said yet whether its chat fetched it, so it is not removed yet.")
        case .notRemoved: .undoFailed("agent-mail does not hold it as removed.")
        }
    }

    /// What an agent-mail from before 2026-12-26 writes when a mail is named by its row number: it
    /// takes `n123` for a broken message ID and says so in Python's words, before it opens its
    /// store (`uuid_text` at the top of `queue_drop` and `queue_restore`, dotfiles 85aec5c).
    static let rowUnknown = "badly formed hexadecimal UUID string"

    /// What to say when agent-mail refused the Undo or could not be run.
    /// - Parameter byRow: The mail has no ID and was named by its row number.
    public static func undoFailure(_ detail: String, byRow: Bool = false) -> Outcome {
        byRow && detail.contains(rowUnknown)
            ? .undoFailed("agent-mail on this Mac cannot put back a mail without an ID yet.")
            : .undoFailed(reason(detail))
    }

    /// What to say when agent-mail refused or could not be run. An agent-mail from before
    /// 2026-12-24 does not know the command and names it as an invalid choice.
    /// - Parameter byRow: The mail has no ID and was named by its row number.
    public static func failure(_ detail: String, byRow: Bool = false) -> Outcome {
        byRow && detail.contains(rowUnknown)
            ? .failed("agent-mail on this Mac cannot remove a mail without an ID yet.")
            : .failed(reason(detail))
    }

    /// agent-mail's reason in one sentence: the last line of what it wrote.
    public static func reason(_ detail: String) -> String {
        // The refusal names the command it does not know and then lists the ones it knows, so
        // an agent-mail without Undo names `_queue-drop` too.
        if detail.contains("invalid choice: '_queue-restore'") {
            return "agent-mail on this Mac cannot put mail back yet."
        }
        if detail.contains("_queue-drop") && detail.contains("invalid choice") {
            return "agent-mail on this Mac cannot take mail back yet."
        }
        let line = detail.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? "agent-mail gave no reason." : line
    }
}
