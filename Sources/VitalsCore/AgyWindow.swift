import Foundation

/// The terminal window of an `agy` chat that hangs on the shared local server.
///
/// The server holds the presence locks of all its chats, so a lock names the server and never the window.
/// The window's own log does name both: "Starting language server process with pid N" at its start, and
/// "Streaming conversation ID" or "Stopping conversation stream" whenever the chat in it changes
/// (read in 1,540 logs of agy 1.6.3 and 1.6.4 on 2026-12-26).
public struct AgyWindow: Sendable {
    public let pid: Int32
    /// The log this process writes to.
    public let logPath: String
    public let log: Log

    public init(pid: Int32, logPath: String, log: Log) {
        self.pid = pid
        self.logPath = logPath
        self.log = log
    }

    /// Which process is the window of which chat, by conversation ID in lower case. Only what is certain: no chat
    /// that two windows show, and nothing from a log that several windows write to.
    public static func byConversation(_ windows: [AgyWindow]) -> [String: Int32] {
        let writers = Dictionary(grouping: windows, by: \.logPath)
        let certain = windows.filter {
            writers[$0.logPath]?.count == 1 && $0.log.process == $0.pid && !$0.log.hasSeveralWriters
        }
        return Dictionary(grouping: certain.filter { $0.log.conversation != nil }, by: { $0.log.conversation ?? "" })
            .compactMapValues { $0.count == 1 ? $0[0].pid : nil }
    }

    /// What a window's log has said so far. Takes the log in pieces of whole lines.
    public struct Log: Sendable {
        public private(set) var process: Int32?
        public private(set) var conversation: String?
        /// Windows opened in the same second share one log and write over each other's lines, so the chat named there
        /// can be the other window's. The times then step back, which they did in 17 of the 1,540 logs.
        public private(set) var hasSeveralWriters = false
        private var last: (day: String, second: Int)?

        public init() {}

        /// Lines look like `I1226 06:18:20.301123     800 conversation_manager.go:2297] Streaming conversation ID`.
        public mutating func append(_ lines: String) {
            for line in lines.split(separator: "\n") {
                let words = line.split(separator: " ", maxSplits: 2)
                guard words.count == 3, words[0].count == 5, let end = line.range(of: "] ") else { continue }
                let clock = words[1].prefix(8).split(separator: ":").compactMap { Int($0) }
                guard clock.count == 3 else { continue }
                let time = (day: String(words[0].dropFirst()), second: clock[0] * 3600 + clock[1] * 60 + clock[2])
                if let last, last.day == time.day, time.second < last.second - 1 { hasSeveralWriters = true }
                last = time
                let message = line[end.upperBound...]
                if message.hasPrefix("Starting language server process with pid ") {
                    process = message.split(separator: " ").last.flatMap { Int32($0) }
                } else if message.hasPrefix("Streaming conversation ") {
                    conversation = message.split(separator: " ").last.flatMap { UUID(uuidString: String($0)) }?
                        .uuidString.lowercased()
                } else if message.hasPrefix("Stopping conversation stream") {
                    conversation = nil
                }
            }
        }
    }
}
