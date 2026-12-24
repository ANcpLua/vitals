import Foundation
import VitalsCore

// MARK: - Per-session token burn from the local transcripts

/// The four usage counters over a window plus the number of API calls.
/// Cache reads dominate by two orders of magnitude, because every call
/// re-reads the whole context, so the raw sum says little; `weighted`
/// applies the price ratios (input 1, cache write 1.25, cache read 0.1,
/// output 5) and `context` is what each call carried.
public struct TokenCounts: Codable, Equatable, Sendable {
    public var calls = 0
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0

    public init(calls: Int = 0, input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0) {
        self.calls = calls
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }

    public var total: Int { input + output + cacheWrite + cacheRead }
    public var weighted: Double { Double(input) + 1.25 * Double(cacheWrite) + 0.1 * Double(cacheRead) + 5 * Double(output) }
    /// Average tokens a call carried in: the size of the conversation.
    public var context: Int { calls == 0 ? 0 : (input + cacheWrite + cacheRead) / calls }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(calls: lhs.calls + rhs.calls, input: lhs.input + rhs.input, output: lhs.output + rhs.output,
                    cacheWrite: lhs.cacheWrite + rhs.cacheWrite, cacheRead: lhs.cacheRead + rhs.cacheRead)
    }
}

/// What one live session burned inside the window, from its transcript
/// under `~/.claude/projects`. Absolute numbers: the usage endpoint only
/// reports percentages.
public struct SessionBurn: Codable, Equatable, Sendable {
    public let pid: Int32
    public let name: String
    public let cwd: String
    public let counts: TokenCounts
    public let minutes: Double
    /// What the latest call carried in, inside the window or not.
    public let lastContext: Int?
    /// Claude Code's own title for the session (`ai-title`), which tells two
    /// sessions in the same directory apart.
    public let title: String?
    /// The name the person gave the session (`custom-title`), shown next to `title`.
    public let customTitle: String?
    /// The last turn ended on text whose last paragraph asks something.
    public let asksUser: Bool?

    public init(
        pid: Int32, name: String, cwd: String, counts: TokenCounts, minutes: Double,
        lastContext: Int? = nil, title: String? = nil, customTitle: String? = nil, asksUser: Bool? = nil
    ) {
        self.pid = pid
        self.name = name
        self.cwd = cwd
        self.counts = counts
        self.minutes = minutes
        self.lastContext = lastContext
        self.title = title
        self.customTitle = customTitle
        self.asksUser = asksUser
    }

    /// Its titles and whether it asks something, without what it used.
    public var withoutUsage: SessionBurn {
        SessionBurn(pid: pid, name: name, cwd: cwd, counts: TokenCounts(), minutes: minutes, title: title, customTitle: customTitle,
                    asksUser: asksUser)
    }

    public var tokens: Int { counts.total }
    public var tokensPerMinute: Double { Double(counts.total) / minutes }
    public var outputPerMinute: Double { Double(counts.output) / minutes }
    public var weightedPerMinute: Double { counts.weighted / minutes }

    /// "×10 · 350k (35%) ctx": calls in the window, subagents' included, and how full the session is, which is
    /// what its latest call carried against the 1M base. The average over the calls stood here until 2026-12-23: a
    /// session at 795k (80%) read 432k (43%) beside twelve small subagents. `long` still gives the average.
    /// Without calls in the window the context alone, and nothing when the transcript has no call at all.
    public var short: String {
        let context = lastContext ?? counts.context
        let full = context > 0 ? TokenFormat.shortContext(context) : ""
        return counts.calls > 0 ? "×\(counts.calls)" + (full.isEmpty ? "" : " · \(full)") : full
    }

    public var long: String {
        if counts.calls == 0 {
            if let lastContext, lastContext > 0 {
                return "no calls in the last \(Int(minutes)) min, last context \(TokenFormat.contextWithPercent(lastContext))"
            }
            return "no calls in the last \(Int(minutes)) min"
        }
        return "\(counts.calls) calls in \(Int(minutes)) min, \(TokenFormat.contextWithPercent(counts.context)) context each, "
            + "\(ClaudeBurn.tokens(outputPerMinute)) output/min, \(ClaudeBurn.tokens(Double(counts.cacheRead) / minutes)) cache read/min, "
            + "weighted \(ClaudeBurn.tokens(weightedPerMinute))/min"
    }
}

public enum ClaudeBurn {
    public static let window: TimeInterval = 15 * 60

    public static func tokens(_ value: Double) -> String {
        TokenFormat.count(value)
    }
}

/// What the tail of a session's transcript says about where it stands.
public struct TranscriptFacts: Equatable, Sendable {
    public var title: String?
    /// The name the person gave the session with /rename (`custom-title`), the latest one.
    public var customTitle: String?
    public var lastContext: Int?
    /// The last thing in the transcript is assistant text whose last
    /// paragraph contains a question mark: the turn ended on a question.
    public var asksUser = false

    public init(title: String? = nil, customTitle: String? = nil, lastContext: Int? = nil, asksUser: Bool = false) {
        self.title = title
        self.customTitle = customTitle
        self.lastContext = lastContext
        self.asksUser = asksUser
    }

    public static func read(_ text: String) -> TranscriptFacts {
        TranscriptTail(text).facts
    }

    /// The last paragraph outside code fences contains a question mark.
    static func endsOnQuestion(_ text: String) -> Bool {
        var inFence = false
        var paragraphs: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { paragraphs.append(current) }
                current = ""
            } else {
                current += line + "\n"
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs.last?.contains("?") ?? false
    }
}

public enum ClaudeTranscripts {
    /// Claude Code names the project directory after the working directory
    /// with every non-alphanumeric character turned into a dash.
    public static func slug(_ cwd: String) -> String {
        String(cwd.map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// Counts every assistant line at or after `since`, one call per message
    /// id: streaming writes one line per content block, all carrying the
    /// message's usage, and the last line carries the final numbers.
    public static func counts(in text: String, since: Date) -> TokenCounts {
        TranscriptTail(text, includesFacts: false).counts(since: since)
    }

    /// Read at most the last megabyte. Drop a partial first row before decoding UTF-8
    /// so a cut inside a multibyte character cannot corrupt the following rows.
    package static func tail(_ url: URL, bytes: Int = 1 << 20) -> String? {
        guard bytes > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
            // Include the preceding byte so a line starting exactly at the boundary survives.
            try handle.seek(toOffset: start > 0 ? start - 1 : start)
            guard let data = try handle.read(upToCount: bytes + (start > 0 ? 1 : 0)) else { return "" }
            if start > 0 {
                guard let newline = data.firstIndex(of: 10) else { return "" }
                return String(decoding: data.suffix(from: newline + 1), as: UTF8.self)
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    public static func burn(
        for session: ClaudeSession, home: ClaudeHome, now: Date,
        window: TimeInterval = ClaudeBurn.window
    ) -> SessionBurn {
        SessionTranscriptScanner.burn(for: session, home: home, now: now, window: window)
    }

    static func date(_ stamp: String) -> Date? {
        fractional.date(from: stamp) ?? plain.date(from: stamp)
    }

    // ISO8601DateFormatter is documented thread-safe; the annotation only
    // tells the compiler so.
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
}
