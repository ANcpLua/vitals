import Foundation

/// The mail queue as its window lists it, for an agent that cannot look at the window: the groups
/// in the window's order, each mail with both names of its chats, the words on its row and the
/// sentence that says where it is. `vitals mail-queue` prints it.
///
/// It carries no mail text. The window shows the text to Alexander; whether a command prints
/// other chats' mail is theirs to decide and is not decided here. A chat reads its own mail with
/// agent-mail.
public struct MailQueueReport: Encodable, Equatable, Sendable {
    public struct Chat: Encodable, Equatable, Sendable {
        /// The name agents write to, with `@`. agent-mail's and Vitals' own records carry none.
        public let address: String
        /// Its other name, left out when it has none: its session's name on this Mac, or a web
        /// chat's own.
        public let also: String?
        /// The inbox as agent-mail's store names it, such as `claude:<session>`. Empty for a
        /// sender that is no chat.
        public let inbox: String
    }

    public struct Mail: Encodable, Equatable, Sendable {
        /// agent-mail's message ID. A broadcast has one mail per recipient under the same ID.
        public let id: String
        public let from: Chat
        public let to: Chat
        public let sentAt: Date
        /// As the row shows it: `just now`, `42s ago`, `7m ago`.
        public let age: String
        /// The words on the row, the place first: `at the relay`, `Request`, `urgent`, `long`.
        public let tags: [String]
        /// Where the mail is, in a sentence, as the opened mail says it.
        public let state: String
        /// What one of agent-mail's own records tells its recipient, left out for a chat's mail.
        public let note: String?
        /// Until when Undo in the window, or `agent-mail _queue-restore`, puts a mail back that
        /// Alexander removed. Left out for every other mail.
        public let undoUntil: Date?
    }

    public struct Group: Encodable, Equatable, Sendable {
        /// `unread`, `unanswered`, `yours` or `removed`.
        public let id: String
        /// The heading in the window, without its count.
        public let title: String
        public let count: Int
        /// Newest first, as the window lists them.
        public internal(set) var mails: [Mail]
    }

    /// Mail the relay counts for a web chat that never passed through this Mac.
    public struct Elsewhere: Encodable, Equatable, Sendable {
        public let to: Chat
        public let count: Int
        public let state: String
    }

    /// True for the invented queue that `MailQueueStoreDirectory` names.
    public let testQueue: Bool
    /// The line in the window's header and on the launcher button.
    public let summary: String
    public let unread: Int
    public let unanswered: Int
    public let heldForYou: Int
    /// The store held more mail than one read takes, and older mail is missing here.
    public let olderMailLeftOut: Bool
    /// How many mails `limited()` left out of the groups. Their `count` still holds them.
    public private(set) var mailsLeftOut = 0
    /// Only the groups that hold mail, in the window's order.
    public private(set) var groups: [Group]
    public let atRelayOnly: [Elsewhere]
    /// Why no mail text is here.
    public let mailText: String

    /// - Parameter age: The age of a time as a row shows it, without `ago`.
    public init(_ stored: MailQueue, testQueue: Bool, now: Date, age: (Date, Date) -> String) {
        // As the window lists it: without the removed mail whose time for Undo is over.
        let queue = stored.current(at: now)
        func chat(_ address: String, also: String?, inbox: String) -> Chat {
            Chat(address: address, also: also, inbox: inbox.contains(":") ? inbox : "")
        }
        self.testQueue = testQueue
        let summary = queue.summary
        self.summary = summary.text
        unread = summary.unread
        unanswered = summary.unanswered
        heldForYou = summary.yours
        olderMailLeftOut = queue.truncated
        groups = QueuedMail.Group.allCases.compactMap { group in
            let mails = queue.mails(in: group)
            guard !mails.isEmpty else { return nil }
            return Group(id: group.rawValue, title: group.title, count: mails.count, mails: mails.map { mail in
                let since = age(mail.sentAt, now)
                return Mail(id: mail.messageID,
                            from: chat(mail.sender, also: mail.senderAlso, inbox: mail.senderID),
                            to: chat(mail.recipient, also: mail.recipientAlso, inbox: mail.recipientID),
                            sentAt: mail.sentAt, age: since == "just now" ? since : "\(since) ago",
                            tags: mail.tags, state: mail.place.sentence(recipient: mail.recipient),
                            note: mail.noteWithoutChatText, undoUntil: mail.undoUntil)
            })
        }
        atRelayOnly = queue.elsewhere.map { rest in
            Elsewhere(to: chat(rest.recipient, also: rest.recipientAlso, inbox: rest.recipientID),
                      count: rest.count, state: rest.sentence)
        }
        mailText = "Not printed. The Mail queue window shows it to Alexander, and chats read their own mail with agent-mail."
    }

