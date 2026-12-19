import Foundation

/// Pure parsers and classifiers for Antigravity (`agy`) and `gemini.google.com/app/<id>`.
public enum GeminiSessionParser {
    /// Matches ClaudeBurn's threshold rule so token labels stay consistent across the app.
    public static func formatTokens(_ value: Double) -> String {
        TokenFormat.count(value)
    }

    public static func isNeonModel(_ model: String?) -> Bool {
        guard let model else { return false }
        return model.range(of: #"\bneon\b|[-_]neon(?:[-_]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func isHeliumModel(_ model: String?) -> Bool {
        guard let model else { return false }
        return model.range(of: #"\bhelium\b|[-_]helium(?:[-_]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Models admitted for Antigravity (`agy`) agent-mail access: Gemini Neon and Gemini Helium.
    /// Carbon, Hydrogen, Argon, and Claude-in-agy stay excluded.
    public static func isAllowedAgyModel(_ model: String?) -> Bool {
        isNeonModel(model) || isHeliumModel(model)
    }

    /// Formats `gemini-4-neon-xhigh` as `neon xhigh` and `gemini-helium-xhigh` as `helium xhigh`.
    public static func displayModel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let family: String
        if isNeonModel(trimmed) {
            family = "neon"
        } else if isHeliumModel(trimmed) {
            family = "helium"
        } else {
            return trimmed
        }
        let lower = trimmed.lowercased()
        for tier in ["xhigh", "high", "medium", "low"] {
            if lower.range(of: #"(?:^|[\s(\-_])\#(tier)(?:$|[\s)\-_])"#, options: .regularExpression) != nil {
                return "\(family) \(tier)"
            }
        }
        return family
    }

    /// Recognizes hosted relay mailboxes opened by Gemini web chats (`via == "gemini-web"`),
    /// falling back to the legacy `@cloud-neon-...` name prefix when `via` is absent.
    public static func isNeonCloudPeer(_ peer: AgentMailPeer) -> Bool {
        guard peer.harnessKind == .cloud else { return false }
        if let via = peer.via?.lowercased(), !via.isEmpty {
            return via == "gemini-web"
        }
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
              chatId.utf8.allSatisfy({ byte in
                  (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                      || (byte >= 48 && byte <= 57) || byte == 95 || byte == 45
              }) else {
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

    // MARK: - RFC 3339 / SQLite UTC timestamps

    private final class FallbackTimestampFormatters: @unchecked Sendable {
        static let shared = FallbackTimestampFormatters()
        private let lock = NSLock()
        private lazy var withFractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private lazy var plain: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()

        func date(from raw: String) -> Date? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let normalized = trimmed.replacingOccurrences(of: " ", with: "T")
            lock.lock()
            defer { lock.unlock() }
            return withFractional.date(from: normalized) ?? plain.date(from: normalized)
        }
    }

    private static func readASCIIDigits(
        _ count: Int,
        index: inout String.UTF8View.Index,
        end: String.UTF8View.Index,
        in utf8: String.UTF8View
    ) -> Int? {
        var value = 0
        for _ in 0..<count {
            guard index < end else { return nil }
            let byte = utf8[index]
            guard byte >= 48, byte <= 57 else { return nil }
            value = value * 10 + Int(byte - 48)
            utf8.formIndex(after: &index)
        }
        return value
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 0
        }
    }

    private enum FastTimestamp {
        case date(Date)
        case invalid
        case fallback
    }

    private static func parseTimestampFast(_ raw: String) -> FastTimestamp {
        let utf8 = raw.utf8
        var i = utf8.startIndex
        var end = utf8.endIndex
        while i < end {
            let b = utf8[i]
            if b == 32 || b == 9 || b == 10 || b == 13 { utf8.formIndex(after: &i) } else { break }
        }
        while end > i {
            let prev = utf8.index(before: end)
            let b = utf8[prev]
            if b == 32 || b == 9 || b == 10 || b == 13 { end = prev } else { break }
        }
        guard i < end else { return .invalid }
        guard let year = readASCIIDigits(4, index: &i, end: end, in: utf8),
              i < end, utf8[i] == 45 else { return .fallback }
        utf8.formIndex(after: &i)
        guard let month = readASCIIDigits(2, index: &i, end: end, in: utf8),
              i < end, utf8[i] == 45 else { return .fallback }
        guard month >= 1, month <= 12 else { return .invalid }
        utf8.formIndex(after: &i)
        guard let day = readASCIIDigits(2, index: &i, end: end, in: utf8),
              i < end else { return .fallback }
        guard day >= 1, day <= daysInMonth(year: year, month: month) else { return .invalid }
        let sep = utf8[i]
        guard sep == 84 || sep == 116 || sep == 32 else { return .fallback }
        utf8.formIndex(after: &i)
        guard let hour = readASCIIDigits(2, index: &i, end: end, in: utf8),
              i < end, utf8[i] == 58 else { return .fallback }
        guard hour <= 23 else { return .invalid }
        utf8.formIndex(after: &i)
        guard let minute = readASCIIDigits(2, index: &i, end: end, in: utf8),
              i < end, utf8[i] == 58 else { return .fallback }
        guard minute <= 59 else { return .invalid }
        utf8.formIndex(after: &i)
        guard let second = readASCIIDigits(2, index: &i, end: end, in: utf8) else { return .fallback }
        if second == 60 { return .fallback }
        guard second <= 59 else { return .invalid }

        var nanos = 0
        if i < end, utf8[i] == 46 {
            utf8.formIndex(after: &i)
            var scale = 100_000_000
            var sawDigit = false
            while i < end {
                let b = utf8[i]
                guard b >= 48, b <= 57 else { break }
                sawDigit = true
                if scale > 0 {
                    nanos += Int(b - 48) * scale
                    scale /= 10
                }
                utf8.formIndex(after: &i)
            }
            guard sawDigit else { return .invalid }
        }

        guard i < end else { return .invalid }
        let tz = utf8[i]
        let offsetSeconds: Int
        if tz == 90 || tz == 122 {
            utf8.formIndex(after: &i)
            offsetSeconds = 0
        } else if tz == 43 || tz == 45 {
            let sign = tz == 43 ? 1 : -1
            utf8.formIndex(after: &i)
            guard let tzHour = readASCIIDigits(2, index: &i, end: end, in: utf8) else { return .invalid }
            guard tzHour <= 23 else { return .invalid }
            let tzMinute: Int
            if i < end {
                if utf8[i] == 58 { utf8.formIndex(after: &i) }
                guard let parsedMinute = readASCIIDigits(2, index: &i, end: end, in: utf8),
                      parsedMinute <= 59 else { return .invalid }
                tzMinute = parsedMinute
            } else {
                tzMinute = 0
            }
            offsetSeconds = sign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return .fallback
        }
        guard i == end else { return .invalid }

        // Civil date to Unix epoch days (Howard Hinnant's algorithm).
        let y = Int64(year - (month <= 2 ? 1 : 0))
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let m = Int64(month + (month > 2 ? -3 : 9))
        let doy = (153 * m + 2) / 5 + Int64(day - 1)
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let whole = days * 86_400 + Int64(hour * 3600 + minute * 60 + second - offsetSeconds)
        return .date(Date(timeIntervalSince1970: Double(whole) + Double(nanos) / 1_000_000_000.0))
    }

    /// Parses RFC 3339 timestamps (`2026-12-04T09:20:42Z`) and SQLite UTC stamps (`2026-12-04 09:16:50.313584+00:00`).
    public static func parseTimestamp(_ raw: String) -> Date? {
        switch parseTimestampFast(raw) {
        case let .date(date): return date
        case .invalid: return nil
        case .fallback: return FallbackTimestampFormatters.shared.date(from: raw)
        }
    }
}
