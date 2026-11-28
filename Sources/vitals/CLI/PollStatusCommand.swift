import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

/// A read-only view of one saved poll for an agent coordinating a handoff.
@MainActor
enum PollStatusCommand {
    struct Status: Encodable {
        let question: AgentQuestion
        let asker: AgentAvailability
        let transcriptPath: String?
        let accepted: Int
        let options: [Option]
        let recipients: [Recipient]
    }
    struct Option: Encodable {
        let label: String
        let votes: Int
    }
    struct Recipient: Encodable {
        let address: String
        let availability: AgentAvailability
        let vote: String?
        let uncountedReply: String?
        let independentSolAdvice: AgentQuestionsModel.Advice?
    }

    static func status(for id: String, ballots: [AgentQuestionsModel.Ballot], roster: [AgentMailPeer],
                       projects: URL, sessions: URL) throws -> Status {
        let matches = ballots.filter { ballot in ballot.poll.accepted.values.contains { $0.requestID == id } }
        guard matches.count == 1, let ballot = matches.first else {
            throw CommandError.failure("No unique saved poll with that request ID.")
        }
        let poll = ballot.poll
        let question = poll.question
        let q = question.id
        let source = roster.first { $0.name == q.address && $0.session == q.session && $0.harness == q.harness }
            ?? AgentMailPeer(name: q.address, label: q.address, harness: q.harness, session: q.session,
                             live: false, cwd: ballot.askerCwd ?? "")
        let recipients = poll.accepted.keys.sorted().map { address -> Recipient in
            let target = ballot.targets.first { $0.name == address }
            let presence = target.map { AgentAvailability(address: address, harness: $0.harness, session: $0.session, roster: roster) }
            let delivery = poll.accepted[address]
            let vote = delivery?.vote.flatMap { question.options.indices.contains($0) ? question.options[$0].label : nil }
            return Recipient(address: address, availability: presence ?? .unknown, vote: vote,
                             uncountedReply: delivery?.uncountedReply, independentSolAdvice: ballot.advice?[address])
        }
        return Status(question: question, asker: AgentAvailability(address: q.address, harness: q.harness, session: q.session, roster: roster),
                      transcriptPath: QuestionObservation.transcriptURL(for: source, projects: projects, sessions: sessions)?.path,
                      accepted: recipients.count, options: question.options.indices.map { Option(label: question.options[$0].label, votes: poll.count(for: $0)) },
                      recipients: recipients)
    }

    static func run(_ args: [String]) async throws {
        guard args.count == 1, let id = args.first, !id.isEmpty else { throw CommandError.usage("poll-status REQUEST_ID") }
        let data = try Data(contentsOf: AgentQuestionsModel.defaultStorage)
        let ballots = try JSONDecoder().decode([AgentQuestionsModel.Ballot].self, from: data)
        let roster = try await AgentMailClient().roster(snapshot: true)
        let output = try status(for: id, ballots: ballots, roster: roster,
                                projects: ClaudeHome().root.appendingPathComponent("projects"), sessions: QuestionObservation.codexSessions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        print(String(decoding: try encoder.encode(output), as: UTF8.self))
    }
}
