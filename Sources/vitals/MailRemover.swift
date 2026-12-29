import Combine
import Foundation
import VitalsCore
import VitalsKernel

/// What the mail queue window knows of mail to web chats that Alexander takes back. The window writes the question
/// into the store's file, the link to the relay asks it and writes the answer there. Outcomes are kept in memory,
/// without any mail text.
@MainActor
final class MailRetractCenter: ObservableObject {
    static let shared = MailRetractCenter(link: MailLinkFolder())

    /// What became of one attempt to take a mail back.
    struct Record: Identifiable, Equatable {
        /// Message and recipient together, as `QueuedMail.id`.
        let id: String
        let recipient: String
        let outcome: MailRemoval.Outcome
        let at: Date
    }

    private let store: MailRetractionStore
    private var link: MailLinkWatch?
    private var watch: FileWatch?
    /// Whether the link runs and its relay takes mail back.
    @Published private(set) var relayTakesRetract = false
    /// Asked for, and the relay has not answered yet. Oldest first.
    @Published private(set) var underway: [MailRetraction] = []
    /// The newest outcomes first, at most twenty.
    @Published private(set) var records: [Record] = []

    /// Without a link nothing is asked, as on a test queue.
    init(store: MailRetractionStore = MailRetractionStore(), link: MailLinkFolder? = nil) {
        self.store = store
        // First the watches and then the first look, so that nothing falls between them.
        watch = FileWatch(store.url) { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        self.link = link.map { MailLinkWatch($0) { [weak self] in self?.refresh() } }
        refresh()
    }

    var underwayKeys: Set<String> { Set(underway.map(\.key)) }

    /// Reads what the link wrote. An answer is noted once, and a question that is settled leaves the file.
    func refresh() {
        let takes = link?.state?.takesRetract ?? false
        if relayTakesRetract != takes { relayTakesRetract = takes }
        var kept = store.load()
        if kept.contains(where: { !$0.isOpen }) {
            // What is noted and what leaves the file is the same reading: the link may write meanwhile.
            try? store.update { now in
                kept = now
                now.removeAll { !$0.isOpen }
            }
        }
        for asked in kept {
            guard let answer = asked.answer, let outcome = answer.outcome else { continue }
            let id = "\(asked.key)|cloud:\(asked.chat)"
            if record(for: id).map({ $0.at < answer.at }) ?? true {
                note(id: id, recipient: asked.recipient, outcome: outcome, now: answer.at)
            }
        }
        let open = kept.filter(\.isOpen)
        if underway != open { underway = open }
    }

    /// Keeps the question in the file, where the link finds it, also after a restart. A file that cannot be written
    /// means that nobody asks: the mail that agent-mail holds back offers Remove again.
    func ask(_ retraction: MailRetraction) {
        try? store.update { kept in
            if !kept.contains(where: { $0.key == retraction.key }) { kept.append(retraction) }
        }
        refresh()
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
