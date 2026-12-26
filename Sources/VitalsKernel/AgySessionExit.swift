import Darwin
import Foundation
import VitalsCore

/// Ends the process of one running Antigravity CLI (`agy`) chat with SIGINT (measured 2026-12-23 on
/// `agy 1.6.3`: 1x SIGINT exits cleanly with status 0; sent up to twice in case the first
/// interrupts a running turn) and produces the shell command that resumes the conversation.
///
/// Of a chat on the shared local CLI server (`daemon/cli-server.json`) it ends the terminal window; the
/// conversation stays on the server. It never signals the server, which has all of its chats in one process.
public enum AgySessionExit {
    public enum Outcome: String, Sendable, Equatable {
        case exited
        case stillRunning = "still running"
        /// No live standalone `agy` process holds this conversation's presence lock, or its window shows another chat.
        case notRunning = "not running"
        /// Only the shared local CLI server is known for the conversation; never killed from one row.
        case sharedServer = "shared server"
    }

    /// One shell line that resumes the Antigravity conversation in its folder.
    public static func resumeCommand(_ session: GeminiSession) -> String {
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let base = session.isSharedServer
            ? "agy --server --resume \(quoted(session.sessionId))"
            : "agy --resume \(quoted(session.sessionId))"
        if let cwd = session.cwd, !cwd.isEmpty {
            return "cd \(quoted(cwd)) && \(base)"
        }
        return base
    }

    /// Sends SIGINT up to twice to the standalone `agy` process holding `presence/<id>.lock`, or to the window of a
    /// chat on the shared server. Whose process it is gets asked again right before.
    public static func end(
        _ session: GeminiSession,
        home: GeminiHome = GeminiHome(),
        agyPIDs: [Int32]? = nil,
        wait: TimeInterval = 5
    ) -> Outcome {
        guard let pid = session.ownPID, pid > 1 else {
            return session.isSharedServer ? .sharedServer : .notRunning
        }
        let server = GeminiSessionStore.liveSharedServer(home: home, agyPIDs: agyPIDs)
        guard server?.pid != pid else { return .sharedServer }
        if session.isSharedServer {
            let running = agyPIDs ?? GeminiSessionStore.runningAgyPIDs()
            let windows = server.map { GeminiSessionStore.windowPIDs(home: home, agyPIDs: running, server: $0.pid) }
            guard windows?[session.sessionId.lowercased()] == pid else { return .notRunning }
        } else {
            let lockURL = home.presenceDirectory.appendingPathComponent("\(session.sessionId).lock")
            let owners = GeminiSessionStore.openLockPIDs(for: [pid], in: home.presenceDirectory)
            guard owners[GeminiSessionStore.canonicalPath(lockURL)] == pid else { return .notRunning }
        }
        for _ in 0..<2 {
            discardLostOutput(pid)
            guard kill(pid, SIGINT) == 0 else { break }
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if !processIsAlive(pid) { return .exited }
                usleep(250_000)
                discardLostOutput(pid)
            }
        }
        return processIsAlive(pid) ? .stillRunning : .exited
    }

    private static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func discardLostOutput(_ pid: Int32) {
        guard let path = GeminiSessionStore.lostTerminalPath(pid) else { return }
        let terminal = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard terminal >= 0 else { return }
        tcflush(terminal, TCOFLUSH)
        close(terminal)
    }
}
