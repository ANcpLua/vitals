import Foundation
import VitalsCore

// MARK: - Prompt cache from the transcripts

/// The prompt-cache state of one conversation, a session's main thread or one
/// subagent, from the usage blocks of its assistant entries. A request that
/// reads the cache keeps it warm; it goes cold one TTL after the last request.
/// Status line JSON would carry the same facts, but only a status line command
/// receives it, and desktop sessions and subagents have none.
public struct PromptCache: Codable, Equatable, Sendable {
    public enum TTLSource: String, Codable, Sendable {
        /// The ephemeral bucket the last writing request used.
        case observed
        /// `promptCacheTtl` / `subagentPromptCacheTtl` or their environment variables.
        case setting
        case standard = "default"
        /// No lifetime is reported: `agy`'s implicit cache, see ``PromptCache/implicitWindow``.
        case estimated
    }

    public enum MissCause: String, Codable, Sendable {
        case expired
        case modelSwitch = "model switch"
        case effortChange = "effort change"
        case fastMode = "fast mode"
        case compaction
        case upgrade = "Claude Code upgrade"
    }

    /// 300 or 3 600 seconds.
    public let ttl: TimeInterval
    public let ttlSource: TTLSource
    public let lastRequestAt: Date
    public let requests: Int
    /// Requests that paid most of the prompt again instead of reading it.
    public let misses: Int
    /// Tokens those misses wrote back into the cache.
    public let missRecacheTokens: Int
    public let lastMissAt: Date?
    public let lastMissCause: MissCause?
    /// Cache reads over all prompt tokens, 0...1.
    public let hitRatio: Double
    /// Prompt size of the last request: what the next message writes again
    /// once the cache is cold.
    public let recacheTokens: Int
    /// Claude Code version that sent the last request.
    public let version: String?
    /// Auto-compaction checkpoints (`CHECKPOINT`) for `agy` transcripts, separate from eviction misses.
    public let compactions: Int
    /// Cache read share of the most recent model step (for `agy`), 0...1.
    public let lastHitRatio: Double?
    /// True when the most recent model step itself missed the implicit cache (for `agy`).
    public let lastRequestMissed: Bool

    public init(
        ttl: TimeInterval, ttlSource: TTLSource = .observed, lastRequestAt: Date, requests: Int, misses: Int = 0,
        missRecacheTokens: Int = 0, lastMissAt: Date? = nil, lastMissCause: MissCause? = nil,
        hitRatio: Double, recacheTokens: Int, version: String? = nil,
        compactions: Int = 0, lastHitRatio: Double? = nil, lastRequestMissed: Bool = false
    ) {
        self.ttl = ttl
        self.ttlSource = ttlSource
        self.lastRequestAt = lastRequestAt
        self.requests = requests
        self.misses = misses
        self.missRecacheTokens = missRecacheTokens
        self.lastMissAt = lastMissAt
        self.lastMissCause = lastMissCause
        self.hitRatio = hitRatio
        self.recacheTokens = recacheTokens
        self.version = version
        self.compactions = compactions
        self.lastHitRatio = lastHitRatio
        self.lastRequestMissed = lastRequestMissed
    }

    public var expiresAt: Date { lastRequestAt.addingTimeInterval(ttl) }

    public func remaining(now: Date) -> TimeInterval { max(0, expiresAt.timeIntervalSince(now)) }

    public func isWarm(now: Date) -> Bool { now < expiresAt }

    /// Warm with less than a fifth of the TTL left.
    public func isExpiring(now: Date) -> Bool { isWarm(now: now) && remaining(now: now) < ttl * 0.2 }

    /// The share of the TTL still left, 0...1.
    public func fractionLeft(now: Date) -> Double { ttl > 0 ? min(1, remaining(now: now) / ttl) : 0 }
}

