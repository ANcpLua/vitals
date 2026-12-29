import Foundation
import VitalsCore

extension MailCleared {
    /// Pigeon's settings, which keep the moment. Inside Pigeon they are its own.
    public static var settings: UserDefaults { UserDefaults(suiteName: "dev.ancplua.pigeon") ?? .standard }
    public static let key = "MailCleared"

    public static func load(from defaults: UserDefaults = settings) -> MailCleared? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(MailCleared.self, from: $0) }
    }

    public static func save(_ cleared: MailCleared?, to defaults: UserDefaults = settings) {
        guard let cleared, let data = try? JSONEncoder().encode(cleared) else { return defaults.removeObject(forKey: key) }
        defaults.set(data, forKey: key)
    }
}

/// What the **Mail queue** window lists, for the command and for the relay.
public enum MailQueueReading {
    /// Why the queue could not be listed.
    public struct Unread: LocalizedError, Equatable {
        /// For a web chat: SQLite's detail can name a file on this Mac and is left out.
        public let message: String
        /// For the command's own output, with that detail.
        public let full: String
        public var errorDescription: String? { message }

        init(message: String, full: String) {
            self.message = message
            self.full = full
        }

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
    public static func report(_ configuration: (url: URL, isTest: Bool), now: Date = Date()) throws -> MailQueueReport {
        // The window takes what Alexander took back and the relay has not answered for from this file.
        let waiting = configuration.isTest
            ? MailRetractionStore(url: configuration.url.deletingLastPathComponent().appendingPathComponent("mail-retractions.json"))
            : MailRetractionStore()
        switch MailQueueStore(url: configuration.url).read(includeText: false) {
        case .success(let snapshot)?:
            let queue = MailQueue(rows: snapshot.rows, peers: snapshot.peers,
                                  removing: Set(waiting.load().map(\.key)), truncated: snapshot.truncated)
            return MailQueueReport(queue, testQueue: configuration.isTest, now: now) { RelativeAge.text(since: $0, now: $1) }
        case .failure(let error)?:
            throw Unread(error)
        case nil:
            throw Unread(nil)
        }
    }

    /// The answer to the relay's call `mail_queue`: the same read, without what stays on the Mac.
    public static func relayData(_ configuration: (url: URL, isTest: Bool) = MailQueueStore.configured(MailQueueStore.appDefaults)) throws -> Data {
        try MailQueueRelayReport(try report(configuration)).json()
    }

    /// The window's list as JSON, for an agent that cannot look at the window: the 20 mails that have waited
    /// longest, or every one.
    public static func printed(unlimited: Bool, _ configuration: (url: URL, isTest: Bool) = MailQueueStore.configured(MailQueueStore.appDefaults)) throws -> String {
        do {
            let whole = try report(configuration)
            return try text(Output(store: configuration.url.path, report: unlimited ? whole : whole.limited()))
        } catch let unread as Unread where configuration.isTest {
            throw Unread(message: unread.message, full: unread.full + " (test queue at \(configuration.url.path))")
        }
    }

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

    /// The JSON as it is printed: keys in a fixed order, times as ISO 8601 in UTC.
    public static func text(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
