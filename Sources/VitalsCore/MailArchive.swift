import Foundation

/// Alexander's archive: mail that a chat had not read when it ended. agent-mail moves it there a
/// day after the chat's end (state `archived`, dotfiles c0f8e29, 2026-12-26). No chat reads it and
/// nothing deletes from it; Alexander looks after it in the Mail queue window, without agents. So
/// nothing of it is in `MailQueueReport`, which agents and the relay read.
public struct MailArchive: Equatable, Sendable {
    /// The lists of the archive. What a chat never had before it stands first and apart from what
    /// it may have read, and what no chat wrote for another stands apart from both.
    public enum List: String, Sendable, CaseIterable {
        case neverRead, maybeRead, automatic, removed

        public var title: String {
            switch self {
            case .neverRead: "Never read"
            case .maybeRead: "Shown, maybe read"
            case .automatic: "Automatic notes"
            case .removed: QueuedMail.Group.removed.title
            }
        }
    }

    /// How much the archive holds. It is counted in the store, so it is whole where the window
    /// has not read the mail, and where it read only the last archived.
    public struct Count: Equatable, Sendable {
        public let total: Int
        /// Of them the messages of a chat that were never put before their recipient: the list
        /// `neverRead`.
        public let neverRead: Int

        public init(total: Int, neverRead: Int) {
            self.total = max(0, total)
            self.neverRead = min(max(0, neverRead), max(0, total))
        }

        public var text: String {
            guard total > 0 else { return "no mail" }
            let mails = total == 1 ? "1 mail" : "\(total.formatted()) mails"
            return "\(mails) · \(neverRead.formatted()) never read"
        }
    }

    /// In the store's order, oldest first. `mails(in:)` is the order of the window.
    public let mails: [QueuedMail]
    public let count: Count
    /// The archive holds more mail than one read takes: these are the last archived.
    public let truncated: Bool

    public static let empty = MailArchive(mails: [], count: Count(total: 0, neverRead: 0))

    init(mails: [QueuedMail], count: Count, truncated: Bool = false) {
        self.mails = mails
        self.count = count
        self.truncated = truncated
    }

    /// The roster is not asked for a name here, as the queue asks it. The chat of an archived mail
    /// ended, agent-mail dropped its inbox a day later (`mail_sweep.py`, dotfiles 85aec5c,
    /// 2026-12-26), and a chat that lives now can have taken the name: the roster would show that
    /// one. So a name is the store's: the inbox's, else the number agent-mail keeps for a chat
    /// that is gone, else what the sender wrote on the mail.
    /// - Parameters:
    ///   - rows: The archived rows, and those Alexander removed from the archive while agent-mail
    ///     keeps them. Any other row is left out.
    ///   - peers: The store's inboxes, and the chats that are gone under the number they had.
    public init(rows: [MailQueueRow], peers: [MailQueuePeer], count: Count, truncated: Bool = false) {
        let peerByID = Dictionary(peers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        mails = QueuedMail.listed(rows.filter { $0.archivedAt > 0 }, peers: peerByID, currentName: { _ in nil })
            .filter { $0.place == .neverRead || $0.place == .maybeRead || $0.place == .removed }
        self.count = count
        self.truncated = truncated
    }

    public var isEmpty: Bool { mails.isEmpty }

    /// The list a mail stands in. A removed one stands apart while Undo can put it back, and what
    /// no chat wrote for another is automatic whether or not it was shown.
    public static func list(of mail: QueuedMail) -> List {
        if mail.place == .removed { return .removed }
        if mail.automatic { return .automatic }
        return mail.place == .maybeRead ? .maybeRead : .neverRead
    }

    /// A list as the window shows it: what was archived last stands first, as agent-mail's own
    /// `_archive` lists it, and mail of one moment in the order agent-mail stored it, newest first.
    public func mails(in list: List) -> [QueuedMail] {
        mails.filter { Self.list(of: $0) == list }
            .sorted { ($0.archivedAt ?? .distantPast, $0.number) > ($1.archivedAt ?? .distantPast, $1.number) }
    }

    /// The archive without the removed mail whose time for Undo is over.
    public func current(at now: Date) -> MailArchive {
        guard mails.contains(where: { $0.place == .removed && !MailRemoval.canUndo($0, now: now) }) else { return self }
        return MailArchive(mails: mails.filter { $0.place != .removed || MailRemoval.canUndo($0, now: now) },
                           count: count, truncated: truncated)
    }
}
