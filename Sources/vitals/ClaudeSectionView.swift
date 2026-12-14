import AppKit
import VitalsClaude
import VitalsCore

struct ClaudeSectionModel: Equatable {
    let telemetry: ClaudeTelemetrySnapshot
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

    init(telemetry: ClaudeTelemetrySnapshot, sessions: ClaudeSessionsSnapshot, now: Date,
         burns: [Int32: SessionBurn] = [:], caches: [Int32: SessionCache] = [:],
         autoFix: [Int32: AutoFixSession] = [:], processes: [Int32: ProcessUsage] = [:],
         gemini: [GeminiSession] = [],
         peers: [AgentMailPeer] = [], pendingQuestions: Set<String> = [], hiddenSessions: Set<String> = [],
         transcripts: [String: AgentTranscriptGroup] = [:]) {
        self.telemetry = telemetry
        self.rows = AgentSessionRow.merge(sessions.sessions, gemini: gemini, peers: peers, hiddenSessions: hiddenSessions, now: now)
        self.now = now
        self.burns = burns
        self.caches = caches
        self.autoFix = autoFix
        self.processes = processes
        self.transcripts = transcripts
        self.pendingQuestions = pendingQuestions
        self.hostedPeers = peers.filter { $0.harness == "cloud" }
    }

    func transcriptGroup(for row: AgentSessionRow) -> AgentTranscriptGroup? {
        guard !row.addressOnly, let key = row.transcriptKey else { return nil }
        return transcripts[key]
    }

    static let usageRowHeight: CGFloat = 42
    static let messageHeight: CGFloat = 24
    static let headerHeight: CGFloat = 28
    static let sessionsHeaderHeight: CGFloat = 36
    static let sessionRowHeight: CGFloat = 37
    static let moreHeight: CGFloat = 20
    static let detailLineHeight: CGFloat = 14
    @MainActor static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    static let bottomPadding: CGFloat = 6
    static let maxSessionRows = 6

    /// How many agents the block shows before "Show n more". The menu lowers it until the
    /// block fits the screen without scrolling.
    var sessionRowLimit = ClaudeSectionModel.maxSessionRows

    /// A Claude Code session that waits on a cold prompt cache: its next turn would read its whole
    /// context again at full price. The block folds these away, and "or close" ends them.
    func isCold(_ row: AgentSessionRow) -> Bool {
        guard let session = row.session, !session.status.isWorking, let cache = caches[session.pid]?.main else { return false }
        return !cache.isWarm(now: now)
    }

    /// Every agent except the cold sessions, in the list's order.
    var openRows: [AgentSessionRow] { rows.filter { !isCold($0) } }
    var coldRows: [AgentSessionRow] { rows.filter(isCold) }

    var visibleSessions: [AgentSessionRow] {
        Array(openRows.prefix(sessionRowLimit))
    }

    /// Behind "Show n more sessions": the agents that did not fit, then the cold sessions.
    var foldedSessions: [AgentSessionRow] {
        Array(openRows.dropFirst(sessionRowLimit)) + coldRows
    }

    var hiddenSessionCount: Int { foldedSessions.count }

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

