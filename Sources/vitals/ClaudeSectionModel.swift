import AppKit
import SwiftUI
import VitalsClaude
import VitalsCore
import VitalsKernel

struct UsageBarItem: Equatable {
    let id: String
    let label: String
    let detail: String
    let fraction: Double
}

/// View state for the redesigned Agents section (both in the menu and in the pop-out window).
/// Defaults to the cleanest view (`clean` scope, compact cards) while letting every agent and
/// every detail be revealed in one click. `Copy all` always exports every agent regardless of view options.
struct AgentViewOptions: Equatable, Sendable {
    enum Scope: String, CaseIterable, Equatable, Sendable {
        case clean
        case all
    }

    var scope: Scope = .clean
    /// In `.clean` mode, reveals cold interactive Claude sessions without switching to `.all`.
    var includeCold = false
    /// Default is compact 2-line cards; true expands every card's details.
    var showAllDetails = false
    /// Individually expanded card IDs (`AgentSessionRow.stableID`) when `showAllDetails` is false.
    var expandedIDs: Set<String> = []
    /// What **Read** shows on a card, by `AgentSessionRow.stableID`, until the card is closed.
    var readings: [String: AgentReading] = [:]
    /// Optional search query used by the pop-out Agents window.
    var searchQuery = ""

    func isExpanded(_ id: String) -> Bool {
        showAllDetails || expandedIDs.contains(id)
    }

    mutating func toggleExpanded(_ id: String) {
        readings[id] = nil
        if showAllDetails {
            showAllDetails = false
            expandedIDs.remove(id)
        } else if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }
}

enum AgentTone: Equatable, Sendable {
    case blue
    case amber
    case mint
    case coral
    case neutral

    @MainActor var color: NSColor {
        switch self {
        case .blue: Palette.blue
        case .amber: Palette.amber
        case .mint: Palette.mint
        case .coral: Palette.coral
        case .neutral: Palette.secondary
        }
    }
}

struct CompactCacheChip: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case gauge(Double)
        case dot(String)
        case pill
    }

    let kind: Kind
    let text: String
    let tone: AgentTone
}

struct AgentCardAlert: Equatable, Sendable {
    let text: String
    let tone: AgentTone
}

struct ClaudeSectionModel: Equatable {
    let telemetry: ClaudeTelemetrySnapshot
    let geminiUsage: GeminiUsageSnapshot
    let rows: [AgentSessionRow]
    let now: Date
    /// By pid; tokens the session's transcript shows for the last 15 minutes
    /// and the subagents it started.
    var burns: [Int32: SessionBurn] = [:]
    /// By pid; prompt cache of the main thread and of recent subagents.
    var caches: [Int32: SessionCache] = [:]
    /// By pid; desktop sessions bound to a PR with Auto-fix on.
    var autoFix: [Int32: AutoFixSession] = [:]
    /// By pid; RAM and CPU from the 2 s sample.
    var processes: [Int32: ProcessUsage] = [:]
    /// By row ``AgentSessionRow/transcriptKey``; `.jsonl` files kept for each agent entity and its subagents.
    var transcripts: [String: AgentTranscriptGroup] = [:]
    /// By pid; who started an agent, for those another agent did.
    private let starters: [Int32: AgentStarter]
    /// By row; computed once, because every view asks several times.
    private var places: [String: AgentPlace] = [:]
    /// By row; the rows of the agents above it, nearest first.
    private var above: [String: [String]] = [:]
    /// By row; the board's name of whoever gave it its work, for the agents that work for one that is known.
    private var orderers: [String: String] = [:]
    /// False until agent-mail has answered once; until then nobody is known not to be in the mail list.
    var rosterRead = true
    let pendingQuestions: Set<String>
    /// How many mails wait for each chat, by inbox in lower case (`MailQueue.waitingCounts`).
    var waitingMail: [String: Int] = [:]
    /// All hosted relay peers from the roster. They are no rows, and `titlesByPeerName` knows them.
    private let hostedPeers: [AgentMailPeer]

    init(telemetry: ClaudeTelemetrySnapshot, geminiUsage: GeminiUsageSnapshot = .empty,
         sessions: ClaudeSessionsSnapshot, now: Date,
         burns: [Int32: SessionBurn] = [:], caches: [Int32: SessionCache] = [:],
         autoFix: [Int32: AutoFixSession] = [:], processes: [Int32: ProcessUsage] = [:],
         gemini: [GeminiSession] = [],
         peers: [AgentMailPeer] = [], pendingQuestions: Set<String> = [], hiddenSessions: Set<String> = [],
         shadow: WebChatShadow? = nil, transcripts: [String: AgentTranscriptGroup] = [:],
         starters: [Int32: AgentStarter] = [:], awaited: Set<String> = []) {
        self.telemetry = telemetry
        self.geminiUsage = geminiUsage
        self.rows = AgentSessionRow.merge(sessions.sessions, gemini: gemini, peers: peers, hiddenSessions: hiddenSessions,
                                          shadow: shadow, now: now).filter { row in
            switch row.subject {
            // A browser tab has no mail address and cannot get one.
            case .geminiWeb: false
            // A web chat runs elsewhere, and Alexander does not want to see chats they do not know (2026-12-29). Mail
            // to and from it goes on. One that they added with **+** is a `webChat` and stays.
            case .hosted: false
            // Signed in a moment ago; the reading under way tells who started it.
            case .peerOnly(let peer): !awaited.contains(peer.session.lowercased())
            default: true
            }
        }
        self.now = now
        self.burns = burns
        self.caches = caches
        self.autoFix = autoFix
        self.processes = processes
        self.transcripts = transcripts
        self.starters = starters
        self.pendingQuestions = pendingQuestions
        self.hostedPeers = peers.filter { $0.harnessKind == .cloud }
        self.places = Dictionary(rows.map { ($0.stableID, placed($0)) }, uniquingKeysWith: { first, _ in first })
        findOrderers()
        // A chat that Alexander named is a card of its own, unless it works for another one that they named: then it
        // stands below that one, in the same column.
        let named = Set(rows.filter { $0.platformLane == .renamed }.map(\.stableID))
        for row in rows where named.contains(row.stableID) && place(row).isHelper && named.isDisjoint(with: above[row.stableID] ?? []) {
            places[row.stableID] = .main(name: boardName(row))
        }
    }