    /// The report with the `AnswerLimit.rows` mails that have waited longest, over all groups together.
    public func limited() -> MailQueueReport {
        var report = self
        for (index, named) in Self.longestWaiting(groups).enumerated() {
            report.groups[index].mails = Array(groups[index].mails.suffix(named))
            report.mailsLeftOut += groups[index].mails.count - named
        }
        return report
    }

    /// How many mails of each group are among the longest waiting of all. A group lists its newest mail
    /// first, so they are its last.
    static func longestWaiting(_ groups: [Group]) -> [Int] {
        let named = groups.enumerated()
            .flatMap { index, group in group.mails.map { (group: index, sentAt: $0.sentAt) } }
            .sorted { ($0.sentAt, $0.group) < ($1.sentAt, $1.group) }
            .prefix(AnswerLimit.rows)
        return groups.indices.map { index in named.count(where: { $0.group == index }) }
    }
}

/// The report as it leaves the Mac for a web chat, in answer to the relay's call `mail_queue`: the
/// fields the relay passes on, and no others. The relay drops the rest itself (`note`, because a
/// chat can write a reason into it, `inbox`, a session's ID, and `mailText`); what does not leave
/// the Mac cannot be passed on by a relay that forgot to.
///
/// It names at most `AnswerLimit.rows` mails, the ones that have waited longest, over all groups together.
/// The groups keep the window's order and every group its full `count`, so the rest is a number.
public struct MailQueueRelayReport: Encodable, Equatable, Sendable {
    /// The groups a web chat reads: mail that is on its way. A group the window gets later, such as
    /// the mail Alexander removed, stays on the Mac until it is named here.
    public static let groupIDs = ["unread", "unanswered", "yours"]

    public struct Chat: Encodable, Equatable, Sendable {
        public let address: String
        public let also: String?

        init(_ chat: MailQueueReport.Chat) {
            address = chat.address
            also = chat.also
        }
    }

    public struct Mail: Encodable, Equatable, Sendable {
        public let id: String
        public let from: Chat
        public let to: Chat
        public let sentAt: Date
        public let age: String
        public let tags: [String]
        public let state: String
    }

    public struct Group: Encodable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// All mail of the group, also what `mails` leaves out.
        public let count: Int
        /// The longest waiting first, the other way round than in the window.
        public let mails: [Mail]
    }

    public struct Elsewhere: Encodable, Equatable, Sendable {
        public let to: Chat
        public let count: Int
        public let state: String
    }

    public let testQueue: Bool
    public let summary: String
    public let unread: Int
    public let unanswered: Int
    public let heldForYou: Int
    public let olderMailLeftOut: Bool
    public let groups: [Group]
    public let atRelayOnly: [Elsewhere]

    public init(_ report: MailQueueReport) {
        testQueue = report.testQueue
        summary = report.summary
        unread = report.unread
        unanswered = report.unanswered
        heldForYou = report.heldForYou
        olderMailLeftOut = report.olderMailLeftOut
        let passed = report.groups.filter { Self.groupIDs.contains($0.id) }
        groups = zip(passed, MailQueueReport.longestWaiting(passed)).map { group, count in
            let named = group.mails.suffix(count).reversed()
            return Group(id: group.id, title: group.title, count: group.count, mails: named.map { mail in
                Mail(id: mail.id, from: Chat(mail.from), to: Chat(mail.to), sentAt: mail.sentAt, age: mail.age,
                     tags: mail.tags, state: mail.state)
            })
        }
        atRelayOnly = report.atRelayOnly.map { Elsewhere(to: Chat($0.to), count: $0.count, state: $0.state) }
    }

    /// The JSON the relay gets: times as ISO 8601 text, which is what it reads `sentAt` as.
    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
