import Darwin
import Foundation
import VitalsCore

/// Ends the process of one running Antigravity CLI (`agy`) chat with SIGINT (measured 2026-12-23 on
/// `agy 1.6.3`: 1x SIGINT exits cleanly with status 0; sent up to twice in case the first
/// interrupts a running turn) and produces the shell command that resumes the conversation.
///
/// Of a chat on the shared local CLI server (`daemon/cli-server.json`) it ends the terminal window. The
/// conversation stays on the server, where mail would wake it, so agent-mail signs it out as well. It never
/// signals the server, which has all of its chats in one process. Only `endAll` stops it, with `agy server stop`.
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

    /// One shell line that resumes the Antigravity conversation in its folder. `--server` fails when no server runs
    /// (`agy help`, 2026-12-27), so after **Close all agy** the line goes without it, and agy's own setting decides.
    public static func resumeCommand(_ session: GeminiSession, serverStopped: Bool = false) -> String {
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let base = session.isSharedServer && !serverStopped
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
        for _ in 0..<2 where processIsAlive(pid) {
            discardLostOutput(pid)
            guard kill(pid, SIGINT) == 0 else { break }
            let deadline = Date().addingTimeInterval(wait)
            while processIsAlive(pid), Date() < deadline {
                usleep(250_000)
                discardLostOutput(pid)
            }
        }
        guard !processIsAlive(pid) else { return .stillRunning }
        return now.isSharedServer ? signOut(session, mail) : .exited
    }

    /// What **Close all agy** did.
    public struct AllOutcome: Sendable, Equatable {
        public enum Server: Sendable, Equatable { case none, stopped, stillRunning }
        public let closed: Int
        public let total: Int
        public let server: Server

        /// Nothing is left of the chats or the server.
        public var isComplete: Bool { closed == total && server != .stillRunning }

        public init(closed: Int, total: Int, server: Server) {
            self.closed = closed
            self.total = total
            self.server = server
        }

        /// What the button says afterwards.
        public var title: String {
            let count = closed == total ? "Closed \(closed)" : "Closed \(closed) of \(total)"
            return switch server {
            case .none: count
            case .stopped: "\(count) · server stopped"
            case .stillRunning: "\(count) · server still runs"
            }
        }
    }

    /// Ends all of these chats, working ones too: first each window, so that none starts the server again, then the
    /// shared server that `daemon/cli-server.json` names. A chat on a server goes on without its window and signed out
    /// of agent-mail, so it counts as closed only when that server is gone. Blocks; call it off the main thread.
    public static func endAll(
        _ sessions: [GeminiSession],
        home: GeminiHome = GeminiHome(),
        agyPIDs: [Int32]? = nil,
        mail: AgentMailClient = AgentMailClient(),
        agy: String? = GeminiUsageClient.resolveExecutable(),
        wait: TimeInterval = 5
    ) -> AllOutcome {
        var open: [(session: GeminiSession, signedOut: Bool)] = []
        for session in sessions {
            let outcome = end(session, home: home, agyPIDs: agyPIDs, mail: mail, wait: wait)
            if outcome == .notRunning || (outcome == .exited && !session.isSharedServer) { continue }
            open.append((session, outcome == .exited))
        }
        let pid = GeminiSessionStore.filedServerPID(home: home, agyPIDs: agyPIDs ?? GeminiSessionStore.runningAgyPIDs())
        let server = pid.map { stopServer($0, agy: agy, wait: wait) } ?? .none
        if server == .stopped {
            // A window that would not end is still there, and so is a chat on another server.
            open.removeAll { session, signedOut in
                session.isSharedServer && session.pid == pid && session.ownPID.map(processIsAlive) != true
                    && (signedOut || signOut(session, mail) == .exited)
            }
        }
        return AllOutcome(closed: sessions.count - open.count, total: sessions.count, server: server)
    }

    private static func stopServer(_ pid: Int32, agy: String?, wait: TimeInterval) -> AllOutcome.Server {
        guard let agy else { return .stillRunning }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: agy)
        process.arguments = ["server", "stop"]
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ANTIGRAVITY_") || $0.key == "ANTIGRAVITY_HOME" }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return .stillRunning }
        // agy itself takes a second or two to start, and the server gets `wait` to go after it.
        let latestAnswer = Date().addingTimeInterval(15)
        while process.isRunning, Date() < latestAnswer { usleep(100_000) }
        if process.isRunning {
            process.terminate()
        } else if process.terminationStatus == 0 {
            let latestEnd = Date().addingTimeInterval(wait)
            while processIsAlive(pid), Date() < latestEnd { usleep(100_000) }
        }
        return processIsAlive(pid) ? .stillRunning : .stopped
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
