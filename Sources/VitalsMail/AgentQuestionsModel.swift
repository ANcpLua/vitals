import Combine
import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
public final class AgentQuestionsModel: ObservableObject {
    public struct Ballot: Codable {
        public var poll: QuestionPoll
        // Capture the roster once. A retry can only reach original, still-live
        // sessions whose local inbox did not previously accept the request.
        public let targets: [AgentMailPeer]
        public var failures: [String: String] = [:]
        // Absent in older ballots. Allocate missing keys before the next send.
        public var deliveryKeys: [String: UUID]?
        // Older polls may need their asker's exact session transcript rediscovered.
        public var askerCwd: String?

        public init(poll: QuestionPoll, targets: [AgentMailPeer], failures: [String: String] = [:],
                    deliveryKeys: [String: UUID]? = nil, askerCwd: String? = nil) {
            self.poll = poll
            self.targets = targets
            self.failures = failures
            self.deliveryKeys = deliveryKeys
            self.askerCwd = askerCwd
        }

        public mutating func prepareDeliveries() -> [String: UUID] {
            var keys = deliveryKeys ?? [:]
            for peer in targets where keys[peer.name] == nil { keys[peer.name] = UUID() }
            deliveryKeys = keys
            return keys
        }
    }

    @Published public private(set) var pending: [AgentQuestion] = []
    @Published public private(set) var ballots: [AgentQuestion.ID: Ballot] = [:]
    @Published public private(set) var sending: AgentQuestion.ID?
    @Published public private(set) var storageError: String?
    public var onPendingChange: (() -> Void)?
    public var pendingAddresses: Set<String> { Set(pending.map { $0.id.address }) }