extension PromptCache {
    /// Empirical likely-cold threshold for Gemini's implicit prefix cache on this Mac (`90m`,
    /// measured 2026-12-23 across 361 local `agy` transcripts / 16,558 clean Neon requests with
    /// prompt >= 20k: <5m 1% miss, 5-30m 17%, 30-60m 29%, 60-90m 44% (56% still warm), 90m+ 97%
    /// miss (38/39), 120m+ 100%). Gemini names no fixed TTL, so `PromptCacheText.line` renders
    /// elapsed idle time and empirical warmth bands instead of a fake countdown bar.
    public static let implicitWindow: TimeInterval = ImplicitCache.coldThreshold

    public func implicitWarmth(now: Date) -> ImplicitCache.Warmth {
        let elapsed = max(0, now.timeIntervalSince(lastRequestAt))
        if elapsed < ImplicitCache.freshWindow { return .fresh }
        if elapsed < ImplicitCache.coldThreshold { return .variable }
        return .likelyCold
    }

    public init(implicit cache: ImplicitCache) {
        self.init(
            ttl: Self.implicitWindow, ttlSource: .estimated, lastRequestAt: cache.lastRequestAt,
            requests: cache.requests, misses: cache.misses, missRecacheTokens: cache.missRepaidTokens,
            lastMissAt: cache.lastMissAt, hitRatio: cache.hitRatio, recacheTokens: cache.recacheTokens,
            compactions: cache.compactions, lastHitRatio: cache.lastHitRatio,
            lastRequestMissed: cache.lastRequestMissed
        )
    }
}

/// A subagent transcript under `<session>/subagents`, labelled from its
/// `.meta.json` description.
public struct SubagentCache: Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let cache: PromptCache
    public let path: String?

    public init(id: String, label: String, cache: PromptCache, path: String? = nil) {
        self.id = id
        self.label = label
        self.cache = cache
        self.path = path
    }
}

public struct SessionCache: Codable, Equatable, Sendable {
    /// Nil until the session's first API response.
    public let main: PromptCache?
    public let subagents: [SubagentCache]
    /// At most one, and only where it applies.
    public let hint: String?

    public init(main: PromptCache?, subagents: [SubagentCache] = [], hint: String? = nil) {
        self.main = main
        self.subagents = subagents
        self.hint = hint
    }
}

/// TTL overrides from `settings.json` (`promptCacheTtl`, `subagentPromptCacheTtl`,
/// or the same as `CLAUDE_CODE_PROMPT_CACHE_TTL` / `CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL`
/// in its `env` block or Vitals' own environment). Used only when no request
/// in the tail wrote to the cache; an observed bucket always wins.
public struct CacheTTLConfig: Equatable, Sendable {
    public var main: TimeInterval?
    public var subagent: TimeInterval?

    public init(main: TimeInterval? = nil, subagent: TimeInterval? = nil) {
        self.main = main
        self.subagent = subagent
    }

    /// Subscription within plan usage: the main conversation gets 1h,
    /// subagents, forks and compaction 5m.
    public static let mainDefault: TimeInterval = 3_600
    public static let subagentDefault: TimeInterval = 300

    public static func seconds(_ raw: String?) -> TimeInterval? {
        switch raw?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "5m": 300
        case "1h": 3_600
        default: nil
        }
    }

    public static func parse(settings: Data?, environment: [String: String]) -> CacheTTLConfig {
        let object = settings.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let env = object["env"] as? [String: Any] ?? [:]
        func pick(_ variable: String, _ setting: String) -> TimeInterval? {
            seconds(environment[variable]) ?? seconds(env[variable] as? String) ?? seconds(object[setting] as? String)
        }
        return CacheTTLConfig(
            main: pick("CLAUDE_CODE_PROMPT_CACHE_TTL", "promptCacheTtl"),
            subagent: pick("CLAUDE_CODE_SUBAGENT_PROMPT_CACHE_TTL", "subagentPromptCacheTtl")
        )
    }
}

public enum PromptCacheParser {
    private struct Request {
        let at: Date
        let compactionBefore: Bool
        var latest: TranscriptRequest
    }

    /// Below this many freshly written tokens a smaller cache read is a
    /// growing conversation, not a miss.
    static let missFloor = 1_024

