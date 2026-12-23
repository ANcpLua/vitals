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

    public init(lastRequestAt: Date, requests: Int, misses: Int = 0, missRepaidTokens: Int = 0,
                lastMissAt: Date? = nil, hitRatio: Double, recacheTokens: Int) {
        self.lastRequestAt = lastRequestAt
        self.requests = requests
        self.misses = misses
        self.missRepaidTokens = missRepaidTokens
        self.lastMissAt = lastMissAt
        self.hitRatio = hitRatio
        self.recacheTokens = recacheTokens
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
    /// Local `agy` process holding the conversation lock, if resolved.
    public let pid: Int32?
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
        subagents: [SubagentTranscript] = []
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

    /// Compact burn text matching the `×N · 180k (18%) ctx` convention used on Claude rows: how full the chat is
    /// now, not the average over the calls.
    public var shortBurn: String {
        if recentCalls > 0, let ctx = lastContext ?? averageContext, ctx > 0 {
            return "×\(recentCalls) · \(TokenFormat.shortContext(ctx))"
        }
        if recentCalls > 0 {
            return "×\(recentCalls)"
        }
        if let lastContext, lastContext > 0 {
            return TokenFormat.shortContext(lastContext)
        }
        return ""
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
            if let displayModel { parts.append(displayModel) }
            parts.append(statusText)
            if let pid { parts.append("pid \(pid)") }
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
