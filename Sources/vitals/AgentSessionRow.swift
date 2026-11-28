import Foundation
import VitalsClaude
import VitalsCore

/// Roster identity and registry telemetry are independently optional sources.
struct AgentSessionRow: Equatable {
    let peer: AgentMailPeer?
    let session: ClaudeSession?

    var addressOnly: Bool { peer?.harness == "app" || peer?.name == "app" }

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

    func primary(title: String?) -> String {
        if let peer { return "@" + peer.name }
        return session?.registryName ?? title ?? session?.name ?? ""
    }

    var context: String {
        guard !addressOnly else { return "" }
        let harness = peer?.harness ?? "claude"
        let folder = session?.abbreviatedCwd() ?? peer?.cwd ?? ""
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
    let addressOnly: Bool

    var turnText: String {
        addressOnly && !turn.needsUser ? "" : turn.rawValue
    }

    func cacheText(at now: Date) -> String {
        return cache.map { PromptCacheText.line($0, now: now) } ?? "Cache expiry not reported"
    }
}
