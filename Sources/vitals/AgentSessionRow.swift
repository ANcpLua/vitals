import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

extension AgentMailPeer {
    var displayFolder: String { (cwd as NSString).abbreviatingWithTildeInPath }
}

/// Roster identity and registry telemetry are independently optional sources.
struct AgentSessionRow: Equatable {
    let peer: AgentMailPeer?
    let session: ClaudeSession?

    var addressOnly: Bool { peer?.harness == "app" || peer?.name == "app" }

    static func relayIDs(_ sessions: [ClaudeSession], arguments: [Int32: [String]],
                         directory: URL = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".local/state/agent-mail")) -> Set<String> {
        Set(sessions.filter { $0.isMailWorker(arguments: arguments[$0.pid], directory: directory) }
            .map { $0.sessionId.lowercased() })
    }

    /// CLI session listings only inspect argv in the worker directory.
    static func localRows(home: ClaudeHome, now: Date) -> [Self] {
        let sessions = ClaudeSessionStore.load(home: home, now: now).sessions
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        var arguments: [Int32: [String]] = [:]
        for session in sessions where URL(fileURLWithPath: session.cwd).standardizedFileURL.path == directory.path {
            arguments[session.pid] = ProcessArguments.read(session.pid)
        }
        let hidden = relayIDs(sessions, arguments: arguments, directory: directory)
        return merge(sessions, peers: RegisteredRoster.snapshot(), hiddenSessions: hidden)
            .filter { $0.session != nil || $0.peer?.harness == "cloud" }
    }

    static func merge(_ sessions: [ClaudeSession], peers: [AgentMailPeer], hiddenSessions: Set<String>) -> [Self] {
        let sorted = peers.filter { !$0.name.isEmpty && $0.name != "human" }.sorted {
            if $0.live != $1.live { return $0.live }
            return $0.name < $1.name
        }
        var addresses = Set<String>()
        let roster = sorted.filter { addresses.insert($0.name).inserted }
        var bySession: [String: AgentMailPeer] = [:]
        for peer in roster where peer.harness == "claude" && !peer.session.isEmpty {
            let key = peer.session.lowercased()
            if bySession[key] == nil { bySession[key] = peer }
        }

        var ids = hiddenSessions
        var names = Set<String>()
        var rows: [Self] = []
        for session in sessions {
            let id = session.sessionId.lowercased()
            guard id.isEmpty || ids.insert(id).inserted else { continue }
            let peer = bySession[id]
            if let peer, !names.insert(peer.name).inserted { continue }
            rows.append(Self(peer: peer, session: session))
        }
        var sessionsByHarness = ["claude": ids]
        for peer in roster where peer.live {
            if !peer.session.isEmpty,
               !sessionsByHarness[peer.harness, default: []].insert(peer.session.lowercased()).inserted { continue }
            guard names.insert(peer.name).inserted else { continue }
            rows.append(Self(peer: peer, session: nil))
        }
        return rows
    }

    /// The one name for messaging: agent-mail's address for the session, which is its Claude Code name.
    func primary(title: String?) -> String {
        if let peer { return "@" + peer.messagingName }
        return session?.registryName ?? title ?? session?.name ?? ""
    }

    /// The inbox's original address, kept beside the name for logs and handoffs that used it.
    var originalAddress: String? {
        guard let peer, peer.messagingName != peer.name else { return nil }
        return "@" + peer.name
    }

    /// Names the inbox had before; each still reaches it.
    var earlierNames: [String] {
        guard let peer else { return [] }
        let shown = [peer.name, peer.messagingName].map { $0.lowercased() }
        return peer.aliases.filter { !shown.contains($0.lowercased()) }
    }

    var context: String {
        guard !addressOnly else { return "" }
        let harness = peer?.harness ?? "claude"
        let folder = peer?.harness == "cloud" ? "" : session?.abbreviatedCwd() ?? peer?.displayFolder ?? ""
        return [harness, folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func record(title: String?) -> String {
        let name = primary(title: title)
        if addressOnly { return name }
        if let session { return ClaudeSessionText.line(session, displayName: name) }
        return [name, context].filter { !$0.isEmpty }.joined(separator: ClaudeSessionText.separator)
    }
}

/// Shared by menu rows and the composer. Render the saved cache at the current
/// clock time so a recipient picker can remain open across expiry.
struct AgentRowStatus: Equatable, Sendable {
    let turn: ClaudeSessionsSnapshot.Turn
    let pendingQuestion: Bool
    let cache: PromptCache?
    var turnText: String {
        turn == .unknown ? "no question seen" : turn.rawValue
    }

    func cacheText(at now: Date) -> String {
        return cache.map { PromptCacheText.line($0, now: now) } ?? "Cache expiry not reported"
    }
}
