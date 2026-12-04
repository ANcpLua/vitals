import Darwin
import Foundation
import VitalsCore

/// File-locked JSON persistence for ``TranscriptEntityLedger``.
/// Writes only when the recorded entities actually change so repeated menu scans stay idle on disk.
public struct TranscriptLedgerStore: Sendable {
    public let fileURL: URL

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
                    try writeAtomically(updated)
                }
                return result
            }
        } catch {
            var transient = TranscriptEntityLedger()
            return body(&transient)
        }
    }

    private func decode() -> TranscriptEntityLedger {
        guard let data = try? Data(contentsOf: fileURL) else { return TranscriptEntityLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(TranscriptEntityLedger.self, from: data)) ?? TranscriptEntityLedger()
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
