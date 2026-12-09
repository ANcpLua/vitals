import CryptoKit
import Darwin
import Foundation
import SQLite3
import VitalsCore

/// One change to the stored history. A list of them is one transaction.
public enum ClipboardEdit: Sendable {
    case addText(String, at: Date)
    /// `png` is written to the image folder inside the same transaction.
    case addImage(ClipboardImage, at: Date, png: Data?)
    case remove(ClipboardEntry)
    case clear
}

/// A finished export folder with `clipboard.md` and `images/`.
public struct ClipboardExportResult: Equatable, Sendable {
    public let folder: URL
    public let texts: Int
    public let images: Int

    public var entries: Int { texts + images }
}

public struct ClipboardStoreError: Error, LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? { message }
}

/// Owner-only SQLite database under Application Support. A capture is one
/// small transaction, and the panel reads a page, so neither grows with the
/// history. Copied images are PNG files in `clipboard-images/` named by their
/// digest. Every change holds the directory lock, also against a second
/// Vitals process, and applies the limit stored in the database.
///
/// A `clipboard.json` from before the database is imported on the first
/// change and then removed.
public enum ClipboardStore {
    public static func url(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Vitals/clipboard.sqlite")
    }

    /// The index Vitals wrote before 2026-12-09, beside the database.
    public static func legacyURL(for database: URL = url()) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("clipboard.json")
    }

    /// Image folder beside the given database, so tests and the app derive it
    /// the same way.
    public static func imagesURL(for database: URL = url()) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("clipboard-images")
    }

    public static func exportsURL(for database: URL = url()) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("clipboard-exports")
    }

    public static func imageURL(digest: String, in folder: URL = imagesURL()) -> URL {
        folder.appendingPathComponent("\(digest).png")
    }

    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func validDigest(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // MARK: Reading

    /// Counts and the limit, without loading an entry.
    public static func summary(at url: URL = url()) throws -> ClipboardSummary {
        guard let database = try Database.existing(at: url) else { return .empty }
        return try readSummary(database)
    }

    /// The newest `count` entries that match the query, and how many match in
    /// all. A blank query reads only that page. A search scans the stored
    /// bytes once and builds strings for the matches it returns.
    public static func page(at url: URL = url(), query: String, count: Int,
                            isCancelled: () -> Bool = { false }) throws -> ClipboardPage {
        guard let database = try Database.existing(at: url) else { return .empty }
        try database.execute("BEGIN")
        defer { try? database.execute("COMMIT") }
        let summary = try readSummary(database)
        var entries: [ClipboardEntry] = []
        guard let search = ClipboardSearch(query) else {
            let statement = try database.prepare("SELECT \(columns) FROM entries ORDER BY id DESC LIMIT ?")
            statement.bind(1, max(0, count))
            while try statement.step() { entries.append(decode(statement)) }
            return ClipboardPage(entries: entries, matched: summary.entries, summary: summary)
        }
        let statement = try database.prepare("SELECT \(columns) FROM entries ORDER BY id DESC")
        var matched = 0
        var scanned = 0
        while try statement.step() {
            if scanned % 256 == 0, isCancelled() { throw CancellationError() }
            scanned += 1
            let hit: Bool
            if statement.isNull(2) {
                hit = search.matches(statement.bytes(1))
            } else {
                hit = search.matches(decode(statement))
            }
            guard hit else { continue }
            matched += 1
            if entries.count < count { entries.append(decode(statement)) }
        }
        return ClipboardPage(entries: entries, matched: matched, summary: summary)
    }

    /// The whole history, newest first, or nil before the first change. For
    /// fixtures and checks: the app reads pages.
    public static func read(from url: URL) throws -> ClipboardHistory? {
        guard let database = try Database.existing(at: url) else { return nil }
        let statement = try database.prepare("SELECT \(columns) FROM entries ORDER BY id DESC")
        var entries: [ClipboardEntry] = []
        while try statement.step() { entries.append(decode(statement)) }
        return ClipboardHistory(entries: entries)
    }

    public static func load(from url: URL = url()) -> ClipboardHistory {
        (try? read(from: url)) ?? .empty
    }

    // MARK: Changing

    /// Creates the database, imports a `clipboard.json` from before it and
    /// drops image files no entry references. Run once when the app starts.
    @discardableResult
    public static func prepare(at url: URL = url()) throws -> ClipboardSummary {
        try withLock(for: url) {
            let database = try Database.writable(at: url)
            let summary = try readSummary(database)
            prune(keeping: try imageDigests(database), in: imagesURL(for: url))
            return summary
        }
    }

    /// Applies the edits to the latest stored history in one transaction. The
    /// same lock covers PNG creation, the commit and removal of evicted PNGs.
    @discardableResult
    public static func apply(_ edits: [ClipboardEdit], at url: URL = url()) throws -> ClipboardSummary {
        try withLock(for: url) {
            let database = try Database.writable(at: url)
            let folder = imagesURL(for: url)
            let before = try imageDigests(database)
            var removesImage = false
            try database.transaction {
                let limit = try storedLimit(database)
                for edit in edits {
                    switch edit {
                    case .addText(let text, let date):
                        try add(ClipboardEntry(text: text, capturedAt: date), to: database, limit: limit)
                    case .addImage(let image, let date, let png):
                        guard ClipboardHistory.records(image: image), validDigest(image.digest) else { continue }
                        if let png {
                            guard try writeImage(png, in: folder) == image.digest else {
                                throw ClipboardStoreError(message: "A copied image does not match its digest.")
                            }
                        }
                        try add(ClipboardEntry(text: "", capturedAt: date, image: image), to: database, limit: limit)
                    case .remove(let entry):
                        removesImage = removesImage || entry.image != nil
                        try remove(entry, from: database)
                    case .clear:
                        try database.execute("DELETE FROM entries")
                    }
                }
            }
            let after = try imageDigests(database)
            // A removal also clears a PNG that a failed write left behind.
            if removesImage || !before.isSubset(of: after) { prune(keeping: after, in: folder) }
            return try readSummary(database)
        }
    }

    /// Replaces the stored history as given, without applying a limit. For
    /// fixtures and for restoring a history.
    public static func save(_ history: ClipboardHistory, to url: URL = url()) throws {
        try withLock(for: url) {
            let database = try Database.writable(at: url)
            guard history.imageDigests.allSatisfy(validDigest) else {
                throw ClipboardStoreError(message: "An image entry has no valid digest.")
            }
            try database.transaction {
                try database.execute("DELETE FROM entries")
                for entry in history.entries.reversed() { try insert(entry, into: database) }
            }
        }
    }

    /// Stores the limit for every writer. Entries a lower limit drops are
    /// exported first, in the same transaction: when the export fails, the
    /// limit and the history stay as they were.
    @discardableResult
    public static func setLimit(_ limit: ClipboardLimit, at url: URL = url(), now: Date = Date(),
                                timeZone: TimeZone = .current) throws -> (summary: ClipboardSummary, export: ClipboardExportResult?) {
        try withLock(for: url) {
            let database = try Database.writable(at: url)
            let folder = imagesURL(for: url)
            let before = try imageDigests(database)
            var export: ClipboardExportResult?
            try database.transaction {
                if let max = limit.maxEntries {
                    let overflow = "id <= (SELECT id FROM entries ORDER BY id DESC LIMIT 1 OFFSET \(max))"
                    if try count(database, where: overflow).entries > 0 {
                        export = try writeExport(of: overflow, from: database, images: folder,
                                                 into: exportsURL(for: url), now: now, timeZone: timeZone)
                    }
                }
                let statement = try database.prepare("INSERT INTO meta(key, value) VALUES ('limit', ?) "
                    + "ON CONFLICT(key) DO UPDATE SET value = excluded.value")
                statement.bind(1, limit.rawValue)
                _ = try statement.step()
                try enforceCaps(database, limit: limit)
            }
            let after = try imageDigests(database)
            if !before.isSubset(of: after) { prune(keeping: after, in: folder) }
            return (try readSummary(database), export)
        }
    }

    /// Writes the whole history as Markdown. With `clearing`, the entries are
    /// deleted after the export is complete and under the same lock, so
    /// exactly what was exported goes: a copy that arrives meanwhile waits for
    /// the lock and stays. When the export fails, nothing is deleted.
    @discardableResult
    public static func export(at url: URL = url(), clearing: Bool, now: Date = Date(),
                              timeZone: TimeZone = .current) throws -> (summary: ClipboardSummary, export: ClipboardExportResult) {
        try withLock(for: url) {
            let database = try Database.writable(at: url)
            let folder = imagesURL(for: url)
            var export: ClipboardExportResult?
            try database.transaction {
                export = try writeExport(of: nil, from: database, images: folder,
                                         into: exportsURL(for: url), now: now, timeZone: timeZone)
                if clearing { try database.execute("DELETE FROM entries") }
            }
            guard let export else { throw ClipboardStoreError(message: "The export did not finish.") }
            if clearing { prune(keeping: [], in: folder) }
            return (try readSummary(database), export)
        }
    }

    // MARK: Rules, as ClipboardHistory states them

    private static let columns = "captured_at, text, image_digest, image_width, image_height, image_bytes"

    private static func decode(_ statement: Statement) -> ClipboardEntry {
        let date = Date(timeIntervalSince1970: statement.double(0))
        guard !statement.isNull(2) else { return ClipboardEntry(text: statement.string(1), capturedAt: date) }
        let image = ClipboardImage(digest: statement.string(2), width: statement.int(3),
                                   height: statement.int(4), bytes: statement.int(5))
        return ClipboardEntry(text: "", capturedAt: date, image: image)
    }

    private static func textDigest(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }

    /// An equal text or image moves to the top, then the caps apply.
    private static func add(_ entry: ClipboardEntry, to database: Database, limit: ClipboardLimit) throws {
        guard entry.image != nil || ClipboardHistory.records(text: entry.text) else { return }
        try remove(entry, from: database)
        try insert(entry, into: database)
        try enforceCaps(database, limit: limit)
    }

    private static func insert(_ entry: ClipboardEntry, into database: Database) throws {
        let statement = try database.prepare("INSERT INTO entries(captured_at, text, text_digest, image_digest, "
            + "image_width, image_height, image_bytes) VALUES (?, ?, ?, ?, ?, ?, ?)")
        statement.bind(1, entry.capturedAt.timeIntervalSince1970)
        if let image = entry.image {
            statement.bind(2, "")
            statement.bind(4, image.digest)
            statement.bind(5, image.width)
            statement.bind(6, image.height)
            statement.bind(7, image.bytes)
        } else {
            statement.bind(2, entry.text)
            statement.bind(3, textDigest(entry.text))
        }
        _ = try statement.step()
    }

    private static func remove(_ entry: ClipboardEntry, from database: Database) throws {
        if let image = entry.image {
            let statement = try database.prepare("DELETE FROM entries WHERE image_digest = ?")
            statement.bind(1, image.digest)
            _ = try statement.step()
        } else {
            let statement = try database.prepare("DELETE FROM entries WHERE text_digest = ?")
            statement.bind(1, textDigest(entry.text))
            _ = try statement.step()
        }
    }

    /// Excess images go first, then everything past the entry limit.
    private static func enforceCaps(_ database: Database, limit: ClipboardLimit) throws {
        try database.execute("DELETE FROM entries WHERE image_digest IS NOT NULL AND id NOT IN "
            + "(SELECT id FROM entries WHERE image_digest IS NOT NULL ORDER BY id DESC LIMIT \(ClipboardHistory.imageLimit))")
        if let max = limit.maxEntries {
            try database.execute("DELETE FROM entries WHERE id <= (SELECT id FROM entries ORDER BY id DESC LIMIT 1 OFFSET \(max))")
        }
    }

    private static func storedLimit(_ database: Database) throws -> ClipboardLimit {
        let statement = try database.prepare("SELECT value FROM meta WHERE key = 'limit'")
        return ClipboardLimit(stored: try statement.step() ? statement.int(0) : nil)
    }

    /// Without a condition both counts come from an index, so they cost the
    /// same for a history of any size.
    private static func count(_ database: Database, where condition: String? = nil) throws -> (entries: Int, images: Int) {
        let all = try database.prepare("SELECT count(*) FROM entries" + (condition.map { " WHERE \($0)" } ?? ""))
        let pictures = try database.prepare("SELECT count(*) FROM entries WHERE image_digest IS NOT NULL"
            + (condition.map { " AND \($0)" } ?? ""))
        guard try all.step(), try pictures.step() else { return (0, 0) }
        return (all.int(0), pictures.int(0))
    }

    private static func readSummary(_ database: Database) throws -> ClipboardSummary {
        let counts = try count(database)
        return ClipboardSummary(entries: counts.entries, images: counts.images, limit: try storedLimit(database))
    }

    private static func imageDigests(_ database: Database) throws -> Set<String> {
        let statement = try database.prepare("SELECT image_digest FROM entries WHERE image_digest IS NOT NULL")
        var digests = Set<String>()
        while try statement.step() { digests.insert(statement.string(0)) }
        return digests
    }

    // MARK: Export

    /// Streams the selected rows, newest first, into a new folder. The folder
    /// gets its name only when it is complete, so a named export is whole.
    private static func writeExport(of condition: String?, from database: Database, images: URL, into exports: URL,
                                    now: Date, timeZone: TimeZone) throws -> ClipboardExportResult {
        let counts = try count(database, where: condition)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var template = Array(exports.appendingPathComponent(".partial-XXXXXX").path.utf8CString)
        guard mkdtemp(&template) != nil else { throw systemError() }
        let partial = URL(fileURLWithPath: String(decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self))
        do {
            let pictures = partial.appendingPathComponent(ClipboardMarkdown.imageFolder)
            try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let file = partial.appendingPathComponent(ClipboardMarkdown.fileName)
            let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw systemError() }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var buffer = Data(ClipboardMarkdown.header(exportedAt: now, timeZone: timeZone,
                                                       texts: counts.entries - counts.images, images: counts.images).utf8)
            let statement = try database.prepare("SELECT \(columns) FROM entries"
                + (condition.map { " WHERE \($0)" } ?? "") + " ORDER BY id DESC")
            var number = 0
            while try statement.step() {
                number += 1
                let entry = decode(statement)
                var available = true
                if let image = entry.image {
                    if let data = imageData(digest: image.digest, in: images) {
                        try writePrivate(data, to: pictures.appendingPathComponent("\(image.digest).png"))
                    } else {
                        available = false
                    }
                }
                buffer.append(contentsOf: ClipboardMarkdown.section(entry, number: number, timeZone: timeZone,
                                                                    imageAvailable: available).utf8)
                if buffer.count >= 1 << 16 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: buffer)
            try handle.synchronize()
            try handle.close()
            let name = ClipboardMarkdown.folderName(at: now, timeZone: timeZone)
            var attempt = 1
            while true {
                let folder = exports.appendingPathComponent(attempt == 1 ? name : "\(name)-\(attempt)")
                if renamex_np(partial.path, folder.path, UInt32(RENAME_EXCL)) == 0 {
                    return ClipboardExportResult(folder: folder, texts: counts.entries - counts.images, images: counts.images)
                }
                guard errno == EEXIST, attempt < 100 else { throw systemError() }
                attempt += 1
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    // MARK: Files

    /// The containing directory stays in place while the database changes.
    /// Darwin's open-time flock is released even if the writer is terminated.
    private static func withLock<T>(for url: URL, _ body: () throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_EXLOCK
        var fd = open(directory.path, flags)
        if fd < 0, errno == ENOENT {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            fd = open(directory.path, flags)
        }
        guard fd >= 0 else { throw systemError() }
        defer { close(fd) }
        return try body()
    }

    /// Writes the PNG once and answers its digest. Re-copying the same image
    /// hits the existing file.
    @discardableResult
    public static func writeImage(_ data: Data, in folder: URL = imagesURL()) throws -> String {
        let digest = digest(data)
        let file = imageURL(digest: digest, in: folder)
        // A damaged or incomplete file can be restored from the new copy.
        if (try? readFile(at: file, limit: data.count)) == data { return digest }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try writePrivate(data, to: file)
        return digest
    }

    public static func imageData(digest: String, in folder: URL = imagesURL()) -> Data? {
        guard validDigest(digest),
              let data = try? readFile(at: imageURL(digest: digest, in: folder), limit: ClipboardHistory.imageByteLimit),
              Self.digest(data) == digest else { return nil }
        return data
    }

    fileprivate static func readFile(at url: URL, limit: Int? = nil) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw systemError()
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw systemError() }
        guard info.st_mode & S_IFMT == S_IFREG, limit.map({ info.st_size <= $0 }) ?? true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try handle.readToEnd() ?? Data()
    }

    fileprivate static func systemError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// mkstemp sets 0600 before the first byte is written. Rename publishes
    /// the complete private file in one step.
    private static func writePrivate(_ data: Data, to url: URL) throws {
        let template = url.deletingLastPathComponent().appendingPathComponent(".clipboard-XXXXXX")
        var temporary = Array(template.path.utf8CString)
        let descriptor = mkstemp(&temporary)
        guard descriptor >= 0 else { throw systemError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary, url.path) == 0 else { throw systemError() }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    /// Deletes PNGs no entry references any more. Best effort: a file that
    /// refuses to go is a leftover, not a failure worth surfacing.
    public static func prune(keeping digests: Set<String>, in folder: URL = imagesURL()) {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else { return }
        defer { close(directory) }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".png") {
            let digest = String(name.dropLast(4))
            guard validDigest(digest), !digests.contains(digest) else { continue }
            // unlink does not descend into a similarly named directory.
            unlinkat(directory, name, 0)
        }
    }

    /// Imports the index from before the database through the same rules as a
    /// capture, oldest first, then removes it. An unreadable index stays in
    /// place and fails the change, so nothing is recorded over it.
    fileprivate static func importLegacy(into database: Database, beside url: URL) throws {
        let legacy = legacyURL(for: url)
        guard let data = try readFile(at: legacy) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let history: ClipboardHistory
        do {
            history = try decoder.decode(ClipboardHistory.self, from: data)
        } catch {
            throw ClipboardStoreError(message: "clipboard.json from an earlier Vitals is unreadable and was left in place.")
        }
        guard history.imageDigests.allSatisfy(validDigest) else { throw CocoaError(.fileReadCorruptFile) }
        try database.transaction {
            let limit = try storedLimit(database)
            for entry in history.entries.reversed() { try add(entry, to: database, limit: limit) }
        }
        unlink(legacy.path)
    }
}

