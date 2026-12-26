import Darwin
import Foundation
import VitalsCore

/// Ends the process of one running Antigravity CLI (`agy`) chat with SIGINT (measured 2026-12-23 on
/// `agy 1.6.3`: 1x SIGINT exits cleanly with status 0; sent up to twice in case the first
/// interrupts a running turn) and produces the shell command that resumes the conversation.
///
/// Of a chat on the shared local CLI server (`daemon/cli-server.json`) it ends the terminal window. The
/// conversation stays on the server, where mail would wake it, so agent-mail signs it out as well. It never
/// signals the server, which has all of its chats in one process.
public enum AgySessionExit {
    public enum Outcome: String, Sendable, Equatable {
        case exited
        case stillRunning = "still running"
        /// No live standalone `agy` process holds this conversation's presence lock, or its window shows another chat.
        case notRunning = "not running"
        /// Only the shared local CLI server is known for the conversation; never killed from one row.
        case sharedServer = "shared server"
        /// The window is closed, but agent-mail did not sign the chat out: mail still wakes it.
        case stillInMail = "still gets mail"

        /// What the button says afterwards.
        public var title: String {
            switch self {
            case .exited, .notRunning: "Exited"
            case .stillRunning: "Still running"
            case .sharedServer: "Not ended"
            case .stillInMail: "Still gets mail"
            }
        }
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

    /// Sends SIGINT up to twice to the process that is this chat's alone: the standalone `agy` holding
    /// `presence/<id>.lock`, or the window of a chat on the shared server. The chats are read again right before, so
    /// what the card showed does not decide. A chat without a window is only signed out of agent-mail.
    public static func end(
        _ session: GeminiSession,
        home: GeminiHome = GeminiHome(),
        agyPIDs: [Int32]? = nil,
        mail: AgentMailClient = AgentMailClient(),
        wait: TimeInterval = 5
    ) -> Outcome {
        let running = agyPIDs ?? GeminiSessionStore.runningAgyPIDs()
        let now = GeminiSessionStore.loadAntigravity(home: home, agyPIDs: running, detachedSharedIDs: [session.sessionId])
            .first { $0.id == session.id }
        guard let now else { return .notRunning }
        if now.isDetached { return signOut(session, mail) }
        guard let pid = session.ownPID, pid > 1, now.ownPID == pid else { return now.isSharedServer ? .sharedServer : .notRunning }
        for _ in 0..<2 {
            discardLostOutput(pid)
            guard kill(pid, SIGINT) == 0 else { break }
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if !processIsAlive(pid) { return now.isSharedServer ? signOut(session, mail) : .exited }
                usleep(250_000)
                discardLostOutput(pid)
            }
        }
        return processIsAlive(pid) ? .stillRunning : now.isSharedServer ? signOut(session, mail) : .exited
    }

    private static func signOut(_ session: GeminiSession, _ mail: AgentMailClient) -> Outcome {
        (try? mail.signOut(agyChat: session.sessionId)) == nil ? .stillInMail : .exited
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