    /// Nil until the transcript has an assistant entry with usage.
    public static func parse(_ text: String, subagent: Bool, configured: TimeInterval? = nil) -> PromptCache? {
        parse(TranscriptTail(text, includesFacts: false), subagent: subagent, configured: configured)
    }

    static func parse(_ tail: TranscriptTail, subagent: Bool, configured: TimeInterval? = nil) -> PromptCache? {
        var requests: [Request] = []
        var indexByKey: [String: Int] = [:]
        var pendingCompaction = false
        for event in tail.events {
            switch event {
            case let .compaction(sidechain):
                if subagent || !sidechain { pendingCompaction = true }
            case let .request(request):
                guard subagent || !request.sidechain, request.model != "<synthetic>",
                      request.counts.context > 0 else { continue }
                // A streaming update replaces the counters but keeps the request's
                // original timestamp and compaction boundary.
                if let index = indexByKey[request.cacheKey] {
                    requests[index].latest = request
                } else {
                    indexByKey[request.cacheKey] = requests.count
                    requests.append(Request(at: request.at, compactionBefore: pendingCompaction, latest: request))
                    pendingCompaction = false
                }
            }
        }
        guard let last = requests.last else { return nil }

        let fallback = configured ?? (subagent ? CacheTTLConfig.subagentDefault : CacheTTLConfig.mainDefault)
        var ttl: TimeInterval?
        var misses = 0
        var missTokens = 0
        var lastMissAt: Date?
        var lastMissCause: PromptCache.MissCause?
        var read = 0
        var total = 0
        var previous: Request?
        for request in requests {
            let latest = request.latest
            let counts = latest.counts
            if let previous, counts.cacheRead < previous.latest.counts.context / 2,
               counts.cacheWrite + counts.input >= missFloor {
                misses += 1
                missTokens += counts.cacheWrite
                lastMissAt = request.at
                lastMissCause = cause(request, after: previous, ttl: ttl ?? fallback)
            }
            if latest.write1h > 0 || latest.write5m > 0 {
                ttl = latest.write1h >= latest.write5m ? 3_600 : 300
            }
            read += counts.cacheRead
            total += counts.context
            previous = request
        }
        return PromptCache(
            ttl: ttl ?? fallback,
            ttlSource: ttl != nil ? .observed : (configured != nil ? .setting : .standard),
            lastRequestAt: last.at,
            requests: requests.count,
            misses: misses,
            missRecacheTokens: missTokens,
            lastMissAt: lastMissAt,
            lastMissCause: lastMissCause,
            hitRatio: total == 0 ? 0 : Double(read) / Double(total),
            recacheTokens: last.latest.counts.context,
            version: last.latest.version
        )
    }

    private static func cause(_ request: Request, after previous: Request, ttl: TimeInterval) -> PromptCache.MissCause? {
        if request.at.timeIntervalSince(previous.at) > ttl { return .expired }
        if request.compactionBefore { return .compaction }
        let current = request.latest
        let prior = previous.latest
        if let model = current.model, let before = prior.model, model != before { return .modelSwitch }
        if let version = current.version, let before = prior.version, version != before { return .upgrade }
        if current.speed == "fast", prior.speed != "fast" { return .fastMode }
        if let effort = current.effort, let before = prior.effort, effort != before { return .effortChange }
        return nil
    }
}

public enum PromptCacheScanner {
    /// Subagents whose transcript changed in this window are listed; older
    /// ones finished long ago.
    public static let subagentWindow: TimeInterval = 30 * 60
    public static let maxSubagents = 3

    /// Claude Code reads `AGENTS.md` through a built-in plugin that is on
    /// unless `enabledPlugins` switches it off. Only the user's `settings.json`
    /// is consulted here, not project or managed settings.
    public static func agentsFilesLoaded(settings: Data?) -> Bool {
        let object = settings.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let plugins = object["enabledPlugins"] as? [String: Any] ?? [:]
        guard let switched = plugins["cc-plugin-agents-md@builtin"] else { return true }
        return switched as? Bool == true
    }

