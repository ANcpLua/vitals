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
    }

    // Read a transactionally consistent projection. Exclude lease heartbeats,
    // reconciliation caches and human_peer's renewal of the human registration.
    func signature() -> Signature? {
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(connection) }
        guard result == SQLITE_OK, let db = connection else { return nil }
        sqlite3_busy_timeout(db, 250)
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }
        let columns = Set(rows(db, "PRAGMA table_info(peers)")?.compactMap { $0.dropFirst().first } ?? [])
        let address = columns.contains("address") && columns.contains("ref") ? "address,ref," : ""
        guard let peers = rows(db, """
            WITH leases AS (
                SELECT id,name,label,cwd,\(address)until,active AND until>(julianday('now')-2440587.5)*86400 AS live
                FROM peers
            )
            SELECT id,name,label,cwd,\(address)live,CASE WHEN live AND id<>'human:local' THEN until END
            FROM leases ORDER BY id
            """),
              let incoming = rows(db, """
            SELECT tag FROM mail WHERE recipient='human:local' AND (seen=0 OR reply_to IS NOT NULL)
              AND timestamp>=strftime('%s','now')-86400
            """) else { return nil }
        // Renewing a live peer can move the deadline without changing a displayed row.
        let nextExpiry = peers.compactMap { $0.last.flatMap { TimeInterval($0) } }.min()
        return Signature(roster: peers.map { Array($0.dropLast()) },
                         incoming: Set(incoming.compactMap(\.first)), nextExpiry: nextExpiry)
    }

    private func rows(_ db: OpaquePointer, _ sql: String) -> [[String]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var result = [[String]]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(statement)).map { i in
                    let bytes = UnsafeBufferPointer(start: sqlite3_column_text(statement, i),
                                                    count: Int(sqlite3_column_bytes(statement, i)))
                    return String(decoding: bytes, as: UTF8.self)
                })
            default: return nil
            }
        }
    }
}

@MainActor
final class AgentMailObservation {
    private let database: MailDatabase
    private let changed: (Bool, Bool) -> Void
    private var watches: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: Task<Void, Never>?
    private var expiryTimer: DispatchSourceTimer?
    private var dirty = false
    private var previous: MailDatabase.Signature?
    private var firstInspection = true
    private var running = false

    init(database: MailDatabase, changed: @escaping (Bool, Bool) -> Void) {
        self.database = database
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
    }

    private func schedule() {
        guard running else { return }
        dirty = true
        guard pending == nil else { return }
        pending = Task { [weak self] in
            guard let self else { return }
            repeat {
                // One coalescing delay per burst, with a bounded first response.
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                dirty = false
                reconcileWatches()
                let snapshot = await Task.detached(priority: .utility) { [database = self.database] in database.signature() }.value
                guard !Task.isCancelled else { return }
                if let snapshot {
                    let roster = snapshot.roster != previous?.roster
                    let inbox = previous == nil || !snapshot.incoming.isSubset(of: previous?.incoming ?? [])
                    if snapshot.nextExpiry != previous?.nextExpiry || (expiryTimer == nil && snapshot.nextExpiry != nil) {
                        scheduleExpiry(snapshot.nextExpiry)
                    }
                    previous = snapshot
                    if roster || inbox { changed(roster, inbox) }
                } else if firstInspection || (previous != nil && !FileManager.default.fileExists(atPath: database.url.path)) {
                    cancelExpiry()
                    previous = nil
                    changed(true, true)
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

    private func reconcileWatches() {
        let file = database.url
        var directory = file.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.path), directory.path != "/" {
            directory.deleteLastPathComponent()
        }
        // The directory reports creation and atomic replacement. If the state
        // directory itself is absent, walk down as each ancestor appears.
        let wanted = Set([directory.path, directory.deletingLastPathComponent().path, file.path, file.path + "-wal"])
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
            let inspect: @Sendable () -> Void = { [weak self] in
                MainActor.assumeIsolated { self?.schedule() }
            }
            source.setRegistrationHandler(handler: inspect)
            source.setEventHandler(handler: inspect)
            source.setCancelHandler { close(fd) }
            watches[path] = source
            source.resume()
        }
    }
}
