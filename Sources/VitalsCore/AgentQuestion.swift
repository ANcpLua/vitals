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
    public init(peer: AgentMailPeer) { self.peer = peer }

    public var pending: [AgentQuestion] {
        calls.keys.sorted().flatMap { calls[$0] ?? [] }
    }

    private typealias Object = [String: Any]

    private static let marker = Data("AskUserQuestion".utf8)

    public mutating func consume(_ line: Data) {
        // While nothing is asked only a question changes anything, and hardly a line holds one:
        // reading every line of a long transcript as JSON took seconds.
        guard !calls.isEmpty || line.range(of: Self.marker) != nil else { return }
        guard let row = try? JSONSerialization.jsonObject(with: line) as? Object else { return }
        if peer.harnessKind == .claude { claude(row) }
    }

    private mutating func clear() {
        calls.removeAll()
    }

    private mutating func finish(_ call: String?) {
        guard let call else { return }
        calls.removeValue(forKey: call)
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
