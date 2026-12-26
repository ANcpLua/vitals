import Foundation
import VitalsCore
import VitalsKernel

/// Where the mail queue window and the relay link meet for mail to web chats that Alexander
/// takes back. The window asks, the link sends `retract` and brings the relay's answer. What
/// waits for the relay is kept in a file; outcomes are kept in memory, without any mail text.
@MainActor
final class MailRetractCenter: ObservableObject {
    static let shared = MailRetractCenter()

    /// What became of one attempt to take a mail back.
    struct Record: Identifiable, Equatable {
        /// Message and recipient together, as `QueuedMail.id`.
        let id: String
        let recipient: String
        let outcome: MailRemoval.Outcome
        let at: Date
    }

    private let store: MailRetractionStore
    /// Whether the relay link is on and its relay named `retract` in its roster.
    @Published private(set) var relayTakesRetract = false
    /// Asked for, and the relay has not answered yet. Oldest first.
    @Published private(set) var underway: [MailRetraction]
    /// The newest outcomes first, at most twenty.
    @Published private(set) var records: [Record] = []
    /// The link sets this while it runs, to send what waits.
    var wakeLink: (@MainActor () -> Void)?

    init(store: MailRetractionStore = MailRetractionStore()) {
        self.store = store
        underway = store.load()
    }

    var underwayKeys: Set<String> { Set(underway.map(\.key)) }

    func linkSaid(retract: Bool) {
        if relayTakesRetract != retract { relayTakesRetract = retract }
    }

    /// Keeps the question before the link is woken, so that it survives a lost link. A file that
    /// cannot be written costs only the memory across a restart: the question still goes out, and
    /// after a restart the mail that agent-mail holds back offers Remove again, which asks anew.
    func ask(_ retraction: MailRetraction) {
        if !underway.contains(where: { $0.key == retraction.key }) {
            underway.append(retraction)
            try? store.save(underway)
        }
        wakeLink?()
    }

    /// The relay answered and agent-mail keeps refusing to record it. The question stays on
    /// record for the next connection, and the window says what happened.
    func unrecorded(key: String, status: RelayRetractStatus, detail: String, now: Date = Date()) {
        guard let asked = underway.first(where: { $0.key == key }) else { return }
        note(id: "\(key)|cloud:\(asked.chat)", recipient: asked.recipient,
             outcome: .unrecorded(status, MailRemoval.reason(detail)), now: now)
    }

    /// The relay answered and agent-mail has recorded it.
    func answered(key: String, status: RelayRetractStatus, now: Date = Date()) {
        guard let asked = underway.first(where: { $0.key == key }) else { return }
        let rest = underway.filter { $0.key != key }
        // The answer stands in agent-mail already, and the relay repeats it for a question that
        // comes twice, so a file that could not be written costs one more question.
        try? store.save(rest)
        underway = rest
        note(id: "\(key)|cloud:\(asked.chat)", recipient: asked.recipient, outcome: MailRemoval.outcome(of: status), now: now)
    }

    func note(id: String, recipient: String, outcome: MailRemoval.Outcome, now: Date = Date()) {
        var next = records.filter { $0.id != id }
        next.insert(Record(id: id, recipient: recipient, outcome: outcome, at: now), at: 0)
        records = Array(next.prefix(20))
    }

    func record(for id: String) -> Record? {
        records.first { $0.id == id }
    }
}

/// Takes one mail back through agent-mail, and puts it back again. agent-mail decides whether the
/// mail was still unread; for mail to a web chat it holds the mail back and the relay decides.
@MainActor
final class MailRemover {
    private let mail: AgentMailClient
    let center: MailRetractCenter

    init(mail: AgentMailClient = AgentMailClient(), center: MailRetractCenter = .shared) {
        self.mail = mail
        self.center = center
    }

    func offer(for mail: QueuedMail) -> MailRemoval.Offer {
        MailRemoval.offer(for: mail, relayTakesRetract: center.relayTakesRetract, underway: center.underwayKeys)
    }

    func remove(_ queued: QueuedMail) async -> MailRemoval.Outcome {
        let outcome: MailRemoval.Outcome
        do {
            let data = try await mail.queueDrop(messageID: queued.key, recipientID: queued.recipientID)
            if let answer = QueueDropAnswer(json: data) {
                if case .atRelay(let chat, let key) = answer {
                    center.ask(MailRetraction(key: key, chat: chat, recipient: queued.recipient, askedAt: Date()))
                }
                outcome = MailRemoval.outcome(of: answer)
            } else {
                outcome = .failed("agent-mail's answer could not be read.")
            }
        } catch {
            outcome = MailRemoval.failure(error.localizedDescription, byRow: queued.messageID.isEmpty)
        }
        center.note(id: queued.id, recipient: queued.recipient, outcome: outcome)
        return outcome
    }

    /// Undo: asks agent-mail to put a removed mail back, which it does while it keeps the mail.
    /// - Returns: What became of it, and the mail as the queue lists it from now on when it is
    ///   back. That is another one for mail to a web chat, which goes out under a new message ID.
    func restore(_ queued: QueuedMail) async -> (outcome: MailRemoval.Outcome, back: QueuedMail.ID?) {
        let outcome: MailRemoval.Outcome
        var back: QueuedMail.ID?
        do {
            let data = try await mail.queueRestore(messageID: queued.key, recipientID: queued.recipientID)
            if let answer = QueueRestoreAnswer(json: data) {
                if case .restored(let id, let recipientID) = answer {
                    back = QueuedMail.id(messageID: id, recipientID: recipientID)
                }
                outcome = MailRemoval.outcome(of: answer)
            } else {
                outcome = .undoFailed("agent-mail's answer could not be read.")
            }
        } catch {
            outcome = MailRemoval.undoFailure(error.localizedDescription, byRow: queued.messageID.isEmpty)
        }
        // The removal's outcome gives way to this one, under the old ID and under the new one.
        center.note(id: queued.id, recipient: queued.recipient, outcome: outcome)
        if let back, back != queued.id {
            center.note(id: back, recipient: queued.recipient, outcome: outcome)
        }
        return (outcome, back)
    }
}
