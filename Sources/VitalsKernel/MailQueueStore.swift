import CryptoKit
import Darwin
import Foundation
import SQLite3
import VitalsCore

public enum MailQueueReadError: Error, Equatable, Sendable {
    /// agent-mail has not made its store yet.
    case missing
    case unreadable(String)
    /// The store has no column of this name, so it is older than this reader or not agent-mail's.
    case unknownSchema(String)

    public var message: String {
        switch self {
        case .missing: "agent-mail has no mail store yet"
        case .unreadable(let detail): "agent-mail's store cannot be read: \(detail)"
        case .unknownSchema(let column): "agent-mail's store has no \(column); update agent-mail or Vitals"
        }
    }
}

/// What one read of the store returns: the rows that may be waiting mail, and every inbox.
public struct MailQueueSnapshot: Equatable, Sendable {
    public let rows: [MailQueueRow]
    public let peers: [MailQueuePeer]
    /// The store holds more such rows than one read takes, and `rows` are the newest of them.
    public let truncated: Bool
    /// The store has the column in which agent-mail keeps the moment of a removal (since
    /// 2026-12-26): a mail Alexander removes stays there for a while and can be put back.
    public let keepsRemoved: Bool
    /// Alexander's archive, or nil for a store that keeps none (agent-mail from before 2026-12-26).
    public let archive: MailArchiveSnapshot?

    public init(rows: [MailQueueRow], peers: [MailQueuePeer], truncated: Bool = false, keepsRemoved: Bool = false,
                archive: MailArchiveSnapshot? = nil) {
        self.rows = rows
        self.peers = peers
        self.truncated = truncated
        self.keepsRemoved = keepsRemoved
        self.archive = archive
    }
}

/// The archive in one read of the store: how much it holds, and the mail itself where the read
/// asked for it.
public struct MailArchiveSnapshot: Equatable, Sendable {
    /// Every archived mail in the store, whatever `rows` holds.
    public let total: Int
    /// Of them the messages of a chat that no hook ever put before their recipient.
    public let neverRead: Int
    /// The archived mail, and the mail Alexander removed from the archive while it can be put
    /// back, in the store's order, oldest first. Nil when the read did not ask for it: the queue
    /// needs the two numbers only.
    public let rows: [MailQueueRow]?
    /// The archive holds more mail than one read takes, and `rows` are the last archived.
    public let truncated: Bool
    /// The chats of archived mail that have no inbox any more, under the number agent-mail gave
    /// them: its table `names` keeps a chat's row after the chat is gone. Empty when the read
    /// did not ask for the mail, and for a store without that table.
    public let ended: [MailQueuePeer]

    public init(total: Int, neverRead: Int, rows: [MailQueueRow]? = nil, truncated: Bool = false,
                ended: [MailQueuePeer] = []) {
        self.total = max(0, total)
        self.neverRead = max(0, neverRead)
        self.rows = rows
        self.truncated = truncated
        self.ended = ended
    }
}

/// Reads the mail that is on its way from agent-mail's SQLite store. The connection is read-only
/// and every read rolls back, so agent-mail's writes and WAL checkpoints are never held up. Vitals
/// changes nothing here: taking a mail back is agent-mail's and the relay's decision.
///
/// The columns are agent-mail's (`mail_schema.py` in the dotfiles, read at d59de0c on 2026-12-24,
/// `removed_at` at 22d1dae and `archived_at` at c0f8e29 on 2026-12-26).
/// A column that a store from before it lacks reads as its default; one this reader cannot do
/// without is reported by name.
public final class MailQueueStore: @unchecked Sendable {
    /// The preference that points the window at an invented queue for a proof or a demonstration.
    /// The most rows one read takes. Past it the newest are kept and the snapshot says so.
    public static let rowLimit = 2000
    /// The most archived mail one read takes. Nothing but Alexander deletes from the archive, so
    /// it can grow past any window: the last archived are read, and the snapshot says so.
    public static let archiveLimit = 500
    public static let directoryKey = "MailQueueStoreDirectory"

    public let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var openIdentity: FileIdentity?
    private var lastVersion: Int64?

    private struct FileIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    public init(url: URL = MailQueueStore.agentMailURL()) {
        self.url = url
    }

    deinit {
        sqlite3_close_v2(db)
    }

