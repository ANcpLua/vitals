import Foundation

public struct AgentQuestion: Codable, Equatable, Identifiable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public let label: String
        public let description: String?
    }

    public struct ID: Codable, Hashable, Sendable {
        public let address: String
        public let harness: String
        public let session: String
        public let call: String
        public let index: Int
    }

    public let id: ID
    public let header: String?
    public let prompt: String
    public let options: [Option]

    public var ballot: String {
        let rows = options.enumerated().map { index, option in
            "\(index + 1). \(option.label)" + (option.description.map { " — " + $0 } ?? "")
        }
        return (["@\(id.address) asks: \(prompt)"] + rows + ["Reply with one option number or its exact label."]).joined(separator: "\n")
    }
}

/// A reducer for one roster session. Only open calls survive the initial replay.
public struct QuestionTranscript: Sendable {
    private let peer: AgentMailPeer
    private var calls: [String: [AgentQuestion]] = [:]
    private var asynchronous = Set<String>()
    private var turn: String?
    public init(peer: AgentMailPeer) { self.peer = peer }

    public var pending: [AgentQuestion] {
        calls.keys.sorted().flatMap { calls[$0] ?? [] }
    }

    private typealias Object = [String: Any]

    public mutating func consume(_ line: Data) {
        guard let row = try? JSONSerialization.jsonObject(with: line) as? Object else { return }
        if peer.harness == "claude" {
            claude(row)
        } else if peer.harness == "codex", let payload = row["payload"] as? Object {
            codex(row["type"] as? String, payload)
        }
    }

    private mutating func clear() {
        calls.removeAll()
        asynchronous.removeAll()
    }

    private mutating func finish(_ call: String?) {
        guard let call else { return }
        calls.removeValue(forKey: call)
        asynchronous.remove(call)
    }

    private mutating func add(_ call: String?, _ input: Object?) {
        guard let call, !call.isEmpty, let questions = input?["questions"] as? [Object] else { return }
        let parsed: [AgentQuestion] = questions.enumerated().compactMap { index, question in
            guard let prompt = (question["question"] ?? question["title"]) as? String, !prompt.isEmpty else { return nil }
            let options: [AgentQuestion.Option] = (question["options"] as? [Any] ?? []).compactMap { option in
                if let label = option as? String, !label.isEmpty { return AgentQuestion.Option(label: label, description: nil) }
                guard let fields = option as? Object else { return nil }
                guard let label = fields["label"] as? String, !label.isEmpty else { return nil }
                return AgentQuestion.Option(label: label, description: fields["description"] as? String)
            }
            guard !options.isEmpty else { return nil }
            return AgentQuestion(id: .init(address: peer.name, harness: peer.harness, session: peer.session,
                                           call: call, index: index),
                                 header: question["header"] as? String, prompt: prompt, options: options)
        }
        if !parsed.isEmpty { calls[call] = parsed }
    }

    private mutating func claude(_ row: Object) {
        guard row["isSidechain"] as? Bool != true,
              row["sessionId"] as? String == nil || row["sessionId"] as? String == peer.session else { return }
        let type = row["type"] as? String
        if type == "system", row["subtype"] as? String == "compact_boundary" { clear(); return }
        guard let message = row["message"] as? Object else { return }
        let content = message["content"]
        let blocks = content as? [Object] ?? []
        if type == "assistant" {
            for block in blocks where block["type"] as? String == "tool_use" && block["name"] as? String == "AskUserQuestion" {
                add(block["id"] as? String, block["input"] as? Object)
            }
        } else if type == "user" {
            for block in blocks where block["type"] as? String == "tool_result" {
                finish(block["tool_use_id"] as? String)
            }
            if row["isMeta"] as? Bool != true,
               content is String || blocks.contains(where: { $0["type"] as? String == "text" }) { clear() }
        }
    }

