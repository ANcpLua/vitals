import Foundation
import VitalsCore
import VitalsKernel

enum HostedAgentsProtocol {
    static let version = 1
    static let maxFrameBytes = 32 * 1024 * 1024

    static func encode(_ type: String, fields: [String: Any]) throws -> String {
        var frame = fields
        frame["type"] = type
        let data = try JSONSerialization.data(withJSONObject: frame)
        guard data.count <= maxFrameBytes else { throw RelayError.frameTooLarge }
        return String(decoding: data, as: UTF8.self)
    }

    static func json(_ value: some Encodable) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: encoder.encode(value))
    }

    struct Frame: Decodable {
        enum Kind: String, Decodable { case heartbeat, call }
        let type: Kind
        let id: UUID?
        let operation: Operation?
        let deadlineMS: Int64?

        enum CodingKeys: String, CodingKey {
            case type, id, operation
            case deadlineMS = "deadline_ms"
        }
    }

    struct Operation: Decodable, Sendable {
        enum Name: String, Decodable {
            case checklistUpdate = "checklist_update"
            case mailSend = "mail_send"
            case mailRead = "mail_read"
            case mailWait = "mail_wait"
            case mailReply = "mail_reply"
        }

        struct Arguments: Decodable, Sendable {
            enum Action: String, Decodable {
                case add, check, uncheck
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

            enum CodingKeys: String, CodingKey {
                case chat, list, action, item, to, text, seconds, urgent
                case requestReply = "request_reply"
                case wakeCold = "wake_cold"
                case replyID = "reply_id"
            }
        }

        let name: Name
        let arguments: Arguments

        func run(store: ChecklistStore, mail: AgentMailClient, deadline: Date) async throws -> ResultData {
            guard arguments.chat.range(of: "\\A[a-z0-9][a-z0-9-]{0,31}\\z", options: .regularExpression) != nil else {
                throw RelayError.invalidArguments
            }
            let seconds = deadline.timeIntervalSinceNow
            guard seconds > 0 else { throw RelayError.expired }
            try Task.checkCancellation()
            let command: AgentMailClient.CloudMail
            switch name {
            case .checklistUpdate:
                let list = try await Task.detached(priority: .utility) { try update(store: store, deadline: deadline) }.value
                return .checklist(list)
            case .mailSend:
                guard let to = arguments.to, valid(to, limit: 256), let text = arguments.text, valid(text) else {
                    throw RelayError.invalidArguments
                }
                let urgent = arguments.urgent ?? false
                let wakeCold = arguments.wakeCold ?? false
                let broadcast = ["all", "@all"].contains(to)
                guard !(urgent || wakeCold) || !broadcast else { throw RelayError.invalidArguments }
                // A broadcast reaches live chats only and wakes nobody.
                if !broadcast, !wakeCold {
                    let peers = (try? await mail.roster(snapshot: true)) ?? []
                    if let refusal = ColdWake.refusal(to: to, peers: peers, cache: { ColdWake.cache(of: $0) }) {
                        throw AgentMailError.failed(refusal)
                    }
                }
                command = .send(to: to, text: text, requestReply: arguments.requestReply ?? false, urgent: urgent)
            case .mailRead:
                command = .read
            case .mailWait:
                let wait = arguments.seconds ?? 25
                guard (1...25).contains(wait) else { throw RelayError.invalidArguments }
                guard seconds > Double(wait) else { throw RelayError.expired }
                return .mail(try await mail.cloud(.wait(seconds: wait), chat: arguments.chat, deadline: deadline))
            case .mailReply:
                guard let id = arguments.replyID, id.range(of: "\\A[a-f0-9]{32}\\z", options: .regularExpression) != nil,
                      let text = arguments.text, valid(text) else { throw RelayError.invalidArguments }
                command = .reply(id: id, text: text)
            }
            return .mail(try await mail.cloud(command, chat: arguments.chat, deadline: min(deadline, .now + 20)))
        }

        private func update(store: ChecklistStore, deadline: Date) throws -> WorkChecklist {
            guard deadline.timeIntervalSinceNow > 0 else { throw RelayError.expired }
            guard let list = arguments.list, let action = arguments.action, let item = arguments.item,
                  valid(item) else { throw RelayError.invalidArguments }
            let actor = ChecklistActor(name: "cloud-" + arguments.chat, human: false)
            let id = list.uuidString.lowercased()
            switch action {
            case .add:
                return try store.add(item, to: id, actor: actor)
            case .check, .uncheck:
                guard let itemID = UUID(uuidString: item) else { throw RelayError.invalidArguments }
                return try store.set(action == .check, item: itemID.uuidString.lowercased(), in: id, actor: actor)
            case .assignHuman, .assignAgents:
                guard let itemID = UUID(uuidString: item) else { throw RelayError.invalidArguments }
                return try store.assign(item: itemID.uuidString.lowercased(), toHuman: action == .assignHuman,
                                        in: id, actor: actor)
            }
        }

        private func valid(_ value: String, limit: Int = 16_000) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.utf8.count <= limit && !value.utf8.contains(0)
        }
    }

    enum ResultData: Sendable {
        case checklist(WorkChecklist)
        case mail(Data)

        func frame(id: UUID) throws -> String {
            var fields: [String: Any] = ["id": id.uuidString.lowercased()]
            switch self {
            case .checklist(let checklist):
                let json = try HostedAgentsProtocol.json(checklist)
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

    static func errorFrame(id: UUID, message: String) throws -> String {
        try encode("result", fields: [
            "id": id.uuidString.lowercased(),
            "result": ["status": "error", "message": message]
        ])
    }

    static func rosterJSON(_ peers: [AgentMailPeer]) throws -> Any {
        // The remote roster needs addresses and status. Folder paths are local UI context.
        let rows = try json(peers) as? [[String: Any]] ?? []
        return rows.map { row in row.filter { $0.key != "cwd" } }
    }
}
