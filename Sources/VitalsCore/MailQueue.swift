import Foundation

/// One row of agent-mail's `mail` table as Vitals reads it: the stored values, with no verdict.
/// agent-mail owns the table (dotfiles `mail_schema.py`); Vitals only reads it.
public struct MailQueueRow: Equatable, Sendable {
    /// `n`, the order of arrival.
    public let number: Int64
    /// `msg_id`. A broadcast has one row per recipient under the same ID.
    public let messageID: String
    /// `recipient`, the inbox's ID: `claude:<session>`, `agy:<chat>`, `cloud:<chat>`, `app:<name>`
    /// or `human:local`.
    public let recipientID: String
    /// The name the sender wrote, empty in rows from before agent-mail kept it. In a dead letter
    /// or a release note it names the recipient of the mail the record is about.
    public let addressed: String
    /// The sender's name when the mail was sent.
    public let sender: String
    public let senderID: String
    public let body: String
    public let sentAt: Date
    public let state: String
    public let seen: Bool
    /// When a hook showed the row to its chat. It stays above zero until the chat's own log proves
    /// that the mail arrived, or agent-mail counts the mail as unread again (`mail_shown.py`).
    public let shownAt: Double
    /// Whether the sender waits for an answer (`reply_to` is set).
    public let wantsReply: Bool
    /// The request this mail answers.
    public let answers: String?
    public let urgent: Bool
    /// `message`, or one of agent-mail's own records: `dead_letter`, `released`, `vitals_event`.
    public let kind: String
    /// The SHA-256 of a long message's full text, or empty.
    public let blob: String
    /// A note that wakes nobody: a start note or the copy of a report.
    public let quiet: Bool
    /// Why a dead letter's mail was not delivered (`dead`).
    public let reason: String
    /// When Alexander removed the mail (`removed_at`, seconds since 1970), or 0. agent-mail keeps
    /// such a row in the state `removed` while the removal can be taken back.
    public let removedAt: Double
    /// How often a hook put the mail before its chat (`shows`). Zero means that the chat never
    /// had it before it.
    public let shows: Int
    /// When the mail went into Alexander's archive (`archived_at`, seconds since 1970), or 0. It
    /// stays set while Alexander removes the mail there and can still put it back.
    public let archivedAt: Double

    public init(number: Int64, messageID: String, recipientID: String, addressed: String = "", sender: String,
                senderID: String = "", body: String, sentAt: Date, state: String, seen: Bool = false,
                shownAt: Double = 0, wantsReply: Bool = false, answers: String? = nil, urgent: Bool = false,
                kind: String = "message", blob: String = "", quiet: Bool = false, reason: String = "",
                removedAt: Double = 0, shows: Int = 0, archivedAt: Double = 0) {
        self.number = number
        self.messageID = messageID
        self.recipientID = recipientID
        self.addressed = addressed
        self.sender = sender
        self.senderID = senderID
        self.body = body
        self.sentAt = sentAt
        self.state = state
        self.seen = seen
        self.shownAt = shownAt
        self.wantsReply = wantsReply
        self.answers = answers
        self.urgent = urgent
        self.kind = kind
        self.blob = blob
        self.quiet = quiet
        self.reason = reason
        self.removedAt = removedAt
        self.shows = shows
        self.archivedAt = archivedAt
    }
}

/// An inbox as agent-mail's `peers` table names it, with what the relay last said about a hosted one.
public struct MailQueuePeer: Equatable, Sendable {
    public let id: String
    /// The name to show, which is the one agents write to: the name a person gave the chat, else the one with its
    /// number (`localWorker-35`), else the address agent-mail wrote for the inbox, else its original name.
    public let name: String
    /// The chat's other name, where it has one that tells more than the shown one: its number beside the name a
    /// person gave it, its session's name beside its number, or a web chat's own name beside `cloud-17`.
    public let also: String?
    /// Mail the relay holds unread for a hosted chat, or nil for an inbox the relay does not count.
    public let unreadAtRelay: Int?

    public init(id: String, name: String, also: String? = nil, unreadAtRelay: Int? = nil) {
        self.id = id
        self.name = name
        self.also = also
        self.unreadAtRelay = unreadAtRelay
    }

