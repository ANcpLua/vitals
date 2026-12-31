import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

extension AgentMailPeer {
    var displayFolder: String { (cwd as NSString).abbreviatingWithTildeInPath }
}

/// The columns of the Agents board, in fixed left-to-right order: one for each platform, and one for the chats of this
/// Mac that Alexander named themselves, whatever they run on (2026-12-31).
enum AgentPlatformLane: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case claudeCode
    case antigravity
    case renamed
    case claudeWeb
    case geminiWeb

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .antigravity: "agy"
        case .renamed: "Renamed"
        case .claudeWeb: "claude.ai"
        case .geminiWeb: "gemini.google.com"
        }
    }

    var symbol: String {
        switch self {
        case .claudeCode: "terminal"
        case .antigravity: "sparkles"
        case .renamed: "tag"
        case .claudeWeb: "cloud"
        case .geminiWeb: "globe"
        }
    }
}

/// One row in Active Sessions and `vitals gemini`.
///
/// The `Subject` sum type makes illegal combinations unrepresentable: local `agy` rows always carry
/// a locked `GeminiSession` (stale `agy` leases never appear), `geminiWeb` rows never carry a mail
/// peer, and hosted relay peers are distinct from local peer-only entries.
struct AgentSessionRow: Equatable, Identifiable {
    enum Subject: Equatable {
        case claude(ClaudeSession, peer: AgentMailPeer?)
        case antigravity(GeminiSession, peer: AgentMailPeer?)
        case geminiWeb(GeminiSession)
        /// A chat Alexander added by its address with **+** (``WebChatShadow``).
        case webChat(WebChatLink)
        case hosted(AgentMailPeer)
        case peerOnly(AgentMailPeer)
    }

    let subject: Subject

    /// Stable identifier across live refreshes so expanded cards keep their state.
    var stableID: String {
        switch subject {
        case .claude(let session, _):
            let sid = session.sessionId.isEmpty ? "pid-\(session.pid)" : session.sessionId.lowercased()
            return "claude:\(sid):\(session.pid)"
        case .antigravity(let gemini, _):
            return "agy:\(gemini.sessionId.lowercased())"
        case .geminiWeb(let gemini):
            return "gemini-web:\(gemini.sessionId.lowercased())"
        case .webChat(let link):
            return "web:\(link.url)"
        case .hosted(let peer):
            return "hosted:\(peer.name.lowercased())"
        case .peerOnly(let peer):
            return "peer:\(peer.name.lowercased())"
        }
    }

    var id: String { stableID }

    /// Which column this agent belongs to. It stands in one only.
    var platformLane: AgentPlatformLane {
        if peer?.isNamed == true { return .renamed }
        switch subject {
        case .claude:
            return .claudeCode
        case .antigravity:
            return .antigravity
        case .geminiWeb:
            return .geminiWeb
        case .webChat(let link):
            return link.url.lowercased().contains("gemini.google.com") ? .geminiWeb : .claudeWeb
        case .hosted(let peer):
            if GeminiSessionParser.isNeonCloudPeer(peer) || peer.via?.lowercased() == "gemini-web" {
                return .geminiWeb
            }
            return .claudeWeb
        case .peerOnly(let peer):
            return peer.harnessKind == .agy ? .antigravity : .claudeCode
        }
    }

    /// Compact harness/model badge for card headers (kept short so it never truncates into fragments).
    var harnessBadge: String {
        switch subject {
        case .claude(let session, let peer):
            if session.kind == "bg" { return "claude bg" }
            return peer?.harness ?? AgentHarness.claude.rawValue
        case .antigravity(let gemini, _):
            return gemini.displayModel ?? gemini.environment.rawValue
        case .geminiWeb(let gemini):
            return gemini.browser.map { "gemini · \($0)" } ?? gemini.environment.rawValue
        case .webChat(let link):
            return link.site
        case .hosted(let peer):
            if GeminiSessionParser.isNeonCloudPeer(peer) { return "gemini · cloud" }
            if peer.via?.lowercased() == "claude.ai" { return "claude.ai" }
            return "cloud"
        case .peerOnly(let peer):
            return peer.harness
        }
    }

    /// True when the card should show a dedicated compact `detached` pill beside the harness badge.
    var isDetachedSurface: Bool {
        switch subject {
        case .antigravity(let gemini, _): gemini.isDetached
        case .claude(let session, let peer): session.kind == "bg" || (peer == nil && session.isScratchpadWorker)
        default: false
        }
    }