    /// The board's row for an address, or for an agent that is not on the board one with what agent-mail says of it.
    func row(for peer: AgentMailPeer) -> AgentSessionRow {
        rows.first { $0.peer?.name == peer.name }
            ?? AgentSessionRow(subject: peer.harnessKind == .cloud ? .hosted(peer) : .peerOnly(peer))
    }

    func transcriptGroup(for row: AgentSessionRow) -> AgentTranscriptGroup? {
        guard !row.addressOnly, let key = row.transcriptKey else { return nil }
        return transcripts[key]
    }

    static let usageRowHeight: CGFloat = 42
    static let messageHeight: CGFloat = 24
    static let headerHeight: CGFloat = 28
    static let sessionsHeaderHeight: CGFloat = 34
    static let filterBarHeight: CGFloat = 28
    static let detailLineHeight: CGFloat = 14
    @MainActor static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    static let bottomPadding: CGFloat = 6
    /// A detached worker (detached shared-server `agy`, Claude `bg` daemon, scratchpad worker) idle
    /// for this long gets an alert.
    static let detachedColdThreshold: TimeInterval = 3_600

    /// Where the row stands on the board: main agent, helper, or not in the mail roster.
    func place(_ row: AgentSessionRow) -> AgentPlace { places[row.stableID] ?? placed(row) }

    private func placed(_ row: AgentSessionRow) -> AgentPlace {
        // Who signed out has no address any more; agent-mail keeps its row for a day.
        let peer = row.peer.flatMap { $0.signedOut == nil ? $0 : nil }
        func place(_ starter: AgentStarter? = nil, detached: Bool = false) -> AgentPlace {
            AgentPlace.of(address: peer?.messagingName, chain: peer?.chain ?? [], starter: starter, detached: detached)
        }
        switch row.subject {
        case .claude(let session, _):
            return place(starters[session.pid], detached: session.kind == "bg" || session.isScratchpadWorker)
        case .antigravity(let gemini, _):
            return place(ownPID(row).flatMap { starters[$0] }, detached: gemini.isDetached)
        case .hosted, .peerOnly:
            return place()
        case .webChat(let link):
            // Alexander put it here with +. It says what it is; it has no name to send to.
            return .main(name: "\(link.site) chat")
        case .geminiWeb:
            return .unlisted
        }
    }

    /// The process of this agent alone. All chats on the shared agy server have the server's.
    private func ownPID(_ row: AgentSessionRow) -> Int32? {
        row.session?.pid ?? row.gemini.flatMap { $0.isSharedServer ? nil : $0.pid }
    }

    /// The row's name on the board. An agent that is not in the mail roster has none.
    func boardName(_ row: AgentSessionRow) -> String {
        switch place(row) {
        case .main(let name), .helper(let name): name
        case .unlisted: rosterRead ? "Not in the mail list" : "The mail list is not read yet"
        }
    }

    /// How a helper's line begins: `↳` for work that somebody gave it, and `◦` when nobody knows who. Whose work it is
    /// stands behind its name, unless that agent is the one right above.
    /// - Parameter main: The name of the agent whose helpers these are, nil in a column without it.
    func lead(_ row: AgentSessionRow, below main: String?) -> (mark: String, whose: String?) {
        guard let orderer = orderers[row.stableID] else { return (main == nil ? "◦" : "↳", nil) }
        return ("↳", orderer == main ? nil : "for \(AgentPlace.short(orderer))")
    }

    /// Fills in for each row the rows above it, nearest first: agent-mail's word, then the agent that started it.
    private mutating func findOrderers() {
        var addresses: [String: String] = [:], others: [String: String] = [:], processes: [Int32: String] = [:]
        for row in rows {
            if let pid = ownPID(row) { processes[pid] = row.stableID }
            guard let peer = row.peer else { continue }
            for name in [peer.messagingName, peer.name] { addresses[AgentPlace.key(name)] = row.stableID }
            for name in peer.aliases { others[AgentPlace.key(name)] = row.stableID }
        }
        func found(_ name: String) -> String? {
            let key = AgentPlace.key(name)
            return addresses[key] ?? others[key]
        }
        func name(_ id: String) -> String? {
            switch places[id] {
            case .main(let name), .helper(let name): name
            case .unlisted, nil: nil
            }
        }
        for row in rows {
            let names = AgentPlace.orderers(row.peer?.chain ?? []) + [row.peer?.reportTo].compactMap { $0 }
            var starter: String?
            if let pid = ownPID(row), case .agent(let process) = starters[pid] { starter = processes[process] }
            let rowsAbove = (names.compactMap(found) + [starter].compactMap { $0 }).filter { $0 != row.stableID }
            if !rowsAbove.isEmpty { above[row.stableID] = rowsAbove }
            guard place(row).isHelper else { continue }
            // One that has ended has no row any more. agent-mail still knows its name.
            orderers[row.stableID] = names.first.map { found($0).flatMap(name) ?? $0 } ?? starter.flatMap(name)
        }
    }

    /// The main agent a helper stands below among these rows, over the helpers between them.
    private func boss(of row: AgentSessionRow, in shown: Set<String>) -> String? {
        var current = row.stableID
        var passed: Set<String> = [current]
        while let next = above[current]?.first(where: shown.contains), passed.insert(next).inserted {
            if case .main = places[next] { return next }
            current = next
        }
        return nil
    }

    /// True for background/detached workers.
    func isDetachedWorker(_ row: AgentSessionRow) -> Bool {
        switch row.subject {
        case .antigravity(let gemini, _):
            return gemini.isDetached
        case .claude(let session, let peer):
            return session.kind == "bg" || (peer == nil && session.isScratchpadWorker)
        case .geminiWeb, .webChat, .hosted, .peerOnly:
            return false
        }
    }

    /// Idle duration for a detached worker (0 while actively working).
    func detachedIdleSeconds(_ row: AgentSessionRow) -> TimeInterval? {
        guard isDetachedWorker(row) else { return nil }
        switch row.subject {
        case .antigravity(let gemini, _):
            if gemini.status.isWorking { return 0 }
            if let cache = gemini.cache { return cache.idle(now: now) }
            if let last = gemini.lastActiveAt { return max(0, now.timeIntervalSince(last)) }
            return nil
        case .claude(let session, _):
            if session.status.isWorking { return 0 }
            if let last = caches[session.pid]?.main?.lastRequestAt { return max(0, now.timeIntervalSince(last)) }
            return max(0, now.timeIntervalSince(session.updatedAt))
        default:
            return nil
        }
    }

