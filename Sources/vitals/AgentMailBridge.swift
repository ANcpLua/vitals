import Darwin
import Foundation
import VitalsCore
import VitalsKernel

/// Owner-only (`0600`) correlation map linking checklist items on `"Agent mail: held"` and
/// `"Agent mail: dead letters"` to their underlying `agent-mail` / relay message and notice IDs.
struct AgentMailLinkStore: Sendable {
    enum Kind: String, Codable, Sendable, Equatable {
        case held
        case hopLocal = "hop_local"
        case hopHosted = "hop_hosted"
        case deadLetter = "dead_letter"
    }

    struct Entry: Codable, Sendable, Equatable {
        let kind: Kind
        let messageId: String
        let noticeId: String
        let senderChat: String?
    }

    let url: URL

    init(url: URL = AgentMailLinkStore.defaultURL()) {
        self.url = url
    }

    static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/agent-mail-links.json")
    }

    func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return [:]
        }
        return map
    }

    func save(_ map: [String: Entry]) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(map)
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
    }
}

/// Projects `agent-mail` and relay notices into the `"Agent mail: held"` and
/// `"Agent mail: dead letters"` Vitals checklists and turns human-only UI checks/removals
/// into Release, Drop, Continue, and Dismiss actions (section 4.4 of the v2 contract).
@MainActor
final class AgentMailBridge {
    static let heldListTitle = "Agent mail: held"
    static let deadLettersListTitle = "Agent mail: dead letters"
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
    private var processedRevisions: [String: Int] = [:]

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

    /// Drains `agent-mail _notices-pop`, projects items into Vitals checklists, emits any
    /// `cancel_request` frames via `emitFrame`, and acknowledges synced IDs.
    func drainLocalNotices(emitFrame: (String) throws -> Void) async throws {
        let data = try await mail.noticesPop()
        let payload = try JSONDecoder().decode(LocalNoticesPayload.self, from: data)
        guard !payload.notices.isEmpty || !payload.cancellations.isEmpty else { return }
        var ackIDs: [String] = []
        try projectLocalNotices(payload.notices)
        ackIDs.append(contentsOf: payload.notices.map(\.id))
        for cancel in payload.cancellations {
            try emitFrame(HostedAgentsProtocol.cancelRequestFrame(requestID: cancel.requestID, reason: cancel.reason))
            ackIDs.append(cancel.requestID)
        }
        if !ackIDs.isEmpty {
            _ = try await mail.noticesAck(ackIDs)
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
                    recacheTokens: notice.recacheTokens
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
                links[itemID] = AgentMailLinkStore.Entry(
                    kind: .deadLetter,
                    messageId: notice.messageID,
                    noticeId: notice.id,
                    senderChat: Self.hostedChatName(from: notice.sender)
                )
                changed = true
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
                links[itemID] = AgentMailLinkStore.Entry(
                    kind: .deadLetter,
                    messageId: notice.messageID,
                    noticeId: notice.noticeID,
                    senderChat: Self.hostedChatName(from: notice.sender)
                )
            }
            existingNoticeIDs.insert(notice.noticeID)
            changed = true
        }
        if changed {
            try linkStore.save(links)
        }
    }

    // MARK: - Human-only UI action observer (A9, A11, A13, A14)

    /// Seeds revision cursors from the initial checklist snapshot without replaying old events.
    func seedRevisions(from lists: [WorkChecklist]) {
        for list in lists where Self.isSpecialList(list.title) {
            processedRevisions[list.id] = list.revision
        }
    }

    /// Processes new `actor.human == true` `checked` and `removed` events on the two special lists.
    /// CLI writes always carry `actor.human == false` (A14) and are strictly ignored.
    func handleChecklistEvents(in lists: [WorkChecklist], emitFrame: (String) throws -> Void) async throws {
        var links = linkStore.load()
        var linksDirty = false
        for list in lists where Self.isSpecialList(list.title) {
            let cursor = processedRevisions[list.id] ?? 0
            guard list.revision > cursor else { continue }
            let humanEvents = list.audit.filter { $0.revision > cursor && $0.actor.human }
            for event in humanEvents {
                guard let itemID = event.itemID, let entry = links[itemID] else { continue }
                switch (event.action, entry.kind) {
                case ("checked", .held):
                    let raw = try await mail.heldRelease(messageID: entry.messageId)
                    if let chat = entry.senderChat,
                       let record = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
                        let key = UUID().uuidString.lowercased()
                        try emitFrame(HostedAgentsProtocol.senderRecordFrame(key: key, toChat: chat, record: record))
                    }
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                case ("removed", .held):
                    let raw = try await mail.heldDrop(messageID: entry.messageId)
                    if let chat = entry.senderChat,
                       let record = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
                        let key = UUID().uuidString.lowercased()
                        try emitFrame(HostedAgentsProtocol.senderRecordFrame(key: key, toChat: chat, record: record))
                    }
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                case ("checked", .hopLocal):
                    _ = try await mail.stoppedContinue(messageID: entry.messageId)
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                case ("removed", .hopLocal):
                    _ = try await mail.stoppedDismiss(messageID: entry.messageId)
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                case ("checked", .hopHosted):
                    try emitFrame(HostedAgentsProtocol.continueStoppedFrame(messageID: entry.messageId, action: "continue"))
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                case ("removed", .hopHosted):
                    try emitFrame(HostedAgentsProtocol.continueStoppedFrame(messageID: entry.messageId, action: "dismiss"))
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                case ("checked", .deadLetter), ("removed", .deadLetter):
                    links.removeValue(forKey: itemID)
                    linksDirty = true
                default:
                    continue
                }
            }
            processedRevisions[list.id] = list.revision
        }
        if linksDirty {
            try linkStore.save(links)
        }
    }

    private static func isSpecialList(_ title: String) -> Bool {
        title == heldListTitle || title == deadLettersListTitle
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
