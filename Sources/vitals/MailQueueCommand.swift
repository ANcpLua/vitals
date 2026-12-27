import Foundation
import VitalsCore
import VitalsKernel

/// `vitals mail-queue`: what the **Mail queue** window lists, for an agent that cannot look at the
/// window. It reads agent-mail's store once, as the window does, prints JSON and ends.
enum MailQueueCommand {
    private static let help = """
    Usage: vitals mail-queue [--unlimited]

    Prints the mail between agents that is on its way, as the Mail queue window lists it, as JSON.
    It names the 20 mails that have waited longest; --unlimited, for an orchestrator that needs
    them all, names every one:
      summary, unread, unanswered, heldForYou   the counts in the window's header
      groups[]                                  id (unread, unanswered, yours, removed), title,
                                                count and mails[], newest first, in the window's
                                                order
      mails[]                                   id, from and to (address, also, inbox), sentAt,
                                                age, tags (the words on the row), state, note,
                                                and undoUntil on a mail Alexander removed
      mailsLeftOut                              how many mails the limit left out; count holds them
      atRelayOnly[]                             mail the relay counts for a web chat that did not
                                                pass through this Mac
      testQueue, store                          whether this is the invented queue, and its file

    `address` is the name agents write to, such as @localWorker-35. `also` is the chat's other
    name: its session's on this Mac, or a web chat's own. No mail text is printed. The window
    shows it, and a chat reads its own mail with agent-mail. A dead letter's note names its
    reason where agent-mail wrote it, and not where a chat wrote it. The group `removed` holds
    the mail Alexander took out of an inbox, until `undoUntil`: so long Undo in the window puts
    it back, and no count includes it.
    """

    private struct Output: Encodable {
        let store: String
        let report: MailQueueReport

        func encode(to encoder: Encoder) throws {
            try report.encode(to: encoder)
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(store, forKey: .store)
        }

        private enum Key: String, CodingKey {
            case store
        }
    }

    static func run(_ arguments: [String]) throws {
        if arguments == ["--help"] || arguments == ["-h"] || arguments == ["help"] {
            Printer.out(help)
            return
        }
        guard arguments.isEmpty || arguments == ["--unlimited"] else { throw CommandError.usage("mail-queue [--unlimited]") }
        let configuration = MailQueueStore.configured(MailQueueStore.appDefaults)
        do {
            let whole = try report(configuration)
            Printer.out(try text(Output(store: configuration.url.path, report: arguments.isEmpty ? whole.limited() : whole)))
        } catch let unread as Unread {
            throw CommandError.failure(unread.full + (configuration.isTest ? " (test queue at \(configuration.url.path))" : ""))
        }
    }

    /// Why the queue could not be listed.
    struct Unread: LocalizedError, Equatable {
        /// For a web chat: SQLite's detail can name a file on this Mac and is left out.
        let message: String
        /// For the command's own output, with that detail.
        let full: String
        var errorDescription: String? { message }

        init(_ error: MailQueueReadError?) {
            full = error?.message ?? "The mail store was not read."
            if case .unreadable? = error {
                message = "agent-mail's store cannot be read"
            } else {
                message = full
            }
        }
    }

    /// One read of the store the window reads, as the window lists it.
    static func report(_ configuration: (url: URL, isTest: Bool), now: Date = Date()) throws -> MailQueueReport {
        // The window takes what Alexander took back and the relay has not answered for from this file.
        let waiting = configuration.isTest
            ? MailRetractionStore(url: configuration.url.deletingLastPathComponent().appendingPathComponent("mail-retractions.json"))
            : MailRetractionStore()
        switch MailQueueStore(url: configuration.url).read(includeText: false) {
        case .success(let snapshot)?:
            let queue = MailQueue(rows: snapshot.rows, peers: snapshot.peers,
                                  removing: Set(waiting.load().map(\.key)), truncated: snapshot.truncated)
            return MailQueueReport(queue, testQueue: configuration.isTest, now: now) { Format.age(since: $0, now: $1) }
        case .failure(let error)?:
            throw Unread(error)
        case nil:
            throw Unread(nil)
        }
    }

    /// The answer to the relay's call `mail_queue`: the same read, without what stays on the Mac.
    static func relayData(_ configuration: (url: URL, isTest: Bool) = MailQueueStore.configured(MailQueueStore.appDefaults)) throws -> Data {
        try MailQueueRelayReport(try report(configuration)).json()
    }

    /// The JSON as it is printed: keys in a fixed order, times as ISO 8601 in UTC.
    static func text(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
