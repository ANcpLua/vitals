import Combine
import Foundation
import VitalsCore
import VitalsKernel

@MainActor
final class AgentQuestionsModel: ObservableObject {
    struct Ballot: Codable {
        var poll: QuestionPoll
        // Capture the roster once. A retry can only reach original, still-live
        // sessions whose local inbox did not previously accept the request.
        let targets: [AgentMailPeer]
        var failures: [String: String] = [:]
        // Absent in older ballots. Allocate missing keys before the next send.
        var deliveryKeys: [String: UUID]?

        mutating func prepareDeliveries() -> [String: UUID] {
            var keys = deliveryKeys ?? [:]
            for peer in targets where keys[peer.name] == nil { keys[peer.name] = UUID() }
            deliveryKeys = keys
            return keys
        }
    }

    @Published private(set) var pending: [AgentQuestion] = []
    @Published private(set) var ballots: [AgentQuestion.ID: Ballot] = [:]
    @Published private(set) var sending: AgentQuestion.ID?
    @Published private(set) var storageError: String?
    var onPendingChange: (() -> Void)?
    var pendingAddresses: Set<String> { Set(pending.map { $0.id.address }) }

    private let client: AgentMailClient
    private var roster: [AgentMailPeer]?
    private let storage: URL
    private var restored = false
    private var needsSave = false
    private var generation = 0
    private var awaitingSnapshot = true
    private var paused = false
    private var earlyReplies: [AgentMailMessage] = []
    private var observation: QuestionObservation?
    private let projects: URL?
    private let sessions: URL?

    init(client: AgentMailClient, storage: URL? = nil, projects: URL? = nil, sessions: URL? = nil) {
        self.client = client
        self.storage = storage ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/question-polls.json")
        self.projects = projects
        self.sessions = sessions
    }

    func setPaused(_ pause: Bool) {
        guard paused != pause else { return }
        paused = pause
        if pause {
            generation += 1
            awaitingSnapshot = true
            roster = nil
            observation?.pause()
        }
    }

    func update(peers: [AgentMailPeer]) {
        guard !paused else { return }
        let live = peers.filter { $0.live && $0.name != "human" }.sorted { $0.name < $1.name }
        if !restored { load() }
        if needsSave { _ = save() }
        guard roster != live else {
            replay()
            observation?.refresh()
            return
        }
        roster = live
        generation += 1
        awaitingSnapshot = true
        replacePending(pending.filter { question in
            live.contains { $0.name == question.id.address && $0.session == question.id.session && $0.harness == question.id.harness }
        })
        if observation == nil {
            let receive: @Sendable (Int, [AgentQuestion]) -> Void = { [weak self] revision, questions in
                DispatchQueue.main.async { [weak self] in
                    guard let self, revision == self.generation else { return }
                    self.replacePending(questions)
                    self.awaitingSnapshot = false
                    self.replay()
                }
            }
            if let projects, let sessions {
                observation = QuestionObservation(projects: projects, sessions: sessions, publish: receive)
            } else {
                observation = QuestionObservation(publish: receive)
            }
        }
        observation?.update(peers: live, generation: generation)
    }

    private func replacePending(_ questions: [AgentQuestion]) {
        guard pending != questions else { return }
        pending = questions
        onPendingChange?()
    }

    func remaining(for question: AgentQuestion) -> [AgentMailPeer] {
        let targets = ballots[question.id]?.targets ?? roster ?? []
        return targets.filter { peer in
            peer.name != question.id.address && peer.name != "human"
                && ballots[question.id]?.poll.accepted[peer.name] == nil
                && roster?.contains(where: { $0.name == peer.name && $0.session == peer.session && $0.harness == peer.harness }) == true
        }
    }

    func poll(_ question: AgentQuestion) {
        guard sending == nil, pending.contains(question), restored else { return }
        let targets = remaining(for: question)
        guard !targets.isEmpty else { return }
        var ballot = ballots[question.id] ?? Ballot(poll: QuestionPoll(question: question), targets: targets)
        let deliveryKeys = ballot.prepareDeliveries()
        ballots[question.id] = ballot
        guard save() else { return }
        sending = question.id
        Task {
            defer { sending = nil; replay() }
            for peer in targets {
                guard pending.contains(question) else { break }
                guard remaining(for: question).contains(peer), let key = deliveryKeys[peer.name] else { continue }
                do {
                    let receipt = try await client.send(to: peer.name, text: question.ballot, requestReply: true, deliveryKey: key)
                    ballots[question.id]?.poll.record(target: peer.name, receipt: receipt)
                    if receipt.acceptedByLocalInbox.contains(peer.name) {
                        ballots[question.id]?.failures[peer.name] = receipt.requestID?.isEmpty == false
                            ? nil : "Accepted without a request ID. Votes cannot be counted."
                    } else {
                        ballots[question.id]?.failures[peer.name] = "No local inbox acceptance."
                    }
                } catch {
                    ballots[question.id]?.failures[peer.name] = error.localizedDescription
                }
                guard save() else { break }
            }
        }
    }

    /// Called only by the existing human inbox reader. A read can complete
    /// during startup replay or before the corresponding send receipt arrives.
    func onReply(_ message: AgentMailMessage) {
        guard message.inReplyTo?.isEmpty == false else { return }
        if needsSave { _ = save() }
        if awaitingSnapshot || sending != nil || !restored {
            deferReply(message)
        } else {
            ingest(message)
        }
    }

    private func deferReply(_ message: AgentMailMessage) {
        if !earlyReplies.contains(message) { earlyReplies.append(message) }
    }

    private func replay() {
        guard restored, !awaitingSnapshot, sending == nil else { return }
        let messages = earlyReplies
        earlyReplies.removeAll()
        for message in messages { ingest(message) }
    }

    private func ingest(_ message: AgentMailMessage) {
        let matches = ballots.filter { $0.value.poll.matches(message) }
        if matches.isEmpty {
            // The server may have accepted a keyed send whose receipt was
            // lost. Recheck against the server's request ID after a retry.
            if pending.contains(where: { question in
                guard let ballot = ballots[question.id] else { return false }
                return ballot.deliveryKeys?[message.from] != nil && ballot.poll.accepted[message.from] == nil
            }) { deferReply(message) }
            return
        }
        guard matches.count == 1, let (id, ballot) = matches.first, pending.contains(ballot.poll.question),
              ballots[id]?.poll.ingest(message) == true else { return }
        _ = save()
    }

    private func load() {
        do {
            let rows = try JSONDecoder().decode([Ballot].self, from: Data(contentsOf: storage))
            ballots = Dictionary(rows.map { ($0.poll.question.id, $0) }, uniquingKeysWith: { _, last in last })
            restored = true
            storageError = nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            restored = true
        } catch {
            storageError = "Could not load question polls. " + error.localizedDescription
        }
    }

    @discardableResult private func save() -> Bool {
        do {
            try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(Array(ballots.values)).write(to: storage, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.path)
            storageError = nil
            needsSave = false
            return true
        } catch {
            needsSave = true
            storageError = "Could not save question polls. " + error.localizedDescription
            return false
        }
    }
}
