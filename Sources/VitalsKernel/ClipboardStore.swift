import CryptoKit
import Darwin
import Foundation
import VitalsCore

/// Owner-only, atomically replaced JSON under Application Support. Copied
/// images are PNG files in `clipboard-images/` named by their digest.
public enum ClipboardStore {
    public static func url(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support/Vitals/clipboard.json")
    }

    /// Image folder beside the given clipboard.json, so tests and the app
    /// derive it the same way.
    public static func imagesURL(for clipboard: URL = url()) -> URL {
        clipboard.deletingLastPathComponent().appendingPathComponent("clipboard-images")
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

    public static func load(from url: URL = url()) -> ClipboardHistory {
        (try? read(from: url)) ?? .empty
    }

    /// A missing index starts a history. An unreadable index must be left
    /// intact, including the image files it may still reference.
    public static func read(from url: URL) throws -> ClipboardHistory? {
        guard let data = try readFile(at: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let history = try decoder.decode(ClipboardHistory.self, from: data)
        guard history.imageDigests.allSatisfy(validDigest) else { throw CocoaError(.fileReadCorruptFile) }
        return history
    }

    public static func save(_ history: ClipboardHistory, to url: URL = url()) throws {
        try withLock(for: url) { try write(history, to: url) }
    }

    /// Apply the edit to the latest published history. The same lock covers
    /// PNG creation by the edit, the index rename and removal of evicted PNGs.
    public static func update(at url: URL, removingImage digest: String? = nil,
                              _ mutation: (ClipboardHistory) throws -> ClipboardHistory) throws -> ClipboardHistory {
        try withLock(for: url) {
            let previous = try read(from: url) ?? .empty
            let next = try mutation(previous)
            if next != previous {
                try write(next, to: url)
            }
            if !previous.imageDigests.isSubset(of: next.imageDigests) {
                prune(keeping: next.imageDigests, in: imagesURL(for: url))
            } else if let digest, validDigest(digest), !next.imageDigests.contains(digest) {
                // A failed index write may have already created this PNG.
                let folder = imagesURL(for: url)
                let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                if directory >= 0 {
                    unlinkat(directory, "\(digest).png", 0)
                    close(directory)
                }
            }
            return next
        }
    }

    public static func pruneOrphans(for url: URL) throws {
        try withLock(for: url) {
            guard let history = try read(from: url) else { return }
            prune(keeping: history.imageDigests, in: imagesURL(for: url))
        }
    }

    private static func write(_ history: ClipboardHistory, to url: URL) throws {
        guard history.imageDigests.allSatisfy(validDigest) else { throw CocoaError(.fileWriteInvalidFileName) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try writePrivate(encoder.encode(history), to: url)
    }

    /// The containing directory stays in place while the index is replaced.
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

    private static func readFile(at url: URL, limit: Int? = nil) throws -> Data? {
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

    private static func systemError() -> POSIXError {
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
}
