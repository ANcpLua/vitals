import Darwin
import Foundation
import VitalsCore

/// Ends a running standalone Antigravity CLI (`agy`) session with SIGINT (measured 2026-12-23 on
/// `agy 1.6.3`: 1x SIGINT exits cleanly with status 0; sent up to twice in case the first
/// interrupts a running turn) and produces the shell command that resumes the conversation.
///
/// Refuses to signal the shared local CLI server (`daemon/cli-server.json`), which hosts multiple
/// conversations in one process.
public enum AgySessionExit {
    public enum Outcome: String, Sendable, Equatable {
        case exited
        case stillRunning = "still running"
        /// No live standalone `agy` process holds this conversation's presence lock.
        case notRunning = "not running"
        /// The conversation is owned by the shared local CLI server; never killed from one row.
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

    /// Sends SIGINT up to twice to the standalone `agy` process holding `presence/<id>.lock`.
    public static func end(
        _ session: GeminiSession,
        home: GeminiHome = GeminiHome(),
        wait: TimeInterval = 5
    ) -> Outcome {
        guard session.environment == .antigravity, let pid = session.pid, pid > 1 else {
            return .notRunning
        }
        if session.isSharedServer {
            return .sharedServer
        }
        if let server = GeminiSessionStore.liveSharedServer(home: home), server.pid == pid {
            return .sharedServer
        }
        let lockURL = home.presenceDirectory.appendingPathComponent("\(session.sessionId).lock")
        let lockPath = GeminiSessionStore.canonicalPath(lockURL)
        let owners = GeminiSessionStore.openLockPIDs(for: [pid], in: home.presenceDirectory)
        guard owners[lockPath] == pid else {
            return .notRunning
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