    /// True when a detached worker has been idle/cold for at least 1 hour.
    func isDetachedCold(_ row: AgentSessionRow) -> Bool {
        guard let idle = detachedIdleSeconds(row) else { return false }
        return idle >= Self.detachedColdThreshold
    }

    /// A non-detached Claude Code session waiting on a cold prompt cache: its next turn would read
    /// its whole context again at full price. Clean mode tucks these behind `+N cold` / `Close N cold`.
    func isCold(_ row: AgentSessionRow) -> Bool {
        guard case .claude(let session, _) = row.subject,
              !isDetachedWorker(row),
              !session.status.isWorking,
              let cache = caches[session.pid]?.main else { return false }
        return !cache.isWarm(now: now)
    }

    /// Cold non-detached Claude Code sessions eligible for one-click handoff close.
    var coldRows: [AgentSessionRow] { rows.filter(isCold) }

    /// Every `agy` chat of this Mac, helpers and those a filter hides too: what **Close all agy** ends.
    var agySessions: [GeminiSession] { rows.compactMap(\.gemini).filter { $0.environment == .antigravity } }

    /// The button's words. The question names the chats that would lose a running turn.
    func closeAllAgyTitle(asking: Bool) -> String {
        let all = agySessions
        guard asking else { return "Close all \(all.count) agy" }
        let working = all.filter(\.status.isWorking).count
        return "Close all \(all.count) agy?" + (working > 0 ? " \(working) working" : "")
    }

    /// The commands that open the closed chats again, one line each.
    var agyResumeCommands: String { agySessions.map { AgySessionExit.resumeCommand($0, serverStopped: true) }.joined(separator: "\n") }

    /// The cold ones that Clean leaves out. An agent without a name waits for a role, cold or not, and a main agent
    /// stays while somebody works for it.
    var tuckedRows: [AgentSessionRow] {
        let all = Set(rows.map(\.stableID))
        let needed = Set(rows.filter { !isCold($0) }.compactMap { boss(of: $0, in: all) })
        return coldRows.filter { place($0) != .unlisted && !needed.contains($0.stableID) }
    }