    /// The instruction files a session reads at its start: user scope first,
    /// then the project's.
    public static func instructionFiles(home: ClaudeHome, cwd: String, agentsFiles: Bool) -> [URL] {
        let project = URL(fileURLWithPath: cwd)
        var files = [
            home.root.appendingPathComponent("CLAUDE.md"),
            project.appendingPathComponent("CLAUDE.md"),
            project.appendingPathComponent("CLAUDE.local.md"),
            project.appendingPathComponent(".claude/CLAUDE.md")
        ]
        if agentsFiles {
            files.insert(home.root.appendingPathComponent("AGENTS.md"), at: 1)
            files.append(project.appendingPathComponent("AGENTS.md"))
            files.append(project.appendingPathComponent(".claude/AGENTS.md"))
        }
        return files
    }

    /// A link counts by its target as well as by itself: `~/.claude/AGENTS.md`
    /// is usually a link into a dotfiles checkout, and an edit there leaves the
    /// link untouched, while pointing the link elsewhere changes only the link.
    /// A link to nothing is no instruction file.
    public static func edited(_ files: [URL], after date: Date) -> Bool {
        func modified(_ url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        return files.contains { url in
            guard FileManager.default.fileExists(atPath: url.path),
                  let latest = [modified(url), modified(url.resolvingSymlinksInPath())].compactMap({ $0 }).max()
            else { return false }
            return latest > date
        }
    }

    static func label(meta: URL, id: String) -> String {
        metaInfo(meta: meta, id: id).label
    }

    static func metaInfo(meta: URL, id: String) -> (label: String, depth: Int?) {
        guard let data = try? Data(contentsOf: meta),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (id, nil) }
        let label = (object["description"] as? String) ?? (object["agentType"] as? String) ?? id
        let depth = (object["spawnDepth"] as? Int) ?? (object["depth"] as? Int)
        return (label, depth)
    }
}

public enum PromptCacheText {
    /// A large cold session where Pro and Max offer resuming from a summary.
    public static let largeSession = 100_000

    public static func ttl(_ seconds: TimeInterval) -> String {
        seconds >= 3_600 ? "\(Int(seconds / 3_600))h" : "\(Int(seconds / 60))m"
    }

    /// "912k": always in thousands.
    public static func kilo(_ tokens: Int) -> String {
        "\(max(1, Int((Double(tokens) / 1_000).rounded())))k"
    }

    /// Five cells, one per fifth of the TTL still left, rounded up. Text only: the menu draws
    /// a gauge in their place.
    public static func bar(_ cache: PromptCache, now: Date) -> String {
        let filled = min(5, Int((cache.fractionLeft(now: now) * 5).rounded(.up)))
        return String(repeating: "▓", count: filled) + String(repeating: "░", count: 5 - filled)
    }

    /// "38m left", or "~38m left" where the lifetime is an estimate.
    public static func left(_ cache: PromptCache, now: Date) -> String {
        let seconds = Int(cache.remaining(now: now))
        return (cache.ttlSource == .estimated ? "~" : "")
            + (seconds >= 60 ? "\(seconds / 60)m left" : "\(seconds)s left")
    }

    /// One phrase for a row in a list, exact to the minute.
    public static func brief(_ cache: PromptCache, now: Date) -> String {
        guard cache.ttlSource != .estimated else {
            let elapsed = idle(now.timeIntervalSince(cache.lastRequestAt))
            return switch cache.implicitWarmth(now: now) {
            case .fresh: "Cache · \(elapsed) idle"
            case .variable: "Cache · \(elapsed) idle (no TTL)"
            case .likelyCold: "Cache likely cold (\(elapsed) idle)"
            }
        }
        guard cache.isWarm(now: now) else { return "Cache expired" }
        return "Cache · \(max(1, Int((cache.expiresAt.timeIntervalSince(now) / 60).rounded(.up)))) min left"
    }