/// One connection per operation: nothing stays open between a capture and the
/// next, and a file replaced underneath is read fresh.
private final class Database {
    private static let schemaVersion = 1
    private let handle: OpaquePointer

    private init(path: String) throws {
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE, nil)
        guard status == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close_v2(connection)
            throw ClipboardStoreError(message: "Clipboard database: \(message)")
        }
        handle = connection
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Nil before the first change has created the database.
    static func existing(at url: URL) throws -> Database? {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw ClipboardStore.systemError()
        }
        close(descriptor)
        let database = try Database(path: url.path)
        return try database.version() == 0 ? nil : database
    }

    /// Call under the directory lock. The file is created owner-only before
    /// SQLite sees it, and its journal inherits that mode.
    static func writable(at url: URL) throws -> Database {
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw ClipboardStore.systemError() }
        close(descriptor)
        let database = try Database(path: url.path)
        // Removed entries may hold secrets: overwrite their pages.
        try database.execute("PRAGMA secure_delete = ON")
        let version = try database.version()
        guard version <= schemaVersion else {
            throw ClipboardStoreError(message: "The clipboard database was written by a newer Vitals.")
        }
        if version == 0 {
            // Set before the first table so that a cleared history gives its pages back.
            try database.execute("PRAGMA auto_vacuum = FULL")
            try database.transaction {
                try database.execute("""
                    CREATE TABLE entries (
                        id INTEGER PRIMARY KEY,
                        captured_at REAL NOT NULL,
                        text TEXT NOT NULL,
                        text_digest BLOB,
                        image_digest TEXT,
                        image_width INTEGER,
                        image_height INTEGER,
                        image_bytes INTEGER
                    );
                    CREATE UNIQUE INDEX entries_text ON entries(text_digest);
                    CREATE UNIQUE INDEX entries_image ON entries(image_digest) WHERE image_digest IS NOT NULL;
                    CREATE TABLE meta (key TEXT PRIMARY KEY, value) WITHOUT ROWID;
                    PRAGMA user_version = \(schemaVersion);
                    """)
            }
        }
        try ClipboardStore.importLegacy(into: database, beside: url)
        return database
    }

    private func version() throws -> Int {
        let statement = try prepare("PRAGMA user_version")
        return try statement.step() ? statement.int(0) : 0
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        return Statement(statement, in: self)
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func failure() -> ClipboardStoreError {
        ClipboardStoreError(message: "Clipboard database: \(String(cString: sqlite3_errmsg(handle)))")
    }
}

