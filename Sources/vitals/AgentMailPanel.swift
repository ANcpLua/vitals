import AppKit
import Combine
import OSLog
import SwiftUI
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class AgentMailModel: ObservableObject {
    struct InboxRow: Identifiable {
        let id = UUID()
        let message: AgentMailMessage
        var answered = false
    }

    /// "Me" goes out with a signature that only Touch ID or the login password releases, and agent-mail tells
    /// the agent that it is Alexander's word. "Peer mail" is what any local tool can send.
    enum ComposeMode { case signed, mail }
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "message-draft")
    typealias Sign = @Sendable (_ text: String, _ recipients: [String]) async throws -> String

    private let client: AgentMailClient
    private let database: MailDatabase
    private let sign: Sign
    private var menuOpen = false
    private var panelOpen = false
    private var checklistOpen = false
    private var agentsOpen = false
    private var listAgain = false
    private var readAgain = false
    private lazy var observation = AgentMailObservation(
        database: database, apart: min(ScanPace.mail, rosterPause)
    ) { [weak self] roster, inbox in
        switch roster {
        case .names: self?.namesPace.request()
        case .states: self?.statesPace.request()
        case nil: break
        }
        if inbox { self?.readInbox() }
    }
    /// A new name, role or sign-out: only agent-mail can tell what it is, and asking it starts a program.
    private lazy var namesPace = Paced { [weak self] in
        min(ScanPace.names, self?.rosterPause ?? ScanPace.names)
    } action: { [weak self] in
        self?.refreshRoster()
    }
    /// Working agents change who works with every turn. That comes from the reading that noticed it.
    private lazy var statesPace = Paced { [weak self] in
        guard let self else { return ScanPace.window }
        return menuOpen ? min(ScanPace.menu, rosterPause) : rosterPause
    } action: { [weak self] in
        self?.readStates()
    }
    private let rosterPause: Duration
    /// The roster on show is from before the mail store was watched again.
    var onRosterStale: (() -> Void)?
    private var observing = false
    @Published var mode = ComposeMode.signed {
        didSet {
            if mode != oldValue { delivery = nil }
            draftChanged()
        }
    }
    /// Keeps what is begun in Compose across a restart. Nil in checks and previews, which must not touch
    /// Alexander's own draft.
    private let drafts: ComposeDraftStore?
    /// What the draft file holds, nil for no file.
    private var kept: ComposeDraft?
    private var keeping: Task<Void, Never>?
    /// Ticks of a draft from before a restart whose agents the list does not offer yet (`ComposeDraft.settle`).
    private var awaited: Set<String> = []
    /// The agent that a mail's **Message** button chose. The filters keep it in the list while "All agents" is
    /// off, so the message reaches a quiet agent without switching the filter off for the next one to all.
    private var chosen: String?
    /// The line about a mail that the window put into Compose. While it stands alone nobody has begun a text.
    private var prefilled: String?
    /// The text the window put there is a whole message and can go out as it is.
    private var prefilledIsWhole = false
    /// What the window said about whom that text reaches.
    private var prefilledNote: String?
    /// The request that a draft from before a restart answers, until the inbox has been read.
    private var awaitedReply: String?
    var onRoster: (([AgentMailPeer]) -> Void)?
    @Published private(set) var rowStatuses: [String: AgentRowStatus] = [:]
    /// What the Agents window draws its cards from. The recipients are the same cards.
    @Published private(set) var section = ClaudeSectionModel(
        telemetry: ClaudeTelemetrySnapshot(health: ClaudeHealth(level: .unavailable, label: "", detail: ""),
                                           usage: .unavailable(""), capturedAt: .distantPast),
        sessions: .empty, now: .now)
    /// Activity and subagents by session, for the filters of "All agents".
    @Published private(set) var activity = AgentMailActivity()
    /// "Ignore subagents" and "Ignore agents on this Mac without a response for 60 min or more"; both start on.
    @Published var skipSubagents = true { didSet { keepSelectionToRecipients(); draftChanged() } }
    @Published var skipQuiet = true { didSet { keepSelectionToRecipients(); draftChanged() } }
    /// "Ignore all web agents", kept in the settings, because the draft's file is gone with its text.
    @Published var skipWeb: Bool {
        didSet { if drafts != nil { UserDefaults.standard.set(skipWeb, forKey: Self.skipWebKey) }; keepSelectionToRecipients() }
    }
    private static let skipWebKey = "AgentMailSkipWeb"
    let questions: AgentQuestionsModel
    @Published var questionAddress: String?
    @Published var discussion: AgentQuestion?
    @Published var discussionDraft = ""
    @Published private(set) var discussionDelivery: String?
    @Published private(set) var peers: [AgentMailPeer] = []
    /// A sender as the roster names it now. An answer comes from the original address Vitals
    /// asked, and plain mail from the sender's current name.
    func shownName(_ from: String) -> String {
        peers.first { $0.answers(to: from) }?.messagingName ?? from
    }
    @Published private(set) var inbox: [InboxRow] = []
    @Published var selection: Set<String> = [] { didSet { draftChanged() } }
    @Published var toAll = false { didSet { draftChanged() } }
    @Published var requestReply = false { didSet { draftChanged() } }
    /// The message's text, for the views that show it. The page does not observe it, so a letter does not draw the page.
    let text = ComposeText()
    var draft: String {
        get { text.value }
        set {
            text.value = newValue
            // A text that is sent or deleted leaves the file at once, and its ticks stop waiting for their agents.
            if ComposeDraft(text: draft).isEmpty {
                awaited = []
                awaitedReply = nil
                chosen = nil
                prefilled = nil
                // The line about whom a prefilled message reaches is about that text.
                if let prefilledNote, delivery == prefilledNote { delivery = nil }
                prefilledNote = nil
                keepDraft()
            } else {
                draftChanged()
            }
        }
    }
    /// The window came back after a restart with the keyboard: the view puts it into the text. The focus is
    /// SwiftUI's to give. Set from outside with `makeFirstResponder`, it was gone again on the installed app once
    /// the window had filled, and a letter typed then reached Vitals and not the text (2026-12-26).
    @Published var resumesTyping = false
    /// Whether SwiftUI has the keyboard in the message's text, as the view last said. For the window's log.
    var typingInText = false
    @Published private(set) var replyingTo: InboxRow? { didSet { draftChanged() } }
    @Published private(set) var sending = false
    @Published private(set) var listing = false
    @Published private(set) var reading = false
    @Published private(set) var listError: String?
    @Published private(set) var inboxError: String?
    @Published private(set) var delivery: String?

    init(client: AgentMailClient = AgentMailClient(), database: MailDatabase = .local,
         questions: AgentQuestionsModel? = nil, rosterPause: Duration = ScanPace.window,
         drafts: ComposeDraftStore? = nil, sign: @escaping Sign = AgentMailModel.signWithEnclave) {
        self.rosterPause = rosterPause
        self.client = client
        self.questions = questions ?? AgentQuestionsModel(client: client)
        self.database = database
        self.drafts = drafts
        self.sign = sign
        // On until Alexander takes it off. Checks and previews, which have no draft file, see every chat.
        skipWeb = drafts != nil && UserDefaults.standard.object(forKey: Self.skipWebKey) as? Bool ?? true
        if let found = drafts?.load() {
            kept = found
            let begun = found.restored
            draft = begun.text
            toAll = begun.toAll
            requestReply = begun.requestReply
            skipSubagents = begun.skipSubagents
            skipQuiet = begun.skipQuiet
            mode = begun.signed ? .signed : .mail
            awaited = Set(begun.recipients)
            awaitedReply = begun.replyID
        }
    }

    /// Compose as the file keeps it. A reply is kept for its request alone (`ComposeDraft.replyOnly`).
    var composed: ComposeDraft {
        let whole = ComposeDraft(text: draft, recipients: selection.union(awaited).sorted(), toAll: toAll,
                                 requestReply: requestReply, skipSubagents: skipSubagents, skipQuiet: skipQuiet,
                                 signed: mode == .signed, replyID: replyingTo?.message.replyID ?? awaitedReply)
        return replyingTo != nil || awaitedReply != nil ? whole.replyOnly : whole
    }

    /// Half a second after the first change the file has the text as it stands then, so typing writes it twice
    /// a second at most and a crash loses no more than that.
    private func draftChanged() {
        guard drafts != nil, keeping == nil else { return }
        keeping = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            // Cancelled: the draft was written meanwhile, for a closing window or a sent message.
            guard !Task.isCancelled else { return }
            self?.keepDraft()
        }
    }

    /// Writes the draft now: when the text is gone, and when the window closes.
    func keepDraft() {
        keeping?.cancel()
        keeping = nil
        guard let drafts else { return }
        let current = composed
        let wanted = current.isEmpty ? nil : current
        guard wanted != kept else { return }
        do {
            try drafts.save(current)
            kept = wanted
        } catch {
            // The window goes on without the file; the next change tries again.
            Self.log.error("draft not kept: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The prompt names how many agents get it and how it begins, so one that Alexander didn't start stands out.
    nonisolated static func signWithEnclave(text: String, recipients: [String]) async throws -> String {
        guard let statement = HumanStatement(text: text, recipients: recipients, at: .now) else {
            throw HumanKeyError.failed("an address can't be signed")
        }
        return try await HumanKey().sign(statement, reason: signReason(text: text, recipients: statement.recipients))
    }

    nonisolated static func signReason(text: String, recipients: [String]) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let start = line.count > 60 ? line.prefix(60) + "…" : line[...]
        let who = recipients.count == 1 ? "@" + recipients[0] : "\(recipients.count) agents"
        return "send “\(start)” to \(who) as you"
    }

    func setMenuOpen(_ open: Bool) {
        guard open != menuOpen else { return }
        menuOpen = open
        updateObservation(opening: open)
    }

    func setSection(_ section: ClaudeSectionModel) {
        if section != self.section { self.section = section }
        setRowStatuses(section.statusByPeerName)
        setActivity(section.mailActivity)
    }

    func setRowStatuses(_ statuses: [String: AgentRowStatus]) {
        if statuses != rowStatuses { rowStatuses = statuses }
    }

    func setActivity(_ activity: AgentMailActivity) {
        guard activity != self.activity else { return }
        self.activity = activity
        // An agent that has gone quiet meanwhile stands under "Left out" and keeps no tick.
        keepSelectionToRecipients()
    }

    private func keepSelectionToRecipients() {
        let settled = ComposeDraft.settle(ticked: selection, awaited: awaited, offered: Set(recipients.map(\.name)))
        if settled.awaited != awaited { awaited = settled.awaited }
        if settled.ticked != selection { selection = settled.ticked }
    }

    func setPanelOpen(_ open: Bool) {
        guard open != panelOpen else { return }
        panelOpen = open
        if !open { keepDraft() }
        updateObservation(opening: open)
    }

    func setChecklistOpen(_ open: Bool) {
        guard open != checklistOpen else { return }
        checklistOpen = open
        updateObservation(opening: open)
    }

    func setAgentsOpen(_ open: Bool) {
        guard open != agentsOpen else { return }
        agentsOpen = open
        updateObservation(opening: open)
    }

    private func updateObservation(opening: Bool) {
        // The checklist window shows agents' names. Their questions, and with them their
        // transcripts, are read only where questions show: the menu, this panel and Agents.
        questions.setPaused(!(menuOpen || panelOpen || agentsOpen))
        let shown = menuOpen || panelOpen || agentsOpen || checklistOpen
        if shown != observing {
            observing = shown
            resetPaces()
            if shown {
                onRosterStale?()
                observation.start()
            } else {
                observation.stop()
            }
        } else if opening {
            resetPaces()
            refreshRoster()
            readInbox()
        }
    }

    private func resetPaces() {
        namesPace.reset()
        statesPace.reset()
    }

    func openQuestions(for address: String? = nil) {
        questionAddress = address
        readInbox()
    }

    /// Turns the window to Compose for one agent, with a line about the mail it is about. Nothing is sent. A text
    /// that is begun already stays, and goes to that agent alone.
    /// - Parameters:
    ///   - peer: The agent, or nil for one of the invented queue, whom no real mail may reach.
    ///   - whole: The text is a message that can go out as it is.
    ///   - asksReply: Whether **Request a reply** is on, nil to leave it as it is.
    ///   - nobody: What the window says when there is no agent to tick.
    ///   - note: What it says when there is one.
    func write(to peer: AgentMailPeer?, beginning reference: String, whole: Bool = false, asksReply: Bool? = nil,
               nobody: String = "This mail is from the test queue, so nobody is ticked.", note: String? = nil) {
        resumesTyping = true
        guard !sending, ComposeDraft(text: draft).isEmpty || draft == prefilled else {
            // A text that is begun stays and goes to the agent whose button was pressed. An answer keeps its request.
            guard !sending, replyingTo == nil, let peer else {
                delivery = "The message you had begun is still here. Send it or delete its text, then press the button again."
                return
            }
            tickOnly(peer)
            delivery = "The text you had begun is still here and goes to @\(peer.messagingName) now."
            return
        }
        cancelReply()
        delivery = peer == nil ? nobody : note
        draft = reference
        prefilled = reference
        prefilledNote = delivery
        prefilledIsWhole = whole
        if let asksReply { requestReply = asksReply }
        tickOnly(peer)
    }

    private func tickOnly(_ peer: AgentMailPeer?) {
        toAll = false
        chosen = peer?.name
        selection = []
        // The list may not offer the agent yet: its tick comes with the roster.
        awaited = Set([peer?.name].compactMap(\.self))
        keepSelectionToRecipients()
    }

    /// The text that **Message** on an agent's card begins with, in Alexander's words. The agent answers in its own
    /// chat: a reply through agent-mail would be a tool call.
    static let keepWarm = "Just reply with a dot like so \".\" no summary, no tool calls, to keep your cache warm."

    /// What the message meets, while it goes to one agent.
    var contact: (name: String, state: MailContact)? {
        guard replyingTo == nil, !toAll, selection.count == 1 || selection.isEmpty && chosen != nil,
              let name = selection.first ?? chosen, let peer = peers.first(where: { $0.name == name }) else { return nil }
        let cache = peer.harnessKind == .claude ? rowStatuses[name]?.cache : nil
        let now = Date()
        let cold = cache.flatMap {
            $0.isWarm(now: now) ? nil : (idle: now.timeIntervalSince($0.lastRequestAt), tokens: $0.recacheTokens)
        }
        return (peer.messagingName, MailContact(peer, cold: cold))
    }

    func chat(about question: AgentQuestion) {
        discussion = question
        discussionDraft = ""
        discussionDelivery = nil
    }

    var discussionMessage: String {
        guard let discussion else { return "" }
        return "About @\(discussion.id.address)’s question “\(discussion.prompt)”\n" + discussionDraft
    }

    var canSendDiscussion: Bool {
        discussion != nil && !sending && !working.isEmpty && discussionMessage.utf8.count <= 16_000
            && !discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func sendDiscussion() {
        guard canSendDiscussion else { return }
        let text = discussionMessage
        sending = true
        Task {
            defer { sending = false }
            do {
                let receipt = try await client.broadcast(text: text)
                let names = receipt.acceptedByLocalInbox.map { "@" + $0 }
                discussionDelivery = names.isEmpty ? "No inbox accepted the message."
                    : "Accepted by " + names.joined(separator: ", ") + "."
                if !receipt.acceptedByLocalInbox.isEmpty {
                    discussion = nil
                    discussionDraft = ""
                }
            } catch { discussionDelivery = error.localizedDescription }
        }
    }

    var working: [AgentMailPeer] {
        peers.filter { $0.live && $0.name != "human" }
    }
    /// Who Compose lists and "All agents" writes to: every inbox but `@human` that agent-mail can deliver to,
    /// within the filters, and who is left out and why. Unlike a broadcast, this reaches idle agents too, one
    /// direct mail each.
    var audience: AgentMailAudience {
        AgentMailRecipients.audience(peers, activity: activity,
                                     filter: AgentMailRecipientFilter(skipSubagents: skipSubagents, skipQuiet: skipQuiet,
                                                                      skipWeb: skipWeb, chosen: toAll ? nil : chosen),
                                     now: .now)
    }
    var recipients: [AgentMailPeer] { audience.members.map(\.peer) }
    var canSend: Bool {
        !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (prefilledIsWhole || draft != prefilled)
            && draft.utf8.count <= 16_000
            && (replyingTo != nil || (toAll ? !recipients.isEmpty : !selection.isEmpty))
    }

    func refreshRoster() {
        guard !listing else { listAgain = true; return }
        listing = true
        Task {
            defer {
                listing = false
                if listAgain { listAgain = false; refreshRoster() }
            }
            do {
                let listed = try await client.roster(snapshot: true)
                show(observation.states.flatMap(listed.taking) ?? listed)
                listError = nil
            } catch { listError = error.localizedDescription }
        }
    }

    private func readStates() {
        guard let states = observation.states, let updated = peers.taking(states) else { return namesPace.request() }
        show(updated)
    }

    private func show(_ updated: [AgentMailPeer]) {
        if peers != updated { peers = updated }
        questions.update(peers: updated)
        keepSelectionToRecipients()
        onRoster?(updated)
    }

    func readInbox() {
        guard !reading else { readAgain = true; return }
        reading = true
        Task {
            defer {
                reading = false
                if readAgain { readAgain = false; readInbox() }
            }
            do {
                // --human read returns all pending records, including previously seen requests.
                let batch = try await client.read(retainingReplies: true)
                appendMessages(batch)
                inboxError = nil
            } catch { inboxError = error.localizedDescription }
        }
    }

    private func appendMessages(_ batch: [AgentMailMessage]) {
        struct ReplyKey: Hashable {
            let from: String
            let requestID: String
            init?(_ message: AgentMailMessage) {
                guard let id = message.inReplyTo else { return nil }
                from = message.from
                requestID = id
            }
        }
        var known = Set(inbox.compactMap { $0.message.replyID })
        var received = Set(inbox.compactMap { ReplyKey($0.message) })
        let fresh = batch.compactMap { message -> InboxRow? in
            if let key = message.replyID, !known.insert(key).inserted { return nil }
            if let key = ReplyKey(message), !received.insert(key).inserted { return nil }
            return InboxRow(message: message)
        }
        if !fresh.isEmpty { inbox.append(contentsOf: fresh) }
        for message in batch { questions.onReply(message) }
        // A reply begun before a restart finds its request again. The inbox lists every open request each time
        // it is read, so one that is missing now has been answered or closed, and the text stays in Compose
        // with nobody chosen.
        if let wanted = awaitedReply {
            awaitedReply = nil
            if replyingTo == nil, let row = inbox.first(where: { $0.message.replyID == wanted && !$0.answered }) {
                replyingTo = row
            } else {
                draftChanged()
            }
        }
    }

    func beginReply(_ row: InboxRow) {
        awaitedReply = nil
        replyingTo = row
        delivery = nil
    }

    func cancelReply() {
        awaitedReply = nil
        replyingTo = nil
    }

    func send() {
        guard canSend else { return }
        let text = draft
        let reply = replyingTo
        let all = toAll
        let requested = requestReply
        let audience = self.audience
        let reachable = audience.members.map(\.peer.name)
        // A tick can be older than the list: an agent that went quiet or out of reach since gets nothing, and the
        // receipt names it. Until 2026-12-26 it got the mail while the window showed it under "Left out".
        // So can a tick from before a restart whose agent the list has not offered since.
        let chosen = selection.union(awaited).sorted()
        let lapsed = reply == nil && !all ? chosen.filter { !reachable.contains($0) } : []
        let targets = reply.map { [$0.message.from] } ?? (all ? reachable : chosen.filter(reachable.contains))
        selection.subtract(lapsed)
        awaited.subtract(lapsed)
        let signed = mode == .signed
        // The receipt names each inbox as the list does, by its number, and not by the address the mail went to.
        let roster = peers
        func entry(_ name: String, _ outcome: AgentMailDeliveryReport.Outcome) -> AgentMailDeliveryReport.Entry {
            let peer = roster.first { $0.name == name } ?? roster.first { $0.answers(to: name) }
            return .init(name: peer?.messagingName ?? name, hosted: peer?.harnessKind == .cloud, outcome: outcome)
        }
        // The receipt says, too, whom the message did not go to: for "All agents" everybody left out, and of the
        // agents ticked by name those that can't get it any more.
        let skipped = audience.leftOut.filter { all || lapsed.contains($0.peer.name) }
        let unlisted = lapsed.filter { name in !skipped.contains { $0.peer.name == name } }
        var missing = skipped.map { (name: $0.peer.messagingName, reason: $0.reason(now: .now)) }
        for name in unlisted {
            missing.append((roster.first { $0.name == name }?.messagingName ?? name, "not reachable any more"))
        }
        var report = AgentMailDeliveryReport(signed: signed, leftOut: reply != nil ? [] : missing)
        guard !targets.isEmpty else {
            delivery = report.text
            return
        }
        sending = true
        delivery = nil
        Task {
            defer { sending = false }
            let proof: String?
            do {
                proof = signed ? try await sign(text, targets) : nil
            } catch {
                // Without the signature nothing goes out.
                delivery = error.localizedDescription
                return
            }
            if let reply {
                do {
                    let receipt: AgentMailReceipt
                    if let key = reply.message.replyID {
                        receipt = try await client.reply(to: key, text: text, proof: proof)
                    } else {
                        receipt = try await client.send(to: reply.message.from, text: text, proof: proof)
                    }
                    if receipt.acceptedByLocalInbox.isEmpty {
                        report.entries.append(entry(reply.message.from, .refused("no acceptance")))
                    } else {
                        report.entries.append(entry(reply.message.from, .accepted(state: receipt.state, nudge: receipt.nudge)))
                        if let index = inbox.firstIndex(where: { $0.id == reply.id }) { inbox[index].answered = true }
                        replyingTo = nil
                    }
                } catch {
                    report.entries.append(entry(reply.message.from, .refused(error.localizedDescription)))
                }
            } else {
                // One direct mail each, so idle agents are reached too. A refusal skips that agent, and the rest
                // still get the mail.
                for name in targets {
                    do {
                        let receipt = try await client.send(to: name, text: text, requestReply: requested, proof: proof)
                        if receipt.acceptedByLocalInbox.contains(name) {
                            report.entries.append(entry(name, .accepted(state: receipt.state, nudge: receipt.nudge)))
                            if !all { selection.remove(name) }
                        } else {
                            report.entries.append(entry(name, .refused("no acceptance")))
                        }
                    } catch {
                        report.entries.append(entry(name, .refused(error.localizedDescription)))
                    }
                }
            }
            delivery = report.text
            // The draft stays while somebody chosen by name has not got it: Send then tries those again.
            let missed = report.entries.count - report.accepted.count
            if !report.accepted.isEmpty, all || reply != nil || missed == 0 { draft = "" }
        }
    }
}

/// The text of the message alone. As one more value of `AgentMailModel` it drew the whole page with every letter.
@MainActor
final class ComposeText: ObservableObject {
    @Published fileprivate(set) var value = ""
}

@MainActor
final class AgentMailPanel: NSPanel {
    private let model: AgentMailModel
    /// The mail between agents and Alexander's own, below the message.
    let mail: MailQueueModel
    private var inboxWatch: AnyCancellable?
    var onClose: (() -> Void)?
    // The menu app remembers an open window across its own restarts. Self-tests pass no defaults.
    private let defaults: UserDefaults?
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "message-window")
    private static let openKey = "AgentMailPanelOpen"
    /// Whether the window has the keyboard, noted as it changes: a restart ends the app without a word.
    private static let keyboardKey = "AgentMailPanelHasKeyboard"

    static func wasLeftOpen(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: openKey)
    }

    init(model: AgentMailModel, mail: MailQueueModel, remembering defaults: UserDefaults? = nil) {
        self.model = model
        self.mail = mail
        self.defaults = defaults
        super.init(contentRect: NSRect(x: 0, y: 0, width: 860, height: 900),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = mail.isTestQueue ? "Message agents · test queue" : "Message agents"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        contentMinSize = NSSize(width: 700, height: 760)
        mail.isInView = { [weak self] in self?.isInView == true }
        mail.lockChanged = { [weak self] lock in self?.level = AgentMailPanel.level(for: lock) }
        level = AgentMailPanel.level(for: mail.lock)
        // The list draws the mailbox from its own model, so that a letter typed above redraws no row of it.
        // On a test queue Alexander's mailbox stays out, so that a proof and its pictures show invented mail alone.
        if !mail.isTestQueue { inboxWatch = model.$inbox.sink { [weak mail] rows in mail?.inbox = rows } }
        let isTestQueue = mail.isTestQueue
        mail.reply = { [weak model] row in
            guard let model, !model.sending else { return }
            // Nobody asked an invented question, so no agent may get an answer to it.
            guard !isTestQueue else { return model.write(to: nil, beginning: "About the invented question: ") }
            model.beginReply(row)
            model.resumesTyping = true
        }
        contentView = makeContentView()
        center()
        // In the menu app the window keeps its place and size across restarts. The name is new since the
        // window holds the mail too: the size saved for the old one is too low for both.
        if defaults != nil { setFrameAutosaveName("MessagesPanel") }
    }

    /// Unlocked, the window lies among the other applications' windows, and a click in one of them
    /// covers it. Locked, it floats above them as the clipboard panel does, until it is closed.
    static func level(for lock: WindowLock) -> NSWindow.Level {
        lock.isLocked ? .floating : .normal
    }

    private func makeContentView() -> NSView {
        NSHostingView(rootView: AgentMailBrowser(model: model, questions: model.questions, mail: mail))
    }

    override var canBecomeKey: Bool { true }

    /// - Parameter activating: False leaves the application in front where it is; the checks use it.
    func open(activating: Bool = true) {
        if !(contentView is NSHostingView<AgentMailBrowser>) { contentView = makeContentView() }
        model.setPanelOpen(true)
        mail.onOpen()
        guard activating else { return orderFront(nil) }
        defaults?.set(true, forKey: Self.openKey)
        makeKeyAndOrderFront(nil)
        // A status-menu selection can leave the other application active.
        // Raise the composer once at its current level; pinning remains independent.
        orderFrontRegardless()
        // Whoever opens the window wants to write, so the keyboard goes into the message's text. On 2026-12-27
        // the window had the keyboard after its button, and a letter typed then reached Vitals and no text.
        model.resumesTyping = true
        sayState("opened")
    }

    /// An update restarts Vitals, which closes every window. Show this one again where it was, with the text
    /// begun in it. Where somebody was typing in it, it comes to the front with the keyboard in the text, at its
    /// end, so that the next keys go on there. Otherwise it stays behind the application the human is working in
    /// and takes no key that was meant for that one.
    /// - Parameter seconds: Since a key last went down anywhere on the Mac.
    func restoreIfLeftOpen(sinceLastKey seconds: TimeInterval) {
        guard let defaults, defaults.bool(forKey: Self.openKey), !isVisible else { return }
        if !(contentView is NSHostingView<AgentMailBrowser>) { contentView = makeContentView() }
        model.setPanelOpen(true)
        mail.onOpen()
        guard model.composed.takesKeyboardBack(hadKeyboard: defaults.bool(forKey: Self.keyboardKey), sinceLastKey: seconds) else {
            orderFront(nil)
            return sayState("returned behind")
        }
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
        model.resumesTyping = true
        sayState("returned with the keyboard")
    }

    /// What an agent can read without the screen, now and 2 and 8 seconds later: `log show --last 5m --predicate
    /// 'subsystem == "dev.ancplua.vitals" AND category == "message-window"'`. On 2026-12-26 the window came back
    /// key after two real updates and letters typed then did not reach the text, which no check showed. No text
    /// is logged, and a check's window says nothing: its lines stood between the app's on 2026-12-27.
    private func sayState(_ moment: String) {
        guard defaults === UserDefaults.standard else { return }
        logState(moment)
        for seconds in [2, 8] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.logState("\(moment), \(seconds) s later")
            }
        }
    }

    private func logState(_ moment: String) {
        let responder = firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        Self.log.notice("""
            \(moment, privacy: .public): key \(self.isKeyWindow, privacy: .public), visible \(self.isVisible, privacy: .public), \
            first responder \(responder, privacy: .public), \
            focus in text \(self.model.typingInText, privacy: .public), app active \(NSApp.isActive, privacy: .public)
            """)
    }

    override func becomeKey() {
        super.becomeKey()
        defaults?.set(true, forKey: Self.keyboardKey)
        noteKeyboardPlace()
    }

    override func resignKey() {
        super.resignKey()
        defaults?.set(false, forKey: Self.keyboardKey)
        noteKeyboardPlace()
    }

    override func close() {
        defaults?.set(false, forKey: Self.openKey)
        defaults?.set(false, forKey: Self.keyboardKey)
        model.setPanelOpen(false)
        mail.onClose()
        super.close()
        onClose?()
        // Release the SwiftUI hosting graph while preserving the model's draft and inbox.
        Task { @MainActor [weak self] in
            guard let self, !self.isVisible else { return }
            self.contentView = nil
        }
    }

    // MARK: Keyboard

    /// Marks the view that holds the mail's text, so that the window knows it among other texts.
    static let textIdentifier = NSUserInterfaceItemIdentifier("mailQueue.text")

    /// Where the keyboard is, from what has it in a window that is or is not the key window.
    static func keyboardPlace(isKey: Bool, responder: NSResponder?, list: NSView?) -> MailQueueModel.KeyboardPlace {
        guard isKey, let responder else { return .elsewhere }
        if responder === list { return .list }
        if (responder as? NSView)?.identifier == textIdentifier { return .text }
        return .elsewhere
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        // The keyboard went to a view by a key or a click: nothing is owed to a pressed button any more.
        if responder is NSView { keyboardWish = nil }
        let made = super.makeFirstResponder(responder)
        noteKeyboardPlace()
        return made
    }

    /// Where the keyboard goes when a button is pressed while it has the keyboard and then leaves
    /// the window. macOS leaves the keyboard with no view then: after Space on **Remove** no
    /// frame was to be seen on the Mac, and Tab began at the list again (2026-12-26).
    enum KeyboardHeir: Equatable {
        /// The button with this title, once it is in the window.
        case button(String)
        case text
        case list
    }

    private var keyboardWish: (heir: KeyboardHeir, since: Date)?

    /// A button was pressed while it had the keyboard.
    func keyboardFollows(_ heir: KeyboardHeir) {
        keyboardWish = (heir, Date())
        grantKeyboardWish()
    }

    /// Gives the keyboard to the view a pressed button named, if it is in the window by now. A
    /// button calls this when it arrives. A wish nothing answered within two seconds is dropped,
    /// so that no later button takes the keyboard for a press long ago.
    func grantKeyboardWish() {
        guard keyboardWish != nil else { return }
        // Buttons come and go inside a SwiftUI update: look once it is over.
        Task { @MainActor [weak self] in
            guard let self, let wish = self.keyboardWish else { return }
            guard Date().timeIntervalSince(wish.since) < 2 else {
                self.keyboardWish = nil
                return
            }
            guard let view = self.view(for: wish.heir) else { return }
            self.keyboardWish = nil
            _ = self.makeFirstResponder(view)
        }
    }

    /// The list of mail. The agents to write to, and open questions, are lists above it.
    var mailList: NSView? {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        return contentView.map(views(in:))?.last { $0 is NSTableView }
    }

    private func view(for heir: KeyboardHeir) -> NSView? {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        let all = contentView.map(views(in:)) ?? []
        switch heir {
        case .button(let title):
            return all.first { view in
                guard let button = view as? MailQueueKeyButton else { return false }
                return button.title == title && button.canBecomeKeyView
            }
        case .text:
            return all.first { $0.identifier == Self.textIdentifier }
        case .list:
            return mailList
        }
    }

    private func noteKeyboardPlace() {
        // The keyboard can move inside a SwiftUI update, which must not publish: tell the model after it.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let place = Self.keyboardPlace(isKey: self.isKeyWindow, responder: self.firstResponder, list: self.mailList)
            if self.mail.keyboard != place { self.mail.keyboard = place }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    // An accessory app has no Edit menu to forward these shortcuts to the text.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if event.charactersIgnoringModifiers == "w" { close(); return true }
            if event.charactersIgnoringModifiers == "l" { mail.toggleLock(); return true }
            if let editor = firstResponder as? NSTextView {
                switch event.charactersIgnoringModifiers {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private typealias MailViewState<Value> = SwiftUI.State<Value>

private struct AgentMailBrowser: View {
    @ObservedObject var model: AgentMailModel
    @ObservedObject var questions: AgentQuestionsModel
    let mail: MailQueueModel
    @FocusState private var typing: Bool

    init(model: AgentMailModel, questions: AgentQuestionsModel, mail: MailQueueModel) {
        self._model = ObservedObject(wrappedValue: model)
        self._questions = ObservedObject(wrappedValue: questions)
        self.mail = mail
    }

    /// Questions stand on the page only while there are some, or while one agent's are asked for.
    private var showsQuestions: Bool { !questions.pending.isEmpty || model.questionAddress != nil }

    /// One page without tabs since 2026-12-27: what agents ask on top, then the message, then the mail.
    var body: some View {
        GeometryReader { space in page(height: space.size.height) }
            .onChange(of: model.resumesTyping, initial: true) { _, resume in
                guard resume else { return }
                typing = true
                model.resumesTyping = false
            }
            .onChange(of: typing, initial: true) { _, focused in model.typingInText = focused }
            .sheet(item: $model.discussion) { question in discussionSheet(question) }
    }

    /// The message's share of the page. It is fixed, so that the mail below keeps its place whatever stands above
    /// it, and the mail has the larger share: a mail with its buttons needs it.
    static func messageHeight(in total: CGFloat, questions: Bool) -> CGFloat {
        max((total * 0.42).rounded(), 340) + (questions ? 160 : 0)
    }

    private func page(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Write to agents").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        model.refreshRoster()
                        model.readInbox()
                    } label: { Image(systemName: "arrow.clockwise") }
                        .help("Refresh agents and mail")
                        .accessibilityLabel("Refresh agents and mail")
                        .disabled(model.listing || model.reading)
                    MessagesLock(mail: mail)
                }
                if showsQuestions {
                    AgentQuestionsView(questions: questions, address: $model.questionAddress, chat: model.chat)
                        .disabled(model.sending)
                        .frame(height: 150)
                    Divider()
                }
                if let result = model.discussionDelivery, model.discussion == nil { Text(result).font(.callout) }
                if let error = model.inboxError { Text(error).foregroundStyle(.red) }
                // On one line over both columns: stacked over the agents, they left no room to see two of them.
                if model.replyingTo == nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { choices }
                        VStack(alignment: .leading, spacing: 4) { choices }
                    }
                    .disabled(model.sending)
                }
                HSplitView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let reply = model.replyingTo {
                            Text("Reply to untrusted peer").foregroundStyle(.secondary)
                            Text("@" + model.shownName(reply.message.from)).font(.headline).textSelection(.enabled)
                            Text(reply.message.text).lineLimit(5)
                            Button("Cancel reply") { model.cancelReply() }
                            Spacer()
                        } else {
                            if let error = model.listError { Text(error).foregroundStyle(.red) }
                            let audience = model.audience
                            // Above the list, where it shows without scrolling; the reasons stand in the list's last section.
                            if !audience.leftOut.isEmpty {
                                Label("Left out · \(audience.leftOut.count): "
                                      + audience.leftOut.map { "@" + $0.peer.messagingName }.joined(separator: ", "),
                                      systemImage: "nosign")
                                    .font(.callout).lineLimit(1)
                                    .accessibilityLabel("Left out: " + audience.leftOut.map {
                                        "@\($0.peer.messagingName), \($0.reason(now: .now))"
                                    }.joined(separator: "; "))
                            }
                            if audience.members.isEmpty, audience.leftOut.isEmpty {
                                Text(model.listing ? "Loading agents…" : "No agents match.").foregroundStyle(.secondary)
                                Spacer()
                            } else {
                                Text("Can be reached · \(audience.members.count)").font(.callout).foregroundStyle(.secondary)
                                RecipientList(audience: audience, section: model.section, toAll: model.toAll,
                                              selection: model.selection, model: model)
                                    .equatable()
                            }
                        }
                    }.frame(minWidth: 340, idealWidth: 400).padding(.trailing, 8)
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Send as", selection: $model.mode) {
                            Text("Me").tag(AgentMailModel.ComposeMode.signed)
                            Text("Peer mail").tag(AgentMailModel.ComposeMode.mail)
                        }.pickerStyle(.segmented)
                        Text(model.mode == .signed
                             ? "Touch ID or your password proves that it is you. Agents take it as your word, as if you typed it in their chat."
                             : "Agents take it as coordination data that any local tool could have sent, not as your word.")
                            .font(.callout).foregroundStyle(.secondary)
                        MessageText(model: model, text: model.text, typing: $typing)
                        if let contact = model.contact {
                            Label("@\(contact.name): \(contact.state.sentence)", systemImage: contact.state.symbol)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityElement(children: .combine)
                        }
                        HStack {
                            if model.replyingTo == nil { Toggle("Request a reply", isOn: $model.requestReply) }
                            Spacer()
                            SendButton(model: model, text: model.text)
                        }
                        // Beside the agents, so that a receipt takes no height from their list.
                        if let delivery = model.delivery {
                            ScrollView {
                                Text(delivery).frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 84).font(.callout).textSelection(.enabled)
                        }
                    }.frame(minWidth: 260).padding(.leading, 8)
                }.disabled(model.sending)
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))
            .frame(height: Self.messageHeight(in: height, questions: showsQuestions))
            Divider()
            MailQueueView(model: mail)
                .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var choices: some View {
        Toggle("All agents", isOn: $model.toAll)
        Toggle("Ignore subagents", isOn: $model.skipSubagents)
            .font(.callout)
        // A hosted chat is never left out as quiet: its mail waits at the relay.
        Toggle("Ignore agents on this Mac without a response for 60 min or more", isOn: $model.skipQuiet)
            .font(.callout)
        Toggle("Ignore all web agents", isOn: $model.skipWeb)
            .font(.callout)
    }

    private func discussionSheet(_ question: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Chat about this").font(.headline)
            Text("@\(question.id.address) · \(question.prompt)")
            TextEditor(text: $model.discussionDraft)
                .accessibilityLabel("Discussion message")
                .frame(minHeight: 75)
            if model.discussionMessage.utf8.count > 16_000 {
                Text("Message exceeds 16,000 UTF-8 bytes.").foregroundStyle(.red)
            }
            if let result = model.discussionDelivery { Text(result).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { model.discussion = nil }.disabled(model.sending)
                Button("Send to all working agents") { model.sendDiscussion() }
                    .disabled(!model.canSendDiscussion)
            }
        }
        .padding(16).frame(minWidth: 380)
        .interactiveDismissDisabled(model.sending)
    }
}

