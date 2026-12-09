import Foundation

/// What macOS lets Vitals read from the general pasteboard when nobody
/// pasted, as `NSPasteboard.accessBehavior` reports it (macOS 15.4). The user
/// sets it per app. One place words the state for the panel, the menu row and
/// any badge built from it.
public enum ClipboardAccess: Int, Equatable, Sendable {
    /// macOS has not asked about Vitals yet, so Vitals is not listed in System Settings.
    case undecided = 0
    case asks = 1
    case allowed = 2
    case denied = 3

    public static let settingsPath = "System Settings › Privacy & Security › Paste from Other Apps"

    /// An unknown raw value is treated like the state macOS starts in.
    public init(behavior rawValue: Int) {
        self = ClipboardAccess(rawValue: rawValue) ?? .undecided
    }

    public var isAllowed: Bool { self == .allowed }

    /// History records nothing in this state.
    public var stopsHistory: Bool { self == .denied }

    /// A few words for the menu row or a badge. Nil while macOS always allows the read.
    public var badge: String? {
        switch self {
        case .allowed: return nil
        case .undecided: return "access not set to always allow"
        case .asks: return "macOS asks before reading"
        case .denied: return "macOS denies reading"
        }
    }

    /// The badge with the place to change it, for the menu row.
    public var menuNote: String? {
        badge.map { "\($0), see Privacy & Security › Paste from Other Apps" }
    }

    /// What happens and where to change it. Nil while macOS always allows the read.
    public var notice: String? {
        switch self {
        case .allowed:
            return nil
        case .undecided:
            return "macOS has not set clipboard access for Vitals to always allow and may ask before a read. "
                + "Once it has asked, choose Always Allow for Vitals in \(Self.settingsPath)."
        case .asks:
            return "macOS asks before Vitals reads the clipboard, so a copy can be missed. "
                + "Choose Always Allow for Vitals in \(Self.settingsPath)."
        case .denied:
            return "macOS denies Vitals reading the clipboard, so history records nothing. "
                + "Choose Always Allow for Vitals in \(Self.settingsPath)."
        }
    }
}

/// A best-effort label for the fence of an exported text entry. It only names
/// the block: a wrong label never changes or loses content. Checked strictest
/// first, and anything unsure is `text`.
public enum ClipboardLanguage: String, CaseIterable, Sendable {
    case json, toml, csharp, markdown, text

    /// The heuristics read this many lines. JSON is parsed whole.
    private static let lineBudget = 2_000

    /// An export labels every entry, so plain text must be cheap: a byte
    /// search for the signs a language needs decides whether its lines are
    /// read at all.
    public static func label(for text: String) -> ClipboardLanguage {
        var copy = text
        let (json, toml, csharp, markdown) = copy.withUTF8 { bytes -> (Bool, Bool, Bool, Bool) in
            let first = bytes.first { !isBlank($0) }
            let last = bytes.last { !isBlank($0) }
            return (
                (first == 0x7B || first == 0x5B) && (last == 0x7D || last == 0x5D),
                has(bytes, "[") && has(bytes, "="),
                has(bytes, "using ") || has(bytes, "namespace ") || has(bytes, "{ get;") || has(bytes, "Console.Write")
                    || has(bytes, "async Task") || has(bytes, "static void Main("),
                has(bytes, "```") || has(bytes, "](") || has(bytes, "**") || has(bytes, "---")
                    || (has(bytes, "# ") && (has(bytes, "- ") || has(bytes, "* ") || has(bytes, "+ ")
                        || has(bytes, ". ") || has(bytes, "> ")))
            )
        }
        // An object or an array that parses. A bare number or string is not labelled.
        if json, (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil { return .json }
        guard toml || csharp || markdown else { return .text }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(lineBudget).map(trimmed)
        if toml, isTOML(lines) { return .toml }
        if csharp, isCSharp(lines) { return .csharp }
        if markdown, isMarkdown(lines) { return .markdown }
        return .text
    }

    private static func isBlank(_ byte: UInt8) -> Bool {
        byte == 0x20 || (0x09...0x0D).contains(byte)
    }

    private static func has(_ bytes: UnsafeBufferPointer<UInt8>, _ needle: StaticString) -> Bool {
        guard let start = bytes.baseAddress else { return false }
        return memmem(start, bytes.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
    }

    private static func trimmed(_ line: Substring) -> Substring {
        var line = line
        while let first = line.first, first == " " || first == "\t" { line.removeFirst() }
        while let last = line.last, last == " " || last == "\t" { line.removeLast() }
        return line
    }

    /// Every line is a comment, a table header or `key = value` with a TOML
    /// value, and both a header and an assignment occur. An INI file fails on
    /// its bare-word values, a lone `key = "value"` could be any language.
    private static func isTOML(_ lines: [Substring]) -> Bool {
        var headers = 0
        var assignments = 0
        var openBrackets = 0
        var multilineQuote: String?
        for line in lines {
            if let quote = multilineQuote {
                if line.contains(quote) { multilineQuote = nil }
                continue
            }
            if openBrackets > 0 {
                openBrackets += bracketBalance(line)
                continue
            }
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                let name = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
                let inner: Substring
                if name.hasPrefix("[["), name.hasSuffix("]]") {
                    inner = name.dropFirst(2).dropLast(2)
                } else if name.hasSuffix("]") {
                    inner = name.dropFirst().dropLast()
                } else {
                    return false
                }
                guard isTOMLKey(inner.trimmingCharacters(in: .whitespaces)) else { return false }
                headers += 1
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { return false }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard isTOMLKey(key), let start = value.first else { return false }
            if value.hasPrefix("\"\"\"") || value.hasPrefix("'''") {
                let quote = String(value.prefix(3))
                if !value.dropFirst(3).contains(quote) { multilineQuote = quote }
            } else if start == "[" || start == "{" {
                openBrackets = max(0, bracketBalance(value))
            } else if start == "\"" || start == "'" {
                guard value.count >= 2 else { return false }
            } else if start.isNumber || start == "+" || start == "-" {
                // Numbers and dates.
            } else {
                let word = value.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
                guard ["true", "false", "inf", "nan"].contains(word) else { return false }
            }
            assignments += 1
        }
        return headers > 0 && assignments > 0 && openBrackets == 0 && multilineQuote == nil
    }

    private static func isTOMLKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        if key.count >= 2, key.hasPrefix("\""), key.hasSuffix("\"") { return true }
        return key.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" || scalar == ".")
        }
    }