    private mutating func codex(_ envelope: String?, _ item: Object) {
        let type = item["type"] as? String
        let call = item["call_id"] as? String
        if envelope == "turn_context", let id = item["turn_id"] as? String {
            if let turn, turn != id { clear() }
            turn = id
            return
        }
        if envelope == "event_msg" {
            switch type {
            case "task_started", "turn_started":
                let next = item["turn_id"] as? String
                if next == nil || next != turn { clear() }
                turn = next
            case "turn_aborted", "task_complete", "turn_complete", "turn_completed":
                if let id = item["turn_id"] as? String, let turn, turn != id { return }
                clear()
                turn = nil
            case "user_message":
                if let text = item["message"] as? String { asyncAnswer(text) }
            case "request_user_input_response", "user_input_response":
                if let call { finish(call) }
            default: break
            }
            return
        }
        guard envelope == "response_item" else { return }
        switch type {
        case "function_call":
            guard let name = (item["name"] as? String)?.split(separator: ".").last,
                  name == "request_user_input" || name == "request_user_input_async",
                  let call else { return }
            add(call, Self.object(item["arguments"]))
            if name == "request_user_input_async", calls[call] != nil { asynchronous.insert(call) }
        case "function_call_output":
            if let call, asynchronous.contains(call) {
                guard let output = Self.object(item["output"]),
                      let answers = output["answers"] as? Object, !answers.isEmpty else { return }
            }
            finish(call)
        case "message":
            guard item["role"] as? String == "user" else { return }
            for part in item["content"] as? [Object] ?? [] where part["type"] as? String == "input_text" {
                if let text = part["text"] as? String { asyncAnswer(text) }
            }
        default: break
        }
    }

    private mutating func asyncAnswer(_ text: String) {
        let open = "<send_user_message_question_reply>"
        let close = "</send_user_message_question_reply>"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(open), trimmed.hasSuffix(close) else { return }
        let json = trimmed.dropFirst(open.count).dropLast(close.count)
        guard let rows = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Object] else { return }
        for row in rows {
            guard row["answer"] is String, let key = row["questionItemId"] as? String,
                  let tuple = try? JSONSerialization.jsonObject(with: Data(key.utf8)) as? [Any],
                  tuple.count == 3, tuple[0] as? String == "request_user_input_async",
                  let call = tuple[1] as? String, asynchronous.contains(call),
                  let index = tuple[2] as? Int else { continue }
            calls[call]?.removeAll { $0.id.index == index }
            if calls[call]?.isEmpty == true { finish(call) }
        }
    }

    private static func object(_ value: Any?) -> Object? {
        if let object = value as? Object { return object }
        guard let string = value as? String else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? Object
    }
}

/// A successful delivery without a request ID still counts as accepted, but
/// cannot be matched to an inbound vote. Retrying skips every accepted inbox.
public struct QuestionPoll: Codable, Equatable, Sendable {
    public struct Delivery: Codable, Equatable, Sendable {
        public let requestID: String?
        public fileprivate(set) var vote: Int?
        public fileprivate(set) var uncountedReply: String?
    }

    public let question: AgentQuestion
    public private(set) var accepted: [String: Delivery] = [:]
    public init(question: AgentQuestion) { self.question = question }

    public mutating func record(target: String, receipt: AgentMailReceipt) {
        guard target != question.id.address, target != "human", accepted[target] == nil,
              receipt.acceptedByLocalInbox.contains(target) else { return }
        accepted[target] = Delivery(requestID: receipt.requestID)
    }

    public func matches(_ message: AgentMailMessage) -> Bool {
        guard let id = message.inReplyTo, !id.isEmpty else { return false }
        return accepted[message.from]?.requestID == id
    }

    @discardableResult public mutating func ingest(_ message: AgentMailMessage) -> Bool {
        guard matches(message), accepted[message.from]?.vote == nil else { return false }
        if let index = choice(in: message.text) {
            accepted[message.from]?.vote = index
            accepted[message.from]?.uncountedReply = nil
            return true
        }
        guard accepted[message.from]?.uncountedReply == nil else { return false }
        accepted[message.from]?.uncountedReply = message.text
        return true
    }

    private func choice(in reply: String) -> Int? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var choices = Set([text])
        var phrase = text
        if phrase.last == "." || phrase.last == "!" { phrase.removeLast() }
        choices.insert(phrase)
        let prefixes = ["i prefer ", "i choose ", "i vote for ", "my vote is "]
        if let prefix = prefixes.first(where: { phrase.hasPrefix($0) }) {
            phrase = String(phrase.dropFirst(prefix.count))
            choices.insert(phrase)
        }
        if phrase.hasPrefix("option ") {
            choices.insert(String(phrase.dropFirst("option ".count)))
        }
        // Compare whole choices. Extra clauses and lists of alternatives
        // require clarification. A numeric label can also collide with an ordinal.
        let matches = question.options.indices.filter {
            choices.contains(String($0 + 1)) || choices.contains(question.options[$0].label.lowercased())
        }
        return matches.count == 1 ? matches[0] : nil
    }

    public func count(for index: Int) -> Int { accepted.values.filter { $0.vote == index }.count }
}
