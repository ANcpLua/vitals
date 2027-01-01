import Foundation
import VitalsCore

/// A hosted chat's mail wakes an idle Claude Code session. Once that session's prompt
/// cache has expired, the wake re-reads its whole context at full price. The Mac then
/// refuses the send and names who is live, so the sender picks another session or queues
/// the work instead of asking the person. `wake_cold` sends anyway, for the one session
/// the person named.
public enum ColdWake {
    public struct Cache: Equatable, Sendable {
        /// Seconds since the session's last API request.
        public let idle: TimeInterval
        public let warm: Bool
        /// Prompt size of the last request: what the wake writes again.
        public let recacheTokens: Int

        public init(idle: TimeInterval, warm: Bool, recacheTokens: Int) {
            self.idle = idle
            self.warm = warm
            self.recacheTokens = recacheTokens
        }
    }

    /// The refusal the sender reads, or nil when the mail may go out. Only one idle Claude
    /// Code session with a cold cache is refused. Unknown or ambiguous addresses stay
    /// agent-mail's to answer, and a session without a readable transcript is let through.
    public static func refusal(to address: String, peers: [AgentMailPeer], cache: (AgentMailPeer) -> Cache?) -> String? {
        let matches = peers.filter { $0.answers(to: address) }
        guard matches.count == 1, let peer = matches.first, peer.harnessKind == .claude, !peer.live,
              let state = cache(peer), !state.warm else { return nil }
        let live = peers.filter { $0.harnessKind == .claude && $0.live }.map { "@" + $0.messagingName }
        let others = live.isEmpty
            ? "No Claude Code session is live right now."
            : "Live now: " + live.joined(separator: ", ") + "."
        return "@\(peer.messagingName) has been idle for \(duration(state.idle)) and their prompt cache is cold: "
            + "a wake re-reads about \(PromptCacheText.kilo(state.recacheTokens)) tokens at full price. Not sent. "
            + others + " Send to a live session, queue the work in the Agent Outbox, "
            + "or repeat with wake_cold when the person named this session."
    }

    /// The cache state from the tail of the session's transcript, as the Agents menu reads it.
    public static func cache(of peer: AgentMailPeer, home: ClaudeHome = ClaudeHome(), now: Date = .now) -> Cache? {
        guard let transcript = transcript(of: peer, home: home) else { return nil }
        let settings = try? Data(contentsOf: home.settingsURL)
        let configured = CacheTTLConfig.parse(settings: settings, environment: ProcessInfo.processInfo.environment).main
        guard let text = ClaudeTranscripts.tail(transcript),
              let cache = PromptCacheParser.parse(text, subagent: false, configured: configured) else { return nil }
        return Cache(idle: max(0, now.timeIntervalSince(cache.lastRequestAt)), warm: cache.isWarm(now: now),
                     recacheTokens: cache.recacheTokens)
    }

    /// Where Claude Code keeps the session's conversation, whether or not the file is there.
    public static func transcript(of peer: AgentMailPeer, home: ClaudeHome = ClaudeHome()) -> URL? {
        guard peer.harnessKind == .claude, !peer.cwd.isEmpty, !peer.session.isEmpty,
              !peer.session.contains("/"), ![".", ".."].contains(peer.session) else { return nil }
        return home.root.appendingPathComponent("projects")
            .appendingPathComponent(ClaudeTranscripts.slug(peer.cwd))
            .appendingPathComponent(peer.session + ".jsonl")
    }

    /// "2 h 14 min" or "47 min".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }
}
