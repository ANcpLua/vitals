import Foundation

/// A copied image, kept as a PNG file next to clipboard.json. Only the
/// reference lives in the history: JSON stays small and the picture stays a
/// picture. The digest is the file name, so equal images collapse.
public struct ClipboardImage: Codable, Equatable, Sendable {
    public let digest: String
    public let width: Int
    public let height: Int
    public let bytes: Int

    public init(digest: String, width: Int, height: Int, bytes: Int) {
        self.digest = digest
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    public var dimensionText: String { "\(width) × \(height)" }

    public var sizeText: String {
        bytes >= 1_048_576
            ? String(format: "%.1f MB", Double(bytes) / 1_048_576)
            : "\(max(1, bytes / 1_024)) KB"
    }
}

/// One copied text or image. Equal texts and equal images collapse into one
/// entry that moves to the top.
public struct ClipboardEntry: Codable, Equatable, Sendable {
    public let text: String
    public let capturedAt: Date
    /// Absent on text entries, and absent in files written before images
    /// were recorded, which is why it decodes as optional.
    public let image: ClipboardImage?

    public init(text: String, capturedAt: Date, image: ClipboardImage? = nil) {
        self.text = text
        self.capturedAt = capturedAt
        self.image = image
    }

    /// The same logical row survives recopying and index date rounding.
    public func hasSameContent(as other: ClipboardEntry) -> Bool {
        if let image { return other.image?.digest == image.digest }
        return other.image == nil && text == other.text
    }

    /// The list row: an image is named by its size, a text by its first
    /// non-blank line with runs of whitespace collapsed.
    public var title: String {
        if let image { return "Image \(image.dimensionText)" }
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
            let words = text[start..<end].split(whereSeparator: \.isWhitespace)
            if !words.isEmpty { return words.joined(separator: " ") }
            guard end < text.endIndex else { break }
            start = text.index(after: end)
        }
        return ""
    }

    public var lineCount: Int { text.split(whereSeparator: \.isNewline).count }
}

/// How many entries the history keeps. Images keep their own caps
/// (`ClipboardHistory.imageLimit`, `imageByteLimit`) under every choice.
public enum ClipboardLimit: Int, CaseIterable, Equatable, Sendable {
    case twoHundred = 200
    case fiveHundred = 500
    /// Stored as 0 so that a missing or unknown value never reads as "keep everything".
    case unlimited = 0

    public static let standard = ClipboardLimit.twoHundred

    /// A value this build does not know falls back to the default.
    public init(stored: Int?) {
        self = stored.flatMap(ClipboardLimit.init(rawValue:)) ?? .standard
    }

    public var maxEntries: Int? { self == .unlimited ? nil : rawValue }

    public var title: String {
        maxEntries.map { "\($0) entries" } ?? "No limit"
    }
}

/// What the menu row and the panel footer need without loading the history.
public struct ClipboardSummary: Equatable, Sendable {
    public var entries: Int
    public var images: Int
    public var limit: ClipboardLimit

    public static let empty = ClipboardSummary(entries: 0, images: 0, limit: .standard)

    public init(entries: Int, images: Int, limit: ClipboardLimit) {
        self.entries = entries
        self.images = images
        self.limit = limit
    }

    public var countText: String { "\(entries) \(entries == 1 ? "entry" : "entries")" }

    /// The Clipboard row of the menu: counts, the hotkey, then what is wrong.
    /// A store error comes before the access note, because it is the one that loses copies now.
    public func menuTitle(hotkey: String?, access: ClipboardAccess, error: String?, testHistory: Bool = false) -> String {
        var title = "Clipboard · \(countText)"
        if images > 0 { title += " · \(images) \(images == 1 ? "image" : "images")" }
        title += " · \(hotkey ?? "hotkey unavailable")"
        if testHistory { title += " · test history" }
        if let problem = error ?? access.menuNote { title += " · \(problem)" }
        return title
    }
}

/// The newest matches the panel asked for, with the totals for its footer.
public struct ClipboardPage: Equatable, Sendable {
    public var entries: [ClipboardEntry]
    /// All matches in the history, of which `entries` is the newest part.
    public var matched: Int
    public var summary: ClipboardSummary

