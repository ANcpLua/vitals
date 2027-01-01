import Foundation

/// The lines at which an agent's log was compacted. What stands behind the last one is what the agent still has in its
/// context, so another agent that is handed the log knows where to read.
public struct LogCompaction: Equatable, Sendable {
    /// The line of the last compaction, counted from 1.
    public private(set) var last: Int?
    /// The one before it.
    public private(set) var previous: Int?
    /// How long the log is. One had 491 MB on 2026-12-31, and nobody should open that as a whole.
    public private(set) var count = 0
    public private(set) var bytes = 0

    /// What **Copy** says below the path of the log.
    public var lines: [String] {
        let length = "length: \(count) lines, \(bytes < 1_000_000 ? "\(bytes / 1_000) KB" : "\(bytes / 1_000_000) MB")"
        guard let last else { return [length, "in their context now: all of it"] }
        var lines = [length, "in their context now: from line \(last)"]
        let start = previous ?? 1
        if start < last { lines.append("before the last compaction: lines \(start) to \(last - 1)") }
        return lines
    }

    /// Reads the log piece by piece: some have more than 100 MB, and Vitals may hold 500 MB in all. Nil when it cannot be
    /// read. Only for a click, never for the scan.
    public static func find(in path: String, piece size: Int = 1 << 20) -> Self? {
        guard let log = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? log.close() }
        var search = Search()
        do {
            while try autoreleasepool(invoking: {
                guard let piece = try log.read(upToCount: size), !piece.isEmpty else { return false }
                search.read(piece)
                return true
            }) {}
        } catch {
            return nil
        }
        return search.found
    }

    /// Goes through a log in pieces that end anywhere.
    private struct Search {
        /// Claude Code and agy write what a line is near its start, and a line can hold a picture of some megabytes.
        private static let beginning = 1_024
        /// Claude Code's line, and agy's. In a text that quotes one, the quotation marks are escaped.
        private static let marks = [Data(#""subtype":"compact_boundary""#.utf8), Data(#""type":"CHECKPOINT""#.utf8)]

        var found = LogCompaction()
        private var line = Data()

        mutating func read(_ piece: Data) {
            found.bytes += piece.count
            piece.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let base = bytes.baseAddress else { return }
                var at = 0
                while at < bytes.count {
                    let newline = memchr(base + at, 10, bytes.count - at).map { UnsafeRawPointer($0) - base }
                    let end = newline ?? bytes.count
                    line.append(contentsOf: bytes[at..<min(end, at + Self.beginning - line.count)])
                    guard newline != nil else { return }
                    found.count += 1
                    if Self.marks.contains(where: { line.range(of: $0) != nil }) {
                        found.previous = found.last
                        found.last = found.count
                    }
                    line.removeAll(keepingCapacity: true)
                    at = end + 1
                }
            }
        }
    }
}
