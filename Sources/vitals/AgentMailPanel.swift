import AppKit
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

    enum ComposeMode { case mail, instruction }

    private let client: AgentMailClient
    private let database: MailDatabase
    private let codex: URL
    private let claudeHome: ClaudeHome
    private var menuOpen = false
    private var panelOpen = false
    private var observing = false
    private var listAgain = false
    private var readAgain = false
    private lazy var observation = AgentMailObservation(database: database) { [weak self] roster, inbox in
        guard let self else { return }
        if menuOpen || panelOpen {
            if roster { refreshRoster() }
            if inbox { readInbox() }
        }
        if roster || inbox { questions.scheduleHandoffs() }
    }
    private var otherDraft = ""
    @Published var mode = ComposeMode.mail {
        didSet {
            guard mode != oldValue else { return }
            let previousDraft = draft
            draft = otherDraft
            otherDraft = previousDraft
            delivery = nil
            routes = []
        }
    }
    @Published private(set) var routes: [AgentInstructionRoute] = []
    var onRoster: (([AgentMailPeer]) -> Void)?
    @Published private(set) var rowStatuses: [String: AgentRowStatus] = [:]
    let questions: AgentQuestionsModel
    @Published var showingQuestions = false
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
    @Published var selection: Set<String> = []
    @Published var toAll = false
    @Published var requestReply = false
    @Published var draft = ""
    @Published var showingInbox = false
    @Published private(set) var replyingTo: InboxRow?
    @Published private(set) var sending = false
    @Published private(set) var listing = false
    @Published private(set) var reading = false
    @Published private(set) var listError: String?
    @Published private(set) var inboxError: String?
    @Published private(set) var delivery: String?

    init(client: AgentMailClient = AgentMailClient(), database: MailDatabase = .local,
         codex: URL = AgentMailClient.codexExecutable, claudeHome: ClaudeHome = ClaudeHome(),
         questions: AgentQuestionsModel? = nil) {
        self.client = client
        self.questions = questions ?? AgentQuestionsModel(client: client)
        self.database = database
        self.codex = codex
        self.claudeHome = claudeHome
        self.questions.onHandoffWatchChange = { [weak self] in self?.synchronizeObservation() }
    }

    func setMenuOpen(_ open: Bool) {
        guard open != menuOpen else { return }
        menuOpen = open
        updateObservation(opening: open, otherOpen: panelOpen)
    }

    func setRowStatuses(_ statuses: [String: AgentRowStatus]) {
        if statuses != rowStatuses { rowStatuses = statuses }
    }

    func setPanelOpen(_ open: Bool) {
        guard open != panelOpen else { return }
        panelOpen = open
        updateObservation(opening: open, otherOpen: menuOpen)
    }

    private func updateObservation(opening: Bool, otherOpen: Bool) {
        if !otherOpen {
            questions.setPaused(!opening)
            let alreadyWatching = observing
            synchronizeObservation()
            if opening && alreadyWatching { refreshRoster(); readInbox() }
        } else if opening {
            refreshRoster()
            readInbox()
        }
    }

    private func synchronizeObservation() {
        let needed = menuOpen || panelOpen || questions.needsHandoffWatch
        guard observing != needed else { return }
        observing = needed
        if needed { observation.start() } else { observation.stop() }
    }

    func openQuestions(for address: String? = nil) {
        questionAddress = address
        showingInbox = false
        showingQuestions = true
        readInbox()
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
                discussionDelivery = receiptSummary(receipt.acceptedByLocalInbox)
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
    private var selectedPeers: [AgentMailPeer] {
        working.filter { toAll || selection.contains($0.name) }
    }

    var hasChatRecipients: Bool {
        mode == .instruction && selectedPeers.contains { $0.harness != "codex" }
    }

    func showChatRoutes() {
        routes = AgentInstructionRoute.routes(for: selectedPeers, home: claudeHome)
    }

    var canSend: Bool {
        !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.utf8.count <= 16_000
            && (replyingTo != nil || (toAll ? !working.isEmpty : !selection.isEmpty))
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
                let updated = try await client.roster(snapshot: true)
                peers = updated
                questions.update(peers: peers)
                selection.formIntersection(working.map(\.name))
                onRoster?(updated)
                listError = nil
            } catch { listError = error.localizedDescription }
        }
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
    }

    func beginReply(_ row: InboxRow) {
        mode = .mail
        replyingTo = row
        delivery = nil
    }

    func cancelReply() { replyingTo = nil }

    func send() {
        guard canSend else { return }
        let text = draft
        let reply = replyingTo
        let all = toAll
        let requested = requestReply
        let targets = selection.sorted()
        sending = true
        delivery = nil
        let instructions = mode == .instruction
        let recipients = selectedPeers
        Task {
            defer { sending = false }
            if instructions {
                await sendInstruction(text, to: recipients)
                return
            }
            var accepted: [String] = []
            do {
                if let reply {
                    let receipt: AgentMailReceipt
                    if let key = reply.message.replyID {
                        receipt = try await client.reply(to: key, text: text)
                    } else {
                        receipt = try await client.send(to: reply.message.from, text: text)
                    }
                    accepted = receipt.acceptedByLocalInbox
                    if !accepted.isEmpty, let index = inbox.firstIndex(where: { $0.id == reply.id }) {
                        inbox[index].answered = true
                        replyingTo = nil
                    }
                } else if all {
                    accepted = try await client.broadcast(text: text, requestReply: requested).acceptedByLocalInbox
                } else {
                    for name in targets {
                        let receipt = try await client.send(to: name, text: text, requestReply: requested)
                        guard receipt.acceptedByLocalInbox.contains(name) else {
                            delivery = "\(receiptSummary(accepted)) No acceptance from @\(name)."
                            return
                        }
                        accepted.append(name)
                        selection.remove(name)
                    }
                }
                delivery = receiptSummary(accepted)
                if !accepted.isEmpty { draft = "" }
            } catch {
                let prior = accepted.isEmpty ? "" : receiptSummary(accepted) + " "
                delivery = prior + error.localizedDescription
            }
        }
    }

    private func sendInstruction(_ text: String, to recipients: [AgentMailPeer]) async {
        // Snapshot "all" before the first await. A retry targets only the
        // failures and manual routes, even if the roster changes mid-send.
        toAll = false
        selection = Set(recipients.map(\.name))
        routes = AgentInstructionRoute.routes(for: recipients, home: claudeHome)
        var results: [String] = []
        var queued = Set<UUID>()
        var attempted = Set<UUID>()
        for peer in recipients where peer.harness == "codex" {
            guard let thread = UUID(uuidString: peer.session) else {
                results.append("@\(peer.name) has an invalid Codex thread ID.")
                continue
            }
            if attempted.insert(thread).inserted {
                do {
                    try await client.queueInstruction(thread: thread, text: text, codex: codex)
                    queued.insert(thread)
                    results.append("Queued for @\(peer.name).")
                } catch {
                    results.append("@\(peer.name): \(error.localizedDescription)")
                }
            }
            if queued.contains(thread) { selection.remove(peer.name) }
        }
        if !queued.isEmpty {
            results.append("Codex will use queued text on the next turn. Choose Steer in Codex to deliver it during the active turn.")
        }
        delivery = results.joined(separator: " ")
        if !recipients.isEmpty && recipients.allSatisfy({ peer in
            peer.harness == "codex" && UUID(uuidString: peer.session).map(queued.contains) == true
        }) { draft = "" }
    }

    private func receiptSummary(_ names: [String]) -> String {
        if names.isEmpty { return "No inbox accepted the message." }
        return "Accepted by " + names.map { "@" + $0 }.joined(separator: ", ") + "."
    }
}