private final class Statement {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let handle: OpaquePointer
    private let database: Database

    init(_ handle: OpaquePointer, in database: Database) {
        self.handle = handle
        self.database = database
    }

    deinit {
        sqlite3_finalize(handle)
    }

    func bind(_ index: Int32, _ value: Int) {
        sqlite3_bind_int64(handle, index, Int64(value))
    }

    func bind(_ index: Int32, _ value: Double) {
        sqlite3_bind_double(handle, index, value)
    }

    /// Bound with its length, so a NUL inside a copied text survives.
    func bind(_ index: Int32, _ value: String) {
        var copy = value
        copy.withUTF8 { bytes in
            guard let start = bytes.baseAddress, !bytes.isEmpty else {
                sqlite3_bind_text(handle, index, "", 0, Self.transient)
                return
            }
            start.withMemoryRebound(to: CChar.self, capacity: bytes.count) { text in
                _ = sqlite3_bind_text64(handle, index, text, UInt64(bytes.count), Self.transient, UInt8(SQLITE_UTF8))
            }
        }
    }

    func bind(_ index: Int32, _ value: Data) {
        value.withUnsafeBytes { bytes in
            _ = sqlite3_bind_blob64(handle, index, bytes.baseAddress, UInt64(bytes.count), Self.transient)
        }
    }

    /// True while a row is available.
    func step() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw database.failure()
        }
    }

    func isNull(_ column: Int32) -> Bool {
        sqlite3_column_type(handle, column) == SQLITE_NULL
    }

    func int(_ column: Int32) -> Int {
        Int(sqlite3_column_int64(handle, column))
    }

    func double(_ column: Int32) -> Double {
        sqlite3_column_double(handle, column)
    }

    /// The stored bytes, valid until the next step.
    func bytes(_ column: Int32) -> UnsafeBufferPointer<UInt8> {
        let start = sqlite3_column_text(handle, column)
        return UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(handle, column)))
    }

    func string(_ column: Int32) -> String {
        String(decoding: bytes(column), as: UTF8.self)
    }
}
