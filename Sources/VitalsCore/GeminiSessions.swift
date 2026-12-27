import Foundation

/// The two Google Gemini environments Vitals recognizes.
public enum GeminiEnvironment: String, Codable, Equatable, Sendable {
    /// A local Antigravity CLI (`agy`) conversation.
    case antigravity = "agy"
    /// A web chat opened at `https://gemini.google.com/app/<id>`.
    case geminiApp = "gemini.app"
}

/// What an `agy` transcript shows of Gemini's implicit prompt cache: each model step carries
/// `input_tokens` (paid in full) and `cache_read_tokens`. `agy` reports no lifetime for the
/// cache; the app adds an estimated one where it draws the clock.
public struct ImplicitCache: Equatable, Sendable {
    /// Below this many freshly paid tokens a smaller cache read is a growing conversation, not
    /// a miss. The same floor as for Claude Code's transcripts.
    public static let missFloor = 1_024

    public let lastRequestAt: Date
    public let requests: Int
    /// Requests that paid most of the prompt again instead of reading it.
    public let misses: Int
    /// Input tokens those misses paid in full.
    public let missRepaidTokens: Int
    public let lastMissAt: Date?
    /// Cache reads over all prompt tokens, 0...1.
    public let hitRatio: Double
    /// Prompt size of the last request: what the next one pays once the cache is cold.
    public let recacheTokens: Int
    /// Auto-compaction checkpoints (`CHECKPOINT`) observed in the transcript, kept separate from eviction misses.
    public let compactions: Int
    /// Cache read share of the most recent model step, 0...1.
    public let lastHitRatio: Double?
    /// True when the most recent model step itself was an eviction miss.
    public let lastRequestMissed: Bool

    /// Empirical warmth bands for Gemini's implicit prefix cache on this Mac (measured 2026-12-23
    /// across 361 local `agy` transcripts, 16,558 clean Neon requests with prompt >= 20k):
    /// < 5m: ~1% miss (fresh); 5-90m: 17% -> 44% miss (variable, no fixed TTL); >= 90m: 97% miss (likely cold).
    public enum Warmth: String, Equatable, Sendable {
        case fresh
        case variable
        case likelyCold
    }

    public static let freshWindow: TimeInterval = 5 * 60
    public static let coldThreshold: TimeInterval = 90 * 60

    public init(lastRequestAt: Date, requests: Int, misses: Int = 0, missRepaidTokens: Int = 0,
                lastMissAt: Date? = nil, hitRatio: Double, recacheTokens: Int,
                compactions: Int = 0, lastHitRatio: Double? = nil, lastRequestMissed: Bool = false) {
        self.lastRequestAt = lastRequestAt
        self.requests = requests
        self.misses = misses
        self.missRepaidTokens = missRepaidTokens
        self.lastMissAt = lastMissAt
        self.hitRatio = hitRatio
        self.recacheTokens = recacheTokens
        self.compactions = compactions
        self.lastHitRatio = lastHitRatio
        self.lastRequestMissed = lastRequestMissed
    }

    public func idle(now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(lastRequestAt))
    }

    public func warmth(now: Date) -> Warmth {
        let elapsed = idle(now: now)
        if elapsed < Self.freshWindow { return .fresh }
        if elapsed < Self.coldThreshold { return .variable }
        return .likelyCold
    }
}

