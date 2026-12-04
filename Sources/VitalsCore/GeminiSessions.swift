import Foundation

/// The two Google Gemini environments Vitals recognizes.
public enum GeminiEnvironment: String, Codable, Equatable, Sendable {
    /// A local Antigravity CLI (`agy`) conversation.
    case antigravity = "agy"
    /// A web chat opened at `https://gemini.google.com/app/<id>`.
    case geminiApp = "gemini.app"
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
    public let cacheRequests: Int
    public let cacheHitRatio: Double?
    public let asksUser: Bool

    public var id: String { "\(environment.rawValue):\(sessionId.lowercased())" }

    public var isNeon: Bool {
        environment == .antigravity && GeminiSessionParser.isNeonModel(model)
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
        cacheRequests: Int = 0,
        cacheHitRatio: Double? = nil,
        asksUser: Bool = false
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
        self.cacheRequests = cacheRequests
        self.cacheHitRatio = cacheHitRatio
        self.asksUser = asksUser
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

    /// Compact burn text matching the `×N · 180k ctx` convention used on Claude rows.
    public var shortBurn: String {
        if recentCalls > 0, let ctx = averageContext ?? lastContext, ctx > 0 {
            return "×\(recentCalls) · \(GeminiSessionParser.formatTokens(Double(ctx))) ctx"
        }
        if recentCalls > 0 {
            return "×\(recentCalls)"
        }
        if let lastContext, lastContext > 0 {
            return "\(GeminiSessionParser.formatTokens(Double(lastContext))) ctx"
        }
        return ""
    }

    /// Honest implicit-cache hit summary for `agy` without inventing an expiry clock.
    public var cacheSummary: String? {
        guard environment == .antigravity, let ratio = cacheHitRatio, cacheRequests > 0 else { return nil }
        let percent = Int((ratio * 100).rounded())
        let unit = cacheRequests == 1 ? "req" : "reqs"
        return "implicit cache · hit \(percent)% · \(cacheRequests) \(unit)"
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
    public var cacheRequests: Int
    public var cacheHitRatio: Double?
    public var asksUser: Bool

    public init(
        model: String? = nil,
        status: GeminiSession.Status = .idle,
        lastActivityAt: Date? = nil,
        recentCalls: Int = 0,
        lastContext: Int? = nil,
        averageContext: Int? = nil,
        cacheRequests: Int = 0,
        cacheHitRatio: Double? = nil,
        asksUser: Bool = false
    ) {
        self.model = model
        self.status = status
        self.lastActivityAt = lastActivityAt
        self.recentCalls = recentCalls
        self.lastContext = lastContext
        self.averageContext = averageContext
        self.cacheRequests = cacheRequests
        self.cacheHitRatio = cacheHitRatio
        self.asksUser = asksUser
    }
}

/// One live tab recovered from a Chromium `SNSS` (`Session_*`) log.
public struct ChromiumTab: Equatable, Sendable {
    public let windowID: UInt32
    public let tabID: UInt32
    public let url: String
    public let title: String
    public let isSelectedInWindow: Bool
    public let isInActiveWindow: Bool
    public let lastActiveAt: Date?

    public var isActive: Bool { isSelectedInWindow && isInActiveWindow }

    public init(
        windowID: UInt32,
        tabID: UInt32,
        url: String,
        title: String,
        isSelectedInWindow: Bool = false,
        isInActiveWindow: Bool = false,
        lastActiveAt: Date? = nil
    ) {
        self.windowID = windowID
        self.tabID = tabID
        self.url = url
        self.title = title
        self.isSelectedInWindow = isSelectedInWindow
        self.isInActiveWindow = isInActiveWindow
        self.lastActiveAt = lastActiveAt
    }
}

/// Pure parsers and classifiers for Antigravity (`agy`) and `gemini.google.com/app/<id>`.
public enum GeminiSessionParser {
    /// Matches ClaudeBurn's threshold rule so token labels stay consistent across the app.
    public static func formatTokens(_ value: Double) -> String {
        if value >= 999_500 { return String(format: "%.1fM", value / 1_000_000) }
        if value >= 9_950 { return String(format: "%.0fk", value / 1_000) }
        if value >= 999.5 { return String(format: "%.1fk", value / 1_000) }
        return String(format: "%.0f", value)
    }

    public static func isNeonModel(_ model: String?) -> Bool {
        guard let model else { return false }
        return model.range(of: #"\bneon\b|[-_]neon(?:[-_]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Formats `gemini-4-neon-xhigh` or `Gemini 4 Neon (XHigh)` as `neon xhigh`.
    public static func displayModel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNeonModel(trimmed) else { return trimmed }
        let lower = trimmed.lowercased()
        for tier in ["xhigh", "high", "medium", "low"] {
            if lower.range(of: #"(?:^|[\s(\-_])\#(tier)(?:$|[\s)\-_])"#, options: .regularExpression) != nil {
                return "neon \(tier)"
            }
        }
        return "neon"
    }

    /// Recognizes hosted relay mailboxes opened by Gemini Neon web chats (`@cloud-neon-...`),
    /// without touching Claude hosted chats such as `@cloud-fable-...` or generic `@cloud-...`.
    public static func isNeonCloudPeer(_ peer: AgentMailPeer) -> Bool {
        guard peer.harness == "cloud" else { return false }
        let name = peer.name.lowercased()
        let label = peer.label.lowercased()
        return name == "cloud-neon" || name.hasPrefix("cloud-neon-")
            || label == "neon" || label.hasPrefix("neon-")
    }

    /// Reads `title:"..."` from an Antigravity `.pbtxt` annotation file, decoding protobuf escapes.
    public static func parseAnnotationTitle(_ text: String) -> String? {
        guard let range = text.range(of: #"(?:^|\s)title\s*:\s*""#, options: .regularExpression) else {
            return nil
        }
        var bytes: [UInt8] = []
        var index = range.upperBound
        while index < text.endIndex {
            let ch = text[index]
            if ch == "\"" {
                let decoded = String(decoding: bytes, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return decoded.isEmpty ? nil : decoded
            }
            if ch == "\\" {
                index = text.index(after: index)
                guard index < text.endIndex else { return nil }
                let escaped = text[index]
                switch escaped {
                case "n": bytes.append(0x0A)
                case "r": bytes.append(0x0D)
                case "t": bytes.append(0x09)
                case "\\": bytes.append(0x5C)
                case "\"": bytes.append(0x22)
                case "'": bytes.append(0x27)
                case "0"..."7":
                    var value = Int(escaped.asciiValue! - 48)
                    var count = 1
                    while count < 3 {
                        let next = text.index(after: index)
                        guard next < text.endIndex,
                              let ascii = text[next].asciiValue,
                              ascii >= 48 && ascii <= 55 else { break }
                        value = value * 8 + Int(ascii - 48)
                        index = next
                        count += 1
                    }
                    bytes.append(UInt8(truncatingIfNeeded: value))
                default:
                    bytes.append(contentsOf: String(escaped).utf8)
                }
            } else {
                bytes.append(contentsOf: String(ch).utf8)
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Reads the first `file://` workspace path from `conversation_summaries.workspace_uris`.
    public static func parseWorkspacePath(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let uris = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        for raw in uris {
            guard let url = URL(string: raw), url.isFileURL else { continue }
            let path = url.path
            if !path.isEmpty { return path }
        }
        return nil
    }

    /// Reads the selected model string from `~/.gemini/antigravity-cli/settings.json`.
    public static func parseSettingsModel(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = object["model"] as? String else { return nil }
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Accepts only `https://gemini.google.com/app/<id>` and `https://gemini.google.com/u/<n>/app/<id>`.
    public static func parseGeminiAppURL(_ rawURL: String) -> (chatId: String, canonicalURL: String)? {
        guard let components = URLComponents(string: rawURL),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "gemini.google.com" else { return nil }
        let segments = components.path.split(separator: "/").map(String.init)
        let chatId: String
        if segments.count == 2, segments[0] == "app" {
            chatId = segments[1]
        } else if segments.count == 4, segments[0] == "u",
                  !segments[1].isEmpty, segments[1].allSatisfy(\.isASCII), segments[1].allSatisfy(\.isNumber),
                  segments[2] == "app" {
            chatId = segments[3]
        } else {
            return nil
        }
        guard chatId.count >= 4, chatId.count <= 128,
              chatId.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil else {
            return nil
        }
        return (chatId, "https://gemini.google.com/app/\(chatId)")
    }

    /// Strips the browser suffix (` - Google Gemini`) and drops bare generic titles.
    public static func cleanGeminiAppTitle(_ rawTitle: String) -> String? {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Google Gemini", " – Google Gemini", " | Google Gemini"] {
            if title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        let lower = title.lowercased()
        guard !title.isEmpty, lower != "google gemini", lower != "gemini" else { return nil }
        return title
    }

    /// Parses RFC 3339 timestamps (`2026-12-04T09:20:42Z`) and SQLite UTC stamps (`2026-12-04 09:16:50.313584+00:00`).
    public static func parseTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: normalized) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: normalized)
    }

    /// Extracts model, turn state, recent call burn and implicit cache hit ratio from `transcript.jsonl`.
    public static func parseAgyTranscript(
        _ text: String,
        now: Date,
        window: TimeInterval = 15 * 60,
        summaryStatus: String? = nil,
        summaryUpdatedAt: Date? = nil
    ) -> AgyTranscriptFacts {
        let cutoff = now.addingTimeInterval(-window)
        var lastModel: String?
        var lastStepType: String?
        var lastStepStatus: String?
        var lastStepToolCalls = 0
        var lastStepAt: Date?
        var lastPlannerStatus: String?
        var lastPlannerText: String?
        var lastActivityAt: Date?
        var recentCalls = 0
        var recentContextSum = 0
        var recentContextCount = 0
        var lastContext: Int?
        var cacheRequests = 0
        var totalInput = 0
        var totalCacheRead = 0

        for slice in text.utf8.split(separator: 10) {
            guard !slice.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(slice)) as? [String: Any] else {
                continue
            }
            let type = object["type"] as? String
            let status = object["status"] as? String
            let toolCalls = (object["tool_calls"] as? [Any])?.count ?? 0
            let createdAt = (object["created_at"] as? String).flatMap(parseTimestamp)
            if let createdAt {
                lastActivityAt = max(lastActivityAt ?? createdAt, createdAt)
            }

            if type != "SYSTEM_MESSAGE" {
                lastStepType = type
                lastStepStatus = status
                lastStepToolCalls = toolCalls
                lastStepAt = createdAt ?? lastStepAt
            }

            if type == "PLANNER_RESPONSE" {
                if let model = object["model"] as? String, !model.isEmpty {
                    lastModel = model
                }
                lastPlannerStatus = status
                if toolCalls > 0 {
                    lastPlannerText = nil
                } else if let content = object["content"] as? String, !content.isEmpty {
                    lastPlannerText = content
                }
                let input = (object["input_tokens"] as? NSNumber)?.intValue ?? 0
                let cacheRead = (object["cache_read_tokens"] as? NSNumber)?.intValue ?? 0
                let promptTokens = max(0, input) + max(0, cacheRead)
                if promptTokens > 0 {
                    lastContext = promptTokens
                    cacheRequests += 1
                    totalInput += max(0, input)
                    totalCacheRead += max(0, cacheRead)
                }
                if let createdAt, createdAt >= cutoff {
                    recentCalls += 1
                    if promptTokens > 0 {
                        recentContextSum += promptTokens
                        recentContextCount += 1
                    }
                }
            } else if type == "USER_INPUT" {
                lastPlannerText = nil
            }
        }

        let summaryNewer: Bool = {
            guard let summaryUpdatedAt else { return lastActivityAt == nil }
            guard let lastActivityAt else { return true }
            return summaryUpdatedAt > lastActivityAt
        }()

        let status: GeminiSession.Status
        if summaryNewer, summaryStatus == "CASCADE_RUN_STATUS_RUNNING" {
            status = .working
        } else if lastStepStatus == "RUNNING" {
            status = .working
        } else if let s = lastStepStatus, s == "CANCELED" || s == "ERROR" || s == "INVALID" {
            status = .idle
        } else if lastStepType == "PLANNER_RESPONSE" {
            status = lastStepToolCalls > 0 ? .working : .idle
        } else if lastStepType == "GENERIC" {
            let aborted = lastPlannerStatus == "CANCELED" || lastPlannerStatus == "ERROR" || lastPlannerStatus == "INVALID"
            status = aborted ? .idle : .working
        } else if lastStepType == "USER_INPUT" {
            // A rejected prompt or quota error leaves USER_INPUT at the tail while SQLite stays IDLE.
            let staleUserInput = lastStepAt.map { now.timeIntervalSince($0) > 600 } ?? false
            if summaryStatus == "CASCADE_RUN_STATUS_IDLE" && (summaryNewer || staleUserInput) {
                status = .idle
            } else {
                status = staleUserInput ? .unknown : .working
            }
        } else if summaryStatus == "CASCADE_RUN_STATUS_RUNNING" {
            status = .working
        } else {
            status = .idle
        }

        let asksUser = status == .idle && (lastPlannerText.map(endsOnQuestion) ?? false)
        let averageContext = recentContextCount > 0 ? recentContextSum / recentContextCount : nil
        let denominator = totalInput + totalCacheRead
        let hitRatio = denominator > 0 ? Double(totalCacheRead) / Double(denominator) : nil
        let activity = [lastActivityAt, summaryUpdatedAt].compactMap { $0 }.max()

        return AgyTranscriptFacts(
            model: lastModel,
            status: status,
            lastActivityAt: activity,
            recentCalls: recentCalls,
            lastContext: lastContext,
            averageContext: averageContext,
            cacheRequests: cacheRequests,
            cacheHitRatio: hitRatio,
            asksUser: asksUser
        )
    }

    /// True when the last non-blank paragraph outside fenced code contains a question mark.
    public static func endsOnQuestion(_ text: String) -> Bool {
        var inFence = false
        var paragraphs: [String] = []
        var current: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if line.isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current.joined(separator: " "))
                    current.removeAll()
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
        guard let last = paragraphs.last else { return false }
        return last.contains("?")
    }

    /// Converts parsed Chromium tabs into deduplicated `gemini.app` sessions.
    public static func geminiAppSessions(from tabs: [ChromiumTab], browser: String) -> [GeminiSession] {
        var byChat: [String: (tab: ChromiumTab, canonicalURL: String)] = [:]
        for tab in tabs {
            guard let parsed = parseGeminiAppURL(tab.url) else { continue }
            if let existing = byChat[parsed.chatId] {
                let replace = (tab.isActive && !existing.tab.isActive)
                    || (tab.isActive == existing.tab.isActive
                        && (tab.lastActiveAt ?? .distantPast) > (existing.tab.lastActiveAt ?? .distantPast))
                if replace { byChat[parsed.chatId] = (tab, parsed.canonicalURL) }
            } else {
                byChat[parsed.chatId] = (tab, parsed.canonicalURL)
            }
        }
        let sessions = byChat.map { chatId, entry in
            GeminiSession(
                environment: .geminiApp,
                sessionId: chatId,
                title: cleanGeminiAppTitle(entry.tab.title),
                status: .open,
                url: entry.canonicalURL,
                browser: browser,
                isActiveTab: entry.tab.isActive,
                lastActiveAt: entry.tab.lastActiveAt
            )
        }
        return sorted(sessions)
    }

    /// Antigravity first (working before idle, newest first), then `gemini.app` (active tab first, newest first).
    public static func sorted(_ sessions: [GeminiSession]) -> [GeminiSession] {
        func rank(_ session: GeminiSession) -> Int {
            switch (session.environment, session.status) {
            case (.antigravity, .working): return 0
            case (.antigravity, .idle): return session.asksUser ? 1 : 2
            case (.antigravity, _): return 3
            case (.geminiApp, _): return session.isActiveTab ? 4 : 5
            }
        }
        return sessions.sorted { left, right in
            let (lRank, rRank) = (rank(left), rank(right))
            if lRank != rRank { return lRank < rRank }
            let lTime = left.lastActiveAt ?? .distantPast
            let rTime = right.lastActiveAt ?? .distantPast
            if lTime != rTime { return lTime > rTime }
            return left.id < right.id
        }
    }
}

/// Binary reader for Chromium `SNSS` (`Session_*`) session restore logs.
/// Reads open window/tab commands without Apple Events or Accessibility permissions.
public enum ChromiumSessionParser {
    private static let magic: [UInt8] = [0x53, 0x4E, 0x53, 0x53] // "SNSS"
    /// Seconds between Windows FILETIME / WebKit epoch (1601-01-01) and Unix epoch (1970-01-01).
    private static let windowsEpochDeltaSeconds: Double = 11_644_473_600

    private enum Command: UInt8 {
        case setTabWindow = 0
        case setTabIndexInWindow = 2
        case pruneNavigationsFromBack = 5
        case updateTabNavigation = 6
        case setSelectedNavigationIndex = 7
        case setSelectedTabInIndex = 8
        case pruneNavigationsFromFront = 11
        case tabClosed = 16
        case windowClosed = 17
        case setActiveWindow = 20
        case setLastActiveTime = 21
    }

    /// Returns `nil` when `data` does not start with a valid `SNSS` header.
    public static func parseTabs(_ data: Data) -> [ChromiumTab]? {
        let bytes = Array(data)
        guard bytes.count >= 8, Array(bytes[0..<4]) == magic else { return nil }
        let version = readUInt32(bytes, at: 4)
        guard (1...4).contains(version) else { return nil }

        var tabWindow: [UInt32: UInt32] = [:]
        var tabIndexInWindow: [UInt32: Int32] = [:]
        var selectedTabInWindow: [UInt32: Int32] = [:]
        var tabNavigations: [UInt32: [Int32: (url: String, title: String)]] = [:]
        var tabSelectedNavigation: [UInt32: Int32] = [:]
        var tabLastActive: [UInt32: Date] = [:]
        var closedTabs: Set<UInt32> = []
        var closedWindows: Set<UInt32> = []
        var activeWindow: UInt32?

        var pos = 8
        while pos + 2 <= bytes.count {
            let recordSize = Int(readUInt16(bytes, at: pos))
            pos += 2
            guard recordSize > 0, pos + recordSize <= bytes.count else { break }
            let commandByte = bytes[pos]
            let payloadStart = pos + 1
            let payloadLength = recordSize - 1
            pos += recordSize

            guard let command = Command(rawValue: commandByte) else { continue }
            switch command {
            case .setTabWindow where payloadLength >= 8:
                let windowID = readUInt32(bytes, at: payloadStart)
                let tabID = readUInt32(bytes, at: payloadStart + 4)
                tabWindow[tabID] = windowID
                closedTabs.remove(tabID)
                closedWindows.remove(windowID)

            case .setTabIndexInWindow where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                tabIndexInWindow[tabID] = index

            case .pruneNavigationsFromBack where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                if var navs = tabNavigations[tabID] {
                    navs = navs.filter { $0.key < index }
                    tabNavigations[tabID] = navs
                }

            case .pruneNavigationsFromFront where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let count = readInt32(bytes, at: payloadStart + 4)
                if count > 0, let navs = tabNavigations[tabID] {
                    var shifted: [Int32: (url: String, title: String)] = [:]
                    for (idx, value) in navs where idx >= count {
                        shifted[idx - count] = value
                    }
                    tabNavigations[tabID] = shifted
                    if let selected = tabSelectedNavigation[tabID] {
                        tabSelectedNavigation[tabID] = max(0, selected - count)
                    }
                }

            case .updateTabNavigation where payloadLength >= 16:
                parseUpdateTabNavigation(bytes, start: payloadStart, length: payloadLength, into: &tabNavigations)

            case .setSelectedNavigationIndex where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                tabSelectedNavigation[tabID] = index

            case .setSelectedTabInIndex where payloadLength >= 8:
                let windowID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                selectedTabInWindow[windowID] = index

            case .tabClosed where payloadLength >= 4:
                let tabID = readUInt32(bytes, at: payloadStart)
                closedTabs.insert(tabID)

            case .windowClosed where payloadLength >= 4:
                let windowID = readUInt32(bytes, at: payloadStart)
                closedWindows.insert(windowID)

            case .setActiveWindow where payloadLength >= 4:
                activeWindow = readUInt32(bytes, at: payloadStart)

            case .setLastActiveTime where payloadLength >= 16:
                let tabID = readUInt32(bytes, at: payloadStart)
                let micros = readInt64(bytes, at: payloadStart + 8)
                if let date = dateFromChromeMicros(micros) {
                    tabLastActive[tabID] = date
                }

            default:
                break
            }
        }

        var result: [ChromiumTab] = []
        for (tabID, navs) in tabNavigations {
            guard !navs.isEmpty, !closedTabs.contains(tabID) else { continue }
            let windowID = tabWindow[tabID] ?? 0
            if let assigned = tabWindow[tabID], closedWindows.contains(assigned) { continue }
            guard let maxKey = navs.keys.max() else { continue }
            let chosenIndex = tabSelectedNavigation[tabID] ?? maxKey
            guard let entry = navs[chosenIndex] ?? navs[maxKey] else { continue }
            let selected = tabWindow[tabID].flatMap { wid -> Bool? in
                guard let tabIdx = tabIndexInWindow[tabID], let selIdx = selectedTabInWindow[wid] else { return nil }
                return tabIdx == selIdx
            } ?? false
            let inActiveWindow = tabWindow[tabID].map { activeWindow == nil || activeWindow == $0 } ?? false
            result.append(ChromiumTab(
                windowID: windowID,
                tabID: tabID,
                url: entry.url,
                title: entry.title,
                isSelectedInWindow: selected,
                isInActiveWindow: inActiveWindow,
                lastActiveAt: tabLastActive[tabID]
            ))
        }
        return result.sorted { ($0.windowID, $0.tabID) < ($1.windowID, $1.tabID) }
    }

    private static func parseUpdateTabNavigation(
        _ bytes: [UInt8],
        start: Int,
        length: Int,
        into navigations: inout [UInt32: [Int32: (url: String, title: String)]]
    ) {
        let end = start + length
        // Leading UInt32 is Chromium Pickle payload size.
        var p = start + 4
        guard p + 12 <= end else { return }
        let tabID = readUInt32(bytes, at: p)
        let navIndex = readInt32(bytes, at: p + 4)
        let urlLength = Int(readUInt32(bytes, at: p + 8))
        p += 12
        guard urlLength >= 0, urlLength <= end - p else { return }
        let url = String(decoding: bytes[p..<(p + urlLength)], as: UTF8.self)
        let urlAligned = (urlLength + 3) & ~3
        guard urlAligned <= end - p else {
            navigations[tabID, default: [:]][navIndex] = (url, "")
            return
        }
        p += urlAligned
        var title = ""
        if p + 4 <= end {
            let charCount = Int(readUInt32(bytes, at: p))
            p += 4
            if charCount > 0, charCount <= (end - p) / 2 {
                let byteCount = charCount * 2
                var units: [UInt16] = []
                units.reserveCapacity(charCount)
                var offset = p
                while offset < p + byteCount {
                    units.append(readUInt16(bytes, at: offset))
                    offset += 2
                }
                title = String(decoding: units, as: UTF16.self)
            }
        }
        navigations[tabID, default: [:]][navIndex] = (url, title)
    }

    private static func dateFromChromeMicros(_ micros: Int64) -> Date? {
        guard micros > 0 else { return nil }
        let unix = Double(micros) / 1_000_000 - windowsEpochDeltaSeconds
        // Guard against zeroed or bogus timestamps outside 2000..2100.
        guard unix >= 946_684_800, unix <= 4_102_444_800 else { return nil }
        return Date(timeIntervalSince1970: unix)
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readInt32(_ bytes: [UInt8], at offset: Int) -> Int32 {
        Int32(bitPattern: readUInt32(bytes, at: offset))
    }

    private static func readInt64(_ bytes: [UInt8], at offset: Int) -> Int64 {
        let low = UInt64(readUInt32(bytes, at: offset))
        let high = UInt64(readUInt32(bytes, at: offset + 4))
        return Int64(bitPattern: low | (high << 32))
    }
}
