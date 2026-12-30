import Foundation

/// The terminal window of an `agy` chat that hangs on the shared local server.
///
/// The server holds the presence locks of all its chats, so a lock names the server and never the window.
/// The window's own log does name both: "Starting language server process with pid N" at its start, and
/// "Streaming conversation ID" or "Stopping conversation stream" whenever the chat in it changes
/// (read in 1,551 logs of agy 1.6.3 and 1.6.4 on 2026-12-26).
public struct AgyWindow: Sendable {
    public let pid: Int32
    public let log: Log

    public init(pid: Int32, log: Log) {
        self.pid = pid
        self.log = log
    }

    /// Which process is the window of which chat, by conversation ID in lower case. Only what is certain: a chat that
    /// two windows show has none, nor has one whose window writes a log that is not its own alone.
    public static func byConversation(_ windows: [AgyWindow]) -> [String: Int32] {
        Dictionary(grouping: windows.filter { $0.log.conversation != nil }, by: { $0.log.conversation ?? "" })
            .compactMapValues { shown in
                shown.count == 1 && shown[0].log.process == shown[0].pid && !shown[0].log.hasSeveralWriters ? shown[0].pid : nil
            }
    }

    /// The windows in which no chat has begun: agy gives a chat its ID with the first message (its logs, 2026-12-30),
    /// so until then no lock, roster or list of chats knows the window. Only what is certain, as above.
    public static func withoutChat(_ windows: [AgyWindow]) -> [Int32] {
        windows.filter { $0.log.conversation == nil && $0.log.process == $0.pid && !$0.log.hasSeveralWriters }.map(\.pid)
    }

    /// What a window's log has said so far. Takes the log in pieces of whole lines, such as
    /// `I1226 06:18:20.301123     800 conversation_manager.go:2297] Streaming conversation ID`.
    public struct Log: Sendable {
        public private(set) var process: Int32?
        public private(set) var conversation: String?
        /// Windows opened in the same second share one log and write over each other's lines, so the chat named there
        /// can be the other window's, also after that one closed. Then a line begins inside another, as in 35 of the
        /// 1,551 logs.
        public private(set) var hasSeveralWriters = false

        public init() {}

        public mutating func append(_ lines: String) {
            let start = #"[IWEF]\d{4} \d\d:\d\d:\d\d\.\d{6} +\d+ [\w.]+:\d+\] "#
            if lines.range(of: #"[^\n]"# + start, options: .regularExpression) != nil { hasSeveralWriters = true }
            for line in lines.split(separator: "\n") {
                guard let head = line.range(of: "^" + start, options: .regularExpression) else { continue }
                let message = line[head.upperBound...]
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

/// An open `agy` window whose chat has not begun. It has no address yet, so no mail reaches it.
public struct AgyNewWindow: Sendable, Equatable, Identifiable {
    public let pid: Int32
    public let cwd: String
    public let openedAt: Date?
    public var id: Int32 { pid }

    public init(pid: Int32, cwd: String, openedAt: Date?) {
        self.pid = pid
        self.cwd = cwd
        self.openedAt = openedAt
    }
}
