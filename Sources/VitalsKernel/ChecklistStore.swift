import Darwin
import Foundation
import os
import VitalsCore

/// Each list is one private JSON file. Locking its stable parent inode serializes
/// read-modify-write operations even as atomic renames replace individual files.
public struct ChecklistStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else if let path = ProcessInfo.processInfo.environment["VITALS_CHECKLIST_DIR"], !path.isEmpty {
            self.directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            self.directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Vitals/checklists", isDirectory: true)
        }
    }

    public func lists() throws -> [WorkChecklist] {
        try lists { $0 }
    }

    public func summaries(includeFinished: Bool = true, workspace: String? = nil) throws -> [ChecklistSummary] {
        ChecklistSummary.filter(try lists(ChecklistSummary.init),
                                includeFinished: includeFinished, workspace: workspace)
    }

    /// Project each checklist as it is read, so discovery can discard item and
    /// audit histories immediately. Both clients use the same display order.
    private func lists<Value>(_ value: (WorkChecklist) -> Value) throws -> [Value] {
        try withLock(O_SHLOCK) { folder in
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let present = Set(files.filter { $0.pathExtension == "json" }.map { cacheKey($0.deletingPathExtension().lastPathComponent) })
            let prefix = directory.path + "/"
            Self.decoded.withLock { cache in
                for key in cache.keys where key.hasPrefix(prefix) && !present.contains(key) { cache.removeValue(forKey: key) }
            }
            let lists = try files.filter { $0.pathExtension == "json" }.map { file in
                let list = try read(file.deletingPathExtension().lastPathComponent, from: folder)
                return (finished: list.finishedAt != nil, updatedAt: list.updatedAt, id: list.id, value: value(list))
            }
            return lists.sorted { lhs, rhs in
                if lhs.finished != rhs.finished { return !lhs.finished }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.id < rhs.id
            }.map(\.value)
        }
    }

    public func load(_ id: String) throws -> WorkChecklist {
        try withLock(O_SHLOCK) { try read(id, from: $0) }
    }

    public func create(title: String, workspace: String, actor: ChecklistActor) throws -> WorkChecklist {
        let list = try WorkChecklist(title: title, workspace: workspace, actor: actor)
        return try withLock(O_EXLOCK) { folder in
            try write(list, to: folder)
            return list
        }
    }

    public func add(_ text: String, to id: String, forHuman: Bool? = nil, ask: ChecklistAsk = ChecklistAsk(),
                    actor: ChecklistActor) throws -> WorkChecklist {
        try update(id, naming: ask) { try $0.add(text, forHuman: forHuman, ask: ask, open: $1, actor: actor) }
    }

    /// What an item says beside its text; ``WorkChecklist/ask(_:item:open:actor:date:)`` holds the rules.
    public func ask(_ ask: ChecklistAsk, item itemID: String, in id: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id, naming: ask) { try $0.ask(ask, item: itemID, open: $1, actor: actor) }
    }

    public func draft(item itemID: String, doing: String, minutes: Int, in id: String,
                      actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.draft(item: itemID, doing: doing, minutes: minutes, actor: actor) }
    }

    public func ready(item itemID: String, in id: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.ready(item: itemID, actor: actor) }
    }

    public func describe(_ id: String, short: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.describe(short: short, actor: actor) }
    }

    public func assign(item itemID: String, toHuman: Bool, in id: String,
                       actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.assign(item: itemID, toHuman: toHuman, actor: actor) }
    }

    /// Every open item that waits for the person, in the display order of the lists.
    public func waiting() throws -> [ChecklistWaiting] {
        ChecklistBoard.waiting(try lists())
    }

    public func set(_ done: Bool, item itemID: String, in id: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.set(done, item: itemID, actor: actor) }
    }

    public func edit(item itemID: String, text: String, ask: ChecklistAsk = ChecklistAsk(), in id: String,
                     actor: ChecklistActor) throws -> WorkChecklist {
        try update(id, naming: ask) {
            try $0.edit(item: itemID, text: text, actor: actor)
            try $0.ask(ask, item: itemID, open: $1, actor: actor)
        }
    }

    public func remove(item itemID: String, in id: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { _ = try $0.remove(item: itemID, actor: actor) }
    }

    /// The person's removal in the window: the item moves to their folder with every wording it had,
    /// and the list's activity lets its text go. Both happen under the store's lock and from the list
    /// as it stands in the file, so a wording an agent wrote a moment ago is in the folder too. A
    /// removal the list refuses writes no folder, and a list that cannot be written leaves none behind.
    public func remove(item itemID: String, in id: String, actor: ChecklistActor,
                       movingTo archive: ChecklistArchiveWriter,
                       creatorDisplay: String? = nil) throws -> (list: WorkChecklist, folder: URL) {
        try withLock(O_EXLOCK) { folder in
            let list = try read(id, from: folder)
            let date = Date()
            var after = list
            let item = try after.remove(item: itemID, actor: actor, date: date, keepingText: false)
            let saved: URL
            do {
                saved = try archive.save(item: item, from: list, removedBy: actor, at: date,
                                         creatorDisplay: creatorDisplay)
            } catch {
                throw ChecklistArchiveFailure(directory: archive.directory, reason: error.localizedDescription)
            }
            do {
                try write(after, to: folder)
            } catch {
                try? FileManager.default.removeItem(at: saved)
                throw error
            }
            return (after, saved)
        }
    }

    /// A hosted chat's change; ``WorkChecklist/apply(_:actor:kind:date:)`` holds its rules.
    public func apply(_ change: HostedChecklistChange, to id: String, actor: ChecklistActor,
                      kind: (String) -> AgentMailItemKind?) throws -> WorkChecklist {
        let named = if case .ask(_, let ask) = change { ask } else { ChecklistAsk() }
        return try update(id, naming: named) { try $0.apply(change, actor: actor, kind: kind, open: $1) }
    }

    public func finish(_ id: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.finish(actor: actor) }
    }

    public func reopen(_ id: String, actor: ChecklistActor) throws -> WorkChecklist {
        try update(id) { try $0.reopen(actor: actor) }
    }

    /// A registration callback also requests a read. It closes the gap between
    /// the caller's initial snapshot and asynchronous kernel event registration.
    public func observe(on queue: DispatchQueue, _ changed: @escaping @Sendable () -> Void) throws -> DispatchSourceFileSystemObject {
        let fd = try openDirectory()
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: queue
        )
        source.setRegistrationHandler(handler: changed)
        source.setEventHandler(handler: changed)
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        return source
    }

    /// The arrangement lies beside the lists, so that whoever observes them sees a move. Its name has no
    /// extension, because every `.json` here is a list.
    private static let blocksFile = "blocks"

    /// How the open lists are arranged. A file that is missing or can't be read arranges nothing.
    public func blocks() throws -> ChecklistBlocks {
        try withLock(O_SHLOCK) { folder in
            let fd = openat(folder, Self.blocksFile, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return ChecklistBlocks() }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            return (try? JSONDecoder().decode(ChecklistBlocks.self, from: file.readToEnd() ?? Data())) ?? ChecklistBlocks()
        }
    }

    public func save(_ blocks: ChecklistBlocks) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(blocks)
        try withLock(O_EXLOCK) { try write(data, as: Self.blocksFile, to: $0) }
    }

    private func update(_ id: String, mutation: (inout WorkChecklist) throws -> Void) throws -> WorkChecklist {
        try update(id, naming: ChecklistAsk()) { list, _ in try mutation(&list) }
    }

    /// - Parameter mutation: Gets the open items of every list too, read under the same lock, where `ask` names some.
    private func update(_ id: String, naming ask: ChecklistAsk,
                        mutation: (inout WorkChecklist, Set<String>) throws -> Void) throws -> WorkChecklist {
        try withLock(O_EXLOCK) { folder in
            var list = try read(id, from: folder)
            let revision = list.revision
            var open: Set<String> = []
            if ask.namesOthers {
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                let lists = try files.filter { $0.pathExtension == "json" }
                    .map { try read($0.deletingPathExtension().lastPathComponent, from: folder) }
                open = Set(ChecklistBoard.openItems(lists).keys)
            }
            try mutation(&list, open)
            if list.revision != revision { try write(list, to: folder) }
            return list
        }
    }

    private func openDirectory(lock: Int32 = 0) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | lock
        var fd = Darwin.open(directory.path, flags)
        if fd < 0, errno == ENOENT {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            fd = Darwin.open(directory.path, flags)
        }
        guard fd >= 0 else { throw Self.systemError() }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let error = Self.systemError()
            Darwin.close(fd)
            throw error
        }
        guard info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else {
            Darwin.close(fd)
            throw ChecklistError.privateDirectory
        }
        return fd
    }

    private func withLock<T>(_ mode: Int32, body: (Int32) throws -> T) throws -> T {
        let fd = try openDirectory(lock: mode)
        defer { Darwin.close(fd) }
        return try body(fd)
    }

    /// A decoded list and the file it came from. A write replaces the file by an atomic rename,
    /// so the same inode, change time and size mean the same content.
    private struct Decoded: Sendable {
        let inode: UInt64
        let seconds: Int
        let nanoseconds: Int
        let size: Int64
        let list: WorkChecklist

        func isSame(as info: stat) -> Bool {
            inode == UInt64(info.st_ino) && seconds == info.st_mtimespec.tv_sec
                && nanoseconds == info.st_mtimespec.tv_nsec && size == Int64(info.st_size)
        }
    }

    private static func isPrivate(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o777 == 0o600 && info.st_uid == geteuid()
    }

    /// The menu app reads every list on each change in the folder, and so does the hosted-agents
    /// link. With 116 lists and 2 MB of JSON that decoding was most of what the idle app did
    /// (profiled 2026-12-10). Only a file that changed is decoded again.
    private static let decoded = OSAllocatedUnfairLock(initialState: [String: Decoded]())

    /// Test hook: how many files were decoded so far.
    package static let decodes = OSAllocatedUnfairLock(initialState: 0)

    private func cacheKey(_ id: String) -> String { directory.path + "/" + id.lowercased() }

    private func read(_ id: String, from folder: Int32) throws -> WorkChecklist {
        guard let uuid = UUID(uuidString: id) else { throw ChecklistError.invalidID }
        let canonical = uuid.uuidString.lowercased()
        let key = cacheKey(canonical)
        // Every change reads all lists, and opening the files was most of that (2026-12-27). One that stayed the same
        // is not opened.
        var seen = stat()
        if fstatat(folder, canonical + ".json", &seen, AT_SYMLINK_NOFOLLOW) == 0, Self.isPrivate(seen),
           let hit = Self.decoded.withLock({ $0[key] }), hit.isSame(as: seen) {
            return hit.list
        }
        let fd = openat(folder, canonical + ".json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { throw ChecklistError.missingList }
            throw Self.systemError()
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Self.systemError() }
        guard Self.isPrivate(info) else { throw ChecklistError.invalidFile }
        Self.decodes.withLock { $0 += 1 }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let list = try decoder.decode(WorkChecklist.self, from: file.readToEnd() ?? Data())
        guard list.formatVersion == 1, list.id == canonical, list.revision > 0, list.revision < Int.max,
              list.audit.count == min(WorkChecklist.auditLimit, list.revision),
              list.audit.enumerated().allSatisfy({ index, event in
                  event.revision == list.revision - list.audit.count + index + 1
              }) else { throw ChecklistError.invalidFile }
        let entry = Decoded(inode: UInt64(info.st_ino), seconds: info.st_mtimespec.tv_sec,
                            nanoseconds: info.st_mtimespec.tv_nsec, size: Int64(info.st_size), list: list)
        Self.decoded.withLock { $0[key] = entry }
        return list
    }

    private func write(_ list: WorkChecklist, to folder: Int32) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try write(encoder.encode(list), as: list.id + ".json", to: folder)
    }

    private func write(_ data: Data, as name: String, to folder: Int32) throws {
        // The exclusive lock permits one fixed staging name. A process killed
        // mid-write leaves at most one file, which the next writer reclaims.
        let staging = ".pending"
        if unlinkat(folder, staging, 0) != 0, errno != ENOENT { throw Self.systemError() }
        let fd = openat(folder, staging, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.systemError() }
        defer { unlinkat(folder, staging, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard renameat(folder, staging, folder, name) == 0 else { throw Self.systemError() }
    }

    private static func systemError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

/// The item's folder could not be written, so the item stays on its list.
public struct ChecklistArchiveFailure: LocalizedError, Sendable {
    public let directory: URL
    public let reason: String

    public var errorDescription: String? { "Could not save item to \(directory.path): \(reason)" }
}

/// Saves a removed checklist item under `~/Downloads/vitalschecklist` as a folder of its own, with
/// one Markdown file per wording the item had and `removed.md` (``ChecklistArchive``). It makes the
/// folder with `mkdir` without looking first and creates the parent only on `ENOENT`, so an existing
/// folder or file is neither reused nor overwritten: a name that is taken gets `-2`, `-3` and so on.
public struct ChecklistArchiveWriter: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Downloads/vitalschecklist", isDirectory: true)
    }

    /// - Returns: The item's folder.
    @discardableResult
    public func save(
        item: ChecklistItem,
        from list: WorkChecklist,
        removedBy actor: ChecklistActor,
        at date: Date = Date(),
        creatorDisplay: String? = nil
    ) throws -> URL {
        let files = ChecklistArchive.files(
            item: item, in: list, removedBy: actor, at: date, creatorDisplay: creatorDisplay
        )
        var createdDirectory = false
        var suffix = 0
        while suffix <= 1000 {
            let name = ChecklistArchive.folderName(for: item, date: date, suffix: suffix)
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            if Darwin.mkdir(folder.path, 0o700) == 0 {
                do {
                    for file in files { try write(file, into: folder) }
                    return folder
                } catch {
                    // Only what this call made: the folder was new, and so is everything in it.
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
            }
            let code = errno
            if code == ENOENT, !createdDirectory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                createdDirectory = true
                continue
            }
            if code == EEXIST {
                suffix = suffix == 0 ? 2 : suffix + 1
                continue
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(EEXIST))
    }

    private func write(_ file: ChecklistArchive.File, into folder: URL) throws {
        let path = folder.appendingPathComponent(file.name, isDirectory: false).path
        let fd = Darwin.open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: Data(file.content.utf8))
        try handle.synchronize()
        try handle.close()
    }
}
