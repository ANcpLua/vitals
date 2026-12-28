import Foundation

/// The one sentence Alexander holds most important. It stands in the menu beside **Agents** and is read with
/// `vitals sentence`. It holds until it is replaced, and every change is added to a file that is never rewritten.
public enum ImportantSentence {
    /// The longest sentence, in characters. It stands in the menu in whole, on two lines beside the buttons of the
    /// narrowest menu, so a longer one is refused and never cut (`SentenceLineChecks`).
    public static let limit = 100

    /// Under `~/Downloads`, where Alexander asked for it on 2026-12-28.
    public static let folderName = "bissentance"
    public static let fileName = "sentences.txt"

    public struct Entry: Equatable, Sendable {
        public let at: Date
        public let sentence: String
        /// The sentence that held until then. The first entry has none.
        public let replaced: String?

        public init(at: Date, sentence: String, replaced: String?) {
            self.at = at
            self.sentence = sentence
            self.replaced = replaced
        }
    }

    public enum Change: Equatable, Sendable {
        /// What is to be added to the file.
        case set(Entry)
        case same
        case empty
        case tooLong(Int)
    }

    /// One line: without line breaks, and with one space between words.
    public static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// What setting `text` does while `current` holds.
    public static func change(to text: String, current: String?, at: Date) -> Change {
        let sentence = clean(text)
        if sentence.isEmpty { return .empty }
        if sentence.count > limit { return .tooLong(sentence.count) }
        if sentence == current { return .same }
        return .set(Entry(at: at, sentence: sentence, replaced: current))
    }

    /// The sentence that holds: the one of the last entry.
    public static func current(_ entries: [Entry]) -> String? { entries.last?.sentence }

    // MARK: The file

    private static let sentenceMark = "Sentence: ", replacedMark = "Replaced: ", firstMark = "First sentence."

    private static func stamp(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter
    }

    /// An entry as it stands in the file: date and time, the sentence, and the one it replaced.
    public static func block(_ entry: Entry, timeZone: TimeZone = .current) -> String {
        [stamp(timeZone).string(from: entry.at), sentenceMark + entry.sentence,
         entry.replaced.map { replacedMark + $0 } ?? firstMark].joined(separator: "\n") + "\n\n"
    }

    /// The entries of a file, oldest first. Lines that are no entry are passed over.
    public static func entries(in text: String) -> [Entry] {
        let formatter = stamp(.current)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var entries: [Entry] = []
        var index = 0
        while index + 2 < lines.count {
            let third = lines[index + 2]
            guard let at = formatter.date(from: lines[index]), lines[index + 1].hasPrefix(sentenceMark),
                  third == firstMark || third.hasPrefix(replacedMark) else { index += 1; continue }
            entries.append(Entry(at: at, sentence: String(lines[index + 1].dropFirst(sentenceMark.count)),
                                 replaced: third == firstMark ? nil : String(third.dropFirst(replacedMark.count))))
            index += 3
        }
        return entries
    }

    // MARK: Words for the shell

    public static let none = "No sentence is set."

    public static func words(of change: Change) -> String {
        switch change {
        case .set(let entry): entry.replaced == nil ? "Set. It is the first sentence." : "Set. It replaced: \(entry.replaced ?? "")"
        case .same: "That is the sentence already. Nothing was added."
        case .empty: "A sentence needs words. Nothing was added."
        case .tooLong(let count): "That has \(count) characters, and the menu shows \(limit) in whole. Nothing was added."
        }
    }

    /// Every entry, oldest first, as the file has it.
    public static func history(_ entries: [Entry], timeZone: TimeZone = .current) -> String {
        entries.isEmpty ? none : entries.map { block($0, timeZone: timeZone) }.joined().trimmingCharacters(in: .newlines)
    }
}