    /// Rows shown for the active view options. `copyAllText()` never uses this filter and always
    /// exports every row in `rows`.
    func displayedRows(for options: AgentViewOptions = AgentViewOptions()) -> [AgentSessionRow] {
        let scoped: [AgentSessionRow]
        switch options.scope {
        case .all:
            // Keep active/open rows ahead of cold interactive Claude sessions so the list stays scannable.
            let nonCold = rows.filter { !isCold($0) }
            scoped = arranged(nonCold + coldRows)
        case .clean:
            let tucked = options.includeCold ? [] : Set(tuckedRows.map(\.stableID))
            scoped = arranged(rows.filter { !tucked.contains($0.stableID) })
        }
        let query = options.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return scoped }
        return scoped.filter { row in
            let fields: [String] = [
                boardName(row),
                chatTitle(row) ?? "",
                row.harnessBadge,
                row.context,
                row.fullWorkspace ?? "",
                status(row).turnText
            ]
            return fields.contains { $0.lowercased().contains(query) }
        }
    }

    private func arranged(_ rows: [AgentSessionRow]) -> [AgentSessionRow] {
        let indices = Dictionary(rows.enumerated().map { ($1.stableID, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = Set(indices.keys)
        return AgentBoardOrder.arranged(rows, place: place, boss: { boss(of: $0, in: shown).flatMap { indices[$0] } })
    }

    /// The helpers that stand below their own main agent in a list of rows, each with that agent's name. The others
    /// belong to an agent of another column or to none here, and must not look like its neighbour's.
    func attachedHelpers(in shown: [AgentSessionRow]) -> [String: String] {
        let ids = Set(shown.map(\.stableID))
        var main: (id: String, name: String)?
        var attached: [String: String] = [:]
        for row in shown {
            switch place(row) {
            case .main(let name): main = (row.stableID, name)
            case .helper: if let main, boss(of: row, in: ids) == main.id { attached[row.stableID] = main.name }
            case .unlisted: main = nil
            }
        }
        return attached
    }

    /// Primary transcript path (if any) for quick Copy path / Show in Finder actions.
    func primaryTranscriptPath(for row: AgentSessionRow) -> String? {
        transcriptGroup(for: row)?.current?.path
    }

    /// The small second line: what the chat is about, since its address alone does not tell one from another
    /// (Alexander, 2026-12-24). A blocked turn says first what it waits for, a card that works for another agent then for
    /// whom, and a hosted chat has only its mail. How many subagents work stands before the title, which is what a narrow
    /// card cuts off.
    /// - Parameter countsMail: False where **Read** beside it has the number.
    func cardSubtitle(_ row: AgentSessionRow, countsMail: Bool = true) -> String? {
        var parts: [String] = []
        switch row.subject {
        case .claude(let session, _):
            if session.status == .waiting, let reason = session.waitingFor, !reason.isEmpty { parts.append(reason) }
        case .hosted(let peer) where countsMail:
            if peer.openRequests > 0 { parts.append("\(peer.openRequests) open") }
            if peer.unreadCount > 0 { parts.append("\(peer.unreadCount) unread") }
        case .antigravity, .geminiWeb, .webChat, .hosted, .peerOnly:
            break
        }
        if let orderer = orderers[row.stableID] { parts.append("↳ for \(AgentPlace.short(orderer))") }
        if let subagents = workingSubagents(row) { parts.append("\(subagents) working") }
        if let title = chatTitle(row) { parts.append(title) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What stands small behind a helper's name. How many subagents work comes first, because the line is cut off at its end,
    /// and without "working", which the state beside it says already.
    func helperSubtitle(_ row: AgentSessionRow, below main: String?) -> String? {
        let parts = [workingSubagents(row), lead(row, below: main).whose, chatTitle(row)].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A subagent of Claude Code that wrote nothing for this long is taken for stopped. A command may run that long.
    private static let subagentQuiet: TimeInterval = 600

    /// How many subagents an agent has at work right now, nil for none. Nobody says so for Claude Code, so their logs tell.
    func workingSubagents(_ row: AgentSessionRow) -> String? {
        let count = row.gemini?.subagents.count { $0.status == "working" }
            ?? row.session.flatMap { caches[$0.pid] }?.unfinished.count { now.timeIntervalSince($0) < Self.subagentQuiet } ?? 0
        return count == 0 ? nil : "\(count) \(count == 1 ? "subagent" : "subagents")"
    }

    /// The inbox of an agent, as agent-mail's store names it.
    func inbox(_ row: AgentSessionRow) -> String? {
        row.peer.map { "\($0.harness):\($0.session)".lowercased() }
    }

    /// The transcript that ends on a question to Alexander, for a Claude Code session that asks one.
    func questionLog(_ row: AgentSessionRow) -> String? {
        guard let session = row.session, burns[session.pid]?.asksUser == true, status(row).turn == .asksYou else { return nil }
        return primaryTranscriptPath(for: row)
    }

    /// How many texts **Read** has for an agent.
    func readable(_ row: AgentSessionRow) -> Int {
        (inbox(row).flatMap { waitingMail[$0] } ?? 0) + (questionLog(row) == nil ? 0 : 1)
    }

    /// What the chat is called where it runs: the name it was given, else its automatic title.
    func chatTitle(_ row: AgentSessionRow) -> String? {
        let burn = row.session.flatMap { burns[$0.pid] }
        // The registry has the name of the conversation that runs now. A title given with `/rename` is remembered
        // for the process, so after a `/clear` or a `/resume` it can be the one before.
        let current = row.session?.registryName
        let given = [burn?.customTitle].compactMap { $0 }.first { current == nil || $0 == current }
        let own = row.session.flatMap { Self.isDerived($0) ? nil : $0.registryName }
        let names = [given, own, burn?.title, current, row.gemini?.title, row.peer?.label]
        let shown = row.peer?.messagingName.lowercased()
        return names.compactMap { $0 }.first { !$0.isEmpty && $0.lowercased() != shown && "cloud-" + $0.lowercased() != shown }
    }

    /// The title of every chat that has an inbox, the hosted ones too, which are no rows: a checklist names its author.
    var titlesByPeerName: [String: String] {
        Dictionary((rows + hostedPeers.map { AgentSessionRow(subject: .hosted($0)) }).compactMap { row in row.peer.flatMap { peer in chatTitle(row).map { (peer.name, $0) } } },
                   uniquingKeysWith: { first, _ in first })
    }

    /// Claude Code calls a session without a name after its folder, `vitals-08`, which says nothing about it.
    private static func isDerived(_ session: ClaudeSession) -> Bool {
        guard let name = session.registryName else { return true }
        let folder = URL(fileURLWithPath: session.cwd).lastPathComponent
        return name.hasPrefix(folder + "-") && name.count == folder.count + 3
    }

    /// The command that opens this conversation again. The ID is the one the running session has now, so it is
    /// right after a `/clear`, a `/resume` and a restart too. It goes into a terminal, so only a UUID will do.
    func resumeCommand(_ row: AgentSessionRow) -> String? {
        func claude(_ id: String) -> String? { UUID(uuidString: id) == nil ? nil : "claude --resume \(id)" }
        if let session = row.session { return claude(session.sessionId) }
        if let peer = row.peer, peer.harnessKind == .claude { return claude(peer.session) }
        guard let gemini = row.gemini, gemini.environment == .antigravity, UUID(uuidString: gemini.sessionId) != nil else { return nil }
        return AgySessionExit.resumeCommand(gemini)
    }

    /// High-signal alert strip shown on collapsed cards for critical states only.
    func cardAlert(_ row: AgentSessionRow) -> AgentCardAlert? {
        switch row.subject {
        case .claude(let session, _):
            if session.terminalClosed {
                return AgentCardAlert(text: "Terminal closed · pid \(session.pid)", tone: .coral)
            }
            if isDetachedCold(row), let idle = detachedIdleSeconds(row) {
                return AgentCardAlert(text: "Detached worker · cold \(PromptCacheText.idle(idle))", tone: .amber)
            }
            if let fix = autoFix[session.pid], let state = autoFixState(session) {
                let tone: AgentTone = switch state {
                case .watching: .blue
                case .working: .amber
                case .failing: .coral
                case .ready: .mint
                case .approval, .closed: .neutral
                }
                return AgentCardAlert(text: "\(AutoFix.marker(fix.pr)) · \(state.label)", tone: tone)
            }
            return nil
        case .antigravity(let gemini, _):
            if gemini.terminalClosed {
                let suffix = gemini.pid.map { " · pid \($0)" } ?? ""
                return AgentCardAlert(text: "Terminal closed\(suffix)", tone: .coral)
            }
            if isDetachedCold(row), let idle = detachedIdleSeconds(row) {
                return AgentCardAlert(text: "Detached · cold \(PromptCacheText.idle(idle))", tone: .amber)
            }
            return nil
        default:
            return nil
        }
    }

    /// How full the chat is now: its tokens, and the number that makes 100 %, if it is known.
    private func fill(_ row: AgentSessionRow) -> (tokens: Int, window: Int?)? {
        let fill: (tokens: Int, window: Int?)? = switch row.subject {
        case .claude(let session, _): burns[session.pid].map { (tokens: $0.lastContext ?? $0.counts.context, window: TokenFormat.defaultContextWindow) }
        case .antigravity(let gemini, _): (gemini.lastContext ?? gemini.averageContext).map { (tokens: $0, window: gemini.contextWindow) }
        case .geminiWeb, .webChat, .hosted, .peerOnly: nil
        }
        return fill.flatMap { $0.tokens > 0 ? $0 : nil }
    }

    /// `180k (35%) ctx` for VoiceOver. The number of calls stands in the CLI only.
    func contextText(_ row: AgentSessionRow) -> String {
        fill(row).map { TokenFormat.shortContext($0.tokens, window: $0.window ?? 0) } ?? row.gemini?.contextText ?? ""
    }

    /// Compact context/activity readout for the right side of a card's telemetry line.
    func compactContext(_ row: AgentSessionRow) -> (text: String, tone: AgentTone) {
        switch row.subject {
        case .claude, .antigravity:
            guard let fill = self.fill(row) else { return (contextText(row), .neutral) }
            guard let pct = TokenFormat.contextPercent(fill.tokens, window: fill.window ?? 0) else {
                return (TokenFormat.count(Double(fill.tokens)), .neutral)
            }
            return ("\(pct)%", pct >= 90 ? .coral : pct >= 75 ? .amber : .neutral)
        case .geminiWeb(let gemini):
            if gemini.isActiveTab { return ("active", .mint) }
            if let at = gemini.lastActiveAt {
                let age = Format.age(since: at, now: now)
                return (age == "just now" ? age : "\(age) ago", .neutral)
            }
            return ("", .neutral)
        case .webChat(let link):
            let age = Format.age(since: link.addedAt, now: now)
            return (age == "just now" ? "added" : "\(age) ago", .neutral)
        case .hosted(let peer):
            if let at = peer.lastCallAt {
                let age = Format.age(since: at, now: now)
                return (age == "just now" ? age : "\(age) ago", .neutral)
            }
            return ("", .neutral)
        case .peerOnly:
            return ("", .neutral)
        }
    }

    /// Compact cache chip for collapsed cards (never shows "Cache expiry not reported" noise).
    func compactCacheChip(_ row: AgentSessionRow) -> CompactCacheChip? {
        guard let cache = status(row).cache else { return nil }
        if cache.ttlSource == .estimated {
            let elapsed = PromptCacheText.idle(now.timeIntervalSince(cache.lastRequestAt))
            switch cache.implicitWarmth(now: now) {
            case .fresh:
                return CompactCacheChip(
                    kind: .dot(cache.lastRequestMissed ? "◐" : "●"),
                    text: elapsed,
                    tone: cache.lastRequestMissed ? .amber : .mint
                )
            case .variable:
                return CompactCacheChip(kind: .dot("◐"), text: elapsed, tone: .amber)
            case .likelyCold:
                return CompactCacheChip(kind: .dot("○"), text: elapsed, tone: .coral)
            }
        }
        if !cache.isWarm(now: now) {
            return CompactCacheChip(kind: .pill, text: "cold", tone: .coral)
        }
        let secs = Int(cache.remaining(now: now))
        let clock = secs >= 60 ? "\(secs / 60)m" : "\(secs)s"
        let tone: AgentTone = cache.isExpiring(now: now) ? .amber : .mint
        return CompactCacheChip(kind: .gauge(cache.fractionLeft(now: now)), text: clock, tone: tone)
    }

    struct AgentLaneGroup: Equatable, Identifiable {
        let lane: AgentPlatformLane
        let rows: [AgentSessionRow]
        var id: AgentPlatformLane { lane }
    }

    /// The columns that have somebody, in fixed left-to-right order: Claude Code, agy, Renamed, claude.ai, gemini.google.com.
    func displayedLanes(for options: AgentViewOptions = AgentViewOptions()) -> [AgentLaneGroup] {
        let visible = displayedRows(for: options)
        return AgentPlatformLane.allCases.compactMap { lane in
            let laneRows = arranged(visible.filter { $0.platformLane == lane })
            return laneRows.isEmpty ? nil : AgentLaneGroup(lane: lane, rows: laneRows)
        }
    }

    /// Whom **Message all** and **Message everyone** write to: every agent with a card among these rows that agent-mail
    /// takes mail for. Never one that works for another agent, whoever started it (Alexander, 2026-12-29), unless they
    /// named it: their mail to all renamed agents is for each of those (2026-12-31).
    func messagePeers(in rows: [AgentSessionRow]) -> [AgentMailPeer] {
        let children = Set(self.rows.flatMap { $0.gemini?.subagents ?? [] }.map { $0.id.lowercased() })
        return rows.compactMap { row in
            guard let peer = row.messagePeer, !children.contains(peer.session.lowercased()) else { return nil }
            if case .main = place(row) { return peer }
            return peer.isNamed ? peer : nil
        }
    }

    /// The menu's width: as wide as its platform columns like to be, and never narrower than for two of them, because
    /// the launcher and the quotas stand side by side above.
    @MainActor
    func menuWidth(for options: AgentViewOptions, maxWidth: CGFloat = 1_240) -> CGFloat {
        let columns = max(2, displayedLanes(for: options).count)
        let idealColumn: CGFloat = switch columns {
        case 2: 320
        case 3: 294
        default: 274
        }
        let gap: CGFloat = columns >= 4 ? 8 : 10
        let outerMargins: CGFloat = 24
        let ideal = CGFloat(columns) * idealColumn + CGFloat(columns - 1) * gap + outerMargins
        return min(ideal, max(MenuBarController.menuWidth, maxWidth))
    }

    /// Height of the Agents header with its filter bar.
    func headerBlockHeight(showsFilterBar: Bool) -> CGFloat {
        Self.sessionsHeaderHeight + (showsFilterBar ? Self.filterBarHeight : 0) + Self.bottomPadding
    }

    /// Height of the Claude and Gemini quotas beside the launcher.
    var quotaHeight: CGFloat {
        Self.headerHeight + usageBlockHeight + Self.bottomPadding
    }

    /// The prompt for the chat that takes over what closed cold sessions left: their names,
    /// folders, log files and the way back, as they are known now.
    func handoff(for sessions: [ClaudeSession]) -> String? {
        ColdSessionHandoff.prompt(sessions.compactMap { session in
            guard let row = rows.first(where: { $0.session?.pid == session.pid }) else { return nil }
            let name = row.primary(title: title(row))
            return ColdSessionHandoff.Closed(
                name: name.isEmpty ? session.sessionId : name,
                workspace: (session.cwd as NSString).abbreviatingWithTildeInPath,
                logFiles: transcriptGroup(for: row)?.allPaths ?? [],
                resume: ClaudeSessionExit.resumeCommand(session))
        })
    }

    /// Compact combined quota bars: Claude limits followed directly by Gemini limits.
    var usageBars: [UsageBarItem] {
        let claude = telemetry.usage.rows.map {
            UsageBarItem(id: "claude:\($0.id)", label: $0.label, detail: $0.detail, fraction: $0.fraction)
        }
        let gemini = geminiUsage.usage.rows.map {
            UsageBarItem(id: "gemini:\($0.id)", label: $0.label, detail: $0.detail, fraction: $0.fraction)
        }
        return claude + gemini
    }

    private var usageBlockHeight: CGFloat {
        let messageHeight: CGFloat = telemetry.usage.unavailableMessage != nil ? Self.messageHeight : 0
        return messageHeight + CGFloat(usageBars.count) * Self.usageRowHeight
    }

    func status(_ row: AgentSessionRow) -> AgentRowStatus {
        let pending = row.peer.map { pendingQuestions.contains($0.name) } ?? false
        let turn: ClaudeSessionsSnapshot.Turn
        let cache: PromptCache?
        let isHosted: Bool
        switch row.subject {
        case .claude(let session, _):
            turn = ClaudeSessionsSnapshot.turn(session.status, asksUser: burns[session.pid]?.asksUser == true,
                                               terminalClosed: session.terminalClosed)
            cache = caches[session.pid]?.main
            isHosted = false
        case .antigravity(let gemini, _), .geminiWeb(let gemini):
            turn = geminiTurn(gemini)
            cache = gemini.cache.map(PromptCache.init(implicit:))
            isHosted = false
        case .hosted, .webChat:
            turn = .unknown
            cache = nil
            isHosted = true
        case .peerOnly:
            turn = .unknown
            cache = nil
            isHosted = false
        }
        return AgentRowStatus(turn: pending && turn != .terminalClosed ? .asksYou : turn,
                              pendingQuestion: pending,
                              cache: cache,
                              isHosted: isHosted)
    }

    private func geminiTurn(_ gemini: GeminiSession) -> ClaudeSessionsSnapshot.Turn {
        if gemini.terminalClosed { return .terminalClosed }
        switch gemini.status {
        case .working: return .working
        case .idle: return gemini.asksUser ? .asksYou : .done
        case .open: return .open
        case .unknown: return .unknown
        }
    }

    /// The row's titles, each with what it is, so none passes for a name to send to. A name
    /// the top line already shows is left out.
    func titles(_ row: AgentSessionRow) -> [(label: String, text: String)] {
        let shown = row.peer.map { [$0.name, $0.messagingName].map { $0.lowercased() } } ?? []
        func fresh(_ name: String) -> Bool {
            !name.isEmpty && !shown.contains(name.split(whereSeparator: \.isWhitespace).joined(separator: "-").lowercased())
        }
        switch row.subject {
        case .claude(let session, let peer):
            if let burn = burns[session.pid] {
                var titles: [(label: String, text: String)] = []
                if let own = burn.customTitle, fresh(own) { titles.append(("your rename", own)) }
                if let auto = burn.title, auto != burn.customTitle, fresh(auto) { titles.append(("auto title", auto)) }
                if !titles.isEmpty { return titles }
            }
            if let label = peer?.label, fresh(label) { return [("label", label)] }
            return []
        case .antigravity(let gemini, let peer):
            if peer != nil, let title = gemini.title, fresh(title) { return [("title", title)] }
            if let label = peer?.label, fresh(label) { return [("label", label)] }
            return []
        case .geminiWeb, .webChat:
            return []
        case .hosted(let peer):
            if peer.hasRedundantCloudLabel { return [] }
            return fresh(peer.label) ? [("label", peer.label)] : []
        case .peerOnly(let peer):
            return fresh(peer.label) ? [("label", peer.label)] : []
        }
    }

    func title(_ row: AgentSessionRow) -> String? {
        let texts = titles(row).map(\.text)
        return texts.isEmpty ? nil : texts.joined(separator: " · ")
    }

    func autoFixState(_ session: ClaudeSession) -> AutoFixState? {
        autoFix[session.pid].map { AutoFix.state($0, busy: session.status.isWorking) }
    }

    @MainActor
    func detailLines(_ row: AgentSessionRow, width: CGFloat) -> [SessionLine] {
        let status = status(row)
        let cacheText = status.cacheText(at: now)
        if row.addressOnly { return [SessionLine(cacheText, Palette.detail)] }
        var lines: [SessionLine] = []
        switch row.subject {
        case .claude(let session, _):
            if session.terminalClosed {
                lines.append(SessionLine("their terminal is gone, nobody can type to them · pid \(session.pid)", Palette.coral))
            }
            lines += sessionDetails(session)
            lines.append(status.cache.map { cacheLine(cacheText, $0) } ?? SessionLine(cacheText, Palette.detail))
            if let hint = caches[session.pid]?.hint {
                lines.append(SessionLine(hint, Palette.detail))
            }
        case .antigravity(let gemini, _):
            if gemini.terminalClosed {
                let suffix = gemini.pid.map { " · pid \($0)" } ?? ""
                lines.append(SessionLine("their terminal is gone, nobody can type to them\(suffix)", Palette.coral))
            }
            lines.append(status.cache.map { cacheLine(cacheText, $0) } ?? SessionLine(cacheText, Palette.detail))
        case .geminiWeb(let gemini):
            var parts: [String] = []
            if gemini.isActiveTab { parts.append("active tab") }
            if let shortURL = gemini.shortURL { parts.append(shortURL) }
            if !parts.isEmpty { lines.append(SessionLine(parts.joined(separator: " · "), Palette.detail)) }
        case .webChat(let link):
            let age = Format.age(since: link.addedAt, now: now)
            let ageText = age == "just now" ? age : "\(age) ago"
            lines.append(SessionLine("added \(ageText) · \(link.url.replacingOccurrences(of: "https://", with: ""))",
                                     Palette.detail))
        case .hosted(let peer):
            var parts: [String] = []
            if let at = peer.lastCallAt {
                let age = Format.age(since: at, now: now)
                let ageText = age == "just now" ? age : "\(age) ago"
                parts.append("last call \(ageText)")
            }
            if peer.openRequests > 0 {
                parts.append(peer.openRequests == 1 ? "1 open" : "\(peer.openRequests) open")
            }
            if peer.unreadCount > 0 {
                parts.append("\(peer.unreadCount) unread")
            }
            parts.append("hosted relay inbox")
            lines.append(SessionLine(parts.joined(separator: " · "), Palette.detail))
        case .peerOnly:
            lines.append(status.cache.map { cacheLine(cacheText, $0) } ?? SessionLine(cacheText, Palette.detail))
        }
        if let compact = transcriptGroup(for: row)?.compactLine {
            lines.append(SessionLine(compact, Palette.detail))
        }
        if !row.earlierNames.isEmpty {
            lines.append(SessionLine("formerly " + row.earlierNames.joined(separator: ", "), Palette.detail))
        }
        for index in lines.indices {
            let textWidth = (lines[index].plain as NSString).size(withAttributes: [.font: Self.detailFont]).width
            lines[index].rows = textWidth > width - 4 ? 2 : 1
        }
        return lines
    }

    @MainActor
    private func sessionDetails(_ session: ClaudeSession) -> [SessionLine] {
        var lines: [SessionLine] = []
        if let fix = autoFix[session.pid], let state = autoFixState(session) {
            lines.append(SessionLine(segments: [
                .init(state.label, Palette.autoFix(state)),
                .init(" · " + AutoFix.reference(fix.pr), Palette.detail)
            ]))
            lines.append(SessionLine(AutoFix.checks(fix), Palette.detail))
            var process = AutoFix.event(fix.activity, now: now, working: state == .working) + " · pid \(session.pid)"
            let usage = processes[session.pid]
            if let bytes = usage?.footprintBytes { process += " · \(Format.megabytes(bytes))" }
            if let cpu = usage?.cpuPercent { process += " · \(String(format: "%.1f", cpu))% CPU" }
            lines.append(SessionLine(process, Palette.detail))
        }
        return lines
    }

    /// Green while warm, yellow under a fifth of the TTL, red when cold.
    /// Differentiate Without Color adds the word as well. The text's bar cells
    /// become a drawn gauge: at this size "░" looked nearly solid, and five
    /// cells moved once in twelve minutes.
    @MainActor
    private func cacheLine(_ text: String, _ cache: PromptCache) -> SessionLine {
        let color: NSColor
        var text = text
        if cache.ttlSource == .estimated {
            switch cache.implicitWarmth(now: now) {
            case .fresh:
                color = cache.lastRequestMissed ? Palette.amber : Palette.mint
            case .variable:
                color = Palette.amber
            case .likelyCold:
                color = Palette.coral
            }
        } else if !cache.isWarm(now: now) {
            color = Palette.coral
        } else if cache.isExpiring(now: now) {
            color = Palette.amber
            if Palette.differentiateWithoutColor { text += " · expiring" }
        } else {
            color = Palette.mint
        }
        // Tint just the state and its clock. Keep historical counts legible.
        guard let mark = text.lastIndex(where: { $0 == "●" || $0 == "◐" || $0 == "○" }) else {
            return SessionLine(text, Palette.detail)
        }
        let state = text[mark...]
        let end = state.range(of: " · ")?.lowerBound ?? state.endIndex
        var segments: [SessionLine.Segment] = [.init(String(text[..<mark]), Palette.detail)]
        let clock = state[..<end]
        let isCell: (Character) -> Bool = { $0 == "▓" || $0 == "░" }
        if cache.ttlSource != .estimated, let first = clock.firstIndex(where: isCell), let last = clock.lastIndex(where: isCell) {
            let cells = first..<clock.index(after: last)
            segments.append(.init(String(state[..<cells.lowerBound]), color))
            segments.append(.init(String(state[cells]), color, gauge: cache.fractionLeft(now: now)))
            segments.append(.init(String(state[cells.upperBound..<end]), color))
        } else {
            segments.append(.init(String(state[..<end]), color))
        }
        segments.append(.init(String(state[end...]), Palette.detail))
        return SessionLine(segments: segments)
    }

    /// Structured labeled summary used by row click copy and Copy all.
    private func sessionCopy(for row: AgentSessionRow) -> AgentSessionCopy {
        let primary = row.primary(title: title(row))
        let isAddress = row.peer != nil
        let rowStatus = status(row)
        let cacheText = rowStatus.cacheText(at: now)

        if row.addressOnly {
            return AgentSessionCopy(
                primary: primary,
                isAddress: isAddress,
                harness: row.peer?.harness,
                cacheStats: cacheText
            )
        }

        let harness: String?
        var modelLabel: String?
        var hasEffort = false
        var state: String?
        var pid: Int32?
        var workspace: String?
        var conversationId: String?
        var sessionId: String?
        var url: String?
        var contextBurn: String?
        var autoFixLines: [String] = []
        var cacheStats: String?
        var cacheHint: String?

        switch row.subject {
        case .claude(let session, let peer):
            let base = peer?.harness ?? AgentHarness.claude.rawValue
            var meta = [session.displayKind]
            if let version = session.version { meta.append("Claude Code \(version)") }
            harness = "\(base) (\(meta.joined(separator: ", ")))"
            pid = session.pid
            if session.terminalClosed {
                state = session.statusText
            } else if rowStatus.turn == .asksYou && session.status == .idle {
                state = "idle (asks you)"
            } else {
                state = session.statusText
            }
            workspace = session.cwd
            sessionId = session.sessionId
            if let burn = burns[session.pid] { contextBurn = burn.long }
            autoFixLines = autoFixSummaryLines(for: session)
            cacheStats = cacheText
            cacheHint = caches[session.pid]?.hint
        case .antigravity(let gemini, let peer):
            harness = gemini.environment.rawValue
            if let displayModel = gemini.displayModel {
                modelLabel = displayModel
                hasEffort = AgentSessionCopy.hasEffort(forDisplayModel: displayModel)
            }
            pid = gemini.ownPID
            let baseState: String
            if gemini.terminalClosed {
                baseState = gemini.statusText
            } else if rowStatus.turn == .asksYou && gemini.status == .idle {
                baseState = "asks you"
            } else {
                baseState = gemini.statusText
            }
            state = gemini.isDetached ? "\(baseState) (detached on shared server)"
                : gemini.isSharedServer ? "\(baseState) (shared server)" : baseState
            workspace = gemini.cwd ?? (peer?.cwd.isEmpty == false ? peer?.cwd : nil)
            conversationId = gemini.sessionId
            if !gemini.shortBurn.isEmpty { contextBurn = gemini.shortBurn }
            cacheStats = cacheText
        case .geminiWeb(let gemini):
            harness = [gemini.environment.rawValue, gemini.browser].compactMap { $0 }.joined(separator: " · ")
            var tabState = gemini.isActiveTab ? "active tab" : gemini.status.rawValue
            if let at = gemini.lastActiveAt, !gemini.isActiveTab {
                let age = Format.age(since: at, now: now)
                let ageText = age == "just now" ? age : "\(age) ago"
                tabState += " · last active \(ageText)"
            }
            state = tabState
            url = gemini.url
        case .webChat(let link):
            harness = row.context
            state = "added by address"
            url = link.url
        case .hosted(let peer):
            harness = row.context
            if let at = peer.lastCallAt {
                let age = Format.age(since: at, now: now)
                let ageText = age == "just now" ? age : "\(age) ago"
                state = "hosted · last call \(ageText)"
            } else {
                state = "hosted · hosted relay inbox"
            }
        case .peerOnly(let peer):
            harness = peer.harness
            state = rowStatus.pendingQuestion ? "asks you" : nil
            if !peer.cwd.isEmpty { workspace = peer.cwd }
            cacheStats = cacheText
        }

        let labeledTitles = titles(row).filter { $0.text != primary }.map {
            AgentSessionCopy.LabeledValue(label: $0.label, value: $0.text)
        }

        return AgentSessionCopy(
            primary: primary,
            isAddress: isAddress,
            harness: harness,
            originalAddress: row.originalAddress,
            earlierNames: row.earlierNames,
            model: modelLabel,
            hasEffort: hasEffort,
            state: state,
            pid: pid,
            workspace: workspace,
            conversationId: conversationId,
            sessionId: sessionId,
            url: url,
            titles: labeledTitles,
            contextBurn: contextBurn,
            autoFixLines: autoFixLines,
            cacheStats: cacheStats,
            cacheHint: cacheHint
        )
    }

    /// What the Copy buttons take. The logs are read only for its text.
    func agentCopy(for row: AgentSessionRow) -> AgentCopy {
        AgentCopy(summary: sessionCopy(for: row), logs: transcriptGroup(for: row))
    }

    static let copyHelp = "Copy who this agent is and the log of their chat, for another agent"
    static let copyFullHelp = "Copy all of it: earlier logs, every subagent's log, their note and what else is kept of them"

    func copyText(for row: AgentSessionRow, full: Bool = false) -> String {
        agentCopy(for: row).text(full: full)
    }

    /// Each agent as **Copy** gives it. With all subagents of all agents nobody could paste it.
    func copyAllText() -> String {
        AgentSessionCopy.joinBlocks(rows.map { copyText(for: $0) })
    }

    private func autoFixSummaryLines(for session: ClaudeSession) -> [String] {
        guard let fix = autoFix[session.pid], let fixState = autoFixState(session) else { return [] }
        var lines = [
            "\(fixState.label) · \(AutoFix.reference(fix.pr))",
            AutoFix.checks(fix)
        ]
        var process = AutoFix.event(fix.activity, now: now, working: fixState == .working)
        let usage = processes[session.pid]
        if let bytes = usage?.footprintBytes { process += " · \(Format.megabytes(bytes))" }
        if let cpu = usage?.cpuPercent { process += " · \(String(format: "%.1f", cpu))% CPU" }
        lines.append(process)
        return lines
    }
}

struct ProcessUsage: Equatable {
    let cpuPercent: Double?
    let footprintBytes: UInt64?
}

/// One line of a session row, in one or more colors.
struct SessionLine: Equatable {
    struct Segment: Equatable {
        let text: String
        let color: NSColor
        /// Drawn in place of the text as a gauge filled to this share, 0...1. `plain`, the
        /// tooltip and what VoiceOver reads keep the text.
        let gauge: Double?

        init(_ text: String, _ color: NSColor, gauge: Double? = nil) {
            self.text = text
            self.color = color
            self.gauge = gauge
        }
    }

    let segments: [Segment]
    var indent: CGFloat = 0
    /// 1, or 2 when the text wraps. What **Read** shows has more.
    var rows = 1

    init(segments: [Segment], indent: CGFloat = 0) {
        self.segments = segments
        self.indent = indent
    }

    init(_ text: String, _ color: NSColor, indent: CGFloat = 0) {
        self.init(segments: [Segment(text, color)], indent: indent)
    }

    var plain: String { segments.map(\.text).joined() }

    /// Without the cells that stand for the gauge.
    var spoken: String { segments.filter { $0.gauge == nil }.map(\.text).joined().replacing("  ", with: " ") }

    /// The same line for a SwiftUI window. What has no colour of its own takes the one around it.
    @MainActor
    var text: Text {
        segments.reduce(Text(verbatim: "")) { line, segment in
            guard let gauge = segment.gauge, let drawn = Self.gauge(gauge, color: segment.color, font: .systemFont(ofSize: 11)).image else {
                let part = Text(verbatim: segment.text)
                return Text("\(line)\(segment.color == Palette.detail ? part : part.foregroundStyle(Color(nsColor: segment.color)))")
            }
            return Text("\(line)\(Text(Image(nsImage: drawn)).baselineOffset(1))")
        }
    }

    @MainActor
    func attributed(_ font: NSFont) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = rows > 1 ? .byWordWrapping : .byTruncatingTail
        let result = NSMutableAttributedString()
        for segment in segments {
            let attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: segment.color, .font: font, .paragraphStyle: paragraph
            ]
            if let gauge = segment.gauge {
                let drawn = NSMutableAttributedString(attachment: Self.gauge(gauge, color: segment.color, font: font))
                drawn.addAttributes(attributes, range: NSRange(location: 0, length: drawn.length))
                result.append(drawn)
            } else {
                result.append(NSAttributedString(string: segment.text, attributes: attributes))
            }
        }
        return result
    }

    /// A capsule as wide as four digits and half a capital high, centred on the capitals:
    /// a dim track and the share that is left on it. A share above zero stays at least a
    /// dot, so the last minute is not an empty track. Increase Contrast outlines the track.
    @MainActor
    static func gauge(_ fraction: Double, color: NSColor, font: NSFont) -> NSTextAttachment {
        let height = max(4, (font.capHeight * 0.62).rounded())
        let size = NSSize(width: height * 9, height: height)
        let share = max(0, min(1, fraction))
        let outlined = Palette.increaseContrast
        let image = NSImage(size: size, flipped: false) { rect in
            let radius = rect.height / 2
            let track = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            color.withAlphaComponent(0.24).setFill()
            track.fill()
            if share > 0 {
                var filled = rect
                filled.size.width = max(rect.height, (rect.width * share).rounded())
                color.setFill()
                NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
            }
            if outlined {
                let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
                color.setStroke()
                outline.stroke()
            }
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: ((font.capHeight - height) / 2).rounded(), width: size.width, height: height)
        return attachment
    }
}