    private let client: AgentMailClient
    @Published private var roster: [AgentMailPeer]?
    private var watched: [AgentMailPeer]?
    private let storage: URL
    public static var defaultStorage: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Vitals/question-polls.json")
    }
    private var restored = false
    private var needsSave = false
    private var generation = 0
    private var awaitingSnapshot = true
    private var paused = false
    private var earlyReplies: [AgentMailMessage] = []
    private var observation: QuestionObservation?
    private let projects: URL?

    public init(client: AgentMailClient, storage: URL? = nil, projects: URL? = nil) {
        self.client = client
        self.storage = storage ?? Self.defaultStorage
        self.projects = projects
    }

    public func setPaused(_ pause: Bool) {
        guard paused != pause else { return }
        paused = pause
        // Vitals and Pigeon both show questions, and the votes are cast in Pigeon: its file is read again.
        if !pause, sending == nil, !needsSave { restored = false }
        if pause {
            generation += 1
            awaitingSnapshot = true
            roster = nil
            watched = nil
            observation?.pause()
        }
    }

    public func update(peers: [AgentMailPeer]) {
        guard !paused else { return }
        let known = peers.filter { $0.name != "human" }.sorted { $0.name < $1.name }
        if !restored { load() }
        if roster != known { roster = known }
        let monitored = sources(in: known, includeWorking: true)
        if needsSave { _ = save() }
        guard watched != monitored else {
            replay()
            observation?.refresh()
            return
        }
        watched = monitored
        generation += 1
        awaitingSnapshot = true
        replacePending(pending.filter { question in
            availability(of: question) == .working || ballots[question.id]?.poll.question == question
        })
        if observation == nil {
            let receive: @Sendable (Int, [AgentQuestion]) -> Void = { [weak self] revision, questions in
                DispatchQueue.main.async { [weak self] in
                    guard let self, revision == self.generation else { return }
                    self.replacePending(questions.filter {
                        self.availability(of: $0) == .working || self.ballots[$0.id]?.poll.question == $0
                    })
                    self.awaitingSnapshot = false
                    self.replay()
                }
            }
            if let projects {
                observation = QuestionObservation(projects: projects, publish: receive)
            } else {
                observation = QuestionObservation(publish: receive)
            }
        }
        observation?.update(peers: monitored, known: known, generation: generation)
    }

    public func availability(of question: AgentQuestion) -> AgentAvailability {
        AgentAvailability(address: question.id.address, harness: question.id.harness,
                          session: question.id.session, roster: roster ?? [])
    }

    public func availability(of target: AgentMailPeer) -> AgentAvailability {
        AgentAvailability(address: target.name, harness: target.harness, session: target.session, roster: roster ?? [])
    }

    private func sources(in known: [AgentMailPeer], includeWorking: Bool, only ids: Set<AgentQuestion.ID>? = nil) -> [AgentMailPeer] {
        var result = includeWorking ? known.filter(\.live) : []
        for (id, ballot) in ballots {
            if let ids, !ids.contains(id) { continue }
            let source = known.first { $0.name == id.address && $0.session == id.session && $0.harness == id.harness }
            if ballot.askerCwd == nil, let source {
                ballots[id]?.askerCwd = source.cwd
                needsSave = true
            }
            if !result.contains(where: { $0.name == id.address }) {
                result.append(source ?? AgentMailPeer(name: id.address, label: id.address, harness: id.harness,
                    session: id.session, live: false, cwd: ballot.askerCwd ?? ""))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    private func replacePending(_ questions: [AgentQuestion]) {
        guard pending != questions else { return }
        pending = questions
        onPendingChange?()
    }

    public func remaining(for question: AgentQuestion) -> [AgentMailPeer] {
        guard !awaitingSnapshot, pending.contains(question),
              availability(of: question) == .working || ballots[question.id]?.poll.question == question else { return [] }
        let targets = ballots[question.id]?.targets ?? roster ?? []
        return targets.filter { peer in
            peer.name != question.id.address && peer.name != "human"
                && ballots[question.id]?.poll.accepted[peer.name] == nil
                && availability(of: peer) == .working
        }
    }

    public func poll(_ question: AgentQuestion) {
        guard sending == nil, pending.contains(question), restored else { return }
        let targets = remaining(for: question)
        guard !targets.isEmpty else { return }
        var ballot = ballots[question.id] ?? Ballot(poll: QuestionPoll(question: question), targets: targets,
            askerCwd: roster?.first { $0.name == question.id.address && $0.session == question.id.session && $0.harness == question.id.harness }?.cwd)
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
    public func onReply(_ message: AgentMailMessage) {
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
        guard matches.count == 1, let (id, ballot) = matches.first, pending.contains(ballot.poll.question) else { return }
        record(message, for: id)
    }

    private func record(_ message: AgentMailMessage, for id: AgentQuestion.ID) {
        guard ballots[id]?.poll.ingest(message) == true else { return }
        _ = save()
    }

    /// Recover accepted votes across restarts, even before a menu opens. Only
    /// correlated replies are inspected; ordinary human inbox mail stays in place.
    public func recoverSavedVotes() async {
        if !restored { load() }
        if needsSave { _ = save() }
        guard restored, ballots.values.contains(where: {
            $0.poll.accepted.values.contains { $0.requestID != nil && $0.vote == nil }
        }) else { return }
        do {
            var candidates: [(AgentQuestion.ID, AgentMailMessage)] = []
            for message in try await client.pollReplies() {
                let matches = ballots.filter { $0.value.poll.matches(message) }
                if matches.count == 1, let (id, ballot) = matches.first, ballot.poll.accepted[message.from]?.vote == nil {
                    candidates.append((id, message))
                }
            }
            guard !candidates.isEmpty else { return }
            let known = try await client.roster(snapshot: true)
            let peers = sources(in: known, includeWorking: false, only: Set(candidates.map { $0.0 }))
            let projects = projects ?? ClaudeHome().root.appendingPathComponent("projects")
            let open = await Task.detached(priority: .utility) {
                QuestionObservation.unresolved(in: peers, projects: projects)
            }.value
            for (id, message) in candidates {
                if watched != nil { onReply(message) }
                else if let question = ballots[id]?.poll.question, open.contains(question) { record(message, for: id) }
            }
            if needsSave { _ = save() }
        } catch {
            storageError = "Could not recover saved poll replies. " + error.localizedDescription
        }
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
