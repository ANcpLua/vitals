import AppKit
import SwiftUI
import VitalsCore
import VitalsKernel

@MainActor
final class AgentMailModel: ObservableObject {
    struct InboxRow: Identifiable {
        let id = UUID()
        let message: AgentMailMessage
        var answered = false
    }

    private let client: AgentMailClient
    var onRoster: (([String: String]) -> Void)?
    @Published private(set) var peers: [AgentMailPeer] = []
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

    init(client: AgentMailClient = AgentMailClient()) { self.client = client }

    var working: [AgentMailPeer] {
        peers.filter { $0.live && $0.name != "human" }
    }
    var canSend: Bool {
        !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.utf8.count <= 16_000
            && (replyingTo != nil || (toAll ? !working.isEmpty : !selection.isEmpty))
    }

    func refreshRoster() {
        guard !listing else { return }
        listing = true
        Task {
            defer { listing = false }
            do {
                let updated = try await client.roster()
                peers = updated
                selection.formIntersection(working.map(\.name))
                let addresses = updated.filter { $0.harness == "claude" && !$0.session.isEmpty }
                    .reduce(into: [String: String]()) { $0[$1.session] = $1.name }
                onRoster?(addresses)
                listError = nil
            } catch { listError = error.localizedDescription }
        }
    }

    func readInbox() {
        guard !reading else { return }
        reading = true
        Task {
            defer { reading = false }
            do {
                while true {
                    let batch = try await client.read()
                    let prior = inbox.count
                    for message in batch {
                        if let key = message.replyID, inbox.contains(where: { $0.message.replyID == key }) { continue }
                        inbox.append(InboxRow(message: message))
                    }
                    if batch.count < 4 || inbox.count == prior { break }
                }
                inboxError = nil
            } catch { inboxError = error.localizedDescription }
        }
    }

    func beginReply(_ row: InboxRow) {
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
        Task {
            defer { sending = false }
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
        contentView = NSHostingView(rootView: AgentMailBrowser(model: model, setPinned: { [weak self] pin in
            self?.level = pin ? .floating : .normal
        }))
        center()
    }

    override var canBecomeKey: Bool { true }

    func open() {
        model.refreshRoster()
        if model.showingInbox { model.readInbox() }
        makeKeyAndOrderFront(nil)
        // A status-menu selection can leave the other application active.
        // Raise the composer once at its current level; pinning remains independent.
        orderFrontRegardless()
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
    let setPinned: (Bool) -> Void
    @MailViewState private var pinned = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("View", selection: $model.showingInbox) {
                    Text("Compose").tag(false)
                    Text("Inbox · \(model.inbox.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
                    .onChange(of: model.showingInbox) { showing in if showing { model.readInbox() } }
                Spacer()
                Toggle("Keep on top", isOn: $pinned)
                    .onChange(of: pinned) { setPinned($0) }
                Button {
                    if model.showingInbox { model.readInbox() } else { model.refreshRoster() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .help(model.showingInbox ? "Refresh inbox" : "Refresh recipients")
                    .accessibilityLabel(model.showingInbox ? "Refresh inbox" : "Refresh recipients")
                    .disabled(model.showingInbox ? model.reading : model.listing)
            }
            Divider()
            if model.showingInbox {
                if let error = model.inboxError { Text(error).foregroundStyle(.red) }
                if model.inbox.isEmpty {
                    Text(model.reading ? "Checking inbox…" : "No messages received.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List(model.inbox.reversed()) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("@" + row.message.from).font(.headline)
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
                            Text("Reply to").foregroundStyle(.secondary)
                            Text("@" + reply.message.from).font(.headline).textSelection(.enabled)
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
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("@" + peer.name).font(.headline).lineLimit(2)
                                            Text(peer.label == peer.name ? peer.harness : peer.label)
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }.padding(.vertical, 3)
                                    }.toggleStyle(.checkbox).disabled(model.toAll)
                                }
                            }
                        }
                    }.frame(minWidth: 245, idealWidth: 320).padding(.trailing, 8)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("From @human").foregroundStyle(.secondary)
                        TextEditor(text: $model.draft)
                            .font(.body)
                            .accessibilityLabel("Message")
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))
                        if model.draft.utf8.count > 16_000 {
                            Text("Message exceeds 16,000 UTF-8 bytes.").foregroundStyle(.red)
                        }
                        HStack {
                            if model.replyingTo == nil { Toggle("Request a reply", isOn: $model.requestReply) }
                            Spacer()
                            Button(model.sending ? "Sending…" : "Send") { model.send() }
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(!model.canSend)
                        }
                    }.frame(minWidth: 260).padding(.leading, 8)
                }.disabled(model.sending)
                if let delivery = model.delivery { Text(delivery).font(.callout).textSelection(.enabled) }
            }
        }.padding(16)
    }
}