    /// Compact elapsed idle duration since the last request, e.g. `"<1m"`, `"34m"`, `"1h 35m"`.
    public static func idle(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "<1m" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rem = minutes % 60
        return rem == 0 ? "\(hours)h" : "\(hours)h \(rem)m"
    }

    /// "cache ● ▓▓▓▓░ 38m left · hit 91% · misses 0" for explicit-TTL Claude caches,
    /// or honest idle age + empirical warmth (no fake countdown bar) for `agy`'s implicit cache.
    public static func line(_ cache: PromptCache, now: Date) -> String {
        if cache.ttlSource == .estimated {
            let elapsed = idle(now.timeIntervalSince(cache.lastRequestAt))
            let hitPct = Int((cache.hitRatio * 100).rounded())
            let compacts = cache.compactions == 0
                ? ""
                : " · \(cache.compactions) \(cache.compactions == 1 ? "compact" : "compacts")"
            switch cache.implicitWarmth(now: now) {
            case .fresh:
                if cache.lastRequestMissed {
                    return "cache ◐ \(elapsed) idle · last miss · hit \(hitPct)% · misses \(cache.misses)\(compacts)"
                }
                return "cache ● \(elapsed) idle · hit \(hitPct)% · misses \(cache.misses)\(compacts)"
            case .variable:
                return "cache ◐ \(elapsed) idle (no TTL) · hit \(hitPct)% · misses \(cache.misses)\(compacts)"
            case .likelyCold:
                return "cache ○ likely cold (\(elapsed) idle) · re-caches \(kilo(cache.recacheTokens)) · hit \(hitPct)%\(compacts)"
            }
        }
        if cache.isWarm(now: now) {
            return "cache ● \(bar(cache, now: now)) \(left(cache, now: now))"
                + " · hit \(Int((cache.hitRatio * 100).rounded()))% · misses \(cache.misses)"
        }
        return "cache ○ cold"
            + " · next message re-caches \(kilo(cache.recacheTokens)) tokens"
            + (cache.lastMissCause.map { " · last miss: \($0.rawValue)" } ?? "")
    }

    /// "↳ Verify candidates · ● ▓▓░░░ 2m left · misses 1, re-paid 180k";
    /// the misses only when there were some.
    public static func subagentLine(_ subagent: SubagentCache, now: Date) -> String {
        let cache = subagent.cache
        let state = cache.isWarm(now: now)
            ? "● \(bar(cache, now: now)) \(left(cache, now: now))"
            : "○ cold · re-caches \(kilo(cache.recacheTokens))"
        let misses = cache.misses == 0 ? "" : " · misses \(cache.misses), re-paid \(kilo(cache.missRecacheTokens))"
        return "↳ \(subagent.label) · \(state)\(misses)"
    }

    /// One hint at most, in this order: a large cold session, a pending
    /// upgrade, a change that just forced a re-read, an edited instruction file.
    /// A cold cache re-reads everything anyway, so it gets no re-read hint.
    public static func hint(_ cache: PromptCache?, runningVersion: String?, instructionsEdited: Bool, now: Date) -> String? {
        guard let cache else { return nil }
        if !cache.isWarm(now: now) {
            if cache.recacheTokens >= largeSession { return "large and cold: resume from summary" }
            return instructionsEdited ? instructionsHint : nil
        }
        if let running = runningVersion, let last = cache.version, running != last {
            return "Claude Code upgrade: expect one full re-read"
        }
        if let cause = cache.lastMissCause, cache.lastMissAt == cache.lastRequestAt {
            switch cause {
            case .compaction:
                return "wrong path: /rewind keeps the existing cache, /compact builds a new one"
            case .modelSwitch, .effortChange, .fastMode, .upgrade:
                return "\(cause.rawValue): expect one full re-read"
            case .expired:
                break
            }
        }
        return instructionsEdited ? instructionsHint : nil
    }

    static let instructionsHint = "instructions edited: cache kept, applies after /clear, /compact or a restart"
}
