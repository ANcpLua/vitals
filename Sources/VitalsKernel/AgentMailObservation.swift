import Darwin
import Foundation
import SQLite3
import VitalsCore

public struct MailDatabase: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static var local: Self {
        let directory = ProcessInfo.processInfo.environment["AGENT_MAIL_STATE"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        return Self(url: directory.appendingPathComponent("mail.sqlite"))
    }

    public struct BridgeSignature: Equatable, Sendable {
        public let outbound: [String]
        public let notices: [String]
        public let cancellations: [String]

        static let empty = Self(outbound: [], notices: [], cancellations: [])

        public var isEmpty: Bool {
            outbound.isEmpty && notices.isEmpty && cancellations.isEmpty
        }
    }

    public struct Signature: Sendable {
        public let roster: MailRosterReading
        public let incoming: Set<String>
        public let bridge: BridgeSignature
        let dataVersion: Int64
    }

    // Read a transactionally consistent projection. Exclude lease heartbeats,
    // reconciliation caches and human_peer's renewal of the human registration.
    public func signature(includeInbox: Bool = true, includeBridge: Bool = false) -> Signature? {
        let reader = MailDatabaseReader(url: url)
        defer { reader.close() }
        return reader.signature(includeInbox: includeInbox, includeBridge: includeBridge, allowCachedVersion: false)
    }
}

/// Keeps one read-only SQLite connection and its prepared statements open across
/// WAL updates so frequent agent-mail hook writes avoid repeated open/schema-parse/close
/// churn. Every read rolls back immediately, so WAL checkpoints are never blocked.
public final class MailDatabaseReader: @unchecked Sendable {
    private struct FileIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    private let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var openIdentity: FileIdentity?
    private var openSchemaVersion: Int64?
    private var dataVersionStmt: OpaquePointer?
    private var schemaVersionStmt: OpaquePointer?
    private var peersStmt: OpaquePointer?
    private var incomingStmt: OpaquePointer?
    private var outboundStmt: OpaquePointer?
    private var noticesStmt: OpaquePointer?
    private var cancellationsStmt: OpaquePointer?
    private var bridgePrepared = false
    private var lastDataVersion: Int64?
    private var lastIncludedInbox = false
    private var lastIncludedBridge = false
    private var lastSignature: MailDatabase.Signature?

    public init(url: URL) {
        self.url = url
    }

    deinit {
        closeUnlocked()
    }

    public func close() {
        lock.lock()
        closeUnlocked()
        lock.unlock()
    }