    /// An inbox as the store names it. agent-mail's own list calls a chat by the name a person gave it, else by
    /// its number, and keeps the other one as a name that reaches it too (`mail_roster.py`, dotfiles 14e38f7,
    /// 2026-12-31), so the window and an agent name the same chat alike.
    /// - Parameters:
    ///   - stored: The address agent-mail wrote for the inbox, else its original name.
    ///   - numbered: The name with the chat's number, or empty for a chat without one.
    ///   - chosen: Whether a person gave the chat the stored name, and it reaches this chat alone.
    public init(id: String, stored: String, numbered: String, chosen: Bool = false, unreadAtRelay: Int? = nil) {
        let chat = id.hasPrefix("cloud:") ? String(id.dropFirst("cloud:".count)) : ""
        let shown = numbered.isEmpty || chosen ? stored : numbered
        let other = numbered.isEmpty ? chat : chosen ? numbered : stored
        // `cloud-sample` beside the chat `sample` tells nothing new.
        let repeats = other.isEmpty || other.lowercased() == shown.lowercased()
            || "cloud-\(other)".lowercased() == shown.lowercased()
        self.init(id: id, name: shown, also: repeats ? nil : other, unreadAtRelay: unreadAtRelay)
    }
}

/// A mail between agents that its chat has not read, or has read and not answered.
public struct QueuedMail: Equatable, Identifiable, Sendable {
    /// Where the mail is. Each place has a word and a sentence, so that colour is never the only sign.
    public enum Place: String, Sendable, CaseIterable {
        /// In a local inbox; the chat gets it with its next step, and an idle chat is woken.
        case waiting
        /// In a local inbox without waking the chat; it gets it when its next turn starts.
        case parked
        /// A hook showed it, and the chat's log has not proven yet that it arrived.
        case shown
        /// On this Mac, on its way to the relay.
        case leaving
        /// At the relay, until the web chat reads its mail.
        case atRelay
        /// Held back for Alexander, who releases or drops it under I have time.
        case held
        /// Stopped at the hop limit, for Alexander to continue or dismiss under I have time.
        case stopped
        /// Read by its chat, and the sender still waits for the answer.
        case unanswered
        /// Taken back by Alexander: agent-mail holds it, and the relay has not said yet whether the
        /// web chat fetched it.
        case removing
        /// Removed by Alexander and out of its inbox. agent-mail keeps it for `MailRemoval.undoWindow`,
        /// in which Undo puts it back.
        case removed
        /// In Alexander's archive: its chat ended, and no hook ever put the mail before it.
        case neverRead
        /// In Alexander's archive: a hook put the mail before its chat, and the chat's log shows
        /// no trace of it. agent-mail's `_archive` calls that `uncertain`.
        case maybeRead

        public var word: String {
            switch self {
            case .waiting: "waits"
            case .parked: "waits quietly"
            case .shown: "shown"
            case .leaving: "leaving"
            case .atRelay: "at the relay"
            case .held: "held for you"
            case .stopped: "stopped"
            case .unanswered: "no answer yet"
            case .removing: "being removed"
            case .removed: "removed"
            case .neverRead: "never read"
            case .maybeRead: "maybe read"
            }
        }

        /// The full state, for the detail and the accessibility value.
        public func sentence(recipient: String) -> String {
            switch self {
            case .waiting: "Waits in the inbox of \(recipient), who gets it with their next step."
            case .parked: "Waits in the inbox of \(recipient) without waking them; they get it when their next turn starts."
            case .shown: "Was shown to \(recipient); their log has not confirmed yet that the mail arrived."
            case .leaving: "On this Mac, on its way to the relay for \(recipient)."
            case .atRelay: "At the relay until \(recipient) reads their mail, which a web chat does when the next turn starts."
            case .held: "Held back for you. Release or drop it under I have time."
            case .stopped: "Stopped at the hop limit. Continue or dismiss it under I have time."
            case .unanswered: "\(recipient) has read it and has not answered yet."
            case .removing: "Being removed: the relay has not said yet whether \(recipient) fetched it."
            case .removed:
                "You removed it from the inbox of \(recipient). Undo puts it back for \(MailRemoval.undoMinutes) minutes "
                    + "after the removal; then only a sender that asked for an answer is told."
            case .neverRead:
                "Never read: \(recipient) ended before this mail was put before them. It is in your archive, which no chat reads."
            case .maybeRead:
                "Maybe read: this mail was put before \(recipient), and their log shows no trace of it. "
                    + "It is in your archive, which no chat reads."
            }
        }