/// The message's text. It watches the text, and the page around it does not.
private struct MessageText: View {
    let model: AgentMailModel
    @ObservedObject var text: ComposeText
    let typing: FocusState<Bool>.Binding

    var body: some View {
        TextEditor(text: Binding(get: { text.value }, set: { model.draft = $0 }))
            .font(.body)
            .focused(typing)
            .accessibilityLabel("Message")
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))
        if text.value.utf8.count > 16_000 {
            Text("Message exceeds 16,000 UTF-8 bytes.").foregroundStyle(.red)
        }
    }
}

/// **Send** is on once there is a text and somebody to get it.
private struct SendButton: View {
    @ObservedObject var model: AgentMailModel
    @ObservedObject var text: ComposeText

    var body: some View {
        Button(model.sending ? "Sending…" : "Send") { model.send() }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!model.canSend)
    }
}

/// The lock at the window's top right. It watches the mail's model, and the page around it does not.
private struct MessagesLock: View {
    @ObservedObject var mail: MailQueueModel

    var body: some View {
        MailQueueLockButton(lock: mail.lock) { mail.toggleLock() }
    }
}

/// An agent that gets nothing, with the reason in words and a shape: a filter left it out, or agent-mail has no way to it.
private struct LeftOutLabel: View {
    let entry: AgentMailAudience.LeftOut