    public func signature(includeInbox: Bool, includeBridge: Bool = false, allowCachedVersion: Bool) -> MailDatabase.Signature? {
        lock.lock()
        defer { lock.unlock() }
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            closeUnlocked()
            return nil
        }
        let identity = FileIdentity(dev: info.st_dev, ino: info.st_ino)
        if openIdentity != identity {
            closeUnlocked()
        }
        for attempt in 0..<2 {
            if db == nil, !openUnlocked(identity: identity) {
                return nil
            }
            guard let db else { return nil }
            guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else {
                closeUnlocked()
                if attempt == 0 { continue }
                return nil
            }
            let outcome = readInTransaction(
                db: db,
                includeInbox: includeInbox,
                includeBridge: includeBridge,
                allowCachedVersion: allowCachedVersion
            )
            _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            switch outcome {
            case let .ok(signature):
                return signature
            case .retry:
                closeUnlocked()
                continue
            case .failed:
                closeUnlocked()
                return nil
            }
        }
        return nil
    }

    private enum ReadOutcome {
        case ok(MailDatabase.Signature)
        case retry
        case failed
    }

    private func readInTransaction(
        db: OpaquePointer,
        includeInbox: Bool,
        includeBridge: Bool,
        allowCachedVersion: Bool
    ) -> ReadOutcome {
        guard let dataVersion = readInt64Pragma(db: db, cached: &dataVersionStmt, sql: "PRAGMA data_version") else {
            return .retry
        }
        if allowCachedVersion,
           let lastSignature,
           lastDataVersion == dataVersion,
           lastIncludedInbox == includeInbox,
           lastIncludedBridge == includeBridge {
            return .ok(lastSignature)
        }
        guard let schemaVersion = readInt64Pragma(db: db, cached: &schemaVersionStmt, sql: "PRAGMA schema_version") else {
            return .retry
        }
        if openSchemaVersion != schemaVersion || peersStmt == nil
            || (includeInbox && incomingStmt == nil)
            || (includeBridge && !bridgePrepared) {
            finalizeQueries()
            guard prepareQueries(db: db, includeInbox: includeInbox, includeBridge: includeBridge) else { return .failed }
            openSchemaVersion = schemaVersion
        }
        guard let peersStmt else { return .failed }
        let peers: [[String]]
        switch stepRows(peersStmt) {
        case let .rows(values): peers = values
        case .schema: return .retry
        case .error: return .retry
        }
        var incomingTags: Set<String> = []
        if includeInbox {
            guard let incomingStmt else { return .failed }
            switch stepFirstColumn(incomingStmt) {
            case let .values(tags): incomingTags = tags
            case .schema: return .retry
            case .error: return .retry
            }
        }
        var bridge = MailDatabase.BridgeSignature.empty
        if includeBridge {
            let outbound: [String]
            if let outboundStmt {
                switch stepOrderedFirstColumn(outboundStmt) {
                case let .values(values): outbound = values
                case .schema: return .retry
                case .error: return .retry
                }
            } else {
                outbound = []
            }
            let notices: [String]
            if let noticesStmt {
                switch stepOrderedFirstColumn(noticesStmt) {
                case let .values(values): notices = values
                case .schema: return .retry
                case .error: return .retry
                }
            } else {
                notices = []
            }
            let cancellations: [String]
            if let cancellationsStmt {
                switch stepOrderedFirstColumn(cancellationsStmt) {
                case let .values(values): cancellations = values
                case .schema: return .retry
                case .error: return .retry
                }
            } else {
                cancellations = []
            }
            bridge = MailDatabase.BridgeSignature(
                outbound: outbound,
                notices: notices,
                cancellations: cancellations
            )
        }
        let signature = MailDatabase.Signature(
            roster: MailRosterReading(peers.map(Self.inbox), now: Date().timeIntervalSince1970, runs: Self.runs),
            incoming: incomingTags,
            bridge: bridge,
            dataVersion: dataVersion
        )
        lastDataVersion = dataVersion
        lastIncludedInbox = includeInbox
        lastIncludedBridge = includeBridge
        lastSignature = signature
        return .ok(signature)
    }

    /// One row of the query in `prepareQueries`.
    private static func inbox(_ row: [String]) -> MailInboxRow {
        func number(_ index: Int) -> Double { Double(row[index]) ?? 0 }
        return MailInboxRow(
            id: row[0], name: row[1], address: row[2], naming: Array(row[3...9]),
            active: number(11) != 0, until: number(12), oneshot: number(13) != 0, lastCall: number(14),
            unreadCount: Int(number(15)), openRequests: Int(number(16)),
            waiter: Double(row[17]).flatMap { Int32(exactly: $0) }, isUntouched: number(10) != 0
        )
    }

    /// As agent-mail asks: a process of somebody else is there too.
    private static func runs(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    private func openUnlocked(identity: FileIdentity) -> Bool {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let opened = connection else {
            sqlite3_close(connection)
            return false
        }
        sqlite3_busy_timeout(opened, 250)
        db = opened
        openIdentity = identity
        return true
    }

    private func prepareQueries(db: OpaquePointer, includeInbox: Bool, includeBridge: Bool) -> Bool {
        var pragma: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(peers)", -1, &pragma, nil) == SQLITE_OK,
              let pragma else { return false }
        defer { sqlite3_finalize(pragma) }
        guard case let .rows(infoRows) = stepRows(pragma) else { return false }
        let columns = Set(infoRows.compactMap { $0.dropFirst().first })
        let tables = existingTables(db: db)
        let waiterPID = tableColumns(db: db, table: "waiters").contains("pid") ? "pid" : "0"
        func column(_ name: String, or missing: String) -> String { columns.contains(name) ? name : missing }
        let named = columns.isSuperset(of: ["address", "ref"])
        // What the names, the roles and a sign-out come from, then what a chat does (`inbox` reads them in this
        // order). The numbers and roles stand in `names`, which also keeps those of every chat and subagent there
        // ever was, so only the rows of the listed inboxes are read, by their index. A NULL would swallow its whole row.
        let hasNames = tables.contains("names")
        // Another orderer stands above the chat: agent-mail's `chain` changes with it.
        let boss = tableColumns(db: db, table: "names").contains("boss") ? "boss" : "''"
        let given = [
            "id", "name", named ? "address" : "''", named ? "ref" : "''", "label", "cwd",
            "ifnull(\(column("via", or: "''")),'')||' '||ifnull(\(column("hosted_address", or: "''")),'')||' '||\(column("chosen", or: "0"))",
            column("signed_out", or: "0"),
            tables.contains("aliases")
                ? "(SELECT group_concat(address,char(10)) FROM aliases WHERE aliases.id=peers.id AND kind='name')" : "''",
            hasNames ? "(SELECT group_concat(ifnull(n,'')||' '||ifnull(role,'')||' '||ifnull(held,'')||' '||ifnull(\(boss),''),char(10) ORDER BY n) FROM names WHERE names.id=peers.id)" : "''",
            hasNames ? "EXISTS(SELECT 1 FROM names WHERE names.id=peers.id AND n=0 AND held=1)" : "0",
        ]
        let does = [
            "active", "until", column("oneshot", or: "0"), column("last_call", or: "0"),
            column("unread_count", or: "0"), column("open_requests", or: "0"),
            tables.contains("waiters") ? "(SELECT \(waiterPID) FROM waiters WHERE waiters.id=peers.id)" : "NULL",
        ]
        let peersSQL = "SELECT " + (given + does).joined(separator: ",") + " FROM peers ORDER BY id"
        guard sqlite3_prepare_v2(db, peersSQL, -1, &peersStmt, nil) == SQLITE_OK else {
            finalizeQueries()
            return false
        }
        if includeInbox {
            let incomingSQL = """
                SELECT tag FROM mail WHERE recipient='human:local' AND (seen=0 OR reply_to IS NOT NULL)
                  AND timestamp>=strftime('%s','now')-86400
                """
            guard sqlite3_prepare_v2(db, incomingSQL, -1, &incomingStmt, nil) == SQLITE_OK else {
                finalizeQueries()
                return false
            }
        }
        if includeBridge {
            if tables.contains("mail") {
                let mailCols = tableColumns(db: db, table: "mail")
                let keyExpr = mailCols.contains("tag")
                    ? "CAST(n AS TEXT) || ':' || COALESCE(tag,'')"
                    : "CAST(n AS TEXT)"
                let outboundSQL: String?
                if mailCols.contains("state") && mailCols.contains("recipient") {
                    // The states agent-mail's `_outbound-list` drains. `outbound_blob` (a long
                    // message's row, since 2026-12-11) was missing here, so such a row woke no
                    // drain and waited for an unrelated hosted call (measured 2026-12-11).
                    outboundSQL = """
                        SELECT \(keyExpr) FROM mail
                        WHERE state IN ('outbound','outbound_blob')
                           OR (recipient LIKE 'cloud:%' AND state IN ('active','parked'))
                        ORDER BY n
                        """
                } else if mailCols.contains("recipient") {
                    outboundSQL = "SELECT \(keyExpr) FROM mail WHERE recipient LIKE 'cloud:%' ORDER BY n"
                } else {
                    outboundSQL = nil
                }
                if let outboundSQL,
                   sqlite3_prepare_v2(db, outboundSQL, -1, &outboundStmt, nil) != SQLITE_OK {
                    finalizeQueries()
                    return false
                }
            }
            if tables.contains("notices") {
                let noticesSQL = "SELECT id FROM notices WHERE synced=0 ORDER BY id"
                guard sqlite3_prepare_v2(db, noticesSQL, -1, &noticesStmt, nil) == SQLITE_OK else {
                    finalizeQueries()
                    return false
                }
            }
            if tables.contains("cancellations") {
                let cancellationsSQL = "SELECT request_id FROM cancellations ORDER BY request_id"
                guard sqlite3_prepare_v2(db, cancellationsSQL, -1, &cancellationsStmt, nil) == SQLITE_OK else {
                    finalizeQueries()
                    return false
                }
            }
            bridgePrepared = true
        }
        return true
    }

    private func existingTables(db: OpaquePointer) -> Set<String> {
        var stmt: OpaquePointer?
        let sql = "SELECT name FROM sqlite_master WHERE type='table' AND name IN "
            + "('mail','notices','cancellations','waiters','aliases','names')"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        guard case let .values(names) = stepFirstColumn(stmt) else { return [] }
        return names
    }

    private func tableColumns(db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        guard case let .rows(rows) = stepRows(stmt) else { return [] }
        return Set(rows.compactMap { $0.dropFirst().first })
    }

    private func readInt64Pragma(db: OpaquePointer, cached: inout OpaquePointer?, sql: String) -> Int64? {
        if cached == nil {
            guard sqlite3_prepare_v2(db, sql, -1, &cached, nil) == SQLITE_OK else {
                cached = nil
                return nil
            }
        }
        guard let stmt = cached else { return nil }
        defer { sqlite3_reset(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    private enum RowsResult {
        case rows([[String]])
        case schema
        case error
    }

    private enum ColumnResult {
        case values(Set<String>)
        case schema
        case error
    }

    private func stepRows(_ statement: OpaquePointer) -> RowsResult {
        defer { sqlite3_reset(statement) }
        let columnCount = Int(sqlite3_column_count(statement))
        var result = [[String]]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return .rows(result)
            case SQLITE_ROW:
                var row = [String]()
                row.reserveCapacity(columnCount)
                for i in 0..<Int32(columnCount) {
                    let bytes = UnsafeBufferPointer(start: sqlite3_column_text(statement, i),
                                                    count: Int(sqlite3_column_bytes(statement, i)))
                    row.append(String(decoding: bytes, as: UTF8.self))
                }
                result.append(row)
            case SQLITE_SCHEMA: return .schema
            default: return .error
            }
        }
    }

    private func stepFirstColumn(_ statement: OpaquePointer) -> ColumnResult {
        defer { sqlite3_reset(statement) }
        var result = Set<String>()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return .values(result)
            case SQLITE_ROW:
                let bytes = UnsafeBufferPointer(start: sqlite3_column_text(statement, 0),
                                                count: Int(sqlite3_column_bytes(statement, 0)))
                result.insert(String(decoding: bytes, as: UTF8.self))
            case SQLITE_SCHEMA: return .schema
            default: return .error
            }
        }
    }

    private enum OrderedColumnResult {
        case values([String])
        case schema
        case error
    }

    private func stepOrderedFirstColumn(_ statement: OpaquePointer) -> OrderedColumnResult {
        defer { sqlite3_reset(statement) }
        var result: [String] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return .values(result)
            case SQLITE_ROW:
                let bytes = UnsafeBufferPointer(start: sqlite3_column_text(statement, 0),
                                                count: Int(sqlite3_column_bytes(statement, 0)))
                result.append(String(decoding: bytes, as: UTF8.self))
            case SQLITE_SCHEMA: return .schema
            default: return .error
            }
        }
    }

    private func finalizeQueries() {
        sqlite3_finalize(peersStmt)
        peersStmt = nil
        sqlite3_finalize(incomingStmt)
        incomingStmt = nil
        sqlite3_finalize(outboundStmt)
        outboundStmt = nil
        sqlite3_finalize(noticesStmt)
        noticesStmt = nil
        sqlite3_finalize(cancellationsStmt)
        cancellationsStmt = nil
        bridgePrepared = false
        openSchemaVersion = nil
    }

    private func closeUnlocked() {
        finalizeQueries()
        sqlite3_finalize(dataVersionStmt)
        dataVersionStmt = nil
        sqlite3_finalize(schemaVersionStmt)
        schemaVersionStmt = nil
        sqlite3_close(db)
        db = nil
        openIdentity = nil
        lastDataVersion = nil
        lastSignature = nil
    }
}