        /// The queue's list for the place, or nil for a place in the archive, which has its own lists.
        public var group: Group? {
            switch self {
            case .waiting, .parked, .shown, .leaving, .atRelay, .removing: .unread
            case .unanswered: .unanswered
            case .held, .stopped: .yours
            case .removed: .removed
            case .neverRead, .maybeRead: nil
            }
        }
    }

    /// The lists of the window: the three of mail that is on its way, and below them the mail
    /// Alexander removed, while Undo can put it back.
    public enum Group: String, Sendable, CaseIterable {
        case unread, unanswered, yours, removed

        public var title: String {
            switch self {
            case .unread: "Not read yet"
            case .unanswered: "Read, no answer yet"
            case .yours: "Waiting for you"
            case .removed: "Removed, can be put back"
            }
        }
    }

    public enum Kind: Equatable, Sendable {
        case message, request, answer, deadLetter, released, vitalsEvent
        case other(String)

        public var word: String {
            switch self {
            case .message: "Message"
            case .request: "Request"
            case .answer: "Answer"
            case .deadLetter: "Dead letter"
            case .released: "Release note"
            case .vitalsEvent: "Checklist event"
            case .other(let name): name
            }
        }

        /// Only a peer's own mail can be taken back; agent-mail's records about a mail cannot.
        public var isPeerMail: Bool {
            switch self {
            case .message, .request, .answer: true
            case .deadLetter, .released, .vitalsEvent, .other: false
            }
        }
    }

    /// Message and recipient together, because a broadcast shares its message ID among its rows.
    public let id: String
    public let messageID: String
    public let recipientID: String
    public let senderID: String
    public let sender: String
    public let recipient: String
    /// The sender's and the recipient's other name, without `@`, where the store has one.
    public let senderAlso: String?
    public let recipientAlso: String?
    public let text: String
    public let sentAt: Date
    public let place: Place
    public let kind: Kind
    public let urgent: Bool
    /// The SHA-256 under which agent-mail keeps the full text of a long message.
    public let longText: String?
    /// What one of agent-mail's own records tells its recipient, or nil for a peer's mail.
    public let note: String?
    /// The note as the list for agents prints it. A dead letter's reason is a word of agent-mail or
    /// of the relay, or what a chat wrote with `agent-mail close --reason`. A chat's words are mail
    /// text, which that list leaves out, so there the note says only that the window shows them.
    public let noteWithoutChatText: String?
    /// Until when Undo puts a removed mail back, or nil for a mail that is not removed.
    public let undoUntil: Date?
    /// Since when the mail is in Alexander's archive, or nil for mail that is on its way. A mail
    /// Alexander removed from the archive keeps it while Undo can put it back there.
    public let archivedAt: Date?
    /// No chat wrote it for another to read and answer: one of agent-mail's own records, or a
    /// note that wakes nobody, such as a start note or the copy of a report.
    public let automatic: Bool
    let number: Int64

    public var isArchived: Bool { archivedAt != nil }

    public var isHosted: Bool { recipientID.hasPrefix("cloud:") }

    /// What agent-mail is told the mail by: its message ID, or `n` and its row number for an old
    /// mail that has none. agent-mail takes that form for a local inbox since 2026-12-26 (its
    /// `_queue-drop` and `_queue-restore`); one from before refuses it before it touches its store.
    public var key: String { messageID.isEmpty ? "n\(number)" : messageID }

    /// The ID of the mail with this message ID in this inbox, as the window selects it.
    public static func id(messageID: String, recipientID: String) -> String {
        "\(messageID)|\(recipientID)"
    }

