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
        public let mails: [Mail]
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
    /// Only the groups that hold mail, in the window's order.
    public let groups: [Group]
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
        mailText = "Not printed. The Mail queue window shows it to Alexander, and a chat reads its own mail with agent-mail."
    }
}