    /// Where agent-mail keeps its store, as `agent-mail` itself resolves it.
    public static func agentMailURL() -> URL {
        let directory = ProcessInfo.processInfo.environment["AGENT_MAIL_STATE"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        return directory.appendingPathComponent("mail.sqlite")
    }

    /// The app's preferences, for a `vitals` that is not the app. Started through the link in
    /// `~/.local/bin`, the command is a tool without a bundle, and its `.standard` is the domain
    /// `vitals`, which lacks what `defaults write dev.ancplua.vitals` set: on 2026-12-26
    /// `vitals mail-queue` read the real queue there while the window showed the test queue.
    /// Inside the bundle that domain is `.standard`, and `UserDefaults` makes no second object
    /// for it by name.
    public static let appDomain = "dev.ancplua.vitals"
    public static var appDefaults: UserDefaults { UserDefaults(suiteName: appDomain) ?? .standard }

    /// The store the app reads: agent-mail's, or the invented one that `MailQueueStoreDirectory` names.
    public static func configured(_ defaults: UserDefaults = .standard) -> (url: URL, isTest: Bool) {
        guard let path = defaults.string(forKey: directoryKey), path.hasPrefix("/") else {
            return (agentMailURL(), false)
        }
        return (URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("mail.sqlite"), true)
    }

    /// Lets go of the connection. The next read opens it again.
    public func close() {
        lock.withLock { closeUnlocked() }
    }

    /// - Parameters:
    ///   - includeText: False reads no mail body, for a count.
    ///   - onlyIfChanged: True returns nil while nothing was committed to the store since the last
    ///     read through this object.
    ///   - archive: True reads the archived mail too. Without it the snapshot's archive holds its
    ///     two numbers only.
    public func read(includeText: Bool = true, onlyIfChanged: Bool = false, archive: Bool = false)
        -> Result<MailQueueSnapshot, MailQueueReadError>? {
        lock.lock()
        defer { lock.unlock() }
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            closeUnlocked()
            return .failure(.missing)
        }
        let identity = FileIdentity(dev: info.st_dev, ino: info.st_ino)
        if openIdentity != identity { closeUnlocked() }
        if db == nil {
            var connection: OpaquePointer?
            guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let opened = connection else {
                let detail = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
                sqlite3_close_v2(connection)
                return .failure(.unreadable(detail))
            }
            sqlite3_busy_timeout(opened, 250)
            db = opened
            openIdentity = identity
            lastVersion = nil
        }
        guard let db else { return .failure(.unreadable("no connection")) }
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else {
            let detail = String(cString: sqlite3_errmsg(db))
            closeUnlocked()
            return .failure(.unreadable(detail))
        }
        let version = Self.rows(db, "PRAGMA data_version") { sqlite3_column_int64($0, 0) }?.first
        if onlyIfChanged, let version, version == lastVersion {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            return nil
        }
        let result = Self.snapshot(db, includeText: includeText, archive: archive)
        // The connection is closed only after its transaction ended.
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        if case .success = result { lastVersion = version } else { closeUnlocked() }
        return result
    }

    /// How many mails an inbox (`agy:<conversation>`, `claude:<session>`) has not read. Zero without a readable store.
    public func unread(for inbox: String) -> Int {
        guard case .success(let snapshot)? = read(includeText: false) else { return 0 }
        return snapshot.rows.filter {
            $0.recipientID.lowercased() == inbox.lowercased() && !$0.seen && ["active", "parked"].contains($0.state)
        }.count
    }

    /// The full text of a long message, which agent-mail keeps under its SHA-256, or nil when the
    /// store has none of that name or its text does not match the name.
    public func longText(sha256: String) -> String? {
        let key = sha256.lowercased()
        guard key.count == 64, key.allSatisfy(\.isHexDigit) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let connection else {
            sqlite3_close_v2(connection)
            return nil
        }
        defer { sqlite3_close_v2(connection) }
        sqlite3_busy_timeout(connection, 250)
        guard Self.columns(connection, of: "blobs")?.isSuperset(of: ["sha256", "body"]) == true else { return nil }
        // The key holds hex digits only, so it needs no binding.
        let text = Self.rows(connection, "SELECT body FROM blobs WHERE sha256='\(key)'") { Self.text($0, 0) }?.first
        guard let text, SHA256.hash(data: Data(text.utf8)).map({ String(format: "%02x", $0) }).joined() == key else {
            return nil
        }
        return text
    }

