import AppKit
import VitalsClaude
import VitalsCore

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

    enum LayoutMode: String, CaseIterable, Equatable, Sendable {
        case columns
        case list
    }

    var scope: Scope = .clean
    /// Default is side-by-side platform columns (`Claude Code`, `agy`, `claude.ai`, `gemini.google.com`).
    var layout: LayoutMode = .columns
    /// In `.clean` mode, reveals active/warm detached workers (< 1h idle) without switching to `.all`.
    var includeActiveDetached = false
    /// In `.clean` mode, reveals cold interactive Claude sessions without switching to `.all`.
    var includeCold = false
    /// Default is compact 2-line cards; true expands every card's details.
    var showAllDetails = false
    /// Individually expanded card IDs (`AgentSessionRow.stableID`) when `showAllDetails` is false.
    var expandedIDs: Set<String> = []
    /// Optional search query used by the pop-out Agents window.
    var searchQuery = ""

    func isExpanded(_ id: String) -> Bool {
        showAllDetails || expandedIDs.contains(id)
    }

    mutating func toggleExpanded(_ id: String) {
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
    let pendingQuestions: Set<String>
    /// All hosted relay peers from the roster, kept so `mailActivity` feeds `lastCallAt` to Message agents'
    /// 60-min quiet filter even after a hosted chat leaves Active Sessions.
    private let hostedPeers: [AgentMailPeer]

    init(telemetry: ClaudeTelemetrySnapshot, geminiUsage: GeminiUsageSnapshot = .empty,
         sessions: ClaudeSessionsSnapshot, now: Date,
         burns: [Int32: SessionBurn] = [:], caches: [Int32: SessionCache] = [:],
         autoFix: [Int32: AutoFixSession] = [:], processes: [Int32: ProcessUsage] = [:],
         gemini: [GeminiSession] = [],
         peers: [AgentMailPeer] = [], pendingQuestions: Set<String> = [], hiddenSessions: Set<String> = [],
         shadow: WebChatShadow? = nil, transcripts: [String: AgentTranscriptGroup] = [:]) {
        self.telemetry = telemetry
        self.geminiUsage = geminiUsage
        self.rows = AgentSessionRow.merge(sessions.sessions, gemini: gemini, peers: peers, hiddenSessions: hiddenSessions,
                                          shadow: shadow, now: now)
        self.now = now
        self.burns = burns
        self.caches = caches
        self.autoFix = autoFix
        self.processes = processes
        self.transcripts = transcripts
        self.pendingQuestions = pendingQuestions
        self.hostedPeers = peers.filter { $0.harnessKind == .cloud }
        // What a protected session costs or how warm it is stays out of the model, so no view or rule has it.
        for row in rows where Self.isProtected(row) {
            guard let pid = row.session?.pid else { continue }
            self.caches[pid] = nil
            self.burns[pid] = burns[pid]?.withoutUsage
        }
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
    static let sectionDividerHeight: CGFloat = 9
    static let detailLineHeight: CGFloat = 14
    @MainActor static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    static let bottomPadding: CGFloat = 6
    /// Detached workers (detached shared-server `agy`, Claude `bg` daemon, scratchpad workers) stay
    /// hidden in the Clean default view until they have been idle/cold for at least one hour.
    static let detachedColdThreshold: TimeInterval = 3_600

    /// True for background/detached workers that shouldn't clutter the Clean default view while
    /// actively working or recently idle (< 1h).
    func isDetachedWorker(_ row: AgentSessionRow) -> Bool {
        switch row.subject {
        case .antigravity(let gemini, _):
            return gemini.isDetached
        case .claude(let session, let peer):
            return !Self.isProtected(session, peer: peer) && (session.kind == "bg" || (peer == nil && session.isScratchpadWorker))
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

    /// True when a detached worker has been idle/cold for at least 1 hour and should surface in Clean view.
    func isDetachedCold(_ row: AgentSessionRow) -> Bool {
        guard let idle = detachedIdleSeconds(row) else { return false }
        return idle >= Self.detachedColdThreshold
    }

    /// True when a detached worker is tucked away in the Clean default view (working or idle < 1h,
    /// and not blocked waiting on the user or orphaned with a closed terminal).
    func isHiddenDetachedWorker(_ row: AgentSessionRow) -> Bool {
        guard isDetachedWorker(row), !isDetachedCold(row) else { return false }
        let turn = status(row).turn
        return turn != .needsYou && turn != .terminalClosed
    }

    /// A non-detached Claude Code session waiting on a cold prompt cache: its next turn would read
    /// its whole context again at full price. Clean mode tucks these behind `+N cold` / `Close N`.
    func isCold(_ row: AgentSessionRow) -> Bool {
        guard case .claude(let session, let peer) = row.subject, !Self.isProtected(session, peer: peer),
              !isDetachedWorker(row),
              !session.status.isWorking,
              let cache = caches[session.pid]?.main else { return false }
        return !cache.isWarm(now: now)
    }

    /// No rule about idling, cache or cost looks at such a session.
    static func isProtected(_ session: ClaudeSession, peer: AgentMailPeer?) -> Bool {
        let kept = ProtectedSessionStore.shared.current
        return kept.protects(session) || peer.map(kept.protects) == true
    }

    static func isProtected(_ row: AgentSessionRow) -> Bool {
        if case .claude(let session, let peer) = row.subject { return isProtected(session, peer: peer) }
        return row.peer.map(ProtectedSessionStore.shared.current.protects) == true
    }

    /// Detached workers hidden in Clean default mode (working or < 1h idle).
    var hiddenDetachedRows: [AgentSessionRow] { rows.filter(isHiddenDetachedWorker) }
    /// Cold non-detached Claude Code sessions eligible for one-click handoff close.
    var coldRows: [AgentSessionRow] { rows.filter(isCold) }

    /// Rows shown for the active view options. `copyAllText()` never uses this filter and always
    /// exports every row in `rows`.
    func displayedRows(for options: AgentViewOptions = AgentViewOptions()) -> [AgentSessionRow] {
        let scoped: [AgentSessionRow]
        switch options.scope {
        case .all:
            // Keep active/open rows ahead of cold interactive Claude sessions so the list stays scannable.
            let nonCold = rows.filter { !isCold($0) }
            scoped = nonCold + coldRows
        case .clean:
            scoped = rows.filter { row in
                if isHiddenDetachedWorker(row) && !options.includeActiveDetached { return false }
                if isCold(row) && !options.includeCold { return false }
                return true
            }
        }
        let query = options.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return scoped }
        return scoped.filter { row in
            let fields: [String] = [
                row.primary(title: title(row)),
                row.originalAddress ?? "",
                row.earlierNames.joined(separator: " "),
                title(row) ?? "",
                row.harnessBadge,
                row.context,
                row.fullWorkspace ?? "",
                status(row).turnText
            ]
            return fields.contains { $0.lowercased().contains(query) }
        }
    }

    /// Primary transcript path (if any) for quick Copy log / Reveal actions.
    func primaryTranscriptPath(for row: AgentSessionRow) -> String? {
        transcriptGroup(for: row)?.current?.path
    }

    /// Compact identity subtitle shown only when it adds real recognition on a collapsed card
    /// (for example a human title under a hash-based `@neon-…` address, or a Claude `waitingFor` reason).
    func cardSubtitle(_ row: AgentSessionRow) -> String? {
        switch row.subject {
        case .antigravity(let gemini, let peer):
            guard let title = gemini.title, !title.isEmpty else { return nil }
            let primary = row.primary(title: self.title(row))
            if primary == title { return nil }
            // Show the title cleanly whenever the top address is an auto-generated peer hash or differs.
            if peer != nil { return title }
            return nil
        case .claude(let session, _):
            if session.status == .waiting, let reason = session.waitingFor, !reason.isEmpty {
                return reason
            }
            return nil
        case .geminiWeb(let gemini):
            return gemini.shortURL
        case .hosted(let peer):
            var parts: [String] = []
            if peer.openRequests > 0 { parts.append("\(peer.openRequests) open") }
            if peer.unreadCount > 0 { parts.append("\(peer.unreadCount) unread") }
            if !peer.hasRedundantCloudLabel, !peer.label.isEmpty {
                parts.insert(peer.label, at: 0)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .webChat, .peerOnly:
            return nil
        }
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

    /// Compact context/activity readout for the right side of a card's telemetry line.
    func compactContext(_ row: AgentSessionRow) -> (text: String, tone: AgentTone) {
        if Self.isProtected(row) { return ("", .neutral) }
        switch row.subject {
        case .claude(let session, _):
            guard let burn = burns[session.pid] else { return ("", .neutral) }
            let ctx = burn.counts.calls > 0 ? burn.counts.context : (burn.lastContext ?? 0)
            let pct = ctx > 0 ? TokenFormat.contextPercent(ctx) : nil
            let tone: AgentTone = if let pct {
                pct >= 90 ? .coral : pct >= 75 ? .amber : .neutral
            } else { .neutral }
            if burn.counts.calls > 0, let pct {
                return ("×\(burn.counts.calls) · \(pct)%", tone)
            }
            if let pct { return ("\(pct)%", tone) }
            return (burn.short, .neutral)
        case .antigravity(let gemini, _):
            let ctx = gemini.lastContext ?? gemini.averageContext ?? 0
            let pct = ctx > 0 ? TokenFormat.contextPercent(ctx) : nil
            let tone: AgentTone = if let pct {
                pct >= 90 ? .coral : pct >= 75 ? .amber : .neutral
            } else { .neutral }
            if gemini.recentCalls > 0, let pct {
                return ("×\(gemini.recentCalls) · \(pct)%", tone)
            }
            if let pct { return ("\(pct)%", tone) }
            if gemini.recentCalls > 0 { return ("×\(gemini.recentCalls)", .neutral) }
            return ("", .neutral)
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

    /// Non-empty platform lanes in fixed left-to-right order: Claude Code, agy, claude.ai, gemini.google.com.
    func displayedLanes(for options: AgentViewOptions = AgentViewOptions()) -> [AgentLaneGroup] {
        let visible = displayedRows(for: options)
        return AgentPlatformLane.allCases.compactMap { lane in
            let laneRows = visible.filter { $0.platformLane == lane }
            return laneRows.isEmpty ? nil : AgentLaneGroup(lane: lane, rows: laneRows)
        }
    }

    /// True when the menu renders side-by-side platform columns (>= 2 non-empty lanes in Columns mode).
    func usesMultiColumnLayout(for options: AgentViewOptions) -> Bool {
        options.layout == .columns && displayedLanes(for: options).count >= 2
    }

    /// Adaptive menu width: 388pt for single-column/List, widening cleanly for 2-4 side-by-side platform lanes.
    @MainActor
    func menuWidth(for options: AgentViewOptions, maxWidth: CGFloat = 1_240) -> CGFloat {
        let lanes = displayedLanes(for: options)
        guard options.layout == .columns, lanes.count >= 2 else { return MenuBarController.menuWidth }
        let idealColumn: CGFloat = switch lanes.count {
        case 2: 320
        case 3: 294
        default: 274
        }
        let gap: CGFloat = lanes.count >= 4 ? 8 : 10
        let outerMargins: CGFloat = 24
        let ideal = CGFloat(lanes.count) * idealColumn + CGFloat(lanes.count - 1) * gap + outerMargins
        return min(ideal, max(MenuBarController.menuWidth, maxWidth))
    }

    /// Height of the top header block (Claude + Quotas + Agents header + filter bar).
    /// When `embeddedUsageOnly` is true (wide multi-column mode where the Launcher sits beside Quotas
    /// in a separate top row), this block holds only the compact single-row Agents toolbar.
    func headerBlockHeight(showsFilterBar: Bool, wideToolbar: Bool = false) -> CGFloat {
        if wideToolbar {
            return Self.sessionsHeaderHeight + (showsFilterBar ? Self.filterBarHeight : 0) + Self.bottomPadding
        }
        return Self.headerHeight + usageBlockHeight + Self.sectionDividerHeight + Self.sessionsHeaderHeight
            + (showsFilterBar ? Self.filterBarHeight : 0) + Self.bottomPadding
    }

    /// Height needed for the standalone Claude + Gemini quota panel when placed beside LauncherView.
    var quotaOnlyHeight: CGFloat {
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

    var statusByPeerName: [String: AgentRowStatus] {
        var result: [String: AgentRowStatus] = [:]
        for row in rows {
            if let name = row.peer?.name { result[name] = status(row) }
        }
        return result
    }

    /// What "All agents" in Message agents filters on: each Claude Code session's last API
    /// request, each agy chat's last transcript step, and which agy conversations are subagents.
    var mailActivity: AgentMailActivity {
        var activity = AgentMailActivity()
        for row in rows {
            switch row.subject {
            case .claude(let session, _):
                if let last = caches[session.pid]?.main?.lastRequestAt {
                    activity.lastActive[session.sessionId.lowercased()] = last
                }
            case .antigravity(let gemini, _), .geminiWeb(let gemini):
                if let last = gemini.lastActiveAt { activity.lastActive[gemini.sessionId.lowercased()] = last }
                for child in gemini.subagents {
                    activity.subagentSessions.insert(child.id.lowercased())
                    if let modified = child.modifiedAt { activity.lastActive[child.id.lowercased()] = modified }
                }
            case .webChat, .hosted, .peerOnly:
                break
            }
        }
        for peer in hostedPeers {
            if let last = peer.lastCallAt {
                activity.lastActive[peer.session.lowercased()] = last
            }
        }
        return activity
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
        // Only the top line is the name to send to. Each value under it says what it is.
        let primary = row.primary(title: title(row))
        for title in titles(row) where title.text != primary {
            lines.append(SessionLine(segments: [.init("\(title.label): ", Palette.detail),
                                                .init(title.text, Palette.secondary)]))
        }
        if let original = row.originalAddress { lines.append(SessionLine("original address: \(original)", Palette.detail)) }
        if !row.earlierNames.isEmpty {
            lines.append(SessionLine("earlier name: \(row.earlierNames.joined(separator: ", "))", Palette.detail))
        }
        switch row.subject {
        case .claude(let session, _):
            if session.terminalClosed {
                lines.append(SessionLine("its terminal is gone, nobody can type to it · pid \(session.pid)", Palette.coral))
            }
            lines += sessionDetails(session)
            if Self.isProtected(row) { break }
            lines.append(status.cache.map { cacheLine(cacheText, $0) } ?? SessionLine(cacheText, Palette.detail))
            if let hint = caches[session.pid]?.hint {
                lines.append(SessionLine(hint, Palette.detail))
            }
        case .antigravity(let gemini, _):
            if gemini.terminalClosed {
                let suffix = gemini.pid.map { " · pid \($0)" } ?? ""
                lines.append(SessionLine("its terminal is gone, nobody can type to it\(suffix)", Palette.coral))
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

    /// Hover text: effective TTL and where it came from, expiry, request counts.
    func cacheTooltip(_ session: ClaudeSession) -> String? {
        guard let cache = caches[session.pid], let main = cache.main else { return nil }
        return cacheTooltip(main, subagents: cache.subagents)
    }

    func cacheTooltip(_ main: PromptCache, subagents: [SubagentCache] = []) -> String {
        let clock = DateFormatter.localizedString(from: main.expiresAt, dateStyle: .none, timeStyle: .short)
        let lifetime = PromptCacheText.ttl(main.ttl)
        var text: String
        switch main.ttlSource {
        case .estimated:
            let elapsed = PromptCacheText.idle(now.timeIntervalSince(main.lastRequestAt))
            text = "implicit cache (no fixed TTL): last call \(elapsed) ago"
            if let lastHit = main.lastHitRatio {
                text += " (last hit \(Int((lastHit * 100).rounded()))%)"
            }
            text += "; overall hit \(Int((main.hitRatio * 100).rounded()))% across \(main.requests) requests, \(main.misses) evictions"
            if main.missRecacheTokens > 0 { text += " (re-paid \(PromptCacheText.kilo(main.missRecacheTokens)))" }
            if main.compactions > 0 {
                text += ", \(main.compactions) \(main.compactions == 1 ? "compaction" : "compactions")"
            }
            text += "; measured Neon eviction risk: <5m ~1%, 5-30m ~17%, 30-60m ~29%, 60-90m ~44%, 90m+ ~97%"
            return text
        case .observed, .setting, .standard:
            let source: String
            switch main.ttlSource {
            case .observed: source = "from the cache bucket the last request wrote"
            case .setting: source = "from promptCacheTtl / CLAUDE_CODE_PROMPT_CACHE_TTL"
            default: source = "default for the main conversation"
            }
            text = "prompt cache: TTL \(lifetime) \(source); "
                + (main.isWarm(now: now) ? "expires \(clock)" : "went cold \(clock)")
        }
        text += "; \(main.requests) requests, hit \(Int((main.hitRatio * 100).rounded()))%, \(main.misses) misses"
        if main.missRecacheTokens > 0 { text += " re-paid \(PromptCacheText.kilo(main.missRecacheTokens))" }
        for subagent in subagents {
            text += "\n" + PromptCacheText.subagentLine(subagent, now: now)
        }
        if !subagents.isEmpty { text += "\nsubagents get 5m unless subagentPromptCacheTtl says otherwise" }
        return text
    }

    /// Structured labeled summary used by row click copy, Copy all, and hover tooltips.
    func sessionCopy(
        for row: AgentSessionRow,
        maxSubagents: Int? = nil,
        includeCacheDetail: Bool = false
    ) -> AgentSessionCopy {
        let primary = row.primary(title: title(row))
        let isAddress = row.peer != nil
        let rowStatus = status(row)
        let cacheText = rowStatus.cacheText(at: now)
        let group = transcriptGroup(for: row)
        let transcriptPaths = group?.detailPathLines(maxSubagents: maxSubagents) ?? []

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
        var cacheDetailLines: [String] = []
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
            autoFixLines = autoFixSummaryLines(for: session)
            if Self.isProtected(row) { break }
            if let burn = burns[session.pid] { contextBurn = burn.long }
            cacheStats = cacheText
            if includeCacheDetail, let detail = cacheTooltip(session) {
                cacheDetailLines = detail.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            }
            cacheHint = caches[session.pid]?.hint
        case .antigravity(let gemini, let peer):
            harness = gemini.environment.rawValue
            if let displayModel = gemini.displayModel {
                modelLabel = displayModel
                hasEffort = AgentSessionCopy.hasEffort(forDisplayModel: displayModel)
            }
            pid = gemini.pid
            let baseState: String
            if gemini.terminalClosed {
                baseState = gemini.statusText
            } else if rowStatus.turn == .asksYou && gemini.status == .idle {
                baseState = "asks you"
            } else {
                baseState = gemini.statusText
            }
            state = gemini.isDetached ? "\(baseState) (detached)" : baseState
            workspace = gemini.cwd ?? (peer?.cwd.isEmpty == false ? peer?.cwd : nil)
            conversationId = gemini.sessionId
            if !gemini.shortBurn.isEmpty { contextBurn = gemini.shortBurn }
            cacheStats = cacheText
            if includeCacheDetail, let cache = rowStatus.cache {
                cacheDetailLines = [cacheTooltip(cache)]
            }
        case .geminiWeb(let gemini):
            harness = [gemini.environment.rawValue, gemini.browser].compactMap { $0 }.joined(separator: " · ")
            var tabState = gemini.isActiveTab ? "active tab" : gemini.status.rawValue
            if let at = gemini.lastActiveAt {
                if !gemini.isActiveTab {
                    let age = Format.age(since: at, now: now)
                    let ageText = age == "just now" ? age : "\(age) ago"
                    tabState += " · last active \(ageText)"
                } else if includeCacheDetail {
                    let clock = DateFormatter.localizedString(from: at, dateStyle: .none, timeStyle: .short)
                    tabState += " · last active \(clock)"
                }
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
            cacheDetailLines: cacheDetailLines,
            cacheHint: cacheHint,
            transcriptPaths: transcriptPaths
        )
    }

    func copyText(for row: AgentSessionRow) -> String {
        sessionCopy(for: row).text
    }

    func copyAllText() -> String {
        AgentSessionCopy.joinBlocks(rows.map { copyText(for: $0) })
    }

    func tooltipLines(for row: AgentSessionRow) -> [String] {
        sessionCopy(for: row, maxSubagents: 12, includeCacheDetail: true).lines()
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
    /// 1, or 2 when the text wraps.
    var rows = 1

    init(segments: [Segment], indent: CGFloat = 0) {
        self.segments = segments
        self.indent = indent
    }

    init(_ text: String, _ color: NSColor, indent: CGFloat = 0) {
        self.init(segments: [Segment(text, color)], indent: indent)
    }

    var plain: String { segments.map(\.text).joined() }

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