    private static func bracketBalance(_ line: some StringProtocol) -> Int {
        line.reduce(0) { $0 + ($1 == "[" || $1 == "{" ? 1 : ($1 == "]" || $1 == "}" ? -1 : 0)) }
    }

    /// Two different C# signs, one of them something Java does not write, and
    /// no sign of Java.
    private static func isCSharp(_ lines: [Substring]) -> Bool {
        var specific = Set<Int>()
        var shared = Set<Int>()
        let modifiers = ["public ", "private ", "internal ", "protected "]
        let declarations = ["class ", "struct ", "record ", "interface ", "enum ", "static ", "void ", "async ",
                            "override ", "sealed ", "partial ", "readonly ", "string ", "int ", "bool "]
        for line in lines {
            if line.hasPrefix("import ") || line.hasPrefix("package ") || line.contains("System.out.")
                || line.contains(" extends ") || line.contains(" implements ") || line.hasPrefix("def ")
                || line.hasPrefix("func ") || line.hasPrefix("fn ") {
                return false
            }
            if line.hasPrefix("using "), line.hasSuffix(";"), !line.contains("("),
               line.dropFirst(6).first?.isUppercase == true || line.hasPrefix("using static ") {
                specific.insert(0)
            }
            if line.hasPrefix("namespace "), !line.contains("(") { specific.insert(1) }
            if line.contains("{ get; set; }") || line.contains("{ get; init; }") || line.contains("{ get; }") {
                specific.insert(2)
            }
            if line.contains("Console.Write") { specific.insert(3) }
            if line.contains("async Task") || line.contains("static void Main(") { specific.insert(4) }
            if let modifier = modifiers.first(where: line.hasPrefix) {
                let rest = line.dropFirst(modifier.count)
                if declarations.contains(where: rest.hasPrefix) { shared.insert(0) }
            }
            if line.hasPrefix("var "), line.contains(" = new "), line.hasSuffix(";") { shared.insert(1) }
            if line.contains("await "), line.hasSuffix(";") { shared.insert(2) }
        }
        return !specific.isEmpty && specific.count + shared.count >= 2
    }

