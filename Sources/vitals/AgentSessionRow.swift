import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

extension AgentMailPeer {
    var displayFolder: String { (cwd as NSString).abbreviatingWithTildeInPath }
}

/// Roster identity and local session telemetry (Claude Code or Gemini) are independently optional sources.
struct AgentSessionRow: Equatable {
    let peer: AgentMailPeer?
    let session: ClaudeSession?
    let gemini: GeminiSession?

    init(peer: AgentMailPeer?, session: ClaudeSession?, gemini: GeminiSession? = nil) {
        self.peer = peer
        self.session = session
        self.gemini = gemini
    }

    var addressOnly: Bool { peer?.harness == "app" || peer?.name == "app" }

    /// Key linking this row to its ``AgentTranscriptGroup`` in ``ClaudeSectionModel/transcripts``.
    var transcriptKey: String? {
        if let session { return "claude:\(session.pid)" }
        if let gemini, gemini.environment == .antigravity { return "agy:\(gemini.sessionId.lowercased())" }
        return nil
    }

    static func relayIDs(_ sessions: [ClaudeSession], arguments: [Int32: [String]],
                         directory: URL = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".local/state/agent-mail")) -> Set<String> {
        Set(sessions.filter { $0.isMailWorker(arguments: arguments[$0.pid], directory: directory) }
            .map { $0.sessionId.lowercased() })
    }

    /// Maximum age since `lastCallAt` for a hosted `@cloud-*` relay inbox to appear in Active Sessions
    /// (matches `CLOUD_LIVE_TTL` in agent-mail: 10 minutes).
    static let cloudFreshnessLimit: TimeInterval = 10 * 60

    /// CLI session listings only inspect argv in the worker directory.
    static func localRows(home: ClaudeHome, geminiHome: GeminiHome = GeminiHome(),
                          browsers: [ChromiumBrowser] = ChromiumBrowser.defaults(), now: Date) -> [Self] {
        let sessions = ClaudeSessionStore.load(home: home, now: now).sessions
        let gemini = GeminiSessionStore.load(home: geminiHome, browsers: browsers, now: now).sessions
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        var arguments: [Int32: [String]] = [:]
        for session in sessions where URL(fileURLWithPath: session.cwd).standardizedFileURL.path == directory.path {
            arguments[session.pid] = ProcessArguments.read(session.pid)
        }
        let hidden = relayIDs(sessions, arguments: arguments, directory: directory)
        return merge(sessions, gemini: gemini, peers: RegisteredRoster.snapshot(), hiddenSessions: hidden, now: now)
            .filter { $0.session != nil || $0.gemini != nil || $0.peer?.harness == "cloud" }
    }

    static func merge(_ sessions: [ClaudeSession], gemini: [GeminiSession] = [],
                      peers: [AgentMailPeer], hiddenSessions: Set<String>, now: Date = .now) -> [Self] {
        let sorted = peers.filter { !$0.name.isEmpty && $0.name != "human" }.sorted {
            if $0.live != $1.live { return $0.live }
            return $0.name < $1.name
        }
        var addresses = Set<String>()
        let roster = sorted.filter { addresses.insert($0.name).inserted }
        var byClaudeSession: [String: AgentMailPeer] = [:]
        var byAgySession: [String: AgentMailPeer] = [:]
        for peer in roster where !peer.session.isEmpty {
            let key = peer.session.lowercased()
            if peer.harness == "claude", byClaudeSession[key] == nil {
                byClaudeSession[key] = peer
            } else if peer.harness == "agy", byAgySession[key] == nil {
                byAgySession[key] = peer
            }
        }

        var claudeIDs = hiddenSessions
        var agyIDs = Set<String>()
        var webIDs = Set<String>()
        var names = Set<String>()
        var rows: [Self] = []
        for session in sessions {
            let id = session.sessionId.lowercased()
            guard id.isEmpty || claudeIDs.insert(id).inserted else { continue }
            let peer = byClaudeSession[id]
            if let peer, !names.insert(peer.name).inserted { continue }
            rows.append(Self(peer: peer, session: session))
        }

        var agyRows: [Self] = []
        var webRows: [Self] = []
        for entry in gemini {
            let id = entry.sessionId.lowercased()
            switch entry.environment {
            case .antigravity:
                guard id.isEmpty || agyIDs.insert(id).inserted else { continue }
                let peer = byAgySession[id]
                if let peer, !names.insert(peer.name).inserted { continue }
                agyRows.append(Self(peer: peer, session: nil, gemini: entry))
            case .geminiApp:
                guard id.isEmpty || webIDs.insert(id).inserted else { continue }
                webRows.append(Self(peer: nil, session: nil, gemini: entry))
            }
        }

        // Place working agy sessions right after working Claude sessions so active CLI work stays grouped.
        let workingAgy = agyRows.filter { $0.gemini?.status.isWorking == true && $0.gemini?.terminalClosed != true }
        let otherAgy = agyRows.filter { !($0.gemini?.status.isWorking == true && $0.gemini?.terminalClosed != true) }
        if !workingAgy.isEmpty {
            let insertAt = rows.lastIndex(where: { $0.session?.status.isWorking == true }).map { $0 + 1 } ?? 0
            rows.insert(contentsOf: workingAgy, at: insertAt)
        }
        rows.append(contentsOf: otherAgy)

        var sessionsByHarness: [String: Set<String>] = ["claude": claudeIDs, "agy": agyIDs]
        var cloudRows: [Self] = []
        for peer in roster where peer.live {
            // Every running local agy process (interactive or -p) holds flock on presence/<uuid>.lock
            // before agent-mail registers it (measured 2026-12-14 on agy 1.5.30), so GeminiSessionStore
            // already surfaces every live local agy chat. An unmatched agy peer is a stale lease from a
            // killed or deleted session (or a filtered subagent); hosted Neon chats use harness "cloud".
            if peer.harness == "agy" { continue }
            if !peer.session.isEmpty,
               !sessionsByHarness[peer.harness, default: []].insert(peer.session.lowercased()).inserted { continue }
            guard names.insert(peer.name).inserted else { continue }
            if peer.harness == "cloud" {
                if let lastCallAt = peer.lastCallAt, now.timeIntervalSince(lastCallAt) >= Self.cloudFreshnessLimit {
                    continue
                }
                cloudRows.append(Self(peer: peer, session: nil))
            } else {
                rows.append(Self(peer: peer, session: nil))
            }
        }
        cloudRows.sort { left, right in
            let lTime = left.peer?.lastCallAt ?? .distantPast
            let rTime = right.peer?.lastCallAt ?? .distantPast
            if lTime != rTime { return lTime > rTime }
            return (left.peer?.name ?? "") < (right.peer?.name ?? "")
        }
        rows.append(contentsOf: cloudRows)
        rows.append(contentsOf: webRows)
        return rows
    }

    /// The one name for messaging: agent-mail's address when registered; otherwise the session title or fallback.
    func primary(title: String?) -> String {
        if let peer { return "@" + peer.messagingName }
        if let gemini { return gemini.fallbackName }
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
        if let gemini {
            switch gemini.environment {
            case .antigravity:
                let folder = gemini.abbreviatedCwd() ?? peer?.displayFolder ?? ""
                return [gemini.environment.rawValue, gemini.displayModel ?? "", folder]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
            case .geminiApp:
                return [gemini.environment.rawValue, gemini.browser ?? ""]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
            }
        }
        if let peer, peer.harness == "cloud" {
            if GeminiSessionParser.isNeonCloudPeer(peer) { return "gemini.app · cloud" }
            if peer.via?.lowercased() == "claude.ai" { return "claude.ai · cloud" }
            return "cloud"
        }
        let harness = peer?.harness ?? "claude"
        let folder = session?.abbreviatedCwd() ?? peer?.displayFolder ?? ""
        return [harness, folder].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func record(title: String?) -> String {
        let name = primary(title: title)
        if addressOnly { return name }
        if let session { return ClaudeSessionText.line(session, displayName: name) }
        if let gemini { return gemini.plainLine(displayName: name, separator: ClaudeSessionText.separator) }
        return [name, context].filter { !$0.isEmpty }.joined(separator: ClaudeSessionText.separator)
    }
}

/// Shared by menu rows and the composer. Render the saved cache at the current
/// clock time so a recipient picker can remain open across expiry.
struct AgentRowStatus: Equatable, Sendable {
    let turn: ClaudeSessionsSnapshot.Turn
    let pendingQuestion: Bool
    let cache: PromptCache?
    let isHosted: Bool

    init(turn: ClaudeSessionsSnapshot.Turn, pendingQuestion: Bool, cache: PromptCache?, isHosted: Bool = false) {
        self.turn = turn
        self.pendingQuestion = pendingQuestion
        self.cache = cache
        self.isHosted = isHosted
    }

    var turnText: String {
        if turn == .unknown { return isHosted ? "hosted" : "no question seen" }
        return turn.rawValue
    }

    func cacheText(at now: Date) -> String {
        return cache.map { PromptCacheText.line($0, now: now) } ?? "Cache expiry not reported"
    }
}
