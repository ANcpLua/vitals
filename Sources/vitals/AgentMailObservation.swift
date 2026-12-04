import Darwin
import Foundation
import SQLite3

struct MailDatabase: Sendable {
    let url: URL

    static var local: Self {
        let directory = ProcessInfo.processInfo.environment["AGENT_MAIL_STATE"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        return Self(url: directory.appendingPathComponent("mail.sqlite"))
    }

    struct Signature: Sendable {
        let roster: [[String]]
        let incoming: Set<String>
        let nextExpiry: TimeInterval?
        let dataVersion: Int64
    }

    // Read a transactionally consistent projection. Exclude lease heartbeats,
    // reconciliation caches and human_peer's renewal of the human registration.
    func signature(includeInbox: Bool = true) -> Signature? {
        let reader = MailDatabaseReader(url: url)
        defer { reader.close() }
        return reader.signature(includeInbox: includeInbox, allowCachedVersion: false)
    }
}

/// Keeps one read-only SQLite connection and its prepared statements open across
/// WAL updates so frequent agent-mail hook writes avoid repeated open/schema-parse/close
/// churn. Every read rolls back immediately, so WAL checkpoints are never blocked.
final class MailDatabaseReader: @unchecked Sendable {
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
    private var lastDataVersion: Int64?
    private var lastIncludedInbox = false
    private var lastSignature: MailDatabase.Signature?

    init(url: URL) {
        self.url = url
    }

    deinit {
        closeUnlocked()
    }

    func close() {
        lock.lock()
        closeUnlocked()
        lock.unlock()
    }

    func signature(includeInbox: Bool, allowCachedVersion: Bool) -> MailDatabase.Signature? {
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
            let outcome = readInTransaction(db: db, includeInbox: includeInbox, allowCachedVersion: allowCachedVersion)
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

    private func readInTransaction(db: OpaquePointer, includeInbox: Bool, allowCachedVersion: Bool) -> ReadOutcome {
        guard let dataVersion = readInt64Pragma(db: db, cached: &dataVersionStmt, sql: "PRAGMA data_version") else {
            return .retry
        }
        if allowCachedVersion,
           let lastSignature,
           lastDataVersion == dataVersion,
           lastIncludedInbox == includeInbox {
            return .ok(lastSignature)
        }
        guard let schemaVersion = readInt64Pragma(db: db, cached: &schemaVersionStmt, sql: "PRAGMA schema_version") else {
            return .retry
        }
        if openSchemaVersion != schemaVersion || peersStmt == nil || (includeInbox && incomingStmt == nil) {
            finalizeQueries()
            guard prepareQueries(db: db, includeInbox: includeInbox) else { return .failed }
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
        // Renewing a live peer can move the deadline without changing a displayed row.
        let nextExpiry = peers.compactMap { $0.last.flatMap { TimeInterval($0) } }.min()
        let signature = MailDatabase.Signature(
            roster: peers.map { Array($0.dropLast()) },
            incoming: incomingTags,
            nextExpiry: nextExpiry,
            dataVersion: dataVersion
        )
        lastDataVersion = dataVersion
        lastIncludedInbox = includeInbox
        lastSignature = signature
        return .ok(signature)
    }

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

    private func prepareQueries(db: OpaquePointer, includeInbox: Bool) -> Bool {
        var pragma: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(peers)", -1, &pragma, nil) == SQLITE_OK,
              let pragma else { return false }
        defer { sqlite3_finalize(pragma) }
        guard case let .rows(infoRows) = stepRows(pragma) else { return false }
        let columns = Set(infoRows.compactMap { $0.dropFirst().first })
        let address = columns.contains("address") && columns.contains("ref") ? "address,ref," : ""
        let peersSQL = """
            WITH leases AS (
                SELECT id,name,label,cwd,\(address)until,active AND until>(julianday('now')-2440587.5)*86400 AS live
                FROM peers
            )
            SELECT id,name,label,cwd,\(address)live,CASE WHEN live AND id<>'human:local' THEN until END
            FROM leases ORDER BY id
            """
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
        return true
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

    private func finalizeQueries() {
        sqlite3_finalize(peersStmt)
        peersStmt = nil
        sqlite3_finalize(incomingStmt)
        incomingStmt = nil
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
final class AgentMailObservation {
    private let database: MailDatabase
    private let reader: MailDatabaseReader
    private let includeInbox: Bool
    private let includeDatabaseChanges: Bool
    private let coalesce: Duration
    private let changed: (Bool, Bool) -> Void
    private var watches: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: Task<Void, Never>?
    private var expiryTimer: DispatchSourceTimer?
    private var dirty = false
    private var previous: MailDatabase.Signature?
    private var firstInspection = true
    private var running = false

    init(database: MailDatabase, includeInbox: Bool = true, includeDatabaseChanges: Bool = false,
         coalesce: Duration = .milliseconds(60), changed: @escaping (Bool, Bool) -> Void) {
        self.database = database
        self.reader = MailDatabaseReader(url: database.url)
        self.includeInbox = includeInbox
        self.includeDatabaseChanges = includeDatabaseChanges
        self.coalesce = coalesce
        self.changed = changed
    }

    func start() {
        firstInspection = true
        running = true
        schedule()
    }

    func stop() {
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
                // One coalescing delay per burst, with a bounded first response.
                try? await Task.sleep(for: coalesce)
                guard !Task.isCancelled else { return }
                dirty = false
                reconcileWatches()
                let now = Date().timeIntervalSince1970
                let expiryDue = previous?.nextExpiry.map { now >= $0 } ?? false
                let allowCached = !firstInspection && previous != nil && !expiryDue
                let snapshot = await Task.detached(priority: .utility) { [reader = self.reader, includeInbox = self.includeInbox] in
                    reader.signature(includeInbox: includeInbox, allowCachedVersion: allowCached)
                }.value
                guard !Task.isCancelled else {
                    let reader = self.reader
                    Task.detached(priority: .utility) { reader.close() }
                    return
                }
                if let snapshot {
                    let roster = snapshot.roster != previous?.roster
                    let inbox = includeInbox && (previous == nil || !snapshot.incoming.isSubset(of: previous?.incoming ?? []))
                    let dbChanged = includeDatabaseChanges && (previous == nil || snapshot.dataVersion != previous?.dataVersion)
                    if snapshot.nextExpiry != previous?.nextExpiry || (expiryTimer == nil && snapshot.nextExpiry != nil) {
                        scheduleExpiry(snapshot.nextExpiry)
                    }
                    previous = snapshot
                    if roster || inbox || dbChanged { changed(roster, inbox || dbChanged) }
                } else if firstInspection || (previous != nil && !Self.pathExists(database.url.path)) {
                    cancelExpiry()
                    previous = nil
                    changed(true, includeInbox)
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
                guard let self, self.running, self.previous?.nextExpiry == expiry else { return }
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