/// A live local Antigravity (`agy`) session or an open `gemini.google.com/app/<id>` browser tab.
public struct GeminiSession: Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case working
        case idle
        case open
        case unknown

        public var isWorking: Bool { self == .working }
    }

    public let environment: GeminiEnvironment
    /// Conversation UUID for `agy`, or the chat identifier from `/app/<id>` for `gemini.app`.
    public let sessionId: String
    /// Local `agy` process holding the conversation lock, if resolved. For a chat on the shared server it is the
    /// server, which has all of its chats.
    public let pid: Int32?
    /// The terminal window of a chat on the shared server, when it is certain which process that is.
    public let windowPID: Int32?
    public let title: String?
    /// Raw model identifier (for example `gemini-4-neon-xhigh` or `Gemini 4 Neon (XHigh)`).
    public let model: String?
    public let status: Status
    public let cwd: String?
    /// Canonical `https://gemini.google.com/app/<id>` URL for `gemini.app` tabs.
    public let url: String?
    /// Running browser name (`Chrome`, `Brave`, `Arc`, `Vivaldi`, `Edge`) for `gemini.app` tabs.
    public let browser: String?
    public let isActiveTab: Bool
    public let terminalClosed: Bool
    public let lastActiveAt: Date?
    public let recentCalls: Int
    public let lastContext: Int?
    public let averageContext: Int?
    /// Nil until the transcript has a dated model step with prompt tokens.
    public let cache: ImplicitCache?
    public let asksUser: Bool
    /// Kernel start time of `pid`, when resolved, for process-scoped transcript grouping.
    public let processStartedAt: Date?
    /// Compact `transcript.jsonl` path for local `agy` sessions, when known.
    public let transcriptPath: String?
    /// Companion `transcript_full.jsonl` path for local `agy` sessions, when present on disk.
    public let fullTranscriptPath: String?
    /// Child subagent transcripts owned by this `agy` conversation.
    public let subagents: [SubagentTranscript]
    /// True when this conversation is hosted by the shared local CLI server (`agy server`).
    public let isSharedServer: Bool
    /// True when hosted by the shared local CLI server with no terminal currently attached.
    public let isDetached: Bool

    public var id: String { "\(environment.rawValue):\(sessionId.lowercased())" }

    public var isNeon: Bool {
        environment == .antigravity && GeminiSessionParser.isNeonModel(model)
    }

    public var isHelium: Bool {
        environment == .antigravity && GeminiSessionParser.isHeliumModel(model)
    }

    public var isAllowedAgyModel: Bool {
        environment == .antigravity && GeminiSessionParser.isAllowedAgyModel(model)
    }

    public init(
        environment: GeminiEnvironment,
        sessionId: String,
        pid: Int32? = nil,
        title: String? = nil,
        model: String? = nil,
        status: Status,
        cwd: String? = nil,
        url: String? = nil,
        browser: String? = nil,
        isActiveTab: Bool = false,
        terminalClosed: Bool = false,
        lastActiveAt: Date? = nil,
        recentCalls: Int = 0,
        lastContext: Int? = nil,
        averageContext: Int? = nil,
        cache: ImplicitCache? = nil,
        asksUser: Bool = false,
        processStartedAt: Date? = nil,
        transcriptPath: String? = nil,
        fullTranscriptPath: String? = nil,
        subagents: [SubagentTranscript] = [],
        isSharedServer: Bool = false,
        isDetached: Bool = false,
        windowPID: Int32? = nil
    ) {
        self.environment = environment
        self.sessionId = sessionId
        self.pid = pid
        self.title = title.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.model = model.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.status = status
        self.cwd = cwd.flatMap { $0.isEmpty ? nil : $0 }
        self.url = url.flatMap { $0.isEmpty ? nil : $0 }
        self.browser = browser.flatMap { $0.isEmpty ? nil : $0 }
        self.isActiveTab = isActiveTab
        self.terminalClosed = terminalClosed
        self.lastActiveAt = lastActiveAt
        self.recentCalls = recentCalls
        self.lastContext = lastContext
        self.averageContext = averageContext
        self.cache = environment == .antigravity ? cache : nil
        self.asksUser = asksUser
        self.processStartedAt = processStartedAt
        self.transcriptPath = transcriptPath.flatMap { $0.isEmpty ? nil : $0 }
        self.fullTranscriptPath = fullTranscriptPath.flatMap { $0.isEmpty ? nil : $0 }
        self.subagents = subagents
        self.isSharedServer = environment == .antigravity && isSharedServer
        self.isDetached = environment == .antigravity && isSharedServer && isDetached
        self.windowPID = self.isSharedServer && !self.isDetached && windowPID != pid ? windowPID : nil
    }

    /// The process that is this chat's alone, which **Exit** ends. Never the shared server.
    public var ownPID: Int32? {
        guard environment == .antigravity else { return nil }
        return isSharedServer ? windowPID : pid
    }

    /// What **Exit** acts on: the chat's own process, or for a chat without a window its place in agent-mail, when
    /// mail still wakes it there. Nil where Exit has nothing to end. A chat that gets a new window gets a new key.
    public func exitKey(getsMail: Bool) -> String? {
        if let ownPID { return "agy:\(sessionId):\(ownPID)" }
        return isDetached && getsMail ? "agy:\(sessionId):mail" : nil
    }

    /// The process line of a card.
    public var processText: String? {
        if isDetached { return "detached on shared server" }
        let own = ownPID.map { "pid \($0)" }
        return isSharedServer ? ["shared server", own.map { "window " + $0 }].compactMap(\.self).joined(separator: " · ") : own
    }

    /// Compact model label such as `neon xhigh` for `gemini-4-neon-xhigh` or `Gemini 4 Neon (XHigh)`.
    public var displayModel: String? {
        guard let model else { return nil }
        return GeminiSessionParser.displayModel(model)
    }

    public var fallbackName: String {
        if let title { return title }
        let short = String(sessionId.prefix(8))
        return environment == .geminiApp ? "gemini/\(short)" : "agy-\(short)"
    }

    public var statusText: String {
        if terminalClosed { return "terminal closed, was \(status.rawValue)" }
        if environment == .antigravity && status == .idle && asksUser { return "asks you" }
        return status.rawValue
    }

    /// `~/projects/example-app` for display.
    public func abbreviatedCwd(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String? {
        guard let cwd else { return nil }
        if cwd == homeDirectory { return "~" }
        if cwd.hasPrefix(homeDirectory + "/") {
            return "~" + cwd.dropFirst(homeDirectory.count)
        }
        return cwd
    }

    /// Where agy compacts this chat, in tokens, and what its own status line divides by; it can go over 100 % just before.
    /// agy takes the number from its server and writes it nowhere. For Neon the last answer before 141 compactions
    /// had read 508k in the median and 513k at most (agy 1.6.4, 2026-12-26). Nil for a model without a compaction to
    /// measure: Opus was seen at 515k without one. `/context` in agy shows the number when it has to be read again.
    public var contextWindow: Int? { isNeon ? 512_000 : nil }

    /// How full the chat is now, not the average over the calls: `180k (35%) ctx`, without a percentage where the
    /// limit is not known, and `compacted` until the first answer after a compaction says the new size.
    public var contextText: String {
        guard let tokens = lastContext ?? averageContext, tokens > 0 else {
            return (cache?.compactions ?? 0) > 0 ? "compacted" : ""
        }
        return TokenFormat.shortContext(tokens, window: contextWindow ?? 0)
    }

    /// The calls and the context, like `×6 · 180k (35%) ctx`, as on Claude rows.
    public var shortBurn: String {
        [recentCalls > 0 ? "×\(recentCalls)" : "", contextText].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Host and path for `gemini.app` rows, without the `https://` scheme prefix.
    public var shortURL: String? {
        guard let url else { return nil }
        if url.hasPrefix("https://") { return String(url.dropFirst("https://".count)) }
        return url
    }

    /// One-line plain-text summary suitable for clipboard copy and CLI listings.
    public func plainLine(displayName: String? = nil, separator: String = "  ·  ") -> String {
        let primary = displayName ?? fallbackName
        var parts = [primary, environment.rawValue]
        switch environment {
        case .antigravity:
            if isDetached { parts.append("detached") }
            else if isSharedServer { parts.append("server") }
            if let displayModel { parts.append(displayModel) }
            parts.append(statusText)
            if let pid { parts.append(isSharedServer ? "shared server pid \(pid)" : "pid \(pid)") }
            if let windowPID { parts.append("window pid \(windowPID)") }
            if let cwd { parts.append(cwd) }
            parts.append("conversation \(sessionId)")
        case .geminiApp:
            if let browser { parts.append(browser) }
            parts.append(isActiveTab ? "active tab" : status.rawValue)
            if let url { parts.append(url) }
        }
        return parts.joined(separator: separator)
    }
}

public struct GeminiSessionsSnapshot: Equatable, Sendable {
    public let sessions: [GeminiSession]
    public let capturedAt: Date

    public init(sessions: [GeminiSession], capturedAt: Date) {
        self.sessions = sessions
        self.capturedAt = capturedAt
    }

    public static let empty = GeminiSessionsSnapshot(sessions: [], capturedAt: .distantPast)

    public var antigravityCount: Int { sessions.filter { $0.environment == .antigravity }.count }
    public var geminiAppCount: Int { sessions.filter { $0.environment == .geminiApp }.count }

    public var summary: String {
        if sessions.isEmpty { return "none detected" }
        var parts: [String] = []
        if antigravityCount > 0 { parts.append("\(antigravityCount) agy") }
        if geminiAppCount > 0 { parts.append("\(geminiAppCount) gemini.app") }
        return parts.joined(separator: " · ")
    }
}

/// Summary extracted from an Antigravity `transcript.jsonl` log.
public struct AgyTranscriptFacts: Equatable, Sendable {
    public var model: String?
    public var status: GeminiSession.Status
    public var lastActivityAt: Date?
    public var recentCalls: Int
    public var lastContext: Int?
    public var averageContext: Int?
    public var cache: ImplicitCache?
    public var asksUser: Bool

    public init(
        model: String? = nil,
        status: GeminiSession.Status = .idle,
        lastActivityAt: Date? = nil,
        recentCalls: Int = 0,
        lastContext: Int? = nil,
        averageContext: Int? = nil,
        cache: ImplicitCache? = nil,
        asksUser: Bool = false
    ) {
        self.model = model
        self.status = status
        self.lastActivityAt = lastActivityAt
        self.recentCalls = recentCalls
        self.lastContext = lastContext
        self.averageContext = averageContext
        self.cache = cache
        self.asksUser = asksUser
    }
}