    /// The first line with text, for the row.
    public var firstLine: String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return line ?? "(no text)"
    }

    /// The words on the row, each in its capsule: where the mail is, what kind it is when it is
    /// no plain message, and what else stands out. An agent reads the same words from
    /// `vitals mail-queue`.
    public var tags: [String] {
        var tags = [place.word]
        if kind != .message { tags.append(kind.word) }
        if isArchived, automatic, kind.isPeerMail { tags.append("quiet note") }
        if urgent { tags.append("urgent") }
        if longText != nil { tags.append("long") }
        return tags
    }

    /// Where the mail is, in a sentence. A mail removed from the archive goes back there.
    public var sentence: String {
        guard isArchived, place == .removed else { return place.sentence(recipient: recipient) }
        return "You removed it from your archive. Undo puts it back for \(MailRemoval.undoMinutes) minutes after the removal."
    }

    /// One sentence for a row's accessibility label.
    public var spoken: String {
        "\(kind.word) from \(sender) to \(recipient), \(place.word): \(firstLine)"
    }

    /// The other names of sender and recipient in a sentence each, for the opened mail, or nil
    /// when the store has none for either.
    public var otherNames: String? {
        var parts: [String] = []
        if let senderAlso { parts.append("\(sender) also goes by \(senderAlso).") }
        if let recipientAlso, recipient != sender { parts.append("\(recipient) also goes by \(recipientAlso).") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// A chat's own mail that is on its way or without its answer, and neither removed nor archived.
    var waitsForItsChat: Bool {
        guard let group = place.group else { return false }
        return !automatic && group != .removed
    }

    /// Whether the mail belongs to an inbox: sent to it, or sent by it.
    public func involves(_ inboxID: String) -> Bool {
        recipientID == inboxID || senderID == inboxID
    }

    /// Where a stored row is, or nil for one that is no waiting mail between agents: Alexander's own
    /// mailbox, which Messages shows, and rows agent-mail keeps after their mail was read.
    public static func place(of row: MailQueueRow) -> Place? {
        guard row.recipientID != "human:local" else { return nil }
        switch row.state {
        case "held": return .held
        case "stopped": return .stopped
        case "outbound", "outbound_blob": return .leaving
        case "retracting": return .removing
        // Only agent-mail's removal writes this state, and it writes the time with it.
        case "removed": return row.removedAt > 0 ? .removed : nil
        // Only agent-mail's sweep writes this state, with the time (dotfiles c0f8e29, 2026-12-26).
        case "archived":
            guard row.archivedAt > 0 else { return nil }
            return row.shows > 0 ? .maybeRead : .neverRead
        case "forwarded":
            if !row.seen { return .atRelay }
            return row.wantsReply ? .unanswered : nil
        case "active", "parked":
            if row.shownAt > 0 { return .shown }
            if !row.seen { return row.state == "parked" || row.quiet ? .parked : .waiting }
            return row.wantsReply ? .unanswered : nil
        default:
            return nil
        }
    }

    static func kind(of row: MailQueueRow) -> Kind {
        switch row.kind {
        case "", "message":
            if row.wantsReply { return .request }
            return row.answers?.isEmpty == false ? .answer : .message
        case "dead_letter": return .deadLetter
        case "released": return .released
        case "vitals_event": return .vitalsEvent
        default: return .other(row.kind)
        }
    }

    /// The reasons agent-mail and the relay write themselves (dotfiles 64a341d and agents-relay,
    /// read 2026-12-26). A reason that is not among them counts as a chat's own words, so a new
    /// reason of agent-mail is left out of the list for agents until it is added here. Mail from before 2027-01-01 has
    /// "before it read this".
    public static let ownReasons: Set<String> = [
        "request expired", "superseded", "inbox expired", "delivery expired", "not released",
        "hop limit", "hop limit: Alexander was told", "dropped by Alexander", "removed by Alexander",
        "the chat ended before reading this", "the chat ended before it read this", "unknown recipient", "ambiguous recipient", "recipient_gone",
    ]

    init(_ row: MailQueueRow, place: Place, recipient: String, sender: String, note: String? = nil,
         noteWithoutChatText: String? = nil, recipientAlso: String? = nil, senderAlso: String? = nil) {
        id = Self.id(messageID: row.messageID.isEmpty ? "n\(row.number)" : row.messageID, recipientID: row.recipientID)
        messageID = row.messageID
        recipientID = row.recipientID
        senderID = row.senderID
        self.sender = sender
        self.recipient = recipient
        self.senderAlso = senderAlso
        self.recipientAlso = recipientAlso
        text = row.body
        sentAt = row.sentAt
        self.place = place
        kind = Self.kind(of: row)
        urgent = row.urgent
        longText = row.blob.isEmpty ? nil : row.blob
        self.note = note
        self.noteWithoutChatText = noteWithoutChatText ?? note
        undoUntil = place == .removed ? Date(timeIntervalSince1970: row.removedAt + MailRemoval.undoWindow) : nil
        archivedAt = row.archivedAt > 0 ? Date(timeIntervalSince1970: row.archivedAt) : nil
        automatic = row.quiet || !Self.kind(of: row).isPeerMail
        number = row.number
    }

    func moved(to place: Place) -> QueuedMail {
        QueuedMail(self, place: place)
    }

    private init(_ mail: QueuedMail, place: Place) {
        id = mail.id
        messageID = mail.messageID
        recipientID = mail.recipientID
        senderID = mail.senderID
        sender = mail.sender
        recipient = mail.recipient
        senderAlso = mail.senderAlso
        recipientAlso = mail.recipientAlso
        text = mail.text
        sentAt = mail.sentAt
        self.place = place
        kind = mail.kind
        urgent = mail.urgent
        longText = mail.longText
        note = mail.note
        noteWithoutChatText = mail.noteWithoutChatText
        // A mail is moved between places of mail that is on its way, never to or from `removed`.
        undoUntil = mail.undoUntil
        archivedAt = mail.archivedAt
        automatic = mail.automatic
        number = mail.number
    }
}

extension QueuedMail {
    /// The name the window shows for an inbox. The inbox is the key and the name is only shown: a
    /// chat keeps its inbox while agent-mail renames it (local-02 becomes localWorker-2). The
    /// store's name for that inbox is read with the mail and wins; the roster, which can be older,
    /// is asked only about a name that the row wrote and the store has no inbox for.
    static func shownName(_ stored: String, id: String, peers peerByID: [String: MailQueuePeer],
                          currentName: (String) -> String?) -> String {
        func bare(_ name: String) -> String { name.hasPrefix("@") ? String(name.dropFirst()) : name }
        if let peer = peerByID[id] { return "@" + bare(peer.name) }
        let written = bare(stored.isEmpty ? id : stored)
        return "@" + (currentName(written) ?? written)
    }

    /// The mail of stored rows in the store's order, oldest first, named as the window names it.
    /// A row that is no mail between agents, or in a state this reader does not know, is left out.
    static func listed(_ rows: [MailQueueRow], peers peerByID: [String: MailQueuePeer],
                       currentName: (String) -> String?) -> [QueuedMail] {
        func shown(_ stored: String, id: String) -> String {
            shownName(stored, id: id, peers: peerByID, currentName: currentName)
        }
        return rows.sorted { $0.number < $1.number }.compactMap { row -> QueuedMail? in
            guard let place = QueuedMail.place(of: row) else { return nil }
            let recipientAlso = peerByID[row.recipientID]?.also
            switch QueuedMail.kind(of: row) {
            case .deadLetter, .released:
                // agent-mail writes these itself, and `addressed` names the mail they are about.
                let recipient = shown("", id: row.recipientID)
                let about = row.addressed.isEmpty ? "another chat" : shown(row.addressed, id: "")
                let undelivered = "Tells \(recipient) that their mail to \(about) was not delivered"
                let note = row.kind == "released"
                    ? "Tells \(recipient) that you released their mail to \(about)."
                    : undelivered + (row.reason.isEmpty ? "." : ": \(row.reason).")
                let chatsWords = row.kind != "released" && !row.reason.isEmpty
                    && !QueuedMail.ownReasons.contains(row.reason)
                return QueuedMail(row, place: place, recipient: recipient, sender: "agent-mail", note: note,
                                  noteWithoutChatText: chatsWords
                                      ? undelivered + ", for a reason the chat wrote. The Mail queue window shows it."
                                      : nil,
                                  recipientAlso: recipientAlso)
            case .vitalsEvent:
                return QueuedMail(row, place: place, recipient: shown(row.addressed, id: row.recipientID), sender: "Vitals",
                                  note: "Tells the chat what you did on a checklist.", recipientAlso: recipientAlso)
            case .message, .request, .answer, .other:
                return QueuedMail(row, place: place, recipient: shown(row.addressed, id: row.recipientID),
                                  sender: shown(row.sender, id: row.senderID),
                                  recipientAlso: recipientAlso, senderAlso: peerByID[row.senderID]?.also)
            }
        }
    }
}

/// The mail between agents that is on its way: what the window lists and the button counts.
public struct MailQueue: Equatable, Sendable {
    /// Mail the relay counts as unread for a web chat and that did not pass through this Mac:
    /// mail from another web chat, or a record the relay wrote itself. Vitals cannot show its text.
    public struct Elsewhere: Equatable, Identifiable, Sendable {
        public let recipientID: String
        public let recipient: String
        /// The web chat's own name beside its `cloud-17`, where the store has one.
        public let recipientAlso: String?
        public let count: Int
        public var id: String { recipientID }

        public init(recipientID: String, recipient: String, recipientAlso: String? = nil, count: Int) {
            self.recipientID = recipientID
            self.recipient = recipient
            self.recipientAlso = recipientAlso
            self.count = count
        }

        public var sentence: String {
            let mail = count == 1 ? "1 more mail waits" : "\(count) more mails wait"
            return "\(mail) at the relay for \(recipient) that did not pass through this Mac, "
                + "such as mail from another web chat. Vitals cannot show it."
        }
    }

    /// In the order agent-mail stored them, oldest first. `mails(in:)` is the order of the window.
    public let mails: [QueuedMail]
    public let elsewhere: [Elsewhere]
    /// The store held more mail than one read takes: these are the newest, and older mail is missing.
    public let truncated: Bool

    public static let empty = MailQueue(mails: [], elsewhere: [])

    /// What chats wrote to an inbox and what waits there: mail that its chat has not read, or has read and not answered.
    /// agent-mail's own notes are left out.
    public func waiting(for inbox: String) -> [QueuedMail] {
        mails.filter { $0.recipientID.lowercased() == inbox.lowercased() && $0.waitsForItsChat }
    }

    /// How many such mails there are, by inbox in lower case.
    public var waitingCounts: [String: Int] {
        Dictionary(mails.filter(\.waitsForItsChat).map { ($0.recipientID.lowercased(), 1) }, uniquingKeysWith: +)
    }

    init(mails: [QueuedMail], elsewhere: [Elsewhere], truncated: Bool = false) {
        self.mails = mails
        self.elsewhere = elsewhere
        self.truncated = truncated
    }

    /// - Parameters:
    ///   - removing: The keys of mail to web chats that Alexander took back and the relay has not
    ///     answered for yet.
    ///   - truncated: The rows are only the newest of more, so older mail is missing from them.
    ///   - currentName: The name the roster shows now for a name the store has no inbox for, or
    ///     nil to keep it.
    public init(rows: [MailQueueRow], peers: [MailQueuePeer], removing: Set<String> = [], truncated: Bool = false,
                currentName: (String) -> String? = { _ in nil }) {
        let peerByID = Dictionary(peers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func shown(_ stored: String, id: String) -> String {
            QueuedMail.shownName(stored, id: id, peers: peerByID, currentName: currentName)
        }
        // What was archived is no mail on its way: `MailArchive` lists it.
        var listed = QueuedMail.listed(rows.filter { $0.archivedAt <= 0 }, peers: peerByID, currentName: currentName)

        // agent-mail marks forwarded mail as read only when the relay reports nothing unread for the
        // chat. A web chat reads all its mail at once, so when the relay counts fewer unread mails
        // than this Mac has forwarded, the oldest of them were read.
        var elsewhere: [Elsewhere] = []
        for peer in peers.sorted(by: { $0.id < $1.id }) {
            guard let unread = peer.unreadAtRelay else { continue }
            let atRelay = listed.indices.filter { listed[$0].recipientID == peer.id && listed[$0].place == .atRelay }
            // A mail agent-mail holds back for removal can have reached the relay just before. The
            // relay counts it then, and it is no mail that did not pass through this Mac.
            let heldBack = listed.filter { $0.recipientID == peer.id && $0.place == .removing }.count
            if atRelay.count > unread {
                for index in atRelay.prefix(atRelay.count - unread) {
                    listed[index] = listed[index].moved(to: .unanswered)
                }
            } else if unread > atRelay.count + heldBack, !truncated {
                // With older rows left out, the difference can be mail of this Mac that was not read.
                elsewhere.append(Elsewhere(recipientID: peer.id, recipient: shown("", id: peer.id), recipientAlso: peer.also,
                                           count: unread - atRelay.count - heldBack))
            }
        }
        // A read mail stays listed only while its sender waits for the answer.
        listed.removeAll { $0.place == .unanswered && $0.kind != .request }
        // What the relay still counts as unread and Alexander took back says so until it answers.
        for index in listed.indices where listed[index].place == .atRelay && removing.contains(listed[index].messageID) {
            listed[index] = listed[index].moved(to: .removing)
        }
        mails = listed
        self.elsewhere = elsewhere
        self.truncated = truncated
    }

    /// A group as the window lists it: the newest mail first, so that what just arrived is at the
    /// top and not below everything that has waited for days. The time is the one the row shows
    /// as its age; mail of the same moment stands in the order agent-mail stored it, newest first.
    /// `mails` itself stays in the store's order, oldest first.
    public func mails(in group: QueuedMail.Group) -> [QueuedMail] {
        mails.filter { $0.place.group == group }
            .sorted { ($0.sentAt, $0.number) > ($1.sentAt, $1.number) }
    }

    /// The queue without the removed mail whose time for Undo is over. agent-mail deletes such a
    /// row with its next sweep, which can be later than the moment the time ends.
    public func current(at now: Date) -> MailQueue {
        guard mails.contains(where: { $0.place == .removed && !MailRemoval.canUndo($0, now: now) }) else { return self }
        return MailQueue(mails: mails.filter { $0.place != .removed || MailRemoval.canUndo($0, now: now) },
                         elsewhere: elsewhere, truncated: truncated)
    }

    /// The mail of one inbox: what waits for it and what it sent.
    public func only(_ inboxID: String) -> MailQueue {
        MailQueue(mails: mails.filter { $0.involves(inboxID) },
                  elsewhere: elsewhere.filter { $0.recipientID == inboxID }, truncated: truncated)
    }

    public var isEmpty: Bool { mails.isEmpty && elsewhere.isEmpty }

    public var summary: MailQueueSummary {
        MailQueueSummary(unread: mails(in: .unread).count + elsewhere.reduce(0) { $0 + $1.count },
                         unanswered: mails(in: .unanswered).count,
                         yours: mails(in: .yours).count, truncated: truncated)
    }
}

/// When Alexander pressed **Clear all** in Pigeon's window. What is older is hidden there and not counted on the **Messages**
/// button, and still reaches its agent. One rule for both, because on 2026-12-29 the window was empty beside a 41.
public struct MailCleared: Codable, Equatable, Sendable {
    public let at: Date
    /// Mail that only the relay counts has no time. It is listed again once there is more of it.
    public let elsewhere: [String: Int]

    public init(at: Date = Date(), of queue: MailQueue) {
        self.at = at
        elsewhere = Dictionary(queue.elsewhere.map { ($0.recipientID, $0.count) }, uniquingKeysWith: max)
    }
}

extension MailQueue {
    /// The queue without what was there when it was cleared, or all of it.
    public func since(_ cleared: MailCleared?) -> MailQueue {
        guard let cleared else { return self }
        return MailQueue(mails: mails.filter { $0.sentAt > cleared.at },
                         elsewhere: elsewhere.filter { $0.count > cleared.elsewhere[$0.recipientID] ?? 0 }, truncated: truncated)
    }
}

/// The counts behind the launcher button, kept while the window is closed instead of the mail itself.
public struct MailQueueSummary: Equatable, Sendable {
    public let unread: Int
    public let unanswered: Int
    public let yours: Int
    /// The counts are of the newest mail only, because the store held more than one read takes.
    public let truncated: Bool

    public static let empty = MailQueueSummary(unread: 0, unanswered: 0, yours: 0)

    public init(unread: Int, unanswered: Int, yours: Int, truncated: Bool = false) {
        self.unread = max(0, unread)
        self.unanswered = max(0, unanswered)
        self.yours = max(0, yours)
        self.truncated = truncated
    }

    public var text: String {
        var parts: [String] = []
        if unread > 0 { parts.append("\(unread) not read") }
        if unanswered > 0 { parts.append("\(unanswered) not answered") }
        if yours > 0 { parts.append("\(yours) held for you") }
        let counts = parts.isEmpty ? "no mail on its way" : parts.joined(separator: " · ")
        return truncated ? counts + " · older mail not counted" : counts
    }
}

extension LauncherStatus {
    /// The button counts the mail that no chat has read yet. Mail on its way is no fault, so the
    /// tone stays neutral. A Mac without agent-mail has nothing to show, and a store that is
    /// there and cannot be read is a fault.
    /// - Parameters:
    ///   - unavailable: Why there is no store to read.
    ///   - broken: Why the store that is there could not be read.
    public static func mailQueue(_ summary: MailQueueSummary, unavailable: String? = nil, broken: String? = nil,
                                 testQueue: Bool = false) -> LauncherStatus {
        let suffix = testQueue ? " · test queue" : ""
        if let broken { return LauncherStatus(.bad, broken + suffix) }
        if let unavailable { return LauncherStatus(.off, unavailable + suffix) }
        return LauncherStatus(.neutral, summary.text + suffix, count: summary.unread)
    }
}