    public static let empty = ClipboardPage(entries: [], matched: 0, summary: .empty)

    public init(entries: [ClipboardEntry], matched: Int, summary: ClipboardSummary) {
        self.entries = entries
        self.matched = matched
        self.summary = summary
    }
}

/// Case-insensitive substring search over UTF-8 bytes, so a history of any
/// size is scanned without building a string per entry. Each character of the
/// query may appear as typed, lowercased or uppercased, precomposed or
/// decomposed, and a run of whitespace in the query matches any run of
/// whitespace in the text.
public struct ClipboardSearch: Sendable {
    private enum Unit: Sendable {
        case whitespace
        case character([[UInt8]])
    }

    private let units: [Unit]
    private let firstBytes: [Bool]

    /// Nil for a blank query, which matches everything.
    public init?(_ query: String) {
        var units: [Unit] = []
        for character in query.trimmingCharacters(in: .whitespacesAndNewlines) {
            if character.isWhitespace {
                if case .whitespace? = units.last { continue }
                units.append(.whitespace)
                continue
            }
            let typed = String(character)
            var forms: [[UInt8]] = []
            for cased in [typed, typed.lowercased(), typed.uppercased()] {
                for form in [cased, cased.precomposedStringWithCanonicalMapping, cased.decomposedStringWithCanonicalMapping] {
                    let bytes = Array(form.utf8)
                    if !bytes.isEmpty, !forms.contains(bytes) { forms.append(bytes) }
                }
            }
            units.append(.character(forms))
        }
        guard case .character(let first)? = units.first else { return nil }
        var firstBytes = [Bool](repeating: false, count: 256)
        for form in first { firstBytes[Int(form[0])] = true }
        self.units = units
        self.firstBytes = firstBytes
    }

    public func matches(_ text: String) -> Bool {
        var copy = text
        return copy.withUTF8 { matches($0) }
    }

    public func matches(_ entry: ClipboardEntry) -> Bool {
        matches(entry.image == nil ? entry.text : entry.title)
    }

    public func matches(_ utf8: UnsafeBufferPointer<UInt8>) -> Bool {
        var start = 0
        while start < utf8.count {
            if firstBytes[Int(utf8[start])], matches(utf8, at: start, unit: 0) { return true }
            start += 1
        }
        return false
    }

    private func matches(_ utf8: UnsafeBufferPointer<UInt8>, at position: Int, unit: Int) -> Bool {
        guard unit < units.count else { return true }
        switch units[unit] {
        case .whitespace:
            var next = position
            while next < utf8.count, Self.whitespaceLength(utf8, at: next) > 0 {
                next += Self.whitespaceLength(utf8, at: next)
            }
            return next > position && matches(utf8, at: next, unit: unit + 1)
        case .character(let forms):
            for form in forms where position + form.count <= utf8.count {
                var same = true
                for offset in form.indices where utf8[position + offset] != form[offset] {
                    same = false
                    break
                }
                if same, matches(utf8, at: position + form.count, unit: unit + 1) { return true }
            }
            return false
        }
    }

    /// Space, tab, line breaks and the no-break space.
    private static func whitespaceLength(_ utf8: UnsafeBufferPointer<UInt8>, at position: Int) -> Int {
        switch utf8[position] {
        case 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: return 1
        case 0xC2 where position + 1 < utf8.count && utf8[position + 1] == 0xA0: return 2
        default: return 0
        }
    }
}