@MainActor
public final class AgentMailObservation {
    private let database: MailDatabase
    private let reader: MailDatabaseReader
    private let includeInbox: Bool
    private let includeBridgeChanges: Bool
    private let coalesce: Duration
    private let apart: Duration
    private let changed: (MailRosterReading.Change?, Bool) -> Void
    private var watches: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: Task<Void, Never>?
    private var expiryTimer: DispatchSourceTimer?
    private var dirty = false
    private var previous: MailDatabase.Signature?
    private var firstInspection = true
    private var lastReading: ContinuousClock.Instant?
    private var running = false

    public init(database: MailDatabase, includeInbox: Bool = true, includeBridgeChanges: Bool = false,
         coalesce: Duration = .milliseconds(60), apart: Duration = ScanPace.mail, changed: @escaping (MailRosterReading.Change?, Bool) -> Void) {
        self.database = database
        self.reader = MailDatabaseReader(url: database.url)
        self.includeInbox = includeInbox
        self.includeBridgeChanges = includeBridgeChanges
        self.coalesce = coalesce
        self.apart = apart
        self.changed = changed
    }

    /// Who works, who rests and who reads mail as of the latest reading; nil before the first one.
    public var states: [MailInboxState]? { previous?.roster.states }

    public func start() {
        firstInspection = true
        lastReading = nil
        running = true
        schedule()
    }

