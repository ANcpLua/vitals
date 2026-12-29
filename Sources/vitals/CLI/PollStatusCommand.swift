import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel
import VitalsMail

/// A read-only view of one saved poll for an agent coordinating a handoff.
@MainActor
enum PollStatusCommand {
    static func run(_ args: [String]) async throws {
        guard args.count == 1, let id = args.first, !id.isEmpty else { throw CommandError.usage("poll-status REQUEST_ID") }
        let data = try Data(contentsOf: AgentQuestionsModel.defaultStorage)
        let ballots = try JSONDecoder().decode([AgentQuestionsModel.Ballot].self, from: data)
        let roster = try await AgentMailClient().roster(snapshot: true)
        let output = try PollStatus.status(for: id, ballots: ballots, roster: roster,
                                projects: ClaudeHome().root.appendingPathComponent("projects"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        print(String(decoding: try encoder.encode(output), as: UTF8.self))
    }
}
