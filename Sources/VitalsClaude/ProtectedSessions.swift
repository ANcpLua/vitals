import Darwin
import Foundation
import os
import VitalsCore

/// Sessions that no rule of Vitals may touch: not for being idle, not for a cold cache, not for what they
/// cost, and not by a button that means several sessions (Alexander about @cordinator, 2026-12-24).
///
/// A name that begins with `cordinator` or `coordinator` protects a session as long as it has it. For
/// `cordinator` its session ID and its process keep the protection, so a `/rename`, a `/clear` or `--resume`
/// does not end it.
public struct ProtectedSessions: Codable, Equatable, Sendable {
    /// Letters and digits only count.
    private static func begins(_ name: String, with beginnings: [String]) -> Bool {
        let plain = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return beginnings.contains(where: plain.hasPrefix)
    }

    public static func isMarked(_ name: String) -> Bool { begins(name, with: ["cordinator", "coordinator"]) }
    private static func isKept(_ name: String) -> Bool { begins(name, with: ["cordinator"]) }

    private var sessionIDs: Set<String> = []
    /// `pid:start`, so that a PID that is given out again carries nothing over.
    private var processes: Set<String> = []
    /// The mail addresses at the last look at the roster, for when it can't be read.
    private var addresses: Set<String> = []
    /// The kept list could not be read. Then every session counts as protected.
    private var unreadable = false

    private enum CodingKeys: String, CodingKey { case sessionIDs, processes, addresses }

    public init() {}

    static var unknown: ProtectedSessions {
        var all = ProtectedSessions()
        all.unreadable = true
        return all
    }

    private static func process(_ session: ClaudeSession) -> String? {
        session.processStartedAt.map { "\(session.pid):\(Int($0.timeIntervalSince1970))" }
    }

    public func protects(_ session: ClaudeSession) -> Bool {
        unreadable || session.registryName.map(Self.isMarked) == true || sessionIDs.contains(session.sessionId.lowercased())
            || Self.process(session).map(processes.contains) == true
    }

    public func protects(_ peer: AgentMailPeer) -> Bool {
        guard peer.harnessKind == .claude else { return false }
        return unreadable || Self.names(peer).contains(where: Self.isMarked) || sessionIDs.contains(peer.session.lowercased())
    }

    private static func names(_ peer: AgentMailPeer) -> [String] { [peer.address, peer.name, peer.label] + peer.aliases }

    /// Who holds a name now decides, and the text only when the roster has nobody by that name.
    func protects(address: String, among peers: [AgentMailPeer]) -> Bool {
        let holders = peers.filter { $0.answers(to: address) }
        guard holders.isEmpty else { return holders.contains(where: protects) }
        let key = AgentMailPeer.target(address).key
        return unreadable || Self.isMarked(key) || addresses.contains(key)
    }

    /// The protected processes that still run, whatever their session files say.
    func runningPIDs(processStart: (Int32) -> Date?) -> Set<Int32> {
        Set(processes.compactMap { process in
            let parts = process.split(separator: ":")
            guard parts.count == 2, let pid = Int32(parts[0]), let kept = TimeInterval(parts[1]),
                  ClaudeSessionStore.isSameProcess(recorded: Date(timeIntervalSince1970: kept), actual: processStart(pid)) else { return nil }
            return pid
        })
    }

    /// - Parameter isNew: Whether a session's conversation began in the process it runs in. After a `/clear` it
    ///   did; one that `/resume` opened there is another session's and gets nothing by it.
    mutating func learn(_ sessions: [ClaudeSession], peers: [AgentMailPeer], isNew: (ClaudeSession) -> Bool) {
        guard !unreadable else { return }
        for peer in peers where peer.harnessKind == .claude && !peer.session.isEmpty && Self.names(peer).contains(where: Self.isKept) {
            sessionIDs.insert(peer.session.lowercased())
        }
        let kept = peers.filter(protects)
        if !kept.isEmpty { addresses = Set(kept.flatMap { [$0.address, $0.name] + $0.aliases }.map { AgentMailPeer.target($0).key }.filter { !$0.isEmpty }) }
        for session in sessions {
            let process = Self.process(session)
            guard session.registryName.map(Self.isKept) == true || sessionIDs.contains(session.sessionId.lowercased())
                    || (process.map(processes.contains) == true && isNew(session)) else { continue }
            if !session.sessionId.isEmpty { sessionIDs.insert(session.sessionId.lowercased()) }
            if let process { processes.insert(process) }
        }
    }
}

