import CryptoKit
import Foundation
import VitalsCore
import VitalsKernel

enum HostedAgentsProtocol {
    static let version = 2
    static let maxFrameBytes = 32 * 1024 * 1024
    /// The largest long message, in UTF-8 bytes, that crosses the relay in either direction
    /// (2026-12-11). A mail body stays at 16,000; agent-mail keeps a longer text as a blob under
    /// its SHA-256. At this size a text is at most about 1.6 MB as escaped JSON, far below a frame.
    static let blobMax = 262_144
    static let mailBodyLimit = 16_000
    static let knownPlatforms: Set<String> = ["claude.ai", "antigravity", "gemini-web"]
    static let releasedText = "released by Alexander"
    static let hopLimitMessage = "hop limit: Alexander was told"

    static func isKnownPlatform(_ via: String?) -> Bool {
        guard let via = via?.trimmingCharacters(in: .whitespacesAndNewlines), !via.isEmpty else {
            return false
        }
        return knownPlatforms.contains(via)
    }

    static func encode(_ type: String, fields: [String: Any]) throws -> String {
        var frame = fields
        frame["type"] = type
        let data = try JSONSerialization.data(withJSONObject: frame)
        guard data.count <= maxFrameBytes else { throw RelayError.frameTooLarge }
        return String(decoding: data, as: UTF8.self)
    }

