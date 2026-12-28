import Foundation

/// What interoception's aspect `suites` wrote down: each run of a whole test suite by an agent, and what it would be told.
public struct TestRunLog: Sendable {
    public struct Line: Equatable, Sendable, Decodable {
        public let at: Date
        public let address: String
        public let subagent: Bool
        public let run: String
        public let folder: String
        public let seconds: Int
        /// Its end is not known.
        public let background: Bool
        /// The same agent ran the same suite within the hour before.
        public let again: Bool
        public let changed: Bool?
        public let text: String
        public let told: Bool

        public var title: String {
            let who = (address.isEmpty ? "unknown agent" : "@" + address) + (subagent ? " (subagent)" : "")
            let took = background ? "in the background" : seconds < 120 ? "\(seconds) s" : "\(seconds / 60) min"
            return "\(who) · \(run) in \(folder) · \(took)"
        }
        /// The whisper, and whether anybody heard it.
        public var detail: String {
            again ? "\(told ? "Told" : "Would be told"): \(text)" : "The first one within the hour, so there is nothing to say."
        }
    }

    /// Newest first.
    public let lines: [Line]

    public init(_ text: String, now: Date = Date(), days: Double = 7) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        lines = text.split(separator: "\n").compactMap { try? decoder.decode(Line.self, from: Data($0.utf8)) }
            .filter { now.timeIntervalSince($0.at) < days * 86_400 }.sorted { $0.at > $1.at }
    }

    /// The number that decides whether a whisper is worth it.
    public var summary: String {
        guard !lines.isEmpty else { return "No agent has run a whole test suite in the last 7 days." }
        let again = lines.filter(\.again), same = again.filter { $0.changed == false }
        let minutes = Int((Double(again.filter { !$0.background }.reduce(0) { $0 + $1.seconds }) / 60).rounded())
        return "7 days: \(lines.count) whole \(lines.count == 1 ? "run" : "runs"), \(again.count) again within the hour (\(minutes) min), "
            + "\(same.count) of them with no file changed."
    }
}

extension TestRunLog {
    /// Invented runs for checks and previews.
    public static let exampleDate = Date(timeIntervalSince1970: 1_798_488_000)
    public static let example = """
    {"at": "2026-12-28T20:10:00+01:00", "address": "localOrchestrator-7", "harness": "claude", "subagent": false, "run": "bun test", "folder": "shop", "seconds": 38, "background": false, "again": false, "changed": null, "text": "", "told": false}
    {"at": "2026-12-28T20:25:00+01:00", "address": "localOrchestrator-7", "harness": "claude", "subagent": false, "run": "bun test", "folder": "shop", "seconds": 40, "background": false, "again": true, "changed": true, "text": "That was bun test in full again within the hour.", "told": false}
    not a line
    {"at": "2026-12-28T20:40:00+01:00", "address": "localWorker-9", "harness": "agy", "subagent": true, "run": "./pack.sh check", "folder": "garden", "seconds": 260, "background": false, "again": true, "changed": false, "text": "No file changed in between.", "told": false}
    {"at": "2026-12-01T20:40:00+01:00", "address": "localWorker-9", "harness": "agy", "subagent": false, "run": "swift test", "folder": "garden", "seconds": 9, "background": false, "again": false, "changed": null, "text": "", "told": false}
    """
}
