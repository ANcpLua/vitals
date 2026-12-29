import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

/// What **Read** shows among the details of a card: the question its agent asks, and the mail that waits for the agent.
/// Looking changes nothing. The store is opened for reading alone, so the agent still gets its mail.
struct AgentReading: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        let head: String
        let text: String
    }

    let parts: [Part]
    /// How much more mail waits than is shown.
    var more = 0

    /// The newest mails, so that a card stays shorter than the menu.
    static let shownMails = 3
    private static let longest = 2_000
    /// The question stands at the end of its transcript.
    private static let tail: UInt64 = 512 * 1_024

    /// - Parameters:
    ///   - inbox: `claude:<session>`, `agy:<conversation>` or `cloud:<chat>`; nil for an agent without one.
    ///   - questionLog: The transcript of an agent that asks something.
    static func read(inbox: String?, questionLog: String?, store url: URL = MailQueueStore.configured().url, now: Date = .now) -> AgentReading {
        var parts: [Part] = []
        if let question = questionLog.flatMap(end(of:)).flatMap(TranscriptFacts.question) {
            parts.append(Part(head: "Asks you", text: cut(question)))
        }
        let store = MailQueueStore(url: url)
        guard let inbox, case .success(let snapshot)? = store.read() else { return AgentReading(parts: parts) }
        let mails = MailQueue(rows: snapshot.rows, peers: snapshot.peers, truncated: snapshot.truncated).waiting(for: inbox)
        for mail in mails.suffix(shownMails).reversed() {
            let age = Format.age(since: mail.sentAt, now: now)
            let head = "\(mail.sender) · \(age == "just now" ? age : "\(age) ago") · \(mail.place.word)"
            parts.append(Part(head: head, text: cut(mail.longText.flatMap { store.longText(sha256: $0) } ?? mail.text)))
        }
        return AgentReading(parts: parts, more: max(0, mails.count - shownMails))
    }

    private static func end(of path: String) -> Data? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), (try? file.seek(toOffset: size > tail ? size - tail : 0)) != nil else { return nil }
        return try? file.readToEnd()
    }

    /// Without the empty lines, which a card has no room for.
    private static func cut(_ text: String) -> String {
        let whole = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
        return whole.count > longest ? whole.prefix(longest) + "…" : whole
    }
}
