import Darwin
import Foundation
import os
import VitalsCore

/// File-locked JSON persistence for ``TranscriptEntityLedger``.
/// The decoded ledger stays in memory while the file is the one it was read from. A new file, session
/// or title is written at once, a mere change of times at most every five minutes, so repeated scans
/// neither decode nor write.
public final class TranscriptLedgerStore: Sendable {
    public let fileURL: URL

    private struct FileIdentity: Equatable, Sendable {
        let dev: dev_t
        let ino: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int
    }

    private struct Memory: Sendable {
        let file: FileIdentity
        var ledger: TranscriptEntityLedger
        var unsaved = false
    }

    private let memory = OSAllocatedUnfairLock<Memory?>(initialState: nil)
    private static let timesWait = 300
    /// How often the file was decoded, for the checks.
    package let decodings = OSAllocatedUnfairLock(initialState: 0)

    public init(fileURL: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let fileURL {
            self.fileURL = fileURL
        } else if let override = environment["VITALS_TRANSCRIPT_LEDGER"], !override.isEmpty {
            self.fileURL = URL(fileURLWithPath: override)
        } else {
            self.fileURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Vitals/agent-transcripts.json")
        }
    }

    public func load() -> TranscriptEntityLedger {
        (try? withLock(O_SHLOCK) { decode() }) ?? TranscriptEntityLedger()
    }

    /// Applies `body` to the persisted ledger and saves atomically only when the state changed.
    @discardableResult
    public func update<T>(_ body: (inout TranscriptEntityLedger) -> T) -> T {
        do {
            return try withLock(O_EXLOCK) {
                let original = decode()
                var updated = original
                let result = body(&updated)
                if updated != original {
                    let written = identity()
                    if let written, updated.recordsTheSame(as: original),
                       Int(Date().timeIntervalSince1970) - written.seconds < Self.timesWait {
                        let waiting = Memory(file: written, ledger: updated, unsaved: true)
                        memory.withLock { $0 = waiting }
                    } else {
                        try save(updated)
                    }
                }
                return result
            }
        } catch {
            var transient = TranscriptEntityLedger()
            return body(&transient)
        }
    }

    /// Writes times that still wait and lets go of the memory. The next use reads the file again.
    public func release() {
        guard let held = memory.withLock({ $0 }) else { return }
        if held.unsaved {
            try? withLock(O_EXLOCK) { () throws -> Void in if identity() == held.file { try writeAtomically(held.ledger) } }
        }
        memory.withLock { $0 = nil }
    }

    private func save(_ ledger: TranscriptEntityLedger) throws {
        try writeAtomically(ledger)
        let file = identity()
        memory.withLock { $0 = file.map { Memory(file: $0, ledger: ledger) } }
    }

    private func identity() -> FileIdentity? {
        var info = stat()
        guard stat(fileURL.path, &info) == 0 else { return nil }
        return FileIdentity(dev: info.st_dev, ino: info.st_ino, size: info.st_size,
                            seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }

    private func decode() -> TranscriptEntityLedger {
        guard let file = identity() else { return TranscriptEntityLedger() }
        if let held = memory.withLock({ $0 }), held.file == file { return held.ledger }
        guard let data = try? Data(contentsOf: fileURL) else { return TranscriptEntityLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decodings.withLock { $0 += 1 }
        guard let ledger = try? decoder.decode(TranscriptEntityLedger.self, from: data) else { return TranscriptEntityLedger() }
        memory.withLock { $0 = Memory(file: file, ledger: ledger) }
        return ledger
    }

    private func writeAtomically(_ ledger: TranscriptEntityLedger) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(ledger)
        let directory = fileURL.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)")
        try data.write(to: temp, options: .withoutOverwriting)
        _ = chmod(temp.path, 0o600)
        if rename(temp.path, fileURL.path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: temp)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
    }

    private func withLock<T>(_ mode: Int32, _ body: () throws -> T) throws -> T {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | mode)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        return try body()
    }
}