    /// Compact workspace label for the card telemetry strip (full path stays in tooltips, details and copy).
    var shortWorkspace: String? {
        let raw: String?
        switch subject {
        case .claude(let session, _):
            raw = session.abbreviatedCwd()
        case .antigravity(let gemini, let peer):
            raw = gemini.abbreviatedCwd() ?? (peer?.cwd.isEmpty == false ? peer?.displayFolder : nil)
        case .peerOnly(let peer):
            raw = peer.cwd.isEmpty ? nil : peer.displayFolder
        case .geminiWeb, .webChat, .hosted:
            raw = nil
        }
        guard let raw, !raw.isEmpty else { return nil }
        if raw == "~" || raw == "/" { return raw }
        let parts = raw.split(separator: "/").map(String.init)
        if let idx = parts.firstIndex(of: "RiderProjects"), idx + 1 < parts.count {
            return parts.dropFirst(idx + 1).joined(separator: "/")
        }
        if raw.hasPrefix("/Users/"), parts.count == 3, parts[2] == "RiderProjects" {
            return "~/RiderProjects"
        }
        if parts.count > 2, raw.hasPrefix("/private/tmp/") || raw.hasPrefix("/tmp/") {
            return "…/" + parts.suffix(2).joined(separator: "/")
        }
        return raw
    }

    /// Full abbreviated workspace string for expanded card details.
    var fullWorkspace: String? {
        switch subject {
        case .claude(let session, _):
            return session.abbreviatedCwd()
        case .antigravity(let gemini, let peer):
            return gemini.abbreviatedCwd() ?? (peer?.cwd.isEmpty == false ? peer?.displayFolder : nil)
        case .peerOnly(let peer):
            return peer.cwd.isEmpty ? nil : peer.displayFolder
        case .geminiWeb, .webChat, .hosted:
            return nil
        }
    }

    var peer: AgentMailPeer? {
        switch subject {
        case .claude(_, let peer), .antigravity(_, let peer): peer
        case .geminiWeb, .webChat: nil
        case .hosted(let peer), .peerOnly(let peer): peer
        }
    }

    /// Whom **Message** on the card writes to: an agent that agent-mail takes mail for.
    var messagePeer: AgentMailPeer? {
        peer.flatMap { $0.name != "human" && AgentMailReach($0).takesMail ? $0 : nil }
    }

    /// The one place that says whether a card offers **Exit**, and for which process or chat.
    var exitKey: String? {
        switch subject {
        case .claude(let session, _) where session.kind == "interactive": "claude:\(session.sessionId)"
        case .antigravity(let gemini, let peer): gemini.exitKey(getsMail: peer?.reachable == true)
        default: nil
        }
    }

    /// What this agent leaves behind when it is ended now: mail it has not read, and a report it owes.
    func leftBehind() -> String? {
        peer.flatMap { $0.leftBehind(unread: MailQueueStore(url: MailQueueStore.configured().url).unread(for: "\($0.harness):\($0.session)")) }
    }

    var session: ClaudeSession? {
        if case .claude(let session, _) = subject { return session }
        return nil
    }

    var gemini: GeminiSession? {
        switch subject {
        case .antigravity(let gemini, _), .geminiWeb(let gemini): gemini
        case .claude, .webChat, .hosted, .peerOnly: nil
        }
    }

    /// The key **×** hides this row by for the day; nil for local sessions, which have Exit.
    var shadowKey: String? {
        switch subject {
        case .hosted(let peer): WebChatShadow.hostedKey(peer.name)
        case .geminiWeb(let gemini): WebChatShadow.webKey(gemini.sessionId)
        case .webChat(let link): WebChatShadow.linkKey(link.url)
        case .claude, .antigravity, .peerOnly: nil
        }
    }

    var addressOnly: Bool {
        if case .peerOnly(let peer) = subject {
            return peer.harnessKind == .app || peer.name == "app"
        }
        return false
    }

    /// Key linking this row to its ``AgentTranscriptGroup`` in ``ClaudeSectionModel/transcripts``.
    var transcriptKey: String? {
        switch subject {
        case .claude(let session, _): "claude:\(session.pid)"
        case .antigravity(let gemini, _): "agy:\(gemini.sessionId.lowercased())"
        case .geminiWeb, .webChat, .hosted, .peerOnly: nil
        }
    }