/// The kept identities, in one private file.
public final class ProtectedSessionStore: Sendable {
    public static let shared = ProtectedSessionStore()
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "protected-sessions")

    private struct State {
        /// Both nil for the checks, which must neither read nor change what is on the Mac.
        var url: URL?
        /// Where agent-mail keeps whom `@orchestrator` means.
        var orchestrator: URL?
        var known: ProtectedSessions?
        /// What is known has not reached the file yet.
        var unsaved = false
        /// When each running session's own file was last written, as far as it was read.
        var read: [Int32: Date] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(url: URL? = nil, orchestrator: URL? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let mail = ProcessInfo.processInfo.environment["AGENT_MAIL_STATE"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".local/state/agent-mail")
        state = OSAllocatedUnfairLock(initialState: State(
            url: url ?? home.appendingPathComponent("Library/Application Support/Vitals/protected-sessions.json"),
            orchestrator: orchestrator ?? mail.appendingPathComponent("orchestrator.json")))
    }

    /// For the checks: forgets the files and keeps everything in memory only.
    public func detachFromDisk() { state.withLock { $0 = State(url: nil, known: ProtectedSessions()) } }

    public var current: ProtectedSessions { state.withLock { Self.known(&$0) } }

    /// `@orchestrator` is no address of its own; agent-mail looks up whom it means with each send.
    public func resolved(_ address: String) -> String {
        guard AgentMailPeer.target(address).key == "orchestrator", let file = state.withLock({ $0.orchestrator }),
              let data = try? Data(contentsOf: file),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let target = record["address"] as? String, !target.isEmpty else { return address }
        return target
    }

    /// - Parameter peers: The roster as it is now, empty when it can't be read.
    public func protects(address: String, among peers: [AgentMailPeer]) -> Bool {
        current.protects(address: resolved(address), among: peers)
    }

    public func learn(_ sessions: [ClaudeSession], peers: [AgentMailPeer] = [], home: ClaudeHome = ClaudeHome()) {
        // Under one lock, file included: two readings at once must not lose what the other one kept.
        state.withLock { state in
            var after = Self.known(&state)
            after.learn(sessions, peers: peers) { Self.beganInItsProcess($0, home: home) }
            guard after != state.known || state.unsaved else { return }
            state.known = after
            guard let url = state.url, let data = try? JSONEncoder().encode(after) else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                state.unsaved = false
            } catch {
                state.unsaved = true
                Self.log.error("Protected sessions are not on disk: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func written(_ url: URL, _ key: FileAttributeKey = .modificationDate) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[key] as? Date
    }

    private static func beganInItsProcess(_ session: ClaudeSession, home: ClaudeHome) -> Bool {
        let transcript = home.root.appendingPathComponent("projects").appendingPathComponent(ClaudeTranscripts.slug(session.cwd))
            .appendingPathComponent(session.sessionId + ".jsonl")
        guard let start = session.processStartedAt, let created = written(transcript, .creationDate) else { return true }
        return created >= start.addingTimeInterval(-2)
    }

    /// Learns from the session files of these processes that changed since the last call: a name given later and
    /// a `/clear` change nothing in the process list. One look at a file's time for each process, so it can run
    /// with every process reading.
    public func follow(_ pids: Set<Int32>, home: ClaudeHome = ClaudeHome(),
                       processStart: (Int32) -> Date? = ClaudeSessionStore.processStartedAt) {
        func file(_ pid: Int32) -> URL { home.sessionsDirectory.appendingPathComponent("\(pid).json") }
        let known = state.withLock { $0.read }
        var sessions: [ClaudeSession] = []
        var read = known.filter { pids.contains($0.key) }
        for pid in pids {
            guard let time = Self.written(file(pid)), time != known[pid], let data = try? Data(contentsOf: file(pid)),
                  // Half a file is read again next time.
                  let parsed = try? ClaudeSessionParser.parse(data) else { continue }
            read[pid] = time
            // A file that an ended process left behind says nothing about the one that has its PID now.
            guard parsed.processStartedAt == nil
                    || ClaudeSessionStore.isSameProcess(recorded: parsed.processStartedAt, actual: processStart(pid)) else { continue }
            sessions.append(parsed)
        }
        let unsaved = state.withLock { [read] in $0.read = read; return $0.unsaved }
        if !sessions.isEmpty || unsaved { learn(sessions, home: home) }
    }

    /// Every process whose end would end a protected session: its own, its shell, its terminal or its tmux.
    public func protectedPIDs(home: ClaudeHome = ClaudeHome(),
                              processStart: (Int32) -> Date? = ClaudeSessionStore.processStartedAt) -> Set<Int32> {
        let kept = current
        // A file left behind by a process that ended says nothing about the one that has its PID now.
        let sessions = ClaudeSessionStore.load(home: home, staleAfter: .infinity).sessions.filter { session in
            kept.protects(session) && (session.processStartedAt == nil
                || ClaudeSessionStore.isSameProcess(recorded: session.processStartedAt, actual: processStart(session.pid)))
        }.map(\.pid)
        return kept.runningPIDs(processStart: processStart).union(sessions).reduce(into: []) { $0.formUnion(ProcessAncestry.chain($1)) }
    }

    /// No file means that nothing was kept yet; a file that says nothing readable protects everyone.
    private static func known(_ state: inout State) -> ProtectedSessions {
        if let known = state.known { return known }
        var read = ProtectedSessions()
        if let url = state.url, FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url), let kept = try? JSONDecoder().decode(ProtectedSessions.self, from: data) {
                read = kept
            } else {
                log.error("The kept list is unreadable, so Vitals ends no Claude session: \(url.path, privacy: .public)")
                read = .unknown
            }
        }
        state.known = read
        return read
    }
}

public enum ProcessAncestry {
    /// The process and everything above it: ending any of them would end it too. `login` and other
    /// processes of root are included, which the process list of the System window cannot read.
    public static func chain(_ pid: Int32) -> Set<Int32> {
        var chain: Set<Int32> = []
        var current = pid
        while current > 1, chain.insert(current).inserted {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { break }
            current = info.kp_eproc.e_ppid
        }
        return chain
    }
}