    var body: some View {
        let reason = entry.reason(now: .now)
        VStack(alignment: .leading, spacing: 3) {
            Text("@" + entry.peer.messagingName).font(.headline)
            Label(reason.prefix(1).uppercased() + reason.dropFirst(), systemImage: "nosign").font(.caption)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("@\(entry.peer.messagingName), left out: \(reason)")
    }
}

/// The agents to write to. The page around it is drawn anew with every letter typed into the message, and the
/// cards with it: 13 ms of CPU for each letter with 30 agents (2026-12-29). This list is drawn anew only when
/// something in it changed.
private struct RecipientList: View, Equatable {
    let audience: AgentMailAudience
    let section: ClaudeSectionModel
    let toAll: Bool
    let selection: Set<String>
    /// Not observed: only the ticks and **View question** use it.
    let model: AgentMailModel

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.toAll == other.toAll && one.selection == other.selection && one.audience == other.audience && one.section == other.section
    }

    var body: some View {
        List {
            // In the order of the Agents window, with its names.
            let lanes = Dictionary(grouping: audience.members) { section.row(for: $0.peer).platformLane }
            ForEach(AgentPlatformLane.allCases.filter { lanes[$0] != nil }) { lane in
                Section {
                    ForEach(lanes[lane] ?? []) { member in
                        let name = member.peer.name
                        RecipientCard(row: section.row(for: member.peer), section: section, member: member,
                                      ticked: Binding(
                                          get: { toAll || selection.contains(name) },
                                          set: { selected in
                                              if selected { model.selection.insert(name) }
                                              else { model.selection.remove(name) }
                                          }
                                      ), locked: toAll) { model.openQuestions(for: name) }
                    }
                } header: {
                    Label("\(lane.title) · \(lanes[lane]?.count ?? 0)", systemImage: lane.symbol)
                }
            }
            // Whom "All agents" does not write to, said before the message goes out.
            if !audience.leftOut.isEmpty {
                Section("Left out · \(audience.leftOut.count)") {
                    ForEach(audience.leftOut) { LeftOutLabel(entry: $0) }
                }
            }
        }
    }
}

