import Darwin
import Foundation
import VitalsCore

/// The mail to web chats that Alexander took back and the relay has not answered for yet, kept
/// in an owner-only file so that a lost link or a restart does not forget the question. The window writes the
/// question there and the link its answer. It holds keys and names, never a mail's text.
public struct MailRetractionStore: Sendable {
    public let url: URL

    public init(url: URL = MailRetractionStore.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/mail-retractions.json")
    }

    /// An absent or unreadable file is an empty list: the rows agent-mail holds back stay held
    /// until Alexander removes them again, which asks the relay anew.
    public func load() -> [MailRetraction] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([MailRetraction].self, from: data)) ?? []
    }

    /// Reads, changes and writes the file while no other program does.
    public func update(_ change: (inout [MailRetraction]) -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = Darwin.open(url.path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var retractions = load()
        let before = retractions
        change(&retractions)
        if retractions != before { try save(retractions) }
    }

    public func save(_ retractions: [MailRetraction]) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(retractions)
        let staging = directory.appendingPathComponent(".\(url.lastPathComponent).pending.\(UUID().uuidString)")
        let descriptor = Darwin.open(staging.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { _ = Darwin.unlink(staging.path) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(staging.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
