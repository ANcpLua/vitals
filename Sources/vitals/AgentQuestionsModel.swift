import Combine
import Foundation
import OSLog
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class AgentQuestionsModel: ObservableObject {
    struct Advice: Codable {
        enum State: String, Codable { case running, answered, failed, superseded }
        let requestID: String
        var state: State
        var choice: String?
        var detail: String?
    }

    struct Ballot: Codable {
        var poll: QuestionPoll
        // Capture the roster once. A retry can only reach original, still-live
        // sessions whose local inbox did not previously accept the request.
        let targets: [AgentMailPeer]
        var failures: [String: String] = [:]
        // Absent in older ballots. Allocate missing keys before the next send.
        var deliveryKeys: [String: UUID]?
        // Older polls may need their asker's exact session transcript rediscovered.
        var askerCwd: String?
        // Separate from QuestionPoll.accepted: an adviser is never an original voter.
        var advice: [String: Advice]?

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
    var onHandoffWatchChange: (() -> Void)?
    private(set) var needsHandoffWatch = false
    @Published private(set) var automaticAdvice: Bool
    private let adviser: IdleVoterAdviser
    private let preferences: UserDefaults?
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "poll-handoff")
    static let advicePreference = "automaticIdleVoterAdvice"
    private var handoff: Task<Void, Never>?
    private var handoffAgain = false
    private var shuttingDown = false
    var pendingAddresses: Set<String> { Set(pending.map { $0.id.address }) }

    private let client: AgentMailClient
    @Published private var roster: [AgentMailPeer]?
    private var watched: [AgentMailPeer]?
    private let storage: URL
    static var defaultStorage: URL {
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
    private let sessions: URL?

    init(client: AgentMailClient, storage: URL? = nil, projects: URL? = nil, sessions: URL? = nil,
         adviser: IdleVoterAdviser = IdleVoterAdviser(), automaticAdvice: Bool? = nil) {
        self.client = client
        self.storage = storage ?? Self.defaultStorage
        self.projects = projects
        self.sessions = sessions
        self.adviser = adviser
        if storage != nil {
            preferences = nil
        } else if Bundle.main.bundleIdentifier == "dev.ancplua.vitals" {
            preferences = .standard
        } else {
            preferences = UserDefaults(suiteName: "dev.ancplua.vitals")
        }
        self.automaticAdvice = automaticAdvice ?? preferences?.bool(forKey: Self.advicePreference) ?? false
        Self.log.debug("Automatic poll advice enabled: \(self.automaticAdvice)")
    }

    func setPaused(_ pause: Bool) {
        guard paused != pause else { return }
        paused = pause
        if pause {
            generation += 1
            awaitingSnapshot = true
            roster = nil
            watched = nil
            observation?.pause()
        }
    }

    func update(peers: [AgentMailPeer]) {
        guard !paused else { return }
        let known = peers.filter { $0.name != "human" }.sorted { $0.name < $1.name }
        if !restored { load() }
        if roster != known { roster = known; scheduleHandoffs() }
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
            if let projects, let sessions {
                observation = QuestionObservation(projects: projects, sessions: sessions, publish: receive)
            } else {
                observation = QuestionObservation(publish: receive)
            }
        }
        observation?.update(peers: monitored, generation: generation)
    }

    func availability(of question: AgentQuestion) -> AgentAvailability {
        AgentAvailability(address: question.id.address, harness: question.id.harness,
                          session: question.id.session, roster: roster ?? [])
    }

    func availability(of target: AgentMailPeer) -> AgentAvailability {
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
        scheduleHandoffs()
    }

    func remaining(for question: AgentQuestion) -> [AgentMailPeer] {
        guard !awaitingSnapshot, pending.contains(question),
              availability(of: question) == .working || ballots[question.id]?.poll.question == question else { return [] }
        let targets = ballots[question.id]?.targets ?? roster ?? []
        return targets.filter { peer in
            peer.name != question.id.address && peer.name != "human"
                && ballots[question.id]?.poll.accepted[peer.name] == nil
                && availability(of: peer) == .working
        }
    }

    func poll(_ question: AgentQuestion) {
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
            defer { sending = nil; replay(); scheduleHandoffs() }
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
        guard matches.count == 1, let (id, ballot) = matches.first, pending.contains(ballot.poll.question) else { return }
        record(message, for: id)
    }

    private func record(_ message: AgentMailMessage, for id: AgentQuestion.ID) {
        guard ballots[id]?.poll.ingest(message) == true else { return }
        _ = save()
        scheduleHandoffs()
    }

    /// Recover accepted votes across restarts, even before a menu opens. Only
    /// correlated replies are inspected; ordinary human inbox mail stays in place.
    func recoverSavedVotes() async {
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
            let sessions = sessions ?? QuestionObservation.codexSessions
            let open = await Task.detached(priority: .utility) {
                QuestionObservation.unresolved(in: peers, projects: projects, sessions: sessions)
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

    func setAutomaticAdvice(_ enabled: Bool) {
        guard enabled != automaticAdvice else { return }
        automaticAdvice = enabled
        preferences?.set(enabled, forKey: Self.advicePreference)
        if enabled { scheduleHandoffs() }
        else { handoffAgain = false; handoff?.cancel(); watchForIdle(false) }
    }

    @discardableResult func retryAdvice(requestID: String) async -> Bool {
        guard automaticAdvice, !shuttingDown else { return false }
        if !restored { load() }
        let matches = outstandingDeliveries.filter { $0.requestID == requestID }
        guard matches.count == 1, let candidate = matches.first else { return false }
        let id = candidate.question.id, voter = candidate.voter
        guard ballots[id]?.advice?[voter.name]?.state == .failed else { return false }
        do {
            let known = try await client.roster(snapshot: true)
            guard AgentAvailability(address: voter.name, harness: voter.harness, session: voter.session, roster: known) == .idle else { return false }
            let open = await openQuestions(for: [id], known: known)
            guard open.contains(candidate.question) else { return false }
            applyRetained(try await client.pollReplies(), open: open)
        } catch {
            storageError = "Could not retry idle-voter advice. " + error.localizedDescription
            return false
        }
        guard automaticAdvice, !shuttingDown, ballots[id]?.advice?[voter.name]?.state == .failed,
              let delivery = ballots[id]?.poll.accepted[voter.name], delivery.requestID == requestID,
              delivery.vote == nil, delivery.uncountedReply == nil else { return false }
        let previous = ballots[id]?.advice?.removeValue(forKey: voter.name)
        guard save() else { ballots[id]?.advice?[voter.name] = previous; return false }
        scheduleHandoffs()
        return true
    }

    private func watchForIdle(_ needed: Bool) {
        guard needed != needsHandoffWatch else { return }
        needsHandoffWatch = needed
        onHandoffWatchChange?()
    }

    func stopHandoffsForExit() async {
        shuttingDown = true
        handoffAgain = false
        handoff?.cancel()
        await handoff?.value
        watchForIdle(false)
    }

    @discardableResult func scheduleHandoffs() -> Task<Void, Never>? {
        guard !shuttingDown, automaticAdvice, restored, sending == nil else { return nil }
        if let handoff { handoffAgain = true; return handoff }
        handoff = Task {
            repeat {
                handoffAgain = false
                do { if try await advanceHandoff() { handoffAgain = true } }
                catch {
                    if !Task.isCancelled {
                        storageError = "Could not check idle-voter handoffs. " + error.localizedDescription
                        Self.log.error("Could not check idle voters: \(error.localizedDescription)")
                    }
                }
            } while handoffAgain && automaticAdvice && !Task.isCancelled
            handoff = nil
            if handoffAgain && automaticAdvice { scheduleHandoffs() }
        }
        return handoff
    }

    private struct Candidate {
        let question: AgentQuestion
        let voter: AgentMailPeer
        let requestID: String
    }

    private var outstandingDeliveries: [Candidate] {
        ballots.values.flatMap { ballot in
            ballot.targets.compactMap { target -> Candidate? in
                guard let delivery = ballot.poll.accepted[target.name], let id = delivery.requestID, !id.isEmpty,
                      delivery.vote == nil else { return nil }
                return Candidate(question: ballot.poll.question, voter: target, requestID: id)
            }
        }.sorted { $0.requestID < $1.requestID }
    }

    private func canAdvise(_ candidate: Candidate, roster: [AgentMailPeer]) -> Bool {
        let voter = candidate.voter
        guard let ballot = ballots[candidate.question.id], ballot.advice?[voter.name] == nil,
              let delivery = ballot.poll.accepted[voter.name], delivery.uncountedReply == nil else { return false }
        return AgentAvailability(address: voter.name, harness: voter.harness, session: voter.session, roster: roster) == .idle
    }

    private func openQuestions(for ids: Set<AgentQuestion.ID>, known: [AgentMailPeer]) async -> [AgentQuestion] {
        let peers = sources(in: known, includeWorking: false, only: ids)
        let projects = projects ?? ClaudeHome().root.appendingPathComponent("projects")
        let sessions = sessions ?? QuestionObservation.codexSessions
        return await Task.detached(priority: .utility) {
            QuestionObservation.unresolved(in: peers, projects: projects, sessions: sessions)
        }.value
    }

    private func applyRetained(_ replies: [AgentMailMessage], open: [AgentQuestion]) {
        for message in replies {
            let matches = ballots.filter { $0.value.poll.matches(message) }
            if matches.count == 1, let (id, ballot) = matches.first, open.contains(ballot.poll.question) {
                record(message, for: id)
            }
        }
    }

    /// Coalesce roster/inbox changes. Reserve one original delivery durably before spending
    /// subscription usage. A completed, failed or interrupted attempt survives refresh/relaunch.
    private func advanceHandoff() async throws -> Bool {
        let initial = outstandingDeliveries
        Self.log.debug("Outstanding accepted deliveries: \(initial.count)")
        guard !initial.isEmpty else { watchForIdle(false); return false }
        let known = try await client.roster(snapshot: true)
        let hasIdle = initial.contains { canAdvise($0, roster: known) }
        let replies = try await client.pollReplies().filter { message in
            initial.contains { candidate in
                candidate.voter.name == message.from && candidate.requestID == message.inReplyTo &&
                    ballots[candidate.question.id]?.poll.accepted[message.from]?.uncountedReply != message.text
            }
        }
        // Recheck the transcript for a new reply, even after independent advice finished.
        // Unrelated roster changes can reuse the existing watch.
        if !hasIdle && replies.isEmpty && needsHandoffWatch {
            if watched != nil && !awaitingSnapshot { watchForIdle(initial.contains { pending.contains($0.question) }) }
            return false
        }
        let open = await openQuestions(for: Set(initial.map { $0.question.id }), known: known)
        try Task.checkCancellation()
        applyRetained(replies, open: open)
        let eligible = outstandingDeliveries.filter { open.contains($0.question) }
        Self.log.debug("Open questions: \(open.count), eligible deliveries: \(eligible.count), idle voter present: \(hasIdle)")
        watchForIdle(automaticAdvice && !eligible.isEmpty)
        guard automaticAdvice, sending == nil, let candidate = eligible.first(where: { canAdvise($0, roster: known) }),
              let transcriptQuestion = open.first(where: { $0 == candidate.question }) else { return false }

        let id = candidate.question.id, target = candidate.voter.name
        var result = Advice(requestID: candidate.requestID, state: .running)
        if ballots[id]?.advice == nil { ballots[id]?.advice = [:] }
        ballots[id]?.advice?[target] = result
        guard save() else {
            ballots[id]?.advice?.removeValue(forKey: target)
            return false
        }
        do {
            let answer = try await adviser.advise(on: transcriptQuestion)
            try Task.checkCancellation()
            let stillOpen = await openQuestions(for: [id], known: known)
            applyRetained(try await client.pollReplies(), open: stillOpen)
            try Task.checkCancellation()
            if stillOpen.contains(candidate.question), let delivery = ballots[id]?.poll.accepted[target],
               delivery.requestID == candidate.requestID, delivery.vote == nil, delivery.uncountedReply == nil {
                result.state = .answered
                if let number = Int(answer.choice) { result.choice = candidate.question.options[number - 1].label }
                result.detail = answer.reason
            } else {
                result.state = .superseded
                result.detail = "The question closed or the original voter replied."
            }
        } catch {
            result.state = .failed
            result.detail = Task.isCancelled ? "Automatic advice was turned off." : error.localizedDescription
        }
        ballots[id]?.advice?[target] = result
        _ = save()
        Self.log.notice("Independent poll advice finished: \(result.state.rawValue, privacy: .public)")
        return true
    }

    private func load() {
        do {
            let rows = try JSONDecoder().decode([Ballot].self, from: Data(contentsOf: storage))
            ballots = Dictionary(rows.map { ($0.poll.question.id, $0) }, uniquingKeysWith: { _, last in last })
            restored = true
            storageError = nil
            for (id, ballot) in ballots {
                for (address, var advice) in ballot.advice ?? [:] where advice.state == .running {
                    advice.state = .failed
                    advice.detail = "Vitals restarted before the adviser result was saved."
                    ballots[id]?.advice?[address] = advice
                    needsSave = true
                }
            }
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
