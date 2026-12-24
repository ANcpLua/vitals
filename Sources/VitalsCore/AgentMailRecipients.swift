import Foundation

/// What Vitals knows about the activity of agent-mail inboxes, keyed by their lowercased session
/// or conversation ID: a Claude Code session's last API request, an agy chat's last transcript
/// step, and the agy child conversations that run as subagents of another chat.
public struct AgentMailActivity: Equatable, Sendable {
    /// Lowercased conversation IDs of agy subagents. Such a child registers its own inbox.
    public var subagentSessions: Set<String>
    /// Last activity per lowercased session or conversation ID.
    public var lastActive: [String: Date]

    public init(subagentSessions: Set<String> = [], lastActive: [String: Date] = [:]) {
        self.subagentSessions = subagentSessions
        self.lastActive = lastActive
    }

    public func isSubagent(_ peer: AgentMailPeer) -> Bool {
        subagentSessions.contains(peer.session.lowercased())
    }

    public func lastActive(_ peer: AgentMailPeer) -> Date? {
        lastActive[peer.session.lowercased()]
    }
}

/// The two filters of "All agents" in Message agents (Alexander, 2026-12-04): leave out
/// subagents, and leave out agents without a response for an hour or more.
public struct AgentMailRecipientFilter: Equatable, Sendable {
    public static let quietLimit: TimeInterval = 60 * 60

    public var skipSubagents: Bool
    public var skipQuiet: Bool

    public init(skipSubagents: Bool = true, skipQuiet: Bool = true) {
        self.skipSubagents = skipSubagents
        self.skipQuiet = skipQuiet
    }
}

public enum AgentMailRecipients {
    /// Every inbox except `@human` that passes the filter, live inboxes first, then the most
    /// recently active, then by name. An inbox whose activity Vitals cannot see counts as quiet
    /// unless agent-mail reports it live.
    public static func select(_ peers: [AgentMailPeer], activity: AgentMailActivity,
                              filter: AgentMailRecipientFilter, now: Date,
                              leavingOut: (AgentMailPeer) -> Bool = { _ in false }) -> [AgentMailPeer] {
        let chosen = peers.filter { peer in
            guard !peer.name.isEmpty, peer.name != "human", !leavingOut(peer) else { return false }
            if filter.skipSubagents, activity.isSubagent(peer) { return false }
            guard filter.skipQuiet else { return true }
            if let last = activity.lastActive(peer) {
                return now.timeIntervalSince(last) < AgentMailRecipientFilter.quietLimit
            }
            return peer.live
        }
        return chosen.sorted { a, b in
            if a.live != b.live { return a.live }
            let left = activity.lastActive(a) ?? .distantPast
            let right = activity.lastActive(b) ?? .distantPast
            if left != right { return left > right }
            return a.messagingName < b.messagingName
        }
    }
}