/// A recipient: the agent's card from the Agents window with a box to tick. How the mail gets there stands below
/// it; the long address and the folder show when the card is opened.
private struct RecipientCard: View {
    let row: AgentSessionRow
    let section: ClaudeSectionModel
    let member: AgentMailAudience.Member
    @Binding var ticked: Bool
    let locked: Bool
    let viewQuestion: () -> Void
    @MailViewState private var open = false

    var body: some View {
        let peer = member.peer
        AgentCardFace(row: row, model: section, raised: ticked, open: open) {
            Toggle("", isOn: $ticked)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(locked)
                .accessibilityLabel(spoken)
                .padding(.leading, 9)
        } beforeState: {
        } afterState: {
            AgentCardChevron(expanded: open) { open.toggle() }
                .accessibilityLabel("Details of @\(peer.messagingName)")
                .accessibilityValue(open ? "expanded" : "collapsed")
        } besideTitle: {
        } details: {
            if let phrase = member.reach.phrase {
                // A list gives a label's icon the accent colour, which is lost on the dark card.
                Label { Text(phrase) } icon: { Image(systemName: member.reach.symbol).foregroundStyle(Color.white.opacity(0.85)) }
                    .font(.system(size: 11))
            }
            if section.status(row).pendingQuestion {
                Button("View question", action: viewQuestion).buttonStyle(.link)
            }
            if open {
                VStack(alignment: .leading, spacing: 2) {
                    if peer.messagingName != peer.name { Text("@" + peer.name) }
                    if let folder = row.fullWorkspace { Text(folder) }
                    if let at = peer.lastCallAt { Text("last call \(Format.age(since: at, now: .now))") }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture { if !locked { ticked.toggle() } }
        // The card's colours are made for a dark ground, so it brings its own into a light window.
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.sRGB, white: 0.13)))
        .environment(\.colorScheme, .dark)
        .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
        .listRowSeparator(.hidden)
    }

    private var spoken: String {
        let status = section.status(row)
        return [section.boardName(row), section.cardSubtitle(row), status.turnText, row.harnessBadge, row.shortWorkspace,
                status.cache.map { PromptCacheText.brief($0, now: .now) }, member.reach.phrase]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
