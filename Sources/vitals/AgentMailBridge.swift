import Darwin
import Foundation
import os
import VitalsClaude
import VitalsCore
import VitalsKernel

/// Owner-only (`0600`) correlation map linking checklist items on `"Agent mail: held"` and
/// `"Agent mail: dead letters"` to their underlying `agent-mail` / relay message and notice IDs.
struct AgentMailLinkStore: Sendable {
    typealias Kind = AgentMailItemKind

    struct Entry: Codable, Sendable, Equatable {
        let kind: Kind
        let messageId: String
        let noticeId: String
        let senderChat: String?
    }

    struct PendingStoppedAction: Codable, Sendable, Equatable {
        let messageId: String
        let action: String
    }

    struct State: Codable, Sendable, Equatable {
        var entries: [String: Entry]
        var processedRevisions: [String: Int]
        var pendingStopped: [PendingStoppedAction]

        init(
            entries: [String: Entry] = [:],
            processedRevisions: [String: Int] = [:],
            pendingStopped: [PendingStoppedAction] = []
        ) {
            self.entries = entries
            self.processedRevisions = processedRevisions
            self.pendingStopped = pendingStopped
        }
    }

    private struct FileRevision: Equatable, Sendable {
        let dev: dev_t
        let ino: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int

        static func read(_ path: String) -> Self? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return Self(
                dev: info.st_dev,
                ino: info.st_ino,
                size: info.st_size,
                mtimeSec: info.st_mtimespec.tv_sec,
                mtimeNsec: info.st_mtimespec.tv_nsec
            )
        }
    }

    private struct CachedState: Sendable {
        let revision: FileRevision
        let state: State
    }

    let url: URL
    private let cache = OSAllocatedUnfairLock<CachedState?>(initialState: nil)

    init(url: URL = AgentMailLinkStore.defaultURL()) {
        self.url = url
    }

    static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/agent-mail-links.json")
    }

    func loadState() -> State {
        guard let revision = FileRevision.read(url.path) else {
            cache.withLock { $0 = nil }
            return State()
        }
        if let hit = cache.withLock({ $0 }), hit.revision == revision {
            return hit.state
        }
        guard let data = try? Data(contentsOf: url) else {
            cache.withLock { $0 = nil }
            return State()
        }
        let decoded: State
        if let state = try? JSONDecoder().decode(State.self, from: data) {
            decoded = state
        } else if let legacy = try? JSONDecoder().decode([String: Entry].self, from: data) {
            decoded = State(entries: legacy)
        } else {
            decoded = State()
        }
        if let after = FileRevision.read(url.path), after == revision {
            cache.withLock { $0 = CachedState(revision: revision, state: decoded) }
        } else {
            cache.withLock { $0 = nil }
        }
        return decoded
    }

    func saveState(_ state: State) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        let staging = directory.appendingPathComponent(".\(url.lastPathComponent).pending.\(UUID().uuidString)")
        let fd = Darwin.open(staging.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = Darwin.unlink(staging.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(staging.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if let revision = FileRevision.read(url.path) {
            cache.withLock { $0 = CachedState(revision: revision, state: state) }
        } else {
            cache.withLock { $0 = nil }
        }
    }

    func load() -> [String: Entry] {
        loadState().entries
    }

    /// What an item stands for, or nil for one this store does not know, also when its file is
    /// missing or unreadable.
    func kind(of itemID: String) -> Kind? {
        loadState().entries[itemID]?.kind
    }

    func save(_ map: [String: Entry]) throws {
        var state = loadState()
        state.entries = map
        try saveState(state)
    }
}

/// Projects `agent-mail` and relay notices into the `"Agent mail: held"` and
/// `"Agent mail: dead letters"` Vitals checklists and turns the person's UI checks/removals
/// into Release, Drop, Continue, and Dismiss actions (section 4.4 of the v2 contract). A web
/// chat's check or removal closes a dead letter and nothing else (2026-12-21).
@MainActor
final class AgentMailBridge {
    static let heldListTitle = WorkChecklist.heldMailTitle
    static let deadLettersListTitle = WorkChecklist.deadLettersTitle
    static let bridgeActor = ChecklistActor(name: "vitals-mail-bridge", human: false)

    struct LocalNotice: Decodable, Sendable, Equatable {
        let id: String
        let kind: String
        let messageID: String
        let sender: String
        let via: String?
        let recipient: String
        let reason: String?
        let requestID: String?
        let preview: String
        let idleSeconds: Int?
        let recacheTokens: Int?

        enum CodingKeys: String, CodingKey {
            case id, kind, sender, via, recipient, reason, preview
            case messageID = "message_id"
            case requestID = "request_id"
            case idleSeconds = "idle_seconds"
            case recacheTokens = "recache_tokens"
        }
    }

    struct LocalCancellation: Decodable, Sendable, Equatable {
        let requestID: String
        let reason: String

        enum CodingKeys: String, CodingKey {
            case reason
            case requestID = "request_id"
        }
    }

    struct LocalNoticesPayload: Decodable, Sendable {
        let notices: [LocalNotice]
        let cancellations: [LocalCancellation]
    }

    private let store: ChecklistStore
    private let mail: AgentMailClient
    private let linkStore: AgentMailLinkStore
    private let workspace: String
    /// As of the last notice that names a cost; empty when it can't be read.
    private var roster: [AgentMailPeer] = []

    init(
        store: ChecklistStore,
        mail: AgentMailClient,
        linkStore: AgentMailLinkStore = AgentMailLinkStore(),
        workspace: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.store = store
        self.mail = mail
        self.linkStore = linkStore
        self.workspace = workspace
    }

    // MARK: - Exact line formatters (section 4.4)

    static func cleanAddress(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@")
            ? String(raw.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst())
            : raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func firstLine(_ preview: String) -> String {
        let line = preview.split(whereSeparator: \.isNewline).first.map(String.init) ?? preview
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func heldLine(
        sender: String,
        via: String,
        recipient: String,
        preview: String,
        idleSeconds: Int? = nil,
        recacheTokens: Int? = nil
    ) -> String {
        let from = cleanAddress(sender)
        let to = cleanAddress(recipient)
        let platform = via.isEmpty ? "unknown" : via
        let head = firstLine(preview)
        if let idleSeconds, let recacheTokens, recacheTokens > 0 {
            let dur = ColdWake.duration(TimeInterval(idleSeconds))
            let approx = max(1, Int((Double(recacheTokens) / 1000.0).rounded()))
            return "Human: held mail from @\(from) (\(platform)) to @\(to) (idle \(dur), ~\(approx)k tokens): \(head)"
        }
        return "Human: held mail from @\(from) (\(platform)) to @\(to): \(head)"
    }

    static func deadLetterLine(sender: String, recipient: String, reason: String, preview: String) -> String {
        "Human: dead letter from @\(cleanAddress(sender)) to @\(cleanAddress(recipient)), \(reason): \(firstLine(preview))"
    }

    static func hopLimitLine(sender: String, recipient: String, preview: String) -> String {
        "Human: continue hop-limit mail from @\(cleanAddress(sender)) to @\(cleanAddress(recipient)): \(firstLine(preview))"
    }

    private static func hostedChatName(from sender: String) -> String? {
        let cleaned = cleanAddress(sender)
        guard cleaned.hasPrefix("cloud-") else { return nil }
        let name = String(cleaned.dropFirst("cloud-".count))
        return name.isEmpty ? nil : name
    }

    // MARK: - Notice projection

    /// The kind agent-mail and the relay give a dead letter. A notice of a kind this version does
    /// not know still becomes a line, without a link: what it stands for is unknown, so a web chat
    /// cannot take it off the list. Its line can appear twice if the first acknowledgment is lost.
    private static let deadLetterKind = AgentMailItemKind.deadLetter.rawValue

    /// Drains `agent-mail _notices-pop`, projects items into Vitals checklists, emits any
    /// `cancel_request` frames via `emitFrame` (when connected), and acknowledges only synced IDs.
    func drainLocalNotices(emitFrame: ((String) throws -> Void)?) async throws {
        let data = try await mail.noticesPop()
        let payload = try JSONDecoder().decode(LocalNoticesPayload.self, from: data)
        guard !payload.notices.isEmpty || !payload.cancellations.isEmpty else { return }
        if payload.notices.contains(where: { $0.recacheTokens != nil }) { roster = await mail.learnProtected() }
        var ackIDs: [String] = []
        try projectLocalNotices(payload.notices)
        ackIDs.append(contentsOf: payload.notices.map(\.id))
        var emitError: (any Error)?
        if let emitFrame {
            for cancel in payload.cancellations {
                do {
                    try emitFrame(HostedAgentsProtocol.cancelRequestFrame(requestID: cancel.requestID, reason: cancel.reason))
                    ackIDs.append(cancel.requestID)
                } catch {
                    emitError = error
                    break
                }
            }
        }
        if !ackIDs.isEmpty {
            _ = try await mail.noticesAck(ackIDs)
        }
        if let emitError {
            throw emitError
        }
    }

    func projectLocalNotices(_ notices: [LocalNotice]) throws {
        guard !notices.isEmpty else { return }
        var links = linkStore.load()
        var existingNoticeIDs = Set(links.values.map(\.noticeId))
        var changed = false
        for notice in notices {
            guard !existingNoticeIDs.contains(notice.id) else { continue }
            switch notice.kind {
            case "held":
                let text = Self.heldLine(
                    sender: notice.sender,
                    via: notice.via ?? "unknown",
                    recipient: notice.recipient,
                    preview: notice.preview,
                    idleSeconds: notice.idleSeconds,
                    // What a protected session costs stays out of its line too.
                    recacheTokens: ProtectedSessionStore.shared.protects(address: notice.recipient, among: roster) ? nil : notice.recacheTokens
                )
                let itemID = try addItem(text, toListTitled: Self.heldListTitle)
                links[itemID] = AgentMailLinkStore.Entry(
                    kind: .held,
                    messageId: notice.messageID,
                    noticeId: notice.id,
                    senderChat: Self.hostedChatName(from: notice.sender)
                )
                changed = true
            case "hop_limit":
                let text = Self.hopLimitLine(
                    sender: notice.sender,
                    recipient: notice.recipient,
                    preview: notice.preview
                )
                let itemID = try addItem(text, toListTitled: Self.deadLettersListTitle)
                links[itemID] = AgentMailLinkStore.Entry(
                    kind: .hopLocal,
                    messageId: notice.messageID,
                    noticeId: notice.id,
                    senderChat: Self.hostedChatName(from: notice.sender)
                )
                changed = true
            default:
                let reason = (notice.reason?.isEmpty == false ? notice.reason! : "delivery expired")
                if reason == "not released" {
                    closeHeldItem(messageID: notice.messageID, links: &links, changed: &changed)
                }
                let text = Self.deadLetterLine(
                    sender: notice.sender,
                    recipient: notice.recipient,
                    reason: reason,
                    preview: notice.preview
                )
                let itemID = try addItem(text, toListTitled: Self.deadLettersListTitle)
                if notice.kind == Self.deadLetterKind {
                    links[itemID] = AgentMailLinkStore.Entry(
                        kind: .deadLetter,
                        messageId: notice.messageID,
                        noticeId: notice.id,
                        senderChat: Self.hostedChatName(from: notice.sender)
                    )
                    changed = true
                }
            }
            existingNoticeIDs.insert(notice.id)
        }
        if changed {
            try linkStore.save(links)
        }
    }

    func projectRelayNotices(_ notices: [HostedAgentsProtocol.RelayNotice]) throws {
        guard !notices.isEmpty else { return }
        var links = linkStore.load()
        var existingNoticeIDs = Set(links.values.map(\.noticeId))
        var changed = false
        for notice in notices {
            guard !existingNoticeIDs.contains(notice.noticeID) else { continue }
            if notice.kind == "hop_limit" {
                let text = Self.hopLimitLine(
                    sender: notice.sender,
                    recipient: notice.recipient,
                    preview: notice.preview
                )
                let itemID = try addItem(text, toListTitled: Self.deadLettersListTitle)
                links[itemID] = AgentMailLinkStore.Entry(
                    kind: .hopHosted,
                    messageId: notice.messageID,
                    noticeId: notice.noticeID,
                    senderChat: Self.hostedChatName(from: notice.sender)
                )
            } else {
                let reason = (notice.reason?.isEmpty == false ? notice.reason! : "delivery expired")
                let text = Self.deadLetterLine(
                    sender: notice.sender,
                    recipient: notice.recipient,
                    reason: reason,
                    preview: notice.preview
                )
                let itemID = try addItem(text, toListTitled: Self.deadLettersListTitle)
                if notice.kind == Self.deadLetterKind {
                    links[itemID] = AgentMailLinkStore.Entry(
                        kind: .deadLetter,
                        messageId: notice.messageID,
                        noticeId: notice.noticeID,
                        senderChat: Self.hostedChatName(from: notice.sender)
                    )
                }
            }
            existingNoticeIDs.insert(notice.noticeID)
            changed = true
        }
        if changed {
            try linkStore.save(links)
        }
    }

    // MARK: - UI action observer (A9, A11, A13, A14)

    /// Emits any hosted `continue_stopped` actions that were recorded while disconnected or
    /// backpressured, persisting remaining items after each failure.
    func flushPendingStopped(emitFrame: (String) throws -> Void) throws {
        var state = linkStore.loadState()
        guard !state.pendingStopped.isEmpty else { return }
        var remaining: [AgentMailLinkStore.PendingStoppedAction] = []
        var sentAny = false
        var firstError: (any Error)?
        for item in state.pendingStopped {
            if firstError != nil {
                remaining.append(item)
                continue
            }
            do {
                try emitFrame(HostedAgentsProtocol.continueStoppedFrame(messageID: item.messageId, action: item.action))
                sentAny = true
            } catch {
                remaining.append(item)
                firstError = error
            }
        }
        if sentAny {
            state.pendingStopped = remaining
            try linkStore.saveState(state)
        }
        if let firstError {
            throw firstError
        }
    }

    private func mutateLinkState(_ body: (inout AgentMailLinkStore.State) -> Void) throws {
        var fresh = linkStore.loadState()
        body(&fresh)
        try linkStore.saveState(fresh)
    }

    /// Processes unprocessed `checked` and `removed` events on the two special lists using the
    /// persisted revision cursor in `agent-mail-links.json`, so human actions clicked while
    /// disconnected or across restarts are never skipped. `ChecklistActor.settles` decides whose
    /// event acts: the person's click on every kind, a web chat's write (`actor.via`) on a dead
    /// letter alone. Every other event is ignored and leaves the item linked for the person's
    /// click; CLI writes always carry `actor.human == false` (A14).
    ///
    /// Returns `true` when `agent-mail` may have queued durable `state = 'outbound'` records
    /// (`released` / `dropped by Alexander` sender records or continued `@cloud-*` mail) that the
    /// caller should drain immediately when connected.
    @discardableResult
    func handleChecklistEvents(
        in lists: [WorkChecklist],
        emitFrame: ((String) throws -> Void)?
    ) async throws -> Bool {
        var needsOutboundDrain = false
        for list in lists where list.isKeptForAgentMail {
            let cursor = linkStore.loadState().processedRevisions[list.id] ?? 0
            guard list.revision > cursor else { continue }
            let humanEvents = list.audit
                .filter { $0.revision > cursor && $0.actor.human }
                .sorted { $0.revision < $1.revision }
            for event in humanEvents {
                let current = linkStore.loadState()
                guard let itemID = event.itemID, let entry = current.entries[itemID],
                      event.actor.settles(entry.kind) else {
                    if event.revision > (current.processedRevisions[list.id] ?? 0) {
                        try mutateLinkState {
                            $0.processedRevisions[list.id] = max($0.processedRevisions[list.id] ?? 0, event.revision)
                        }
                    }
                    continue
                }
                var pendingAction: AgentMailLinkStore.PendingStoppedAction?
                switch (event.action, entry.kind) {
                case ("checked", .held):
                    // agent-mail _held-release atomically persists the hosted sender's
                    // `kind: "released"` outbound row; drainMailBridge() delivers & acks it.
                    _ = try await mail.heldRelease(messageID: entry.messageId)
                    needsOutboundDrain = true
                case ("removed", .held):
                    // agent-mail _held-drop atomically persists the hosted sender's
                    // `dead: "dropped by Alexander"` outbound row with no Vitals notice.
                    _ = try await mail.heldDrop(messageID: entry.messageId)
                    needsOutboundDrain = true
                case ("checked", .hopLocal):
                    _ = try await mail.stoppedContinue(messageID: entry.messageId)
                    needsOutboundDrain = true
                case ("removed", .hopLocal):
                    _ = try await mail.stoppedDismiss(messageID: entry.messageId)
                case ("checked", .hopHosted), ("removed", .hopHosted):
                    let action = event.action == "checked" ? "continue" : "dismiss"
                    var sent = false
                    if let emitFrame {
                        do {
                            try emitFrame(HostedAgentsProtocol.continueStoppedFrame(
                                messageID: entry.messageId,
                                action: action
                            ))
                            sent = true
                        } catch {
                            sent = false
                        }
                    }
                    if !sent {
                        pendingAction = .init(messageId: entry.messageId, action: action)
                    }
                case ("checked", .deadLetter), ("removed", .deadLetter):
                    break
                default:
                    continue
                }
                // Re-read linkStore synchronously after any await so concurrent notice
                // projections on @MainActor are never overwritten.
                try mutateLinkState { state in
                    // A ticked dead letter stays on the list, and its kind stays known until the
                    // line is removed, so that a web chat can still take it off.
                    if entry.kind != .deadLetter || event.action == "removed" {
                        state.entries.removeValue(forKey: itemID)
                    }
                    if let pendingAction,
                       !state.pendingStopped.contains(where: { $0.messageId == pendingAction.messageId }) {
                        state.pendingStopped.append(pendingAction)
                    }
                    state.processedRevisions[list.id] = max(state.processedRevisions[list.id] ?? 0, event.revision)
                }
            }
            if list.revision > (linkStore.loadState().processedRevisions[list.id] ?? 0) {
                try mutateLinkState { state in
                    state.processedRevisions[list.id] = max(state.processedRevisions[list.id] ?? 0, list.revision)
                }
            }
        }
        return needsOutboundDrain
    }

    private func addItem(_ text: String, toListTitled title: String) throws -> String {
        let summaries = try store.summaries()
        let listID: String
        if let existing = summaries.first(where: { $0.title == title && $0.finishedAt == nil }) {
            listID = existing.id
        } else if let finished = summaries.first(where: { $0.title == title }) {
            _ = try store.reopen(finished.id, actor: Self.bridgeActor)
            listID = finished.id
        } else {
            let created = try store.create(title: title, workspace: workspace, actor: Self.bridgeActor)
            listID = created.id
        }
        let updated = try store.add(text, to: listID, forHuman: true, actor: Self.bridgeActor)
        guard let item = updated.items.last else {
            throw ChecklistError.missingItem
        }
        return item.id
    }

    private func closeHeldItem(messageID: String, links: inout [String: AgentMailLinkStore.Entry], changed: inout Bool) {
        let matching = links.filter { $0.value.kind == .held && $0.value.messageId == messageID }.map(\.key)
        guard !matching.isEmpty else { return }
        if let heldSummary = (try? store.summaries())?.first(where: { $0.title == Self.heldListTitle }) {
            for itemID in matching {
                _ = try? store.set(true, item: itemID, in: heldSummary.id, actor: Self.bridgeActor)
            }
        }
        for itemID in matching {
            links.removeValue(forKey: itemID)
            changed = true
        }
    }
}

extension AgentMailClient {
    /// The roster as it is now, before an address decides how Vitals writes. Empty when it can't be read.
    func learnProtected() async -> [AgentMailPeer] {
        guard let peers = try? await roster(snapshot: true) else { return [] }
        ProtectedSessionStore.shared.learn([], peers: peers)
        return peers
    }
}
