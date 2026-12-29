import Foundation
import VitalsCore

/// A read-only view of one saved poll, for an agent that coordinates a handoff.
public enum PollStatus {
    public struct NotFound: LocalizedError {
        public var errorDescription: String? { "No unique saved poll with that request ID." }
    }

    public struct Status: Encodable {
        public let question: AgentQuestion
        public let asker: AgentAvailability
        public let transcriptPath: String?
        public let accepted: Int
        public let options: [Option]
        public let recipients: [Recipient]
    }
    public struct Option: Encodable {
        public let label: String
        public let votes: Int
    }
    public struct Recipient: Encodable {
        public let address: String
        public let availability: AgentAvailability
        public let vote: String?
        public let uncountedReply: String?
    }

    @MainActor public static func status(for id: String, ballots: [AgentQuestionsModel.Ballot], roster: [AgentMailPeer],
                       projects: URL) throws -> Status {
        let matches = ballots.filter { ballot in ballot.poll.accepted.values.contains { $0.requestID == id } }
        guard matches.count == 1, let ballot = matches.first else {
            throw NotFound()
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
                             uncountedReply: delivery?.uncountedReply)
        }
        return Status(question: question, asker: AgentAvailability(address: q.address, harness: q.harness, session: q.session, roster: roster),
                      transcriptPath: QuestionObservation.transcriptURL(for: source, projects: projects)?.path,
                      accepted: recipients.count, options: question.options.indices.map { Option(label: question.options[$0].label, votes: poll.count(for: $0)) },
                      recipients: recipients)
    }
}
