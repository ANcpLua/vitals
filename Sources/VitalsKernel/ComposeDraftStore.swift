import Darwin
import Foundation
import VitalsCore

/// The one message begun in Message agents, in a file that only its owner can read. It never leaves this Mac,
/// and it is gone once the message is sent or its text is deleted.
public struct ComposeDraftStore: Sendable {
    public let url: URL

    public init(url: URL = ComposeDraftStore.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/message-draft.json")
    }

    /// Nil without a file, and for one that cannot be read: the window then starts empty, as it did before.
    public func load() -> ComposeDraft? {
        guard let data = try? Data(contentsOf: url),
              let draft = try? JSONDecoder().decode(ComposeDraft.self, from: data), !draft.isEmpty else { return nil }
        return draft
    }

    /// A draft without text removes the file.
    public func save(_ draft: ComposeDraft) throws {
        guard !draft.isEmpty else {
            guard Darwin.unlink(url.path) == 0 || errno == ENOENT else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(draft)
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

/// When a key last went to a window of Vitals: an empty file whose modification time is that moment. It holds no
/// key and no text. An installer reads it to wait for a pause before it restarts Vitals (`TypingPause`).
public struct TypingMark: Sendable {
    public let url: URL

    public init(url: URL = TypingMark.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/last-key")
    }

    public var last: Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    public func touch(at time: Date = .now) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(url.path, O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        defer { Darwin.close(descriptor) }
        let seconds = time.timeIntervalSince1970
        let stamp = timespec(tv_sec: Int(seconds.rounded(.down)),
                             tv_nsec: Int((seconds - seconds.rounded(.down)) * 1_000_000_000))
        var times = [stamp, stamp]
        _ = Darwin.futimens(descriptor, &times)
    }
}