    public func stop() {
        running = false
        cancelExpiry()
        pending?.cancel()
        pending = nil
        watches.values.forEach { $0.cancel() }
        watches.removeAll()
        previous = nil
        let reader = self.reader
        Task.detached(priority: .utility) { reader.close() }
    }

    private func schedule() {
        guard running else { return }
        dirty = true
        guard pending == nil else { return }
        pending = Task { [weak self] in
            guard let self else { return }
            repeat {
                // One coalescing delay per burst, with a bounded first response. What changes during the wait belongs
                // to this reading and does not put it off.
                let wait = ScanPace.next(burst: coalesce, apart: apart, sinceLast: lastReading.map { $0.duration(to: .now) })
                try? await Task.sleep(for: wait, tolerance: wait / 10)
                guard !Task.isCancelled else { return }
                dirty = false
                reconcileWatches()
                let now = Date().timeIntervalSince1970
                let expiryDue = previous?.roster.nextExpiry.map { now >= $0 } ?? false
                let allowCached = !firstInspection && previous != nil && !expiryDue
                let snapshot = await Task.detached(priority: .utility) {
                    [reader = self.reader, includeInbox = self.includeInbox, includeBridge = self.includeBridgeChanges] in
                    reader.signature(includeInbox: includeInbox, includeBridge: includeBridge, allowCachedVersion: allowCached)
                }.value
                guard !Task.isCancelled else {
                    let reader = self.reader
                    Task.detached(priority: .utility) { reader.close() }
                    return
                }
                lastReading = .now
                if let snapshot {
                    let roster = snapshot.roster.change(since: previous?.roster)
                    let inbox = includeInbox && (previous == nil || !snapshot.incoming.isSubset(of: previous?.incoming ?? []))
                    // Only wake the relay bridge when outbound rows, unsynced notices, or cancellations
                    // actually appear or change — ignore peers.until lease heartbeats and unrelated writes.
                    let bridgeChanged = includeBridgeChanges && !snapshot.bridge.isEmpty
                        && (previous == nil || snapshot.bridge != previous?.bridge)
                    let expiry = snapshot.roster.nextExpiry
                    if expiry != previous?.roster.nextExpiry || (expiryTimer == nil && expiry != nil) {
                        scheduleExpiry(expiry)
                    }
                    previous = snapshot
                    if roster != nil || inbox || bridgeChanged { changed(roster, inbox || bridgeChanged) }
                } else if firstInspection || (previous != nil && !Self.pathExists(database.url.path)) {
                    cancelExpiry()
                    previous = nil
                    changed(.names, includeInbox)
                }
                firstInspection = false
            } while dirty
            pending = nil
        }
    }