    static func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: data(value))
    }

    private static func data(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // The same content is the same bytes after a restart too, so a list keeps its tag.
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    /// The checklists as the relay mirrors them. A list is encoded again only when it has a new revision, also after
    /// a reconnect: they were 313 lists with 6 MB of JSON on 2026-12-26.
    actor ChecklistMirror {
        private var entries: [String: (revision: Int, tag: String, json: Data)] = [:]
        private(set) var encodings = 0
        /// About as many bytes go into one frame, so that answers and heartbeats get through between them.
        static let frameBytes = 256 * 1024

        private func encode(_ lists: [WorkChecklist]) throws {
            var kept: [String: (revision: Int, tag: String, json: Data)] = [:]
            for list in lists {
                if let entry = entries[list.id], entry.revision == list.revision {
                    kept[list.id] = entry
                    continue
                }
                let json = try HostedAgentsProtocol.data(mirror(list))
                let tag = SHA256.hash(data: json).prefix(8).map { String(format: "%02x", $0) }.joined()
                kept[list.id] = (list.revision, tag, json)
                encodings += 1
            }
            entries = kept
        }

        /// Each list's ID with a tag that names its content: the relay asks only for those it lacks.
        func tags(_ lists: [WorkChecklist]) throws -> [String: String] {
            try encode(lists)
            return entries.mapValues(\.tag)
        }

        /// What turns the relay's lists, given by their tags, into these: the new and changed ones, and the IDs of
        /// those that are gone.
        func changes(_ lists: [WorkChecklist], relayHas: [String: String]) throws -> (frames: [String], tags: [String: String]) {
            try encode(lists)
            let removed = relayHas.keys.filter { entries[$0] == nil }.sorted()
            var frames: [String] = []
            var set = Data()
            func close(removing: [String] = []) throws {
                let gone = String(decoding: try HostedAgentsProtocol.data(removing), as: UTF8.self)
                frames.append(#"{"type":"checklist_changes","set":["# + String(decoding: set, as: UTF8.self) + #"],"removed":"# + gone + "}")
                set = Data()
            }
            for list in lists {
                guard let entry = entries[list.id], relayHas[list.id] != entry.tag else { continue }
                if !set.isEmpty { set.append(44) }
                set.append(Data(#"{"tag":"\#(entry.tag)","checklist":"#.utf8) + entry.json + Data("}".utf8))
                if set.count >= Self.frameBytes { try close() }
            }
            if !set.isEmpty || !removed.isEmpty { try close(removing: removed) }
            return (frames, entries.mapValues(\.tag))
        }

        /// Every checklist in one frame, for a relay from before 2026-12-27.
        func whole(_ lists: [WorkChecklist]) throws -> String {
            try encode(lists)
            var frame = Data(#"{"type":"checklists","checklists":["#.utf8)
            for (index, list) in lists.enumerated() {
                if index > 0 { frame.append(44) }
                frame.append(entries[list.id]?.json ?? Data())
            }
            frame.append(Data("]}".utf8))
            guard frame.count <= maxFrameBytes else { throw RelayError.frameTooLarge }
            return String(decoding: frame, as: UTF8.self)
        }
    }

    /// A checklist as the relay mirrors it: with the activity, from which it answers a web chat's
    /// `include_audit` and `checklist_changes`.
    static func mirror(_ list: WorkChecklist) -> ChecklistView {
        ChecklistView(list, withActivity: true)
    }

    struct HostedInbox: Codable, Sendable, Equatable {
        let name: String
        let address: String?
        let via: String
        let lastCallAt: String
        let unreadCount: Int?
        let openRequests: Int?

        init(
            name: String,
            address: String?,
            via: String,
            lastCallAt: String,
            unreadCount: Int? = nil,
            openRequests: Int? = nil
        ) {
            self.name = name
            self.address = address
            self.via = via
            self.lastCallAt = lastCallAt
            self.unreadCount = unreadCount
            self.openRequests = openRequests
        }

        enum CodingKeys: String, CodingKey {
            case name, address, via
            case lastCallAt = "last_call_at"
            case unreadCount = "unread_count"
            case openRequests = "open_requests"
        }
    }

    struct RelayNotice: Codable, Sendable, Equatable {
        let noticeID: String
        let kind: String
        let messageID: String
        let sender: String
        let via: String?
        let recipient: String
        let reason: String?
        let requestID: String?
        let preview: String
        let createdAt: String?

        enum CodingKeys: String, CodingKey {
            case kind, sender, via, recipient, reason, preview
            case noticeID = "notice_id"
            case messageID = "message_id"
            case requestID = "request_id"
            case createdAt = "created_at"
        }
    }

    struct Frame: Decodable {
        enum Kind: String, Decodable {
            case heartbeat
            case call
            case hostedRoster = "hosted_roster"
            case outboundAck = "outbound_ack"
            case notices
            case cancelRequest = "cancel_request"
            /// The relay's answer to `retract` (2026-12-24). It comes only to a Vitals that sent one.
            case retractAck = "retract_ack"
            /// The lists this relay does not have as the snapshot's tags name them (2026-12-27).
            case checklistsWanted = "checklists_wanted"
        }

        let type: Kind
        let id: UUID?
        let operation: Operation?
        let deadlineMS: Int64?
        let inboxes: [HostedInbox]?
        let key: String?
        let status: String?
        let errorCode: String?
        let reason: String?
        let items: [RelayNotice]?
        let requestID: String?
        /// On `hosted_roster`: the largest blob text the relay takes in `outbound_deliver`. A relay
        /// from before 2026-12-11 sends none and takes no blob.
        let blobMax: Int?
        /// On `hosted_roster`: true when the relay takes the frame `retract` (2026-12-24). A relay
        /// that leaves it out drops the link on that frame, so Vitals then sends none.
        let retract: Bool?
        /// On `hosted_roster`: true when the relay takes single lists (2026-12-27). To one that leaves it out Vitals
        /// sends every list with each change.
        let checklistChanges: Bool?
        let ids: [String]?

        enum CodingKeys: String, CodingKey {
            case type, id, operation, inboxes, key, status, reason, items, retract, ids
            case checklistChanges = "checklist_changes"
            case deadlineMS = "deadline_ms"
            case errorCode = "error_code"
            case requestID = "request_id"
            case blobMax = "blob_max"
        }
    }

    struct Operation: Decodable, Sendable {
        enum Name: String, Decodable {
            case checklistUpdate = "checklist_update"
            case mailSend = "mail_send"
            case mailRead = "mail_read"
            case mailWait = "mail_wait"
            case mailReply = "mail_reply"
            /// Since 2026-12-26, and only from a relay that saw `mail_queue` in the snapshot: what
            /// the **Mail queue** window lists. It belongs to no inbox and comes with empty arguments.
            case mailQueue = "mail_queue"
        }

        struct Arguments: Decodable, Sendable {
            enum Action: String, Decodable {
                case add, check, uncheck, edit, remove, ask
                case assignHuman = "assign_human"
                case assignAgents = "assign_agents"
            }

            let chat: String
            let list: UUID?
            let action: Action?
            let item: String?
            let to: String?
            let text: String?
            let requestReply: Bool?
            let urgent: Bool?
            let wakeCold: Bool?
            let seconds: Int?
            let replyID: String?
            let key: UUID?
            let via: String?
            let thread: UUID?
            let hop: Int?
            let queued: Bool?
            let inReplyTo: String?
            let released: String?
            let requestID: String?
            // With `ask` alone.
            var short: String?
            var why: String?
            var minutes: Int?
            var colour: ChecklistColour?
            var blocks: [UUID]?

            enum CodingKeys: String, CodingKey {
                case chat, list, action, item, to, text, seconds, urgent, key, via, thread, hop, queued, released
                case short, why, minutes, colour, blocks
                case requestReply = "request_reply"
                case requestID = "request_id"
                case wakeCold = "wake_cold"
                case replyID = "reply_id"
                case inReplyTo = "in_reply_to"
            }

            /// The arguments of a call that has none.
            static let none = Arguments(
                chat: "", list: nil, action: nil, item: nil, to: nil, text: nil, requestReply: nil, urgent: nil,
                wakeCold: nil, seconds: nil, replyID: nil, key: nil, via: nil, thread: nil, hop: nil, queued: nil,
                inReplyTo: nil, released: nil, requestID: nil
            )
        }

        let name: Name
        let arguments: Arguments

        private static let replyIDPattern =
            "\\A([a-f0-9]{32}|[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})\\z"

        /// `mailItemKind` is the link store's answer for an item on the two agent-mail lists.
        /// Without it no kind is known and every hosted change there is refused.
        /// `mailQueue` reads what the **Mail queue** window lists, as JSON without mail text.
        func run(
            store: ChecklistStore,
            mail: AgentMailClient,
            deadline: Date,
            mailItemKind: @escaping @Sendable (String) -> AgentMailItemKind? = { _ in nil },
            cacheLookup: @Sendable (AgentMailPeer) -> ColdWake.Cache? = { ColdWake.cache(of: $0) },
            mailQueue: @escaping @Sendable () throws -> Data = { try MailQueueCommand.relayData() }
        ) async throws -> ResultData {
            guard name == .mailQueue
                    || arguments.chat.range(of: "\\A[a-z0-9][a-z0-9-]{0,31}\\z", options: .regularExpression) != nil else {
                throw RelayError.invalidArguments
            }
            let seconds = deadline.timeIntervalSinceNow
            guard seconds > 0 else { throw RelayError.expired }
            try Task.checkCancellation()
            let command: AgentMailClient.CloudMail
            var preReplyPeers: [AgentMailPeer]?
            switch name {
            case .checklistUpdate:
                let list = try await Task.detached(priority: .utility) {
                    try update(store: store, deadline: deadline, mailItemKind: mailItemKind)
                }.value
                return .checklist(list)
            case .mailSend:
                // A text over 16,000 bytes becomes a blob in agent-mail; the snapshot's blob_max
                // tells the relay this bound (2026-12-11).
                guard let to = arguments.to, valid(to, limit: 256), let text = arguments.text,
                      valid(text, limit: HostedAgentsProtocol.blobMax) else {
                    throw RelayError.invalidArguments
                }
                if let hop = arguments.hop, hop < 0 { throw RelayError.invalidArguments }
                if let requestID = arguments.requestID,
                   requestID.range(of: "\\A[a-f0-9]{32}\\z", options: .regularExpression) == nil {
                    throw RelayError.invalidArguments
                }
                let urgent = arguments.urgent ?? false
                let wakeCold = arguments.wakeCold ?? false
                let queued = arguments.queued ?? false
                let broadcast = ["all", "@all"].contains(to)
                guard !(urgent || wakeCold) || !broadcast else { throw RelayError.invalidArguments }
                // Unverified `via` must pass through to agent-mail as `held` (A9/A13), and queued
                // retries park cold idle Claude targets instead of refusing (A17). For live sends
                // from a known platform without wake_cold, return a structured `refused` receipt
                // (`status: "ok"`) so the caller keeps its idempotency key untouched.
                if !broadcast, !wakeCold, !queued, HostedAgentsProtocol.isKnownPlatform(arguments.via) {
                    let peers = (try? await mail.roster(snapshot: true)) ?? []
                    if let refusal = ColdWake.refusal(to: to, peers: peers, cache: cacheLookup) {
                        let recipient = peers.first(where: { $0.answers(to: to) })?.messagingName
                            ?? to.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                        let payload: [String: Any] = [
                            "state": "refused",
                            "recipient": recipient,
                            "reason": refusal,
                            "acceptedByLocalInbox": [String]()
                        ]
                        return .mail(try JSONSerialization.data(withJSONObject: payload))
                    }
                }
                command = .send(
                    to: to,
                    text: text,
                    requestReply: arguments.requestReply ?? false,
                    urgent: urgent,
                    wakeCold: wakeCold,
                    key: arguments.key,
                    via: arguments.via,
                    thread: arguments.thread,
                    hop: arguments.hop,
                    queued: queued,
                    inReplyTo: arguments.inReplyTo,
                    released: arguments.released == HostedAgentsProtocol.releasedText,
                    requestID: arguments.requestID
                )
            case .mailRead:
                command = .read
            case .mailWait:
                let wait = arguments.seconds ?? 25
                guard (1...25).contains(wait) else { throw RelayError.invalidArguments }
                guard seconds > Double(wait) else { throw RelayError.expired }
                return .mail(try await mail.cloud(.wait(seconds: wait), chat: arguments.chat, deadline: deadline))
            case .mailReply:
                guard let id = arguments.replyID,
                      id.range(of: Self.replyIDPattern, options: .regularExpression) != nil,
                      let text = arguments.text, valid(text, limit: HostedAgentsProtocol.blobMax) else {
                    throw RelayError.invalidArguments
                }
                if let hop = arguments.hop, hop < 0 { throw RelayError.invalidArguments }
                preReplyPeers = try? await mail.roster(snapshot: true)
                command = .reply(
                    id: id,
                    text: text,
                    key: arguments.key,
                    via: arguments.via,
                    thread: arguments.thread,
                    hop: arguments.hop,
                    queued: arguments.queued ?? false
                )
            case .mailQueue:
                // One read of agent-mail's store, off the main thread, as the window's own reads are.
                return .mail(try await Task.detached(priority: .utility) { try mailQueue() }.value)
            }
            let raw = try await mail.cloud(command, chat: arguments.chat, deadline: min(deadline, .now + 20))
            if name == .mailReply, let peers = preReplyPeers {
                return .mail(Self.attachRecacheTokensIfNeeded(raw, peers: peers, cacheLookup: cacheLookup))
            }
            return .mail(raw)
        }

        /// Ensures hosted `mail_reply` receipts waking a cold idle Claude session carry `recacheTokens` (A15).
        private static func attachRecacheTokensIfNeeded(
            _ data: Data,
            peers: [AgentMailPeer],
            cacheLookup: (AgentMailPeer) -> ColdWake.Cache?
        ) -> Data {
            guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  obj["recacheTokens"] == nil else { return data }
            let state = obj["state"] as? String
            let wakesName = (obj["wakesIdleChat"] as? String)
                ?? (state == "woke" ? (obj["recipient"] as? String) : nil)
            guard let target = wakesName,
                  let peer = peers.first(where: { $0.answers(to: target) && $0.harnessKind == .claude && !$0.live }),
                  let cache = cacheLookup(peer), !cache.warm else { return data }
            obj["recacheTokens"] = cache.recacheTokens
            return (try? JSONSerialization.data(withJSONObject: obj)) ?? data
        }

        private func update(store: ChecklistStore, deadline: Date,
                            mailItemKind: (String) -> AgentMailItemKind?) throws -> WorkChecklist {
            guard deadline.timeIntervalSinceNow > 0 else { throw RelayError.expired }
            guard let list = arguments.list, let action = arguments.action, let item = arguments.item,
                  valid(item), (action == .edit) == (arguments.text != nil) else { throw RelayError.invalidArguments }
            let change: HostedChecklistChange
            switch (action, UUID(uuidString: item)?.uuidString.lowercased()) {
            case (.add, _): change = .add(item)
            case (.check, let itemID?): change = .check(itemID)
            case (.uncheck, let itemID?): change = .uncheck(itemID)
            case (.edit, let itemID?):
                guard let text = arguments.text, valid(text) else { throw RelayError.invalidArguments }
                change = .edit(itemID, text: text)
            case (.remove, let itemID?): change = .remove(itemID)
            case (.assignHuman, let itemID?): change = .assign(itemID, toHuman: true)
            case (.assignAgents, let itemID?): change = .assign(itemID, toHuman: false)
            case (.ask, let itemID?):
                let ask = ChecklistAsk(short: arguments.short, why: arguments.why, minutes: arguments.minutes,
                                       colour: arguments.colour, blocks: arguments.blocks?.map(\.uuidString))
                guard !ask.isEmpty, [ask.short, ask.why].allSatisfy({ $0.map { $0.isEmpty || valid($0) } ?? true }) else {
                    throw RelayError.invalidArguments
                }
                change = .ask(itemID, ask)
            case (_, nil): throw RelayError.invalidArguments
            }
            return try store.apply(change, to: list.uuidString.lowercased(),
                                   actor: .hosted(chat: arguments.chat, via: arguments.via), kind: mailItemKind)
        }

        private func valid(_ value: String, limit: Int = HostedAgentsProtocol.mailBodyLimit) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.utf8.count <= limit && !value.utf8.contains(0)
        }
    }

    enum ResultData: Sendable {
        case checklist(WorkChecklist)
        /// JSON from agent-mail, or the mail queue's.
        case mail(Data)

        func frame(id: UUID) throws -> String {
            var fields: [String: Any] = ["id": id.uuidString.lowercased()]
            switch self {
            case .checklist(let checklist):
                let json = try HostedAgentsProtocol.json(mirror(checklist))
                fields["checklist"] = json
                fields["result"] = ["status": "ok", "data": json]
            case .mail(let data):
                fields["result"] = ["status": "ok", "data": try JSONSerialization.jsonObject(with: data)]
            }
            return try HostedAgentsProtocol.encode("result", fields: fields)
        }
    }

    enum RelayError: String, LocalizedError {
        case frameTooLarge = "The hosted agents frame exceeds the link size limit."
        case invalidArguments = "Invalid hosted agents tool arguments."
        case invalidFrame = "Invalid hosted agents link frame."
        case expired = "The Mac received the call after its deadline."
        var errorDescription: String? { rawValue }
    }

    struct ClassifiedError: Equatable, Sendable {
        let code: String
        let retryable: Bool
        let message: String
    }

    static func classifyError(_ error: Error) -> ClassifiedError {
        if let relayError = error as? RelayError {
            switch relayError {
            case .expired:
                return ClassifiedError(code: "expired", retryable: true, message: relayError.rawValue)
            case .invalidArguments, .invalidFrame, .frameTooLarge:
                return ClassifiedError(code: "invalid_argument", retryable: false, message: relayError.rawValue)
            }
        }
        // The list as it stands refuses the change, so the same call fails again.
        if let refusal = error as? ChecklistError {
            return ClassifiedError(code: "invalid_argument", retryable: false, message: refusal.rawValue)
        }
        let raw = error.localizedDescription
        let stripped = raw.hasPrefix("agent-mail: ") ? String(raw.dropFirst("agent-mail: ".count)) : raw
        let lower = stripped.lowercased()
        if lower.contains("hop limit: alexander was told") {
            return ClassifiedError(code: "hop_limit", retryable: false, message: hopLimitMessage)
        }
        if lower.contains("no unique live recipient") {
            return ClassifiedError(code: "unknown_recipient", retryable: false, message: stripped)
        }
        if lower.contains("inboxes; add the [ref]") {
            return ClassifiedError(code: "ambiguous_recipient", retryable: false, message: stripped)
        }
        if lower.contains("no unanswered") {
            return ClassifiedError(code: "request_not_found", retryable: false, message: stripped)
        }
        if lower.contains("delivery key already used") {
            return ClassifiedError(code: "key_conflict", retryable: false, message: stripped)
        }
        if lower.contains("unverified platform cannot broadcast")
            || lower.contains("must be 1")
            || lower.contains("requires ")
            || lower.contains("require --cloud")
            || lower.contains("badly formed hexadecimal uuid") {
            return ClassifiedError(code: "invalid_argument", retryable: false, message: stripped)
        }
        if lower.contains("timed out") || lower.contains("expired before launch") {
            return ClassifiedError(code: "expired", retryable: true, message: stripped)
        }
        return ClassifiedError(code: "internal", retryable: true, message: stripped)
    }

    static func errorFrame(id: UUID, code: String? = nil, retryable: Bool? = nil, message: String) throws -> String {
        var result: [String: Any] = ["status": "error", "message": message]
        if let code { result["code"] = code }
        if let retryable { result["retryable"] = retryable }
        return try encode("result", fields: [
            "id": id.uuidString.lowercased(),
            "result": result
        ])
    }

    static func errorFrame(id: UUID, for error: Error) throws -> String {
        let info = classifyError(error)
        return try errorFrame(id: id, code: info.code, retryable: info.retryable, message: info.message)
    }

    static func noticesAckFrame(noticeIDs: [String]) throws -> String {
        try encode("notices_ack", fields: ["notice_ids": noticeIDs])
    }

    static func continueStoppedFrame(messageID: String, action: String) throws -> String {
        try encode("continue_stopped", fields: ["message_id": messageID, "action": action])
    }

    static func cancelRequestFrame(requestID: String, reason: String) throws -> String {
        try encode("cancel_request", fields: ["request_id": requestID, "reason": reason])
    }

    /// Asks the relay to delete a mail to a hosted chat before the chat fetches it. The relay
    /// answers `retract_ack` and keeps that answer for 30 days, so the frame can be sent again.
    static func retractFrame(key: String, toChat: String) throws -> String {
        try encode("retract", fields: ["key": key, "to_chat": toChat])
    }

    static func senderRecordFrame(key: String, toChat: String, record: [String: Any]) throws -> String {
        try encode("sender_record", fields: [
            "key": key,
            "to_chat": toChat,
            "record": record
        ])
    }

    /// The first frame of a link. `blob_max` tells the relay the longest text this Vitals takes in
    /// a relayed mail_send or mail_reply; a relay sees none from a Vitals before 2026-12-11 and
    /// then refuses a longer hosted send itself. `checklist_edit` tells it that this Vitals knows
    /// the checklist actions `edit` and `remove`; an unknown action in a call ends the link, so
    /// the relay passes them on only when it is true (2026-12-21). `mail_queue` tells it in the
    /// same way that this Vitals takes the call `mail_queue` (2026-12-26), and `checklist_ask` that it
    /// knows the checklist action `ask` (2026-12-27).
    /// It names the checklists by their tags and holds none (2026-12-27): the relay hangs up on a snapshot that is
    /// not there within five seconds, and all lists together were 6 MB.
    static func snapshotFrame(tags: [String: String], roster: Any, rules: Any) throws -> String {
        try encode("snapshot", fields: [
            "version": version, "checklists": [Any](), "checklist_tags": tags, "roster": roster, "rules": rules,
            "blob_max": blobMax, "checklist_edit": true, "checklist_ask": true, "mail_queue": true
        ])
    }

    /// The hosted inboxes for `agent-mail _sync-hosted`. While the relay has named its blob_max,
    /// each entry carries the size both ends take, and agent-mail accepts a long message to that
    /// inbox up to it; without it no entry carries the key and agent-mail refuses long mail there.
    static func syncPayload(_ inboxes: [HostedInbox], relayBlobMax: Int?) throws -> Data {
        guard let entries = try JSONSerialization.jsonObject(with: JSONEncoder().encode(inboxes))
                as? [[String: Any]] else { throw RelayError.invalidFrame }
        guard let relayBlobMax else { return try JSONSerialization.data(withJSONObject: entries) }
        let size = max(0, min(relayBlobMax, blobMax))
        return try JSONSerialization.data(withJSONObject: entries.map { entry in
            var entry = entry
            entry["blob_max"] = size
            return entry
        })
    }

    /// The blob of an outbound row from `_outbound-list --blobs`, if the row has one.
    static func outboundBlob(of item: [String: Any]) -> [String: Any]? {
        item["blob"] as? [String: Any]
    }

    /// Whether this link may send the row now. A row with a blob waits in agent-mail until the
    /// connected relay has named a blob_max that covers the text; at connect Vitals drains before
    /// the relay's first hosted_roster arrives, and a relay before 2026-12-11 names none and would
    /// keep only the short body.
    static func mayDeliver(_ item: [String: Any], relayBlobMax: Int?) -> Bool {
        guard let blob = outboundBlob(of: item) else { return true }
        guard let relayBlobMax else { return false }
        let bytes = (blob["text"] as? String)?.utf8.count ?? 0
        return bytes <= relayBlobMax
    }

    static func outboundDeliverFrame(from item: [String: Any]) throws -> String {
        var fields: [String: Any] = [
            "key": item["key"] ?? "",
            "sender": item["sender"] ?? "",
            "to_chat": item["to_chat"] ?? "",
            "text": item["text"] ?? "",
            "thread": item["thread"] ?? "",
            "hop": item["hop"] ?? 0,
            "request_reply": item["request_reply"] ?? false,
            "urgent": item["urgent"] ?? false
        ]
        fields["request_id"] = item["request_id"] ?? NSNull()
        fields["in_reply_to"] = item["in_reply_to"] ?? NSNull()
        fields["released"] = item["released"] ?? NSNull()
        // `text` stays the short body; the relay checks the blob's hash and size and keeps it.
        if let blob = outboundBlob(of: item) {
            fields["blob"] = ["sha256": blob["sha256"] ?? "", "text": blob["text"] ?? ""]
        }
        return try encode("outbound_deliver", fields: fields)
    }

}

extension HostedAgentsProtocol.Operation {
    /// Every call names an inbox in its arguments, except `mail_queue`, whose arguments are empty.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(Name.self, forKey: .name)
        if name == .mailQueue {
            arguments = .none
        } else {
            arguments = try container.decode(Arguments.self, forKey: .arguments)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name, arguments
    }
}