/// Pure clipboard history: newest first, capped, no I/O. It states the rules
/// the store follows (the selftest holds the store to it), carries captures
/// that wait for a failed write, and decodes a clipboard.json from before the
/// database.
public struct ClipboardHistory: Codable, Equatable, Sendable {
    /// Images are files, so they get their own, much smaller cap and a size
    /// ceiling: the history must never grow into a disk problem.
    public static let imageLimit = 30
    public static let imageByteLimit = 16 * 1_048_576
    /// Pasteboard types that mark a write as secret or ephemeral. Password
    /// managers set the first two; nothing carrying them is ever recorded.
    public static let ignoredTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType"
    ]
    public static let empty = ClipboardHistory(entries: [])

    public var entries: [ClipboardEntry]

    public init(entries: [ClipboardEntry]) {
        self.entries = entries
    }

    public static func records(types: [String]) -> Bool {
        !types.contains(where: ignoredTypes.contains)
    }

    /// An image this big is a screen recording frame or a RAW scan, not
    /// something to keep 30 of.
    public static func records(imageBytes: Int) -> Bool {
        imageBytes > 0 && imageBytes <= imageByteLimit
    }

    /// Blank text is never an entry.
    public static func records(text: String) -> Bool {
        text.contains { !$0.isWhitespace }
    }

    public static func records(image: ClipboardImage) -> Bool {
        records(imageBytes: image.bytes) && image.width > 0 && image.height > 0
    }

    public func adding(_ text: String, at date: Date, limit: ClipboardLimit = .standard) -> ClipboardHistory {
        guard Self.records(text: text) else { return self }
        var next = entries.filter { $0.image != nil || $0.text != text }
        next.insert(ClipboardEntry(text: text, capturedAt: date), at: 0)
        return ClipboardHistory(entries: next).trimmed(to: limit)
    }

    public func adding(_ image: ClipboardImage, at date: Date, limit: ClipboardLimit = .standard) -> ClipboardHistory {
        guard Self.records(image: image) else { return self }
        var next = entries.filter { $0.image?.digest != image.digest }
        next.insert(ClipboardEntry(text: "", capturedAt: date, image: image), at: 0)
        // Evict excess images first. At both limits, dropping the oldest
        // image already frees the slot, even when the oldest entry is text.
        return ClipboardHistory(entries: next).trimmingImages().trimmed(to: limit)
    }

    /// The newest entries the limit keeps.
    public func trimmed(to limit: ClipboardLimit) -> ClipboardHistory {
        guard let max = limit.maxEntries, entries.count > max else { return self }
        return ClipboardHistory(entries: Array(entries.prefix(max)))
    }

    /// The entries a limit would drop, newest first: what an export has to
    /// hold before the limit is lowered.
    public func overflow(beyond limit: ClipboardLimit) -> [ClipboardEntry] {
        guard let max = limit.maxEntries, entries.count > max else { return [] }
        return Array(entries.dropFirst(max))
    }

    public func removing(_ entry: ClipboardEntry) -> ClipboardHistory {
        guard let index = entries.firstIndex(where: { $0.hasSameContent(as: entry) }) else { return self }
        var next = self
        next.entries.remove(at: index)
        return next
    }

    /// Restore selection within the visible results across a reload. A writer
    /// may have inserted or moved rows in the same transaction as the removal.
    public static func selection(afterReload visible: [ClipboardEntry], previously: [ClipboardEntry],
                                 selectedRow: Int) -> Int? {
        guard !visible.isEmpty else { return nil }
        guard previously.indices.contains(selectedRow) else { return 0 }
        for distance in 0..<previously.count {
            let next = selectedRow + distance
            if previously.indices.contains(next),
               let index = visible.firstIndex(where: { $0.hasSameContent(as: previously[next]) }) { return index }
            let previous = selectedRow - distance
            if distance > 0, previously.indices.contains(previous),
               let index = visible.firstIndex(where: { $0.hasSameContent(as: previously[previous]) }) { return index }
        }
        return min(selectedRow, visible.count - 1)
    }

    public func filtered(_ query: String) -> [ClipboardEntry] {
        guard let search = ClipboardSearch(query) else { return entries }
        return entries.filter(search.matches)
    }

    public var summary: ClipboardSummary {
        ClipboardSummary(entries: entries.count, images: imageDigests.count, limit: .standard)
    }

    /// Files the store may keep; everything else in the image folder is an
    /// orphan from a dropped or cleared entry.
    public var imageDigests: Set<String> {
        Set(entries.compactMap { $0.image?.digest })
    }

    /// Drops the oldest image entries past `imageLimit`, texts untouched.
    private func trimmingImages() -> ClipboardHistory {
        var seen = 0
        return ClipboardHistory(entries: entries.filter { entry in
            guard entry.image != nil else { return true }
            seen += 1
            return seen <= Self.imageLimit
        })
    }
}