    private func cancelExpiry() {
        expiryTimer?.cancel()
        expiryTimer = nil
    }

    private func scheduleExpiry(_ expiry: TimeInterval?) {
        cancelExpiry()
        guard let expiry else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.running, self.previous?.roster.nextExpiry == expiry else { return }
                self.cancelExpiry()
                self.schedule()
            }
        }
        let delay = max(0, expiry - Date().timeIntervalSince1970)
        timer.schedule(wallDeadline: .now() + delay)
        expiryTimer = timer
        timer.resume()
    }

    private static func pathExists(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0
    }

    private func reconcileWatches() {
        let file = database.url
        let targetDirectory = file.deletingLastPathComponent()
        var directory = targetDirectory
        while !Self.pathExists(directory.path), directory.path != "/" {
            directory.deleteLastPathComponent()
        }
        // Watch the state directory for file creation/replacement; only watch an
        // ancestor while the state directory itself does not yet exist.
        var wanted: Set<String> = [directory.path, file.path, file.path + "-wal"]
        if directory.path != targetDirectory.path {
            wanted.insert(directory.deletingLastPathComponent().path)
        }
        for (path, source) in watches {
            var current = stat()
            var opened = stat()
            if !wanted.contains(path) || stat(path, &current) != 0 || fstat(Int32(source.handle), &opened) != 0
                || current.st_dev != opened.st_dev || current.st_ino != opened.st_ino {
                if path == file.path {
                    cancelExpiry()
                    previous = nil
                    firstInspection = true
                }
                source.cancel()
                watches.removeValue(forKey: path)
            }
        }
        for path in wanted where watches[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
            // reconcileWatches runs directly before reading signature(), so no
            // registration callback is needed (it would trigger a redundant second read).
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.schedule() }
            }
            source.setCancelHandler { close(fd) }
            watches[path] = source
            source.resume()
        }
    }
}
