import Foundation

/// A web chat added to Active Sessions by its address with the **+** button.
///
/// The relay knows hosted chats by their `@cloud-*` name only and no chat knows its own address,
/// so an added address stands as its own row rather than being matched to a relay inbox.
public struct WebChatLink: Codable, Equatable, Sendable {
    public let url: String
    public let addedAt: Date

    public init(url: String, addedAt: Date) {
        self.url = url
        self.addedAt = addedAt
    }

    /// `claude.ai` or `gemini.app`, the same platform names the relay's `via` uses.
    public var site: String { url.hasPrefix("https://claude.ai/") ? "claude.ai" : "gemini.app" }

    /// The chat's identifier from its address.
    public var chatID: String { String(url.split(separator: "/").last ?? "") }

    /// The canonical address of a claude.ai or Gemini Web chat in `text`, or nil when `text`
    /// is no such address: `https://claude.ai/chat/<uuid>` or `https://gemini.google.com/app/<id>`.
    /// Query, fragment and surrounding whitespace are dropped.
    public static func canonical(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace),
              var parts = URLComponents(string: trimmed),
              parts.scheme == "https", let host = parts.host?.lowercased() else {
            return nil
        }
        parts.query = nil
        parts.fragment = nil
        let path = parts.path.split(separator: "/").map(String.init)
        guard path.count == 2 else { return nil }
        switch (host, path[0]) {
        case ("claude.ai", "chat"):
            guard UUID(uuidString: path[1]) != nil else { return nil }
            return "https://claude.ai/chat/\(path[1].lowercased())"
        case ("gemini.google.com", "app"):
            guard path[1].range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
            return "https://gemini.google.com/app/\(path[1])"
        default:
            return nil
        }
    }
}

/// What **×** and **+** changed in Active Sessions today.
///
/// Hidden rows are hidden for the local day they were hidden on; the app keeps this in a file
/// under `/tmp`, so it survives a restart of Vitals and is gone after a restart of the Mac.
public struct WebChatShadow: Codable, Equatable, Sendable {
    /// The local day, `yyyy-MM-dd`, the entries belong to.
    public var day: String
    /// Row keys (``hostedKey(_:)``, ``webKey(_:)``, ``linkKey(_:)``) hidden for `day`.
    public var hidden: Set<String>
    public var added: [WebChatLink]

    public init(day: String, hidden: Set<String> = [], added: [WebChatLink] = []) {
        self.day = day
        self.hidden = hidden
        self.added = added
    }

    public static func day(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// This shadow for `now`'s day: a shadow from an earlier day hides nothing, and its added
    /// addresses stay, because an added chat is still open after midnight.
    public func current(_ now: Date, calendar: Calendar = .current) -> Self {
        let today = Self.day(of: now, calendar: calendar)
        return today == day ? self : Self(day: today, added: added)
    }

    public static func hostedKey(_ name: String) -> String { "cloud:\(name)" }
    public static func webKey(_ chatID: String) -> String { "web:\(chatID)" }
    public static func linkKey(_ url: String) -> String { "link:\(url)" }

    public mutating func hide(_ key: String, now: Date, calendar: Calendar = .current) {
        self = current(now, calendar: calendar)
        hidden.insert(key)
    }

    /// Adds the chat at `url` (canonical, from ``WebChatLink/canonical(_:)``) and shows it again
    /// if it was hidden today, also as a Gemini tab row with the same chat.
    public mutating func add(_ url: String, now: Date, calendar: Calendar = .current) {
        self = current(now, calendar: calendar)
        let link = WebChatLink(url: url, addedAt: now)
        hidden.remove(Self.linkKey(url))
        hidden.remove(Self.webKey(link.chatID))
        if !added.contains(where: { $0.url == url }) {
            added.append(link)
        }
    }
}