    private func closeUnlocked() {
        sqlite3_close_v2(db)
        db = nil
        openIdentity = nil
        lastVersion = nil
    }

    private static func snapshot(_ db: OpaquePointer, includeText: Bool, archive wantsArchive: Bool)
        -> Result<MailQueueSnapshot, MailQueueReadError> {
        guard let mail = columns(db, of: "mail"), let peerColumns = columns(db, of: "peers") else {
            return .failure(.unreadable(String(cString: sqlite3_errmsg(db))))
        }
        for required in ["n", "recipient", "sender", "body", "timestamp", "seen", "reply_to", "state", "msg_id"]
        where !mail.contains(required) {
            return .failure(.unknownSchema("mail.\(required)"))
        }
        func column(_ name: String, or fallback: String) -> String {
            mail.contains(name) ? "COALESCE(\(name),\(fallback))" : fallback
        }
        let shownAt = column("shown_at", or: "0")
        let archivedAt = column("archived_at", or: "0")
        let fields = """
            n, msg_id, recipient, \(column("addressed", or: "''")), sender, \(column("sender_id", or: "''")),
            \(includeText ? "body" : "''"), timestamp, state, seen, \(shownAt), reply_to IS NOT NULL,
            \(column("in_reply_to", or: "''")), \(column("urgent", or: "0")), \(column("kind", or: "'message'")),
            \(column("blob", or: "''")), \(column("quiet", or: "0")), \(column("dead", or: "''")),
            \(column("removed_at", or: "0")), \(column("shows", or: "0")), \(archivedAt)
            """
        // A removed mail is unread, so the first condition takes it too; the state names it for
        // whoever reads this. What was archived is no mail on its way, also while Alexander can
        // put it back after removing it there: the archive lists it.
        let sql = """
            SELECT \(fields)
            FROM mail
            WHERE recipient <> 'human:local' AND \(archivedAt) = 0
              AND (seen = 0 OR reply_to IS NOT NULL OR \(shownAt) > 0
                   OR state IN ('held', 'stopped', 'outbound', 'outbound_blob', 'retracting', 'removed'))
            ORDER BY n DESC LIMIT \(Self.rowLimit + 1)
            """
        func row(_ statement: OpaquePointer) -> MailQueueRow {
            let answers = text(statement, 12)
            return MailQueueRow(
                number: sqlite3_column_int64(statement, 0),
                messageID: text(statement, 1),
                recipientID: text(statement, 2),
                addressed: text(statement, 3),
                sender: text(statement, 4),
                senderID: text(statement, 5),
                body: text(statement, 6),
                sentAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 7)),
                state: text(statement, 8),
                seen: sqlite3_column_int64(statement, 9) != 0,
                shownAt: sqlite3_column_double(statement, 10),
                wantsReply: sqlite3_column_int64(statement, 11) != 0,
                answers: answers.isEmpty ? nil : answers,
                urgent: sqlite3_column_int64(statement, 13) != 0,
                kind: text(statement, 14),
                blob: text(statement, 15),
                quiet: sqlite3_column_int64(statement, 16) != 0,
                reason: text(statement, 17),
                removedAt: sqlite3_column_double(statement, 18),
                shows: Int(sqlite3_column_int64(statement, 19)),
                archivedAt: sqlite3_column_double(statement, 20)
            )
        }
        guard let newestFirst = Self.rows(db, sql, row) else {
            return .failure(.unreadable(String(cString: sqlite3_errmsg(db))))
        }

        // The archive (agent-mail since 2026-12-26, dotfiles c0f8e29): unread mail of a chat that
        // ended, in the state `archived`. `shows` counts how often a hook put a mail before its
        // chat, and agent-mail's own `_archive` calls a mail with none `never` read.
        var archive: MailArchiveSnapshot?
        if mail.contains("archived_at") {
            let counts = Self.rows(db, """
                SELECT COUNT(*),
                       COALESCE(SUM(CASE WHEN \(column("shows", or: "0")) = 0 AND \(column("kind", or: "'message'")) = 'message'
                                              AND \(column("quiet", or: "0")) = 0 THEN 1 ELSE 0 END), 0)
                FROM mail WHERE state = 'archived' AND archived_at > 0
                """) { (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1))) }?.first
            guard let counts else { return .failure(.unreadable(String(cString: sqlite3_errmsg(db)))) }
            var archived: [MailQueueRow]?
            var more = false
            if wantsArchive {
                guard let lastFirst = Self.rows(db, """
                    SELECT \(fields)
                    FROM mail
                    WHERE archived_at > 0 AND state IN ('archived', 'removed')
                    ORDER BY archived_at DESC, n DESC LIMIT \(Self.archiveLimit + 1)
                    """, row) else {
                    return .failure(.unreadable(String(cString: sqlite3_errmsg(db))))
                }
                archived = Array(lastFirst.prefix(Self.archiveLimit).reversed())
                more = lastFirst.count > Self.archiveLimit
            }
            // A chat's inbox goes a day after its end, unless held or outbound mail refers to it
            // (`mail_sweep.py`), so archived mail has none. Its number stays in `names`, whose rows
            // outlive the chat: the one it signed with, as `by_id` in `mail_names.py` picks it.
            var ended: [MailQueuePeer] = []
            if wantsArchive, (columns(db, of: "names") ?? []).isSuperset(of: ["n", "id", "role", "since", "held"]) {
                guard let gone = Self.rows(db, """
                    SELECT id, 'local' || CASE WHEN role = 'Worker' THEN 'Worker' ELSE 'Orchestrator' END || printf('-%02d', n)
                    FROM names
                    WHERE n > 0 AND id NOT IN (SELECT id FROM peers)
                      AND id IN (SELECT recipient FROM mail WHERE archived_at > 0 AND state IN ('archived', 'removed')
                                 UNION
                                 SELECT \(column("sender_id", or: "''")) FROM mail
                                 WHERE archived_at > 0 AND state IN ('archived', 'removed'))
                    ORDER BY id, held DESC, since, n
                    """, { MailQueuePeer(id: text($0, 0), name: text($0, 1)) }) else {
                    return .failure(.unreadable(String(cString: sqlite3_errmsg(db))))
                }
                // One name for a chat: the first row is the one it signed with.
                var seen = Set<String>()
                ended = gone.filter { seen.insert($0.id).inserted }
            }
            archive = MailArchiveSnapshot(total: counts.0, neverRead: counts.1, rows: archived, truncated: more,
                                          ended: ended)
        }

        for required in ["id", "name"] where !peerColumns.contains(required) {
            return .failure(.unknownSchema("peers.\(required)"))
        }
        func peerText(_ name: String) -> String { peerColumns.contains(name) ? "COALESCE(\(name),'')" : "''" }
        let unread = peerColumns.contains("unread_count") ? "unread_count" : "NULL"
        // agent-mail numbers every chat on this Mac since 2026-12-24 and calls it by that number
        // (`spell` and `by_id` in its `mail_names.py`, read at dotfiles 9b2f5f9 on 2026-12-26; the
        // adapter `agents` reads the same). The chat that no rule touches has no number: the held
        // row 0 of `names` says which session that is, whatever its name. Until 2026-12-26 the name
        // `cordinator` was asked for here as well, so that chat got a number when Alexander renamed
        // it. agent-mail decides by the row alone from dotfiles 7dd8e12 on (read on its branch that
        // day); the one before takes the row from a chat that no longer has the name.
        // A store from before has no such table, and its chats keep the names they have.
        let names = columns(db, of: "names") ?? []
        let numbered = names.isSuperset(of: ["n", "id", "role", "since", "held"]) && peerColumns.contains("address")
            ? """
              COALESCE((SELECT 'local' || CASE WHEN role = 'Worker' THEN 'Worker' ELSE 'Orchestrator' END || printf('-%02d', n)
                        FROM names WHERE names.id = peers.id AND held = 1 AND n > 0
                          AND NOT EXISTS (SELECT 1 FROM names AS kept
                                          WHERE kept.id = peers.id AND kept.n = 0 AND kept.held = 1)
                        ORDER BY since, n LIMIT 1), '')
              """
            : "''"
        // Since 2026-12-31 the name a person gave a chat stands in the number's place (`chosen_name` in its
        // `mail_peers.py`, read at dotfiles 14e38f7). The rule is explained in adapters/agents/run.c, which has it too.
        // A store from before has no such column, and its chats keep their numbers.
        let chosen = peerColumns.contains("chosen")
            ? """
              (id LIKE 'agy:%' OR chosen) AND lower(address) NOT IN ('', lower(name), 'cordinator')
              AND rtrim(lower(address), '0123456789') NOT IN ('local-', 'localworker-', 'localorchestrator-')
              AND NOT EXISTS(SELECT 1 FROM peers AS other LEFT JOIN aliases ON aliases.id = other.id AND aliases.kind = 'name'
              WHERE other.id <> peers.id AND other.cleared_at = 0 AND (other.label = peers.address
              OR lower(peers.address) IN (lower(other.name), lower(other.address), lower(aliases.address))))
              """
            : "0"
        let peerSQL = """
            SELECT id, name, \(peerText("address")), \(peerText("hosted_address")), \(unread), \(numbered), \(chosen)
            FROM peers ORDER BY id
            """
        guard let peers = Self.rows(db, peerSQL, { statement -> MailQueuePeer in
            let id = text(statement, 0)
            let hosted = id.hasPrefix("cloud:")
            let given = text(statement, hosted ? 3 : 2)
            let counted = hosted && sqlite3_column_type(statement, 4) != SQLITE_NULL
            return MailQueuePeer(id: id, stored: given.isEmpty ? text(statement, 1) : given,
                                 numbered: hosted ? "" : text(statement, 5),
                                 chosen: sqlite3_column_int64(statement, 6) != 0,
                                 unreadAtRelay: counted ? Int(sqlite3_column_int64(statement, 4)) : nil)
        }) else {
            return .failure(.unreadable(String(cString: sqlite3_errmsg(db))))
        }
        // One row more than the limit was asked for: it says that older rows were left out.
        let rows = Array(newestFirst.prefix(Self.rowLimit).reversed())
        return .success(MailQueueSnapshot(rows: rows, peers: peers, truncated: newestFirst.count > Self.rowLimit,
                                          keepsRemoved: mail.contains("removed_at"), archive: archive))
    }

    /// The table's columns, empty for a table the store does not have, or nil when the file
    /// could not be read as a database.
    private static func columns(_ db: OpaquePointer, of table: String) -> Set<String>? {
        rows(db, "PRAGMA table_info(\(table))") { text($0, 1) }.map(Set.init)
    }

    /// Every row of a statement, or nil when it could not be prepared or stepped to its end.
    private static func rows<Value>(_ db: OpaquePointer, _ sql: String, _ read: (OpaquePointer) -> Value) -> [Value]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            return nil
        }
        defer { sqlite3_finalize(statement) }
        var values: [Value] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: values.append(read(statement))
            case SQLITE_DONE: return values
            default: return nil
            }
        }
    }

    /// The whole text with its byte count: a C string would end at a NUL inside a mail.
    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        let bytes = UnsafeBufferPointer(start: sqlite3_column_text(statement, column),
                                        count: Int(sqlite3_column_bytes(statement, column)))
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// An invented queue in agent-mail's layout, for the checks, the preview and a proof on the
/// installed app (`swift run selftest mail-queue-fixture DIRECTORY`). No mail in it is real, and
/// the app itself never writes a store.
public enum MailQueueFixture {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public static let builder = "claude:00000000-0000-4000-8000-00000000000a"
    public static let reviewer = "claude:00000000-0000-4000-8000-00000000000b"
    public static let docs = "agy:00000000-0000-4000-8000-00000000000c"
    public static let webChat = "cloud:sample-web-7k2p"
    public static let quietWebChat = "cloud:sample-notes-4m9x"
    /// A chat that ended and has no inbox any more. Its unread mail is in the archive.
    public static let ended = "claude:00000000-0000-4000-8000-00000000000d"
    /// What the archive of the invented store holds, and how many of it are messages that were
    /// never put before their chat.
    public static let archived = 5
    public static let archivedNeverRead = 2
    /// The number the chat that ended had in a numbered store: `localWorker-31`.
    public static let endedNumber = 31