    /// The largest number of agents, up to `maxSessionRows`, whose rows fit into `available` points
    /// together with the block's fixed parts. At least one agent is shown.
    @MainActor
    func rowLimit(fitting available: CGFloat, width: CGFloat) -> Int {
        let usageCount = telemetry.usage.rows.count
        let fixed = Self.headerHeight + (usageCount == 0 ? Self.messageHeight : CGFloat(usageCount) * Self.usageRowHeight)
            + Self.sessionsHeaderHeight + Self.bottomPadding
        var used = fixed
        var limit = 0
        let open = openRows
        let folded = rows.count - open.count
        for row in open.prefix(Self.maxSessionRows) {
            let height = Self.rowHeight(detailLines(row, width: width))
            let more = open.count > limit + 1 || folded > 0 ? Self.moreHeight : 0
            if limit > 0, used + height + more > available { break }
            used += height
            limit += 1
        }
        return max(1, limit)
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
            if let session = row.session, let last = caches[session.pid]?.main?.lastRequestAt {
                activity.lastActive[session.sessionId.lowercased()] = last
            }
            guard let gemini = row.gemini else { continue }
            if let last = gemini.lastActiveAt { activity.lastActive[gemini.sessionId.lowercased()] = last }
            for child in gemini.subagents {
                activity.subagentSessions.insert(child.id.lowercased())
                if let modified = child.modifiedAt { activity.lastActive[child.id.lowercased()] = modified }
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
        if let session = row.session {
            turn = ClaudeSessionsSnapshot.turn(session.status, asksUser: burns[session.pid]?.asksUser == true,
                                               terminalClosed: session.terminalClosed)
        } else if let gemini = row.gemini {
            if gemini.terminalClosed {
                turn = .terminalClosed
            } else {
                switch gemini.status {
                case .working: turn = .working
                case .idle: turn = gemini.asksUser ? .asksYou : .done
                case .open: turn = .open
                case .unknown: turn = .unknown
                }
            }
        } else {
            turn = .unknown
        }
        return AgentRowStatus(turn: pending && turn != .terminalClosed ? .asksYou : turn, pendingQuestion: pending,
                              cache: row.session.flatMap { caches[$0.pid]?.main }
                                  ?? row.gemini?.cache.map(PromptCache.init(implicit:)),
                              isHosted: row.peer?.harness == "cloud")
    }

    /// The row's titles, each with what it is, so none passes for a name to send to. A name
    /// the top line already shows is left out.
    func titles(_ row: AgentSessionRow) -> [(label: String, text: String)] {
        let shown = row.peer.map { [$0.name, $0.messagingName].map { $0.lowercased() } } ?? []
        func fresh(_ name: String) -> Bool {
            !name.isEmpty && !shown.contains(name.split(whereSeparator: \.isWhitespace).joined(separator: "-").lowercased())
        }
        if let pid = row.session?.pid, let burn = burns[pid] {
            var titles: [(label: String, text: String)] = []
            if let own = burn.customTitle, fresh(own) { titles.append(("your rename", own)) }
            if let auto = burn.title, auto != burn.customTitle, fresh(auto) { titles.append(("auto title", auto)) }
            if !titles.isEmpty { return titles }
        }
        if let gemini = row.gemini, row.peer != nil, let title = gemini.title, fresh(title) {
            return [("title", title)]
        }
        if let peer = row.peer, peer.harness == "cloud",
           peer.name.lowercased() == "cloud-\(peer.label.lowercased())" {
            return []
        }
        if let label = row.peer?.label, fresh(label) { return [("label", label)] }
        return []
    }

    func title(_ row: AgentSessionRow) -> String? {
        let texts = titles(row).map(\.text)
        return texts.isEmpty ? nil : texts.joined(separator: " · ")
    }

    func height(with details: [[SessionLine]]) -> CGFloat {
        let usageCount = telemetry.usage.rows.count
        let usageHeight = usageCount == 0 ? Self.messageHeight : CGFloat(usageCount) * Self.usageRowHeight
        return Self.headerHeight + usageHeight + Self.sessionsHeaderHeight
            + details.reduce(0) { $0 + Self.rowHeight($1) }
            + (hiddenSessionCount > 0 ? Self.moreHeight : 0) + Self.bottomPadding
    }

    static func rowHeight(_ lines: [SessionLine]) -> CGFloat {
        sessionRowHeight + CGFloat(lines.reduce(0) { $0 + $1.rows }) * detailLineHeight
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
        if let session = row.session {
            if session.terminalClosed {
                lines.append(SessionLine("its terminal is gone, nobody can type to it · pid \(session.pid)", Palette.coral))
            }
            lines += sessionDetails(session)
        } else if let gemini = row.gemini {
            if gemini.terminalClosed {
                let suffix = gemini.pid.map { " · pid \($0)" } ?? ""
                lines.append(SessionLine("its terminal is gone, nobody can type to it\(suffix)", Palette.coral))
            }
            if gemini.environment == .geminiApp {
                var parts: [String] = []
                if gemini.isActiveTab { parts.append("active tab") }
                if let shortURL = gemini.shortURL { parts.append(shortURL) }
                if !parts.isEmpty { lines.append(SessionLine(parts.joined(separator: " · "), Palette.detail)) }
            }
        }
        if let peer = row.peer, peer.harness == "cloud" {
            if let at = peer.lastCallAt {
                let age = Format.age(since: at, now: now)
                let ageText = age == "just now" ? age : "\(age) ago"
                lines.append(SessionLine("last call \(ageText) · hosted relay inbox", Palette.detail))
            } else {
                lines.append(SessionLine("hosted relay inbox", Palette.detail))
            }
        } else if row.gemini?.environment != .geminiApp {
            // A Claude Code session and an agy chat get the same line; a browser tab has no cache to read.
            if let cache = status.cache {
                lines.append(cacheLine(cacheText, cache))
            } else {
                lines.append(SessionLine(cacheText, Palette.detail))
            }
        }
        if let pid = row.session?.pid, let hint = caches[pid]?.hint {
            lines.append(SessionLine(hint, Palette.detail))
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
        if !cache.isWarm(now: now) {
            color = Palette.coral
        } else if cache.isExpiring(now: now) {
            color = Palette.amber
            if Palette.differentiateWithoutColor { text += " · expiring" }
        } else {
            color = Palette.mint
        }
        // Tint just the state and its clock. Keep historical counts legible.
        guard let mark = text.lastIndex(where: { $0 == "●" || $0 == "○" }) else {
            return SessionLine(text, Palette.detail)
        }
        let state = text[mark...]
        let end = state.range(of: " · ")?.lowerBound ?? state.endIndex
        var segments: [SessionLine.Segment] = [.init(String(text[..<mark]), Palette.detail)]
        let clock = state[..<end]
        let isCell: (Character) -> Bool = { $0 == "▓" || $0 == "░" }
        if let first = clock.firstIndex(where: isCell), let last = clock.lastIndex(where: isCell) {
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
            text = "implicit cache: agy reports no lifetime, \(lifetime) is an estimate from this Mac's transcripts; "
                + (main.isWarm(now: now) ? "likely warm until \(clock)" : "likely cold since \(clock)")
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

        if let session = row.session {
            let base = row.peer?.harness ?? "claude"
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
            if includeCacheDetail, let detail = cacheTooltip(session) {
                cacheDetailLines = detail.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            }
            cacheHint = caches[session.pid]?.hint
        } else if let gemini = row.gemini {
            switch gemini.environment {
            case .antigravity:
                harness = gemini.environment.rawValue
                if let displayModel = gemini.displayModel {
                    modelLabel = displayModel
                    hasEffort = AgentSessionCopy.hasEffort(forDisplayModel: displayModel)
                }
                pid = gemini.pid
                if gemini.terminalClosed {
                    state = gemini.statusText
                } else if rowStatus.turn == .asksYou && gemini.status == .idle {
                    state = "asks you"
                } else {
                    state = gemini.statusText
                }
                workspace = gemini.cwd ?? (row.peer?.cwd.isEmpty == false ? row.peer?.cwd : nil)
                conversationId = gemini.sessionId
                if !gemini.shortBurn.isEmpty { contextBurn = gemini.shortBurn }
                cacheStats = cacheText
                if includeCacheDetail, let cache = rowStatus.cache {
                    cacheDetailLines = [cacheTooltip(cache)]
                }
            case .geminiApp:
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
            }
        } else if let peer = row.peer, peer.harness == "cloud" {
            harness = row.context
            if let at = peer.lastCallAt {
                let age = Format.age(since: at, now: now)
                let ageText = age == "just now" ? age : "\(age) ago"
                state = "hosted · last call \(ageText)"
            } else {
                state = "hosted · hosted relay inbox"
            }
        } else {
            harness = row.peer?.harness
            state = rowStatus.pendingQuestion ? "asks you" : nil
            if let cwd = row.peer?.cwd, !cwd.isEmpty { workspace = cwd }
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

@MainActor
final class ClaudeSectionView: NSView {
    private static let horizontalInset: CGFloat = 16
    private let contentWidth: CGFloat
    private let sectionLabel = NSTextField(labelWithString: "Claude")
    private let statusBadge = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let sessionsLabel = NSTextField(labelWithString: "Agents")
    private let sessionsDetail = NSTextField(labelWithString: "")
    private let copyAllLabel = FlashLabel(text: "Copy all")
    private let refreshLabel = FlashLabel(text: "Refresh")
    /// Asks for fresh usage numbers and sessions. The caption says when they were last read.
    var onRefresh: (@MainActor () -> Void)?
    private let moreButton = NSButton(title: "", target: nil, action: nil)
    private let closeColdButton = NSButton(title: "", target: nil, action: nil)
    /// "or close" was clicked once: until when a second click ends the cold sessions.
    private var closeArmedUntil: Date?
    private var closingCold = false
    /// What the last close did, shown in the button's place for a minute, also in the view that
    /// replaces this one when the list changes.
    static var closedNote: (text: String, until: Date)?
    /// Ends the sessions and reports the ones that are gone. Replaced by the interaction checks,
    /// which must not signal a process.
    var endSessions: @MainActor ([ClaudeSession], @escaping @MainActor @Sendable ([ClaudeSession]) -> Void) -> Void = { sessions, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let ended = sessions.filter { ClaudeSessionExit.end($0) != .stillRunning }
            DispatchQueue.main.async { finished(ended) }
        }
    }
    private var usageRows: [MetricBarView] = []
    private var sessionRows: [ClaudeSessionRowView] = []
    private weak var sectionItem: NSMenuItem?
    private var remainingItems: [NSMenuItem] = []
    private(set) var sessionsExpanded = false
    private var details: [[SessionLine]]
    private var model: ClaudeSectionModel
    /// Replaced by interaction checks so clipboard tests never touch the user's pasteboard.
    var copyText: @MainActor (String) -> Void = Clipboard.copy

    init(model: ClaudeSectionModel, width: CGFloat = 352) {
        self.model = model
        let contentWidth = width - Self.horizontalInset * 2
        self.contentWidth = contentWidth
        details = model.visibleSessions.map { model.detailLines($0, width: contentWidth) }
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: model.height(with: details)))

        sectionLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        sectionLabel.textColor = Palette.primary

        statusBadge.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        statusBadge.alignment = .center
        statusBadge.drawsBackground = true
        statusBadge.wantsLayer = true
        statusBadge.layer?.cornerRadius = 8
        statusBadge.layer?.masksToBounds = true

        messageLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        messageLabel.lineBreakMode = .byTruncatingTail

        sessionsLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        sessionsLabel.textColor = Palette.primary
        sessionsDetail.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        sessionsDetail.lineBreakMode = .byTruncatingTail

        moreButton.isBordered = false
        moreButton.alignment = .left
        moreButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        moreButton.contentTintColor = Palette.secondary
        moreButton.target = self
        moreButton.action = #selector(toggleRemainingSessions)

        closeColdButton.isBordered = false
        closeColdButton.alignment = .left
        closeColdButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        closeColdButton.target = self
        closeColdButton.action = #selector(closeColdClicked)
        closeColdButton.setAccessibilityLabel("Close cold sessions")

        copyAllLabel.toolTip = "Copy every agent, including hidden ones"
        copyAllLabel.setAccessibilityLabel("Copy all agents")
        copyAllLabel.onClick = { [weak self] in
            guard let self else { return }
            self.copyText(self.model.copyAllText())
        }

        addSubview(sectionLabel)
        addSubview(statusBadge)
        addSubview(messageLabel)
        addSubview(sessionsLabel)
        addSubview(sessionsDetail)
        refreshLabel.setAccessibilityLabel("Refresh Claude")
        refreshLabel.onClick = { [weak self] in self?.onRefresh?() }
        addSubview(copyAllLabel)
        addSubview(refreshLabel)
        addSubview(moreButton)
        addSubview(closeColdButton)
        rebuildRows()
        apply()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// "Refresh · 1m ago": the small button in the block's header, in place of a menu row.
    func setRefreshHint(_ hint: String) {
        refreshLabel.setText("Refresh · \(hint)")
        refreshLabel.setAccessibilityValue(hint)
        needsLayout = true
    }

    func add(to menu: NSMenu, expanded: Bool) {
        let item = NSMenuItem.wrapping(self, width: frame.width)
        menu.addItem(item)
        sectionItem = item
        sessionsExpanded = expanded
        updateRemainingSessions()
    }

    @objc private func toggleRemainingSessions() {
        sessionsExpanded.toggle()
        updateRemainingSessions()
    }

    private func updateRemainingSessions() {
        let count = model.hiddenSessionCount
        moreButton.isHidden = count == 0
        moreButton.title = sessionsExpanded ? "Show fewer sessions"
            : "Show \(count) more \(count == 1 ? "session" : "sessions")"
        moreButton.setAccessibilityExpanded(sessionsExpanded)
        updateCloseCold()

        guard let sectionItem, let menu = sectionItem.menu else { return }
        let remainingCount = sessionsExpanded ? count : 0
        while remainingItems.count > remainingCount {
            menu.removeItem(remainingItems.removeLast())
        }
        guard remainingCount > 0 else { return }

        // Each additional session is its own menu item so AppKit can scroll a long list.
        let firstIndex = menu.index(of: sectionItem) + 1
        for (offset, session) in model.foldedSessions.enumerated() {
            let lines = model.detailLines(session, width: contentWidth)
            let height = ClaudeSectionModel.rowHeight(lines)
            if offset < remainingItems.count, let row = remainingItems[offset].view as? ClaudeSessionRowView,
               row.frame.height == height {
                row.update(session, model: model, lines: lines)
                continue
            }
            let row = ClaudeSessionRowView(horizontalInset: Self.horizontalInset)
            row.copyText = { [weak self] text in self?.copyText(text) }
            // Exit on a cold session leaves the handoff prompt on the clipboard, not only the way back.
            row.endSession = { [weak self] session, finished in
                guard let self else { return }
                let model = self.model
                guard model.rows.contains(where: { $0.session?.pid == session.pid && model.isCold($0) }) else {
                    self.copyText(ClaudeSessionExit.resumeCommand(session))
                    self.endSessions([session]) { ended in finished(ended.isEmpty ? .stillRunning : .exited) }
                    return
                }
                self.endSessions([session]) { [weak self] ended in
                    if let prompt = model.handoff(for: ended) { self?.copyText(prompt) }
                    finished(ended.isEmpty ? .stillRunning : .exited)
                }
            }
            row.frame.size.height = height
            row.update(session, model: model, lines: lines)
            let item = NSMenuItem.wrapping(row, width: frame.width)
            if offset < remainingItems.count {
                menu.removeItem(remainingItems[offset])
                remainingItems[offset] = item
            } else {
                remainingItems.append(item)
            }
            menu.insertItem(item, at: firstIndex + offset)
        }
    }

    /// "or close n cold" beside "Show n more sessions": the first click asks, the second within
    /// five seconds ends the cold sessions and copies the handoff prompt.
    private func updateCloseCold() {
        let cold = model.coldRows.count
        let asking = (closeArmedUntil ?? .distantPast) > Date()
        if closingCold {
            closeColdButton.title = "closing…"
        } else if asking {
            closeColdButton.title = "close \(cold) cold \(cold == 1 ? "session" : "sessions")?"
        } else if let note = Self.closedNote, note.until > Date() {
            closeColdButton.title = note.text
        } else {
            closeColdButton.title = "or close \(cold) cold"
        }
        let showsNote = !closingCold && !asking && (Self.closedNote?.until ?? .distantPast) > Date()
        closeColdButton.isHidden = model.hiddenSessionCount == 0 || (cold == 0 && !showsNote && !closingCold)
        closeColdButton.isEnabled = cold > 0 && !closingCold
        closeColdButton.contentTintColor = asking ? Palette.amber : Palette.secondary
        closeColdButton.setAccessibilityValue(closeColdButton.title)
        needsLayout = true
    }

    @objc private func closeColdClicked() {
        let cold = model.coldRows.compactMap(\.session)
        guard !cold.isEmpty, !closingCold else { return }
        guard let until = closeArmedUntil, until > Date() else {
            closeArmedUntil = Date().addingTimeInterval(5)
            Self.closedNote = nil
            updateCloseCold()
            return
        }
        closeArmedUntil = nil
        closingCold = true
        updateCloseCold()
        // The names and log files as they are now: the list forgets a session once it is gone.
        let model = model
        endSessions(cold) { [weak self] ended in
            let note: String
            if let prompt = model.handoff(for: ended) {
                self?.copyText(prompt)
                note = "closed \(ended.count) · prompt copied"
            } else {
                note = "still running"
            }
            ClaudeSectionView.closedNote = (note, Date().addingTimeInterval(60))
            self?.closingCold = false
            self?.updateCloseCold()
        }
    }

    /// A menu item cannot resize in place. Measure the new detail lines once
    /// and reuse them for both drawing and layout.
    @discardableResult
    func update(_ model: ClaudeSectionModel) -> Bool {
        let details = model.visibleSessions.map { model.detailLines($0, width: contentWidth) }
        guard model.telemetry.usage.rows.count == usageRows.count,
              details.count == sessionRows.count,
              model.height(with: details) == frame.height else { return false }
        self.model = model
        self.details = details
        apply()
        return true
    }

    private func rebuildRows() {
        usageRows.forEach { $0.removeFromSuperview() }
        sessionRows.forEach { $0.removeFromSuperview() }
        usageRows = model.telemetry.usage.rows.map { _ in MetricBarView() }
        sessionRows = model.visibleSessions.map { _ in
            let row = ClaudeSessionRowView()
            row.copyText = { [weak self] text in self?.copyText(text) }
            return row
        }
        usageRows.forEach(addSubview)
        sessionRows.forEach(addSubview)
    }

    private func apply() {
        let health = model.telemetry.health
        let color: NSColor
        switch health.level {
        case .operational: color = Palette.mint
        case .degraded: color = Palette.amber
        case .outage: color = Palette.coral
        case .unavailable: color = Palette.secondary
        }
        statusBadge.stringValue = health.label
        statusBadge.textColor = color
        statusBadge.backgroundColor = color.withAlphaComponent(0.13)
        statusBadge.toolTip = health.hoverText
        statusBadge.setAccessibilityLabel("Claude service status")
        statusBadge.setAccessibilityValue(health.label)
        statusBadge.setAccessibilityHelp(health.hoverText)

        for (view, row) in zip(usageRows, model.telemetry.usage.rows) {
            view.update(
                title: row.label,
                detail: row.detail,
                fraction: row.fraction,
                color: Palette.usage(row.fraction)
            )
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.progressIndicator)
            view.setAccessibilityLabel(row.label)
            view.setAccessibilityMinValue(0)
            view.setAccessibilityMaxValue(1)
            view.setAccessibilityValue(row.fraction)
            view.setAccessibilityValueDescription(row.detail)
            view.setAccessibilityChildren([])
        }
        if let unavailable = model.telemetry.usage.unavailableMessage {
            messageLabel.stringValue = unavailable
            messageLabel.textColor = Palette.detail
            messageLabel.isHidden = false
            messageLabel.toolTip = unavailable
        } else {
            messageLabel.isHidden = true
        }

        let turns = model.rows.map { model.status($0) }.filter { !$0.turnText.isEmpty }.map(\.turn)
        let counts = Dictionary(grouping: turns, by: { $0 })
        sessionsDetail.stringValue = model.rows.isEmpty ? "none running" : ClaudeSessionsSnapshot.Turn.summaryOrder.compactMap { turn in
            counts[turn].map { "\($0.count) \(turn.rawValue)" }
        }.joined(separator: " · ")
        sessionsDetail.toolTip = sessionsDetail.stringValue
        sessionsDetail.textColor = turns.contains(where: \.needsUser) ? Palette.amber
            : turns.contains(.working) ? Palette.blue : Palette.detail
        copyAllLabel.isHidden = model.rows.isEmpty
        for (index, session) in model.visibleSessions.enumerated() {
            sessionRows[index].update(session, model: model, lines: details[index])
        }
        updateRemainingSessions()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inset = Self.horizontalInset
        let contentWidth = width - inset * 2
        var y = bounds.height - ClaudeSectionModel.headerHeight

        sectionLabel.frame = NSRect(x: inset, y: y + 5, width: contentWidth - 108, height: 20)
        let statusWidth = statusBadge.intrinsicContentSize.width + 14
        statusBadge.frame = NSRect(x: width - inset - statusWidth, y: y + 6, width: statusWidth, height: 16)
        let refreshWidth = min(refreshLabel.fittingWidth, max(0, statusBadge.frame.minX - inset - 70))
        refreshLabel.frame = NSRect(x: statusBadge.frame.minX - 8 - refreshWidth, y: y + 5, width: refreshWidth, height: 18)

        if usageRows.isEmpty {
            y -= ClaudeSectionModel.messageHeight
            messageLabel.frame = NSRect(x: inset, y: y + 5, width: contentWidth, height: 16)
        } else {
            for row in usageRows {
                y -= ClaudeSectionModel.usageRowHeight
                row.frame = NSRect(x: inset, y: y, width: contentWidth, height: ClaudeSectionModel.usageRowHeight)
            }
        }

        y -= ClaudeSectionModel.sessionsHeaderHeight
        let copyWidth: CGFloat = 58
        sessionsLabel.frame = NSRect(x: inset, y: y + 15, width: contentWidth - copyWidth - 8, height: 18)
        sessionsDetail.frame = NSRect(x: inset, y: y, width: contentWidth, height: 15)
        copyAllLabel.frame = NSRect(x: width - inset - copyWidth, y: y + 15, width: copyWidth, height: 18)

        for (row, lines) in zip(sessionRows, details) {
            let height = ClaudeSectionModel.rowHeight(lines)
            y -= height
            row.frame = NSRect(x: inset, y: y, width: contentWidth, height: height)
        }
        if model.hiddenSessionCount > 0 {
            y -= ClaudeSectionModel.moreHeight
            let moreWidth = min(ceil(moreButton.intrinsicContentSize.width) + 4, contentWidth)
            moreButton.frame = NSRect(x: inset, y: y, width: moreWidth, height: ClaudeSectionModel.moreHeight)
            closeColdButton.frame = NSRect(x: inset + moreWidth + 6, y: y, width: max(0, contentWidth - moreWidth - 6),
                                           height: ClaudeSectionModel.moreHeight)
        }
    }
}

@MainActor
final class ClaudeSessionRowView: NSView {
    private let horizontalInset: CGFloat
    private let nameLabel = NSTextField(labelWithString: "")
    private let turnLabel = NSTextField(labelWithString: "")
    private let marker = NSTextField(labelWithString: "")
    private let cwdLabel = NSTextField(labelWithString: "")
    private let burnLabel = NSTextField(labelWithString: "")
    private var lineLabels: [NSTextField] = []
    private var lines: [SessionLine] = []
    private var row: AgentSessionRow?
    private var copiedText = ""
    private var burn: SessionBurn?
    let exitButton = NSButton(title: "Exit", target: nil, action: nil)
    /// The session whose Exit was clicked once, and until when a second click ends it.
    private var armed: (sessionId: String, until: Date)?
    private var exiting: String?
    /// Replaced by the interaction checks, which must neither signal a process nor take the clipboard.
    var copyText: @MainActor (String) -> Void = Clipboard.copy
    var endSession: @MainActor (ClaudeSession, @escaping @MainActor @Sendable (ClaudeSessionExit.Outcome) -> Void) -> Void = { session, finished in
        Clipboard.copy(ClaudeSessionExit.resumeCommand(session))
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = ClaudeSessionExit.end(session)
            DispatchQueue.main.async { finished(outcome) }
        }
    }

    init(horizontalInset: CGFloat = 0) {
        self.horizontalInset = horizontalInset
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: ClaudeSectionModel.sessionRowHeight))

        wantsLayer = true
        layer?.cornerRadius = 5
        let click = NSClickGestureRecognizer(target: self, action: #selector(copySession))
        click.delegate = self
        addGestureRecognizer(click)
        exitButton.bezelStyle = .inline
        exitButton.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        exitButton.target = self
        exitButton.action = #selector(exitClicked)
        exitButton.toolTip = "Click twice: copies the command that resumes this session, then sends SIGINT"
        exitButton.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityChildren([exitButton])
        setAccessibilityHelp("Press to copy the session and its details")

        // The messaging name is the row's largest text, in its turn's color.
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = Palette.primary
        nameLabel.lineBreakMode = .byTruncatingMiddle
        turnLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        turnLabel.alignment = .right

        marker.font = NSFont.systemFont(ofSize: 9, weight: .bold)
        marker.alignment = .center
        marker.drawsBackground = true
        marker.wantsLayer = true
        marker.layer?.cornerRadius = 7
        marker.layer?.masksToBounds = true
        marker.isHidden = true

        cwdLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        cwdLabel.lineBreakMode = .byTruncatingMiddle

        burnLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        burnLabel.alignment = .right

        addSubview(nameLabel)
        addSubview(turnLabel)
        addSubview(marker)
        addSubview(cwdLabel)
        addSubview(burnLabel)
        addSubview(exitButton)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    @objc private func copySession() {
        guard row != nil, !copiedText.isEmpty else { return }
        copyText(copiedText)
        flash(self)
    }

    /// The first click asks, the second within five seconds ends the session.
    @objc private func exitClicked() {
        guard let session = row?.session else { return }
        guard let armed, armed.sessionId == session.sessionId, armed.until > Date() else {
            armed = (session.sessionId, Date().addingTimeInterval(5))
            showExitState(session)
            return
        }
        self.armed = nil
        exiting = session.sessionId
        showExitState(session)
        endSession(session) { [weak self] outcome in
            guard let self, self.exiting == session.sessionId, self.row?.session?.sessionId == session.sessionId else { return }
            self.exiting = nil
            self.exitButton.isEnabled = true
            self.exitButton.title = outcome == .stillRunning ? "Still running" : "Exited"
            self.needsLayout = true
        }
    }

    private func showExitState(_ session: ClaudeSession) {
        let leaving = exiting == session.sessionId
        let asking = armed?.sessionId == session.sessionId && (armed?.until ?? .distantPast) > Date()
        exitButton.title = leaving ? "Exiting" : asking ? "Exit?" : "Exit"
        exitButton.contentTintColor = asking ? Palette.amber : Palette.secondary
        exitButton.isEnabled = !leaving
        needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool {
        guard row != nil else { return false }
        copySession()
        return true
    }

    override func accessibilityValue() -> Any? {
        guard let row else { return nil }
        let spokenLines = lines.map {
            $0.plain.replacingOccurrences(of: "●", with: "warm")
                .replacingOccurrences(of: "○ ", with: "")
                .replacingOccurrences(of: "[▓░]+ ", with: "", options: .regularExpression)
        }
        var summary = [turnLabel.stringValue, row.context].filter { !$0.isEmpty }
        if let session = row.session, session.status == .waiting, let reason = session.waitingFor, !reason.isEmpty { summary.append(reason) }
        if let burn {
            summary.append(burn.long)
        } else if let gemini = row.gemini, gemini.environment == .antigravity, !gemini.shortBurn.isEmpty {
            summary.append(gemini.shortBurn)
        }
        if !marker.isHidden { summary.append(marker.stringValue) }
        return (summary + spokenLines).joined(separator: "\n")
    }

    func update(_ row: AgentSessionRow, model: ClaudeSectionModel, lines: [SessionLine]) {
        let session = row.session
        let burn = session.flatMap { model.burns[$0.pid] }
        self.row = row
        copiedText = model.copyText(for: row)
        self.lines = lines
        self.burn = burn
        // The turn, not the session's age: working, needs you (a prompt blocks
        // it), asks you (the turn ended on a question) or done.
        let status = model.status(row)
        let turn = status.turn
        let color: NSColor
        switch turn {
        case .working: color = Palette.blue
        case .needsYou, .asksYou: color = Palette.amber
        case .done: color = Palette.mint
        case .open: color = Palette.secondary
        case .terminalClosed: color = Palette.coral
        case .unknown: color = Palette.secondary
        }
        nameLabel.stringValue = row.primary(title: model.title(row))
        nameLabel.textColor = (turn == .unknown || turn == .open) ? Palette.primary : color
        cwdLabel.stringValue = row.context
        cwdLabel.textColor = Palette.detail
        turnLabel.stringValue = status.turnText
        turnLabel.textColor = color
        if row.addressOnly {
            burnLabel.stringValue = ""
        } else if let burn {
            burnLabel.stringValue = burn.short
        } else if let gemini = row.gemini {
            switch gemini.environment {
            case .antigravity:
                burnLabel.stringValue = gemini.shortBurn
            case .geminiApp:
                if gemini.isActiveTab {
                    burnLabel.stringValue = "active"
                } else if let at = gemini.lastActiveAt {
                    let age = Format.age(since: at, now: model.now)
                    burnLabel.stringValue = age == "just now" ? age : "\(age) ago"
                } else {
                    burnLabel.stringValue = ""
                }
            }
        } else if let peer = row.peer, peer.harness == "cloud", let at = peer.lastCallAt {
            let age = Format.age(since: at, now: model.now)
            burnLabel.stringValue = age == "just now" ? age : "\(age) ago"
        } else {
            burnLabel.stringValue = ""
        }
        burnLabel.textColor = Palette.detail

        if !row.addressOnly, let session, let fix = model.autoFix[session.pid], let state = model.autoFixState(session) {
            let stateColor = Palette.autoFix(state)
            marker.stringValue = AutoFix.marker(fix.pr)
            marker.textColor = stateColor
            marker.backgroundColor = stateColor.withAlphaComponent(Palette.increaseContrast ? 0.32 : 0.15)
            marker.layer?.borderWidth = Palette.increaseContrast ? 1 : 0
            marker.layer?.borderColor = stateColor.cgColor
            marker.toolTip = "Auto-fix: the desktop app wakes this session on CI failures, merge conflicts and review comments. State: \(state.label)"
            marker.isHidden = false
            if case .closed = state {
                alphaValue = Palette.increaseContrast ? 0.75 : 0.55
            } else {
                alphaValue = 1
            }
        } else {
            marker.isHidden = true
            alphaValue = 1
        }

        while lineLabels.count < lines.count {
            let label = NSTextField(labelWithString: "")
            label.maximumNumberOfLines = 2
            label.cell?.wraps = true
            label.cell?.truncatesLastVisibleLine = true
            addSubview(label)
            lineLabels.append(label)
        }
        while lineLabels.count > lines.count {
            lineLabels.removeLast().removeFromSuperview()
        }
        for (label, line) in zip(lineLabels, lines) {
            label.attributedStringValue = line.attributed(ClaudeSectionModel.detailFont)
            label.toolTip = line.plain
            // A drawn gauge is an attachment character; VoiceOver reads the text it stands for.
            label.setAccessibilityValue(line.plain)
        }

        toolTip = (model.tooltipLines(for: row) + ["Click to copy"]).joined(separator: "\n")
        setAccessibilityLabel(nameLabel.stringValue)
        if let session, !row.addressOnly, session.kind == "interactive" {
            exitButton.isHidden = false
            showExitState(session)
        } else {
            exitButton.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let content = bounds.insetBy(dx: horizontalInset, dy: 0)
        let width = content.width
        let top = bounds.height - ClaudeSectionModel.sessionRowHeight
        let gap: CGFloat = 8
        let turnWidth = ceil(turnLabel.intrinsicContentSize.width) + 4
        var nameEnd = content.maxX - turnWidth
        if !exitButton.isHidden {
            let buttonWidth = ceil(exitButton.intrinsicContentSize.width) + 4
            exitButton.frame = NSRect(x: nameEnd - 4 - buttonWidth, y: top + 15, width: buttonWidth, height: 16)
            nameEnd = exitButton.frame.minX
        }
        nameLabel.frame = NSRect(x: content.minX, y: top + 14, width: max(0, nameEnd - content.minX - gap), height: 18)
        turnLabel.frame = NSRect(x: content.maxX - turnWidth, y: top + 15, width: turnWidth, height: 16)

        var cwdX: CGFloat = 0
        if !marker.isHidden {
            let markerWidth = min(ceil(marker.intrinsicContentSize.width) + 8, width / 3)
            marker.frame = NSRect(x: content.minX, y: top + 1, width: markerWidth, height: 14)
            cwdX = markerWidth + 4
        }
        cwdLabel.frame = NSRect(
            x: content.minX + cwdX,
            y: top,
            width: max(0, width - cwdX - burnLabel.intrinsicContentSize.width - 4 - gap),
            height: 15
        )
        let burnWidth = ceil(burnLabel.intrinsicContentSize.width) + 4
        burnLabel.frame = NSRect(x: content.maxX - burnWidth, y: top, width: burnWidth, height: 15)
        var y = top
        for (label, line) in zip(lineLabels, lines) {
            let height = CGFloat(line.rows) * ClaudeSectionModel.detailLineHeight
            y -= height
            let x = line.indent
            label.frame = NSRect(x: content.minX + x, y: y + 1, width: max(0, width - x), height: height)
        }
    }
}

extension ClaudeSessionRowView: NSGestureRecognizerDelegate {
    /// A click on Exit is the button's alone; elsewhere it copies the row.
    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        exitButton.isHidden || !exitButton.frame.contains(convert(event.locationInWindow, from: nil))
    }
}

/// Clickable copy caption in the Claude and MCP sections.
@MainActor
final class FlashLabel: NSView {
    private let label: NSTextField
    var onClick: (@MainActor () -> Void)?

    init(text: String) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        label.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        label.textColor = Palette.secondary
        label.alignment = .center
        label.drawsBackground = true
        label.backgroundColor = Palette.track
        label.wantsLayer = true
        label.layer?.cornerRadius = 9
        label.layer?.masksToBounds = true
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        setAccessibilityChildren([])
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        label.frame = bounds
    }

    /// The caption changes with the state it reports; the accessibility label stays the action's name.
    func setText(_ text: String) {
        label.stringValue = text
    }

    var fittingWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 14 }

    @objc private func clicked() {
        onClick?()
        flash(self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard onClick != nil else { return false }
        clicked()
        return true
    }
}

/// 150 ms background pulse as the only copy confirmation: no alert, no sound.
@MainActor
func flash(_ view: NSView) {
    view.wantsLayer = true
    let highlight = Palette.primary.withAlphaComponent(0.22).cgColor
    let pulse = CABasicAnimation(keyPath: "backgroundColor")
    pulse.fromValue = highlight
    pulse.toValue = NSColor.clear.cgColor
    pulse.duration = 0.15
    view.layer?.add(pulse, forKey: "flash")
}

enum Clipboard {
    /// Replaces the pasteboard contents. Goes through the general pasteboard
    /// on purpose so clipboard managers such as Maccy record it.
    @MainActor
    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// PNG of the section on the menu's dark material, for `vitals sessions-preview`.
@MainActor
enum SessionsPreview {
    static func write(_ model: ClaudeSectionModel, to url: URL) throws {
        let view = ClaudeSectionView(model: model)
        let pad: CGFloat = 10
        let bounds = NSRect(x: 0, y: 0, width: view.frame.width + pad * 2, height: view.frame.height + pad * 2)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let container = NSView(frame: bounds)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1).cgColor
        view.frame.origin = NSPoint(x: pad, y: pad)
        container.addSubview(view)
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        container.display()
        guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { throw CocoaError(.fileWriteUnknown) }
        container.cacheDisplay(in: container.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    /// Warm, a background session waiting for input, about to expire, cold,
    /// an auto-fix PR whose CI fails, and an agy chat on its estimated clock.
    static func samples(now: Date, telemetry: ClaudeTelemetrySnapshot) -> ClaudeSectionModel {
        func session(
            _ pid: Int32, _ name: String, _ cwd: String, _ status: ClaudeSession.Status, hours: Double,
            kind: String = "interactive", waitingFor: String? = nil
        ) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: "sample-\(pid)", name: name, kind: kind, status: status, cwd: cwd,
                          startedAt: now.addingTimeInterval(-hours * 3_600), updatedAt: now, version: "2.1.292",
                          waitingFor: waitingFor)
        }
        func cache(ttl: TimeInterval, ago: TimeInterval, requests: Int, misses: Int = 0, repaid: Int = 0,
                   cause: PromptCache.MissCause? = nil, hit: Double, prompt: Int) -> PromptCache {
            PromptCache(ttl: ttl, lastRequestAt: now.addingTimeInterval(-ago), requests: requests, misses: misses,
                        missRecacheTokens: repaid, lastMissAt: misses > 0 ? now.addingTimeInterval(-ago - 900) : nil,
                        lastMissCause: cause, hitRatio: hit, recacheTokens: prompt, version: "2.1.292")
        }
        let home = "/Users/example"
        let warm = session(41_001, "Sessions view", home + "/Projects/example", .busy, hours: 1)
        let waiting = session(41_005, "Nightly analyzer run", home + "/Projects/example", .waiting, hours: 2,
                              kind: "bg", waitingFor: "input needed")
        let expiring = session(41_002, "Rename the interfaces", home + "/Projects/example", .idle, hours: 5)
        let cold = session(41_003, "Review notes", home + "/Projects/example", .idle, hours: 16)
        let failing = session(41_004, "Migrate the build paths", home + "/Projects/example", .idle, hours: 16)
        let coldCache = cache(ttl: 3_600, ago: 3 * 3_600, requests: 212, misses: 2, repaid: 1_300_000, cause: .expired, hit: 0.94, prompt: 912_000)
        let neon = GeminiSession(
            environment: .antigravity, sessionId: "0a1b2c3d-0000-4000-8000-000000000000", pid: 41_006,
            title: "Review today's commits", model: "gemini-4-neon-xhigh", status: .idle, cwd: home + "/Projects/example",
            lastActiveAt: now.addingTimeInterval(-34 * 60), lastContext: 392_000,
            cache: ImplicitCache(lastRequestAt: now.addingTimeInterval(-34 * 60), requests: 185, misses: 3,
                                 missRepaidTokens: 1_100_000, hitRatio: 0.96, recacheTokens: 392_000)
        )
        let pr = BoundPullRequest(number: 700, repo: "example-org/example", branch: "bugfix/example-branch", baseRef: "develop")
        return ClaudeSectionModel(
            telemetry: telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [warm, waiting, expiring, cold, failing], capturedAt: now),
            now: now,
            burns: [
                warm.pid: SessionBurn(pid: warm.pid, name: warm.name, cwd: warm.cwd,
                                      counts: TokenCounts(calls: 10, cacheRead: 3_500_000), minutes: 15,
                                      title: "Track prompt cache changes in the menu"),
                expiring.pid: SessionBurn(pid: expiring.pid, name: expiring.name, cwd: expiring.cwd,
                                          counts: TokenCounts(), minutes: 15, lastContext: 180_000, asksUser: true)
            ],
            caches: [
                warm.pid: SessionCache(
                    main: cache(ttl: 3_600, ago: 22 * 60, requests: 48, hit: 0.91, prompt: 240_000),
                    subagents: [SubagentCache(id: "a1", label: "Explore desktop store",
                                              cache: cache(ttl: 300, ago: 170, requests: 12, hit: 0.84, prompt: 61_000))]
                ),
                expiring.pid: SessionCache(
                    main: cache(ttl: 3_600, ago: 52 * 60, requests: 30, misses: 1, repaid: 140_000, hit: 0.88, prompt: 180_000),
                    subagents: [SubagentCache(id: "a2", label: "Run the test target",
                                              cache: cache(ttl: 300, ago: 280, requests: 9, misses: 2, repaid: 180_000, cause: .expired, hit: 0.41, prompt: 92_000))]
                ),
                cold.pid: SessionCache(main: coldCache, hint: PromptCacheText.hint(coldCache, runningVersion: "2.1.292", instructionsEdited: false, now: now)),
                failing.pid: SessionCache(main: cache(ttl: 3_600, ago: 6 * 60, requests: 21, hit: 0.9, prompt: 150_000))
            ],
            autoFix: [
                failing.pid: AutoFixSession(
                    pid: failing.pid, localId: "local_sample", cliSessionId: failing.sessionId, pr: pr,
                    activity: AutoFixActivity(kinds: ["CI failure"], at: now.addingTimeInterval(-9 * 60), pushed: "da8f1b6"),
                    status: PullRequestStatus(state: "OPEN", ci: .failing, failingChecks: ["build / ubuntu-latest"],
                                              reviewDecision: "REVIEW_REQUIRED", mergeable: "MERGEABLE", fetchedAt: now)
                )
            ],
            processes: [failing.pid: ProcessUsage(cpuPercent: 0.3, footprintBytes: 274_726_912)],
            gemini: [neon]
        )
    }
}