    /// A fence, a link, bold text or a table rule is a strong sign; a heading,
    /// a list, a numbered list or a quote is a weak one, because a shell
    /// comment or a YAML list looks the same. One strong sign with any other,
    /// or three weak ones.
    private static func isMarkdown(_ lines: [Substring]) -> Bool {
        var strong = Set<Int>()
        var weak = Set<Int>()
        var bullets = 0
        var numbered = 0
        for line in lines {
            if line.hasPrefix("```") { strong.insert(0) }
            if let open = line.range(of: "]("), line[..<open.lowerBound].contains("["),
               line[open.upperBound...].contains(")") {
                strong.insert(1)
            }
            if let open = line.range(of: "**"), let close = line[open.upperBound...].range(of: "**"),
               close.lowerBound > open.upperBound, line[open.upperBound] != " " {
                strong.insert(2)
            }
            if line.hasPrefix("|"), line.hasSuffix("|"), line.contains("---"),
               line.allSatisfy({ "|-: ".contains($0) }) {
                strong.insert(3)
            }
            let hashes = line.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), line.dropFirst(hashes).first == " " { weak.insert(0) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                bullets += 1
                if bullets >= 2 { weak.insert(1) }
            }
            let digits = line.prefix { $0.isASCII && $0.isNumber }.count
            if digits > 0, line.dropFirst(digits).hasPrefix(". ") {
                numbered += 1
                if numbered >= 2 { weak.insert(2) }
            }
            if line.hasPrefix("> ") { weak.insert(3) }
        }
        return (!strong.isEmpty && strong.count + weak.count >= 2) || weak.count >= 3
    }
}

/// The text of a clipboard export: one folder per export with `clipboard.md`
/// and `images/`. Pure, so the store can stream a history of any size
/// through it one entry at a time.
public enum ClipboardMarkdown {
    public static let fileName = "clipboard.md"
    public static let imageFolder = "images"

    /// `clipboard-export-<yyyyMMdd-HHmmss>` in the given time zone.
    public static func folderName(at date: Date, timeZone: TimeZone) -> String {
        let parts = parts(date, timeZone)
        return "clipboard-export-\(pad(parts.year, 4))\(pad(parts.month))\(pad(parts.day))"
            + "-\(pad(parts.hour))\(pad(parts.minute))\(pad(parts.second))"
    }

    public static func header(exportedAt date: Date, timeZone: TimeZone, texts: Int, images: Int) -> String {
        let parts = parts(date, timeZone)
        let stamp = "\(pad(parts.year, 4))-\(pad(parts.month))-\(pad(parts.day)) "
            + "\(pad(parts.hour)):\(pad(parts.minute)):\(pad(parts.second))"
        let offset = timeZone.secondsFromGMT(for: date)
        let zone = "UTC\(offset < 0 ? "-" : "+")\(pad(abs(offset) / 3_600)):\(pad(abs(offset) / 60 % 60))"
        let total = texts + images
        return "# Clipboard export\n\n"
            + "Exported \(stamp) \(zone). \(total) \(total == 1 ? "entry" : "entries"), newest first: "
            + "\(texts) text, \(images) \(images == 1 ? "image" : "images").\n\n"
    }

    /// One `##` section. Text goes into a fence byte for byte; an image is a
    /// relative link to its copy in `images/`.
    public static func section(_ entry: ClipboardEntry, number: Int, timeZone: TimeZone,
                               imageAvailable: Bool = true) -> String {
        let parts = parts(entry.capturedAt, timeZone)
        let heading = "## \(number) · \(pad(parts.year, 4))-\(pad(parts.month))-\(pad(parts.day)) "
            + "\(pad(parts.hour)):\(pad(parts.minute))\n"
        if let image = entry.image {
            guard imageAvailable else {
                return heading + "_Image \(image.dimensionText): its file was no longer in the history._\n\n"
            }
            return heading + "![Image \(image.dimensionText)](\(imageFolder)/\(image.digest).png)\n\n"
        }
        let fence = fence(for: entry.text)
        let closing = entry.text.utf8.last == 0x0A ? "" : "\n"
        return heading + fence + ClipboardLanguage.label(for: entry.text).rawValue + "\n"
            + entry.text + closing + fence + "\n\n"
    }

    /// Longer than the longest run of backticks in the text, and at least three.
    public static func fence(for text: String) -> String {
        var longest = 0
        var run = 0
        for byte in text.utf8 {
            run = byte == 0x60 ? run + 1 : 0
            longest = max(longest, run)
        }
        return String(repeating: "`", count: max(3, longest + 1))
    }

    private static func pad(_ value: Int, _ width: Int = 2) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// Gregorian date and time in the zone, by arithmetic: an export formats
    /// one date per entry, and a Calendar is far slower at that.
    private static func parts(_ date: Date, _ timeZone: TimeZone)
        -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        let local = Int(date.timeIntervalSince1970.rounded(.down)) + timeZone.secondsFromGMT(for: date)
        let days = Int((Double(local) / 86_400).rounded(.down))
        let seconds = local - days * 86_400
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day, seconds / 3_600, seconds / 60 % 60, seconds % 60)
    }
}
