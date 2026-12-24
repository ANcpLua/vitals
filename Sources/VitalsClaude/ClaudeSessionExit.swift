import Foundation

/// Ends a running Claude Code session with SIGINT, which it answers by shutting down,
/// and keeps the way back to it.
public enum ClaudeSessionExit {
    public enum Outcome: String, Sendable, Equatable {
        case exited
        case stillRunning = "still running"
        /// The registry holds no such session under this pid, so nothing was signalled.
        case notRunning = "not running"
        /// One of `ProtectedSessions`: nothing was signalled, whoever asked.
        case protected

        public var ended: Bool { self == .exited || self == .notRunning }
    }

    /// One shell line that resumes the session in its folder, under the name it had.
    public static func resumeCommand(_ session: ClaudeSession) -> String {
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "cd \(quoted(session.cwd)) && claude --resume \(quoted(session.sessionId))"
        return session.registryName.map { "\(command) --name \(quoted($0))" } ?? command
    }

    /// A session whose terminal is gone is blocked writing to it and never gets to the
    /// signal, so its unread output is discarded while waiting. SIGINT is sent twice at most.
    public static func end(_ session: ClaudeSession, home: ClaudeHome = ClaudeHome(),
                           wait: TimeInterval = 5, protected: ProtectedSessionStore = .shared) -> Outcome {
        // Asked here and not only where a button is drawn, so that no caller can leave it out, and about the
        // session as it is now, which may have been renamed since the caller read it.
        let kept = protected.current
        if kept.protects(session) { return .protected }
        guard let fresh = ClaudeSessionStore.load(home: home).sessions
            .first(where: { $0.pid == session.pid && $0.sessionId == session.sessionId }) else { return .notRunning }
        if kept.protects(fresh) { return .protected }
        for _ in 0..<2 {
            discardLostOutput(session.pid)
            guard kill(session.pid, SIGINT) == 0 else { break }
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if !ClaudeSessionStore.processIsAlive(session.pid) { return .exited }
                usleep(250_000)
                discardLostOutput(session.pid)
            }
        }
        return ClaudeSessionStore.processIsAlive(session.pid) ? .stillRunning : .exited
    }

    /// Output nobody can read any more; a live terminal is left alone.
    private static func discardLostOutput(_ pid: Int32) {
        guard let path = ClaudeSessionStore.lostTerminal(pid) else { return }
        let terminal = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard terminal >= 0 else { return }
        tcflush(terminal, TCOFLUSH)
        close(terminal)
    }
}