    static func relayIDs(_ sessions: [ClaudeSession], arguments: [Int32: [String]],
                         directory: URL = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".local/state/agent-mail")) -> Set<String> {
        Set(sessions.filter { $0.isMailWorker(arguments: arguments[$0.pid], directory: directory) }
            .map { $0.sessionId.lowercased() })
    }

    /// Live reachable local `agy` conversation IDs from the `agent-mail` roster, used to keep
    /// detached shared-server conversations visible in Vitals while `agy server` is running.
    static func liveAgySessionIDs(from peers: [AgentMailPeer]) -> Set<String> {
        Set(peers.filter {
            $0.harnessKind == .agy && $0.reachable && $0.signedOut == nil && !$0.session.isEmpty
        }.map { $0.session.lowercased() })
    }

    /// CLI session listings only inspect argv in the worker directory.
    static func localRows(home: ClaudeHome, geminiHome: GeminiHome = GeminiHome(),
                          browsers: [ChromiumBrowser] = ChromiumBrowser.defaults(), now: Date) -> [Self] {
        let peers = RegisteredRoster.snapshot()
        let sessions = ClaudeSessionStore.load(home: home, now: now).sessions
        let gemini = GeminiSessionStore.load(
            home: geminiHome,
            browsers: browsers,
            detachedSharedIDs: liveAgySessionIDs(from: peers),
            now: now
        ).sessions
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        var arguments: [Int32: [String]] = [:]
        for session in sessions where URL(fileURLWithPath: session.cwd).standardizedFileURL.path == directory.path {
            arguments[session.pid] = ProcessArguments.read(session.pid)
        }
        let hidden = relayIDs(sessions, arguments: arguments, directory: directory)
        return merge(sessions, gemini: gemini, peers: peers, hiddenSessions: hidden, now: now)
            .filter {
                switch $0.subject {
                case .claude, .antigravity, .geminiWeb, .webChat, .hosted: true
                case .peerOnly: false
                }
            }
    }

    /// Recency window matching `agents-relay`'s default `mail_roster` hosted filter (2 hours):
    /// idle hosted inboxes with zero open requests and zero unread mail drop out of Active Sessions
    /// past this window so day-old ghosts stop cluttering the menu.
    static let hostedRecencyWindow: TimeInterval = 2 * 3600

    /// A hosted chat silent for longer than this is gone, unread mail or not: the relay ends its
    /// open requests after a day (`REQUEST_TTL_SECS`), and what remains is mail the chat never
    /// picked up, kept for the 7 days the relay keeps its inbox. On 2026-12-21 five such claude.ai
    /// chats, 4 to 6 days silent with 1 or 2 unread, were listed while one remote chat was open.
    static let hostedDormantWindow: TimeInterval = 24 * 3600

    static func isIdleStaleHosted(_ peer: AgentMailPeer, now: Date) -> Bool {
        guard peer.harnessKind == .cloud, let lastCall = peer.lastCallAt else { return false }
        let silent = now.timeIntervalSince(lastCall)
        if silent > hostedDormantWindow { return true }
        return peer.openRequests == 0 && peer.unreadCount == 0 && silent > hostedRecencyWindow
    }

    /// Hosted `@cloud-*` inboxes stay listed while recent (within `hostedRecencyWindow`) or while
    /// they hold open requests or unread mail, until **×** hides them for the day. Idle hosted
    /// ghosts with zero open requests and zero unread mail past `hostedRecencyWindow`, and every
    /// hosted chat past `hostedDormantWindow`, hide automatically. `shadow` hides rows and adds
    /// the chats added by address.
    static func merge(_ sessions: [ClaudeSession], gemini: [GeminiSession] = [],
                      peers: [AgentMailPeer], hiddenSessions: Set<String>, shadow: WebChatShadow? = nil,
                      now: Date = .now) -> [Self] {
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
            switch peer.harnessKind {
            case .claude where byClaudeSession[key] == nil:
                byClaudeSession[key] = peer
            case .agy where byAgySession[key] == nil:
                byAgySession[key] = peer
            default:
                break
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
            rows.append(Self(subject: .claude(session, peer: peer)))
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
                agyRows.append(Self(subject: .antigravity(entry, peer: peer)))
            case .geminiApp:
                guard id.isEmpty || webIDs.insert(id).inserted else { continue }
                webRows.append(Self(subject: .geminiWeb(entry)))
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

        var sessionsByHarness: [String: Set<String>] = ["claude": claudeIDs]
        var cloudRows: [Self] = []
        for peer in roster {
            switch peer.harnessKind {
            case .agy:
                // Every running local agy process holds flock on presence/<uuid>.lock before
                // registering in agent-mail, so GeminiSessionStore already surfaced it above.
                continue
            case .cloud:
                if Self.isIdleStaleHosted(peer, now: now) { continue }
                if !peer.session.isEmpty,
                   !sessionsByHarness[peer.harness, default: []].insert(peer.session.lowercased()).inserted { continue }
                guard names.insert(peer.name).inserted else { continue }
                cloudRows.append(Self(subject: .hosted(peer)))
            case .claude, .app, .other:
                guard peer.live else { continue }
                if !peer.session.isEmpty,
                   !sessionsByHarness[peer.harness, default: []].insert(peer.session.lowercased()).inserted { continue }
                guard names.insert(peer.name).inserted else { continue }
                rows.append(Self(subject: .peerOnly(peer)))
            }
        }
        cloudRows.sort { left, right in
            let lTime = left.peer?.lastCallAt ?? .distantPast
            let rTime = right.peer?.lastCallAt ?? .distantPast
            if lTime != rTime { return lTime > rTime }
            return (left.peer?.name ?? "") < (right.peer?.name ?? "")
        }
        rows.append(contentsOf: cloudRows)
        // A chat added by its address stays while its tab is open: the tab itself is no row of the board.
        let added = shadow?.added ?? []
        let addedIDs = Set(added.map { $0.chatID.lowercased() })
        rows.append(contentsOf: webRows.filter { !addedIDs.contains($0.gemini?.sessionId.lowercased() ?? "") })
        rows.append(contentsOf: added.map { Self(subject: .webChat($0)) })
        guard let hidden = shadow?.hidden, !hidden.isEmpty else { return rows }
        return rows.filter { row in row.shadowKey.map { !hidden.contains($0) } ?? true }
    }

    /// The one name for messaging: agent-mail's address when registered; otherwise the session title or fallback.
    func primary(title: String?) -> String {
        switch subject {
        case .claude(let session, let peer):
            if let peer { return "@" + peer.messagingName }
            return session.registryName ?? title ?? session.name
        case .antigravity(let gemini, let peer):
            if let peer { return "@" + peer.messagingName }
            return gemini.fallbackName
        case .geminiWeb(let gemini):
            return gemini.fallbackName
        case .webChat(let link):
            return "\(link.site) chat \(link.chatID.prefix(8))"
        case .hosted(let peer), .peerOnly(let peer):
            return "@" + peer.messagingName
        }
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
        if addressOnly { return "" }
        switch subject {
        case .claude(let session, let peer):
            let harness = peer?.harness ?? AgentHarness.claude.rawValue
            let folder = session.abbreviatedCwd()
            return [harness, folder].filter { !$0.isEmpty }.joined(separator: " · ")
        case .antigravity(let gemini, let peer):
            let folder = gemini.abbreviatedCwd() ?? peer?.displayFolder ?? ""
            let envLabel = gemini.isDetached ? "\(gemini.environment.rawValue) (detached)" : gemini.environment.rawValue
            return [envLabel, gemini.displayModel ?? "", folder]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        case .geminiWeb(let gemini):
            return [gemini.environment.rawValue, gemini.browser ?? ""]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
        case .webChat(let link):
            return "\(link.site) · added"
        case .hosted(let peer):
            if GeminiSessionParser.isNeonCloudPeer(peer) { return "gemini.app · cloud" }
            if peer.via?.lowercased() == "claude.ai" { return "claude.ai · cloud" }
            return "cloud"
        case .peerOnly(let peer):
            return [peer.harness, peer.displayFolder].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    func record(title: String?) -> String {
        let name = primary(title: title)
        if addressOnly { return name }
        switch subject {
        case .claude(let session, _):
            return ClaudeSessionText.line(session, displayName: name)
        case .antigravity(let gemini, _), .geminiWeb(let gemini):
            return gemini.plainLine(displayName: name, separator: ClaudeSessionText.separator)
        case .webChat(let link):
            return [name, context, link.url].joined(separator: ClaudeSessionText.separator)
        case .hosted, .peerOnly:
            return [name, context].filter { !$0.isEmpty }.joined(separator: ClaudeSessionText.separator)
        }
    }
}

/// What the menu and the Agents window say of a row.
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

    /// The state as a shape beside its colour.
    var mark: String {
        switch turn {
        case .working: "▶"
        case .needsYou, .asksYou: "?"
        case .done: "✓"
        case .open: "○"
        case .terminalClosed: "✕"
        case .unknown: "·"
        }
    }

    /// Mark and word as the board shows them.
    var boardText: String { "\(mark) \(boardWord)" }
    var boardWord: String { turn == .terminalClosed ? "closed" : turnText }

    var turnText: String {
        if turn == .unknown { return isHosted ? "hosted" : "no question seen" }
        return turn.rawValue
    }

    func cacheText(at now: Date) -> String {
        cache.map { PromptCacheText.line($0, now: now) } ?? "Cache expiry not reported"
    }
}