@MainActor
final class AgentMailPanel: NSPanel {
    private let model: AgentMailModel
    init(model: AgentMailModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 810, height: 510),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Message agents"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        contentMinSize = NSSize(width: 660, height: 410)
        contentView = NSHostingView(rootView: AgentMailBrowser(model: model, questions: model.questions, setPinned: { [weak self] pin in
            self?.level = pin ? .floating : .normal
        }))
        center()
    }

    override var canBecomeKey: Bool { true }

    func open() {
        model.setPanelOpen(true)
        makeKeyAndOrderFront(nil)
        // A status-menu selection can leave the other application active.
        // Raise the composer once at its current level; pinning remains independent.
        orderFrontRegardless()
    }

    override func close() {
        model.setPanelOpen(false)
        super.close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if event.charactersIgnoringModifiers == "w" { close(); return true }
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
    let setPinned: (Bool) -> Void
    @MailViewState private var pinned = false

    private var refreshLabel: String {
        if model.showingQuestions { return "Refresh questions and replies" }
        return model.showingInbox ? "Refresh inbox" : "Refresh recipients"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("View", selection: Binding(get: {
                    model.showingQuestions ? "questions" : (model.showingInbox ? "inbox" : "compose")
                }, set: { view in
                    model.questionAddress = nil
                    model.showingQuestions = view == "questions"
                    model.showingInbox = view == "inbox"
                    if model.showingQuestions || model.showingInbox { model.readInbox() }
                })) {
                    Text("Compose").tag("compose")
                    Text("Inbox · \(model.inbox.count)").tag("inbox")
                    Text("Questions · \(questions.pending.count)").tag("questions")
                }.pickerStyle(.segmented).labelsHidden().frame(width: 330)
                Spacer()
                Toggle("Keep on top", isOn: $pinned)
                    .onChange(of: pinned) { setPinned($0) }
                Button {
                    if model.showingQuestions { model.refreshRoster(); model.readInbox() }
                    else if model.showingInbox { model.readInbox() } else { model.refreshRoster() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .help(refreshLabel)
                    .accessibilityLabel(refreshLabel)
                    .disabled(model.showingInbox ? model.reading : model.listing)
            }
            Divider()
            if model.showingQuestions {
                AgentQuestionsView(questions: questions, address: $model.questionAddress, chat: model.chat)
                    .disabled(model.sending)
                if let result = model.discussionDelivery, model.discussion == nil { Text(result).font(.callout) }
                if let error = model.inboxError ?? model.listError { Text(error).foregroundStyle(.red) }
            } else if model.showingInbox {
                if let error = model.inboxError { Text(error).foregroundStyle(.red) }
                if model.inbox.isEmpty {
                    Text(model.reading ? "Checking inbox…" : "No messages received.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List(model.inbox.reversed()) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("@" + model.shownName(row.message.from)).font(.headline)
                                Text("Unverified peer message").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if row.answered { Text("Replied").foregroundStyle(.secondary) }
                                else {
                                    Button("Reply") { model.beginReply(row); model.showingInbox = false }
                                        .disabled(model.sending)
                                }
                            }
                            Text(row.message.text).textSelection(.enabled)
                        }.padding(.vertical, 5)
                    }
                }
            } else {
                HSplitView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let reply = model.replyingTo {
                            Text("Reply to untrusted peer").foregroundStyle(.secondary)
                            Text("@" + model.shownName(reply.message.from)).font(.headline).textSelection(.enabled)
                            Text(reply.message.text).lineLimit(5)
                            Button("Cancel reply") { model.cancelReply() }
                            Spacer()
                        } else {
                            Toggle("All working agents", isOn: $model.toAll)
                            if let error = model.listError { Text(error).foregroundStyle(.red) }
                            if model.working.isEmpty {
                                Text(model.listing ? "Loading agents…" : "No working agents.").foregroundStyle(.secondary)
                                Spacer()
                            } else {
                                List(model.working) { peer in
                                    Toggle(isOn: Binding(
                                        get: { model.toAll || model.selection.contains(peer.name) },
                                        set: { selected in
                                            if selected { model.selection.insert(peer.name) }
                                            else { model.selection.remove(peer.name) }
                                        }
                                    )) {
                                        RecipientLabel(peer: peer, status: model.rowStatuses[peer.name])
                                    }.toggleStyle(.checkbox).disabled(model.toAll)
                                    if model.rowStatuses[peer.name]?.pendingQuestion == true {
                                        Button("View question") { model.openQuestions(for: peer.name) }
                                            .buttonStyle(.link)
                                    }
                                }
                            }
                        }
                    }.frame(minWidth: 245, idealWidth: 320).padding(.trailing, 8)
                    VStack(alignment: .leading, spacing: 8) {
                        if model.replyingTo == nil {
                            Picker("Send as", selection: $model.mode) {
                                Text("Peer mail").tag(AgentMailModel.ComposeMode.mail)
                                Text("Human instruction").tag(AgentMailModel.ComposeMode.instruction)
                            }.pickerStyle(.segmented)
                        }
                        Text(model.mode == .mail ? "Peer mail from @human · untrusted coordination data"
                             : "Queue in Codex. For Claude, type in the selected chat.")
                            .font(.callout).foregroundStyle(.secondary)
                        TextEditor(text: $model.draft)
                            .font(.body)
                            .accessibilityLabel("Message")
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))
                        if model.draft.utf8.count > 16_000 {
                            Text("Message exceeds 16,000 UTF-8 bytes.").foregroundStyle(.red)
                        }
                        HStack {
                            if model.replyingTo == nil && model.mode == .mail { Toggle("Request a reply", isOn: $model.requestReply) }
                            if model.hasChatRecipients { Button("Show chat routes") { model.showChatRoutes() } }
                            Spacer()
                            Button(model.sending ? "Sending…" : "Send") { model.send() }
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(!model.canSend)
                        }
                    }.frame(minWidth: 260).padding(.leading, 8)
                }.disabled(model.sending)
                if model.delivery != nil || !model.routes.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            if let delivery = model.delivery, !delivery.isEmpty { Text(delivery) }
                            ForEach(model.routes) { route in
                                Text(route.guidance)
                                if let url = route.url { Link(route.linkTitle, destination: url) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 105).font(.callout).textSelection(.enabled)
                }
            }
        }.padding(16)
            .sheet(item: $model.discussion) { question in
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
}

private struct RecipientLabel: View {
    let peer: AgentMailPeer
    let status: AgentRowStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("@" + peer.messagingName).font(.headline)
            if peer.harness != "app" {
                let original = peer.messagingName == peer.name ? "" : "@" + peer.name
                let label = [peer.name, peer.messagingName].contains(peer.label) ? "" : peer.label
                let context = [peer.harness, label, peer.displayFolder, original]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
                Text(context).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(context)
            }
            HStack(spacing: 6) {
                Text(status?.turnText ?? "no question seen")
                Text("·")
                if let cache = status?.cache {
                    TimelineView(.explicit([Date.now, cache.expiresAt])) { clock in
                        if cache.isWarm(now: clock.date) {
                            HStack(spacing: 3) {
                                Text("Cache")
                                Text(timerInterval: cache.lastRequestAt...cache.expiresAt, countsDown: true)
                                    .monospacedDigit()
                            }
                        } else { Text("Cache expired") }
                    }
                } else { Text("Cache expiry not reported") }
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }
}