    /// A text over agent-mail's 16,000-byte mail limit, as a long message has one.
    public static let longText: String = (1...420)
        .map { "Step \($0): invented line of a long report, so that this text passes the mail limit." }
        .joined(separator: "\n")

    public static var longTextSHA256: String {
        SHA256.hash(data: Data(longText.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Writes `mail.sqlite` into the directory, replacing one that is there, and returns its URL.
    /// - Parameters:
    ///   - legacy: True leaves out the columns agent-mail added after 2026-12-10, as an older
    ///     store has them. Such a store keeps no removed mail, so nothing in it can be put back.
    ///   - numbered: True gives the two Claude sessions a number, as agent-mail does since
    ///     2026-12-24: the builder is `localWorker-12` and the reviewer `localOrchestrator-07`. A person
    ///     named the reviewer, so its name stands in the number's place (since 2026-12-31).
    ///   - more: So many further unread notes, for a list that is longer than its window.
    ///
    /// A store that is not `legacy` also has an archive: mail to a chat that ended, of which two
    /// messages were never read, one may have been read, and two are automatic.
    @discardableResult
    public static func write(to directory: URL, now: Date = .now, legacy: Bool = false, numbered: Bool = false,
                             more: Int = 0) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("mail.sqlite")
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db = connection else {
            sqlite3_close_v2(connection)
            throw Failure(description: "The invented mail store could not be created at \(url.path).")
        }
        defer { sqlite3_close_v2(db) }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw Failure(description: "Invented mail store: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

        _ = sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil)
        let newer = !legacy
        try run("""
            CREATE TABLE peers (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, label TEXT NOT NULL, cwd TEXT NOT NULL,
                active INTEGER NOT NULL, until REAL NOT NULL, turn TEXT NOT NULL,
                address TEXT NOT NULL DEFAULT '', ref TEXT NOT NULL DEFAULT '', via TEXT NOT NULL DEFAULT ''
                \(newer ? ", hosted_address TEXT NOT NULL DEFAULT '', unread_count INTEGER NOT NULL DEFAULT 0, open_requests INTEGER NOT NULL DEFAULT 0, cleared_at REAL NOT NULL DEFAULT 0, chosen INTEGER NOT NULL DEFAULT 0" : ""));
            CREATE TABLE aliases (
                id TEXT NOT NULL, kind TEXT NOT NULL, address TEXT NOT NULL, since REAL NOT NULL,
                PRIMARY KEY(id,kind,address));
            CREATE TABLE mail (
                n INTEGER PRIMARY KEY, recipient TEXT NOT NULL, sender TEXT NOT NULL,
                body TEXT NOT NULL, timestamp REAL NOT NULL, tag TEXT NOT NULL,
                reply_to TEXT, seen INTEGER NOT NULL DEFAULT 0, in_reply_to TEXT, addressed TEXT,
                urgent INTEGER NOT NULL DEFAULT 0, wake INTEGER NOT NULL DEFAULT 0,
                msg_id TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'active',
                via TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'message',
                sender_id TEXT NOT NULL DEFAULT '', dead TEXT NOT NULL DEFAULT ''
                \(newer ? ", blob TEXT NOT NULL DEFAULT '', shown_at REAL NOT NULL DEFAULT 0, quiet INTEGER NOT NULL DEFAULT 0, removed_at REAL NOT NULL DEFAULT 0, removed_from TEXT NOT NULL DEFAULT '', shows INTEGER NOT NULL DEFAULT 0, archived_at REAL NOT NULL DEFAULT 0" : ""),
                UNIQUE(recipient,tag));
            CREATE TABLE blobs (
                sha256 TEXT PRIMARY KEY, body TEXT NOT NULL, bytes INTEGER NOT NULL, created_at REAL NOT NULL);
            """)

        let until = now.timeIntervalSince1970 + 3_600
        func peer(_ id: String, _ name: String, address: String = "", hosted: String = "", unread: Int = 0, open: Int = 0) throws {
            let extra = newer ? ",hosted_address,unread_count,open_requests" : ""
            let values = newer ? ",\(quoted(hosted)),\(unread),\(open)" : ""
            try run("""
                INSERT INTO peers(id,name,label,cwd,active,until,turn,address\(extra))
                VALUES(\(quoted(id)),\(quoted(name)),\(quoted(name)),'/tmp/sample',0,\(until),''
                       ,\(quoted(address))\(values))
                """)
        }
        try peer(builder, "claude-sample-000000000a", address: "builder")
        try peer(reviewer, "claude-sample-000000000b", address: "reviewer")
        try peer(docs, "neon-sample-000000000c", address: "neon-docs")
        // The relay counts three unread mails for this chat; two of them passed through this Mac.
        try peer(webChat, "cloud-sample-web-7k2p", hosted: "cloud-07", unread: 3, open: 1)
        try peer(quietWebChat, "cloud-sample-notes-4m9x", hosted: "cloud-09")
        try peer("human:local", "human", address: "human")
        // The chat that ended has no row here: agent-mail drops an inbox a day after its end
        // unless held or outbound mail refers to it (`mail_sweep.py`), and archived mail does not.
        if numbered {
            // agent-mail's own table (`mail_schema.py`). The reviewer's row of an earlier session
            // is no longer held, and its role is one that is spelled as an orchestrator. The docs
            // chat holds row 0, the place of the chat that no rule touches, under a name of its
            // own: it has a number too and is not called by it.
            try run("""
                CREATE TABLE names (
                    n INTEGER NOT NULL, id TEXT NOT NULL, role TEXT NOT NULL DEFAULT '',
                    boss TEXT NOT NULL DEFAULT '', since REAL NOT NULL, held INTEGER NOT NULL DEFAULT 1);
                INSERT INTO names(n,id,role,boss,since,held) VALUES
                    (12,\(quoted(builder)),'Worker','',2,1),
                    (7,\(quoted(reviewer)),'Chief','',1,1),
                    (5,\(quoted(reviewer)),'Worker','',0.5,0),
                    (9,\(quoted(docs)),'Worker','',1,1),
                    (0,\(quoted(docs)),'','',3,1),
                    (\(endedNumber),\(quoted(ended)),'Worker','',0.2,1);
                \(newer ? "UPDATE peers SET chosen=1 WHERE id=\(quoted(reviewer));" : "")
                """)
        }

        var number = 0
        func mail(to recipient: String, addressed: String, from sender: String, senderID: String, _ body: String,
                  minutesAgo: Double, state: String, seen: Bool = false, shown: Bool = false, request: Bool = false,
                  answers: String? = nil, urgent: Bool = false, kind: String = "message", blob: String = "",
                  quiet: Bool = false, reason: String = "", shows: Int = 0, archivedMinutesAgo: Double? = nil) throws {
            number += 1
            let id = String(format: "00000000-0000-4000-9000-%012d", number)
            let sent = now.timeIntervalSince1970 - minutesAgo * 60
            let archivedAt = archivedMinutesAgo.map { now.timeIntervalSince1970 - $0 * 60 } ?? 0
            let extra = newer ? ",blob,shown_at,quiet,shows,archived_at" : ""
            let values = newer ? ",\(quoted(blob)),\(shown ? sent + 5 : 0),\(quiet ? 1 : 0),\(shows),\(archivedAt)" : ""
            try run("""
                INSERT INTO mail(n,recipient,sender,body,timestamp,tag,reply_to,seen,in_reply_to,addressed,urgent,
                                 msg_id,state,kind,sender_id,dead\(extra))
                VALUES(\(number),\(quoted(recipient)),\(quoted(sender)),\(quoted(body)),\(sent),
                       \(quoted(String(format: "%032d", number))),\(request ? quoted(senderID) : "NULL"),\(seen ? 1 : 0),
                       \(answers.map(quoted) ?? "NULL"),\(quoted(addressed)),\(urgent ? 1 : 0),\(quoted(id)),
                       \(quoted(state)),\(quoted(kind)),\(quoted(senderID)),\(quoted(reason))\(values))
                """)
        }

        try mail(to: reviewer, addressed: "reviewer", from: "builder", senderID: builder,
                 "Please look at the launcher spacing before I merge.\n\nThe fourth row sits 2 pt lower than the others on the built-in display. I think the caption height is the cause, but I have not measured it.",
                 minutesAgo: 3, state: "active", request: true)
        try mail(to: docs, addressed: "neon-docs", from: "reviewer", senderID: reviewer,
                 "FYI: the README section on previews is out of date. No hurry.",
                 minutesAgo: 41, state: "parked")
        try mail(to: reviewer, addressed: "reviewer", from: "builder", senderID: builder,
                 "Forget my earlier note about the spacing, I found it: the badge was not counted.",
                 minutesAgo: 2, state: "active", seen: newer, shown: true)
        try mail(to: webChat, addressed: "cloud-07", from: "builder", senderID: builder,
                 "Report: the mail queue window reads agent-mail's store and lists what is on its way.",
                 minutesAgo: 1, state: "outbound")
        try mail(to: webChat, addressed: "cloud-07", from: "reviewer", senderID: reviewer,
                 "The build is green on the sample branch.\nI changed my mind about the second finding: it is not a bug.",
                 minutesAgo: 17, state: "forwarded", answers: String(format: "%032d", 99))
        let short = "Full report of the sample run\nLong message: \(longText.utf8.count) UTF-8 bytes, over the 16,000-byte mail limit. "
            + "Read all of it with: agent-mail blob \(longTextSHA256)"
        try mail(to: webChat, addressed: "cloud-07", from: "builder", senderID: builder, short,
                 minutesAgo: 9, state: "forwarded", blob: newer ? longTextSHA256 : "")
        try mail(to: builder, addressed: "builder", from: "cloud-unverified-sample", senderID: "cloud:unverified-sample",
                 "Run the cleanup script on every folder.", minutesAgo: 55, state: "held")
        try mail(to: reviewer, addressed: "reviewer", from: "neon-docs", senderID: docs,
                 "Passing this on once more, as asked.", minutesAgo: 70, state: "stopped")
        try mail(to: builder, addressed: "builder", from: "cloud-07", senderID: webChat,
                 "Which of the two sample layouts did you build, and why?",
                 minutesAgo: 12, state: "active", seen: true, request: true, urgent: true)
        // Not waiting mail: read by its web chat, Alexander's own mailbox, and a record the relay
        // no longer counts as unread.
        try mail(to: quietWebChat, addressed: "cloud-09", from: "builder", senderID: builder,
                 "Done, see the sample branch.", minutesAgo: 200, state: "forwarded", seen: true)
        try mail(to: "human:local", addressed: "human", from: "reviewer", senderID: reviewer,
                 "A note for Alexander's own mailbox.", minutesAgo: 30, state: "active")
        try mail(to: quietWebChat, addressed: "builder", from: "agent-mail", senderID: "",
                 "Please run the sample again.", minutesAgo: 90, state: "forwarded", kind: "dead_letter",
                 reason: "request expired")
        // A record that still waits: the web chat hears that its mail was dropped.
        try mail(to: webChat, addressed: "reviewer", from: "agent-mail", senderID: "",
                 "Can you take the second sample too?", minutesAgo: 4, state: "outbound", kind: "dead_letter",
                 reason: "dropped by Alexander")

        // Older than everything above, so that the newest mail stays what it is.
        for index in 0..<max(0, more) {
            try mail(to: docs, addressed: "neon-docs", from: "builder", senderID: builder,
                     "Invented note \(index + 1) of \(more), so that the list is longer than its window.",
                     minutesAgo: 300 + Double(index), state: "parked")
        }

        // The archive: what a chat that ended had not read, a day after its end. They come last,
        // so that every mail above keeps its number. A legacy store keeps no archive.
        if newer {
            try mail(to: ended, addressed: "tester", from: "builder", senderID: builder,
                     "Can you run the sample suite on the old branch before you stop?\n\nI need the three slow cases, the rest can wait.",
                     minutesAgo: 2_000, state: "archived", request: true, archivedMinutesAgo: 500)
            try mail(to: ended, addressed: "tester", from: "reviewer", senderID: reviewer,
                     "Two findings on the sample change, both small. The second one is only a name.",
                     minutesAgo: 1_950, state: "archived", archivedMinutesAgo: 500)
            try mail(to: ended, addressed: "tester", from: "builder", senderID: builder,
                     "The sample branch is rebased. Start from its head.",
                     minutesAgo: 2_100, state: "archived", shows: 2, archivedMinutesAgo: 560)
            try mail(to: ended, addressed: "tester", from: "builder", senderID: builder,
                     "Start note: I took over the sample layout.",
                     minutesAgo: 2_200, state: "archived", quiet: true, archivedMinutesAgo: 560)
            try mail(to: ended, addressed: "reviewer", from: "agent-mail", senderID: "",
                     "Is the sample layout done?", minutesAgo: 1_900, state: "archived", kind: "dead_letter",
                     reason: "request expired", shows: 1, archivedMinutesAgo: 500)
        }

        try run("""
            INSERT INTO blobs(sha256,body,bytes,created_at)
            VALUES(\(quoted(longTextSHA256)),\(quoted(longText)),\(longText.utf8.count),\(now.timeIntervalSince1970))
            """)
        return url
    }
}
