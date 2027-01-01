import Foundation
import VitalsCore

/// Compact facts retained between scans. Message text and tool payloads are discarded after parsing.
struct TranscriptTail: Sendable {
    private(set) var facts = TranscriptFacts()
    private(set) var events: [TranscriptUsageEvent] = []
    /// The last answer calls no tool any more, or only the one that hands over a result.
    private(set) var ended = false
    /// Where the line of each event starts in the file, so that old ones can be dropped.
    private var offsets: [Int] = []
    private var latestUsage: Date?
    private static let usageKey = Data("\"usage\"".utf8)
    private static let compactionMarker = Data("compact_boundary".utf8)
    /// The tools with which a subagent hands over its result. Nothing but that tool's own answer follows.
    private static let lastTools: Set = ["StructuredOutput", "SubagentHandback"]
    private static let factMarkers = ["\"ai-title\"", "\"custom-title\"", "\"assistant\"", "\"user\""].map { Data($0.utf8) }

    init() {}

    init(_ text: String, includesFacts: Bool = true) {
        append(Data(text.utf8), at: 0, includesFacts: includesFacts)
    }

    /// Takes in further lines of the same file. A question stays open until a later line answers it.
    /// - Parameter offset: Where `lines` starts in the file.
    /// - Returns: The text that the lines end on, for whoever shows it. It is not kept here.
    @discardableResult
    mutating func append(_ lines: Data, at offset: Int, includesFacts: Bool) -> String? {
        // Nil while no line said anything, .some(nil) after one that ends the last text.
        var lastText: String??
        for line in lines.split(separator: 10) {
            let start = offset + line.startIndex - lines.startIndex
            let data = Data(line)
            guard data.range(of: Self.usageKey) != nil || data.range(of: Self.compactionMarker) != nil
                    || (includesFacts && Self.factMarkers.contains { data.range(of: $0) != nil }),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            let type = object["type"] as? String
            let sidechain = object["isSidechain"] as? Bool == true
            let message = object["message"] as? [String: Any]
            let usage = message?["usage"] as? [String: Any]
            let counts = usage.map {
                TokenCounts(calls: 1, input: TokenFormat.read($0["input_tokens"]), output: TokenFormat.read($0["output_tokens"]),
                            cacheWrite: TokenFormat.read($0["cache_creation_input_tokens"]), cacheRead: TokenFormat.read($0["cache_read_input_tokens"]))
            }

            if includesFacts && !sidechain {
                switch type {
                case "ai-title":
                    if let title = object["aiTitle"] as? String, !title.isEmpty { facts.title = title }
                case "custom-title":
                    if let title = object["customTitle"] as? String, !title.isEmpty { facts.customTitle = title }
                case "assistant":
                    if let counts, counts.context > 0 { facts.lastContext = counts.context }
                    for block in message?["content"] as? [[String: Any]] ?? [] {
                        switch block["type"] as? String {
                        case "text": lastText = .some(block["text"] as? String)
                        case "tool_use": lastText = .some(nil)
                        default: break
                        }
                    }
                case "user":
                    let content = message?["content"]
                    if content is String || (content as? [[String: Any]])?.contains(where: { $0["type"] as? String == "text" }) == true {
                        lastText = .some(nil)
                    }
                default: break
                }
            }

            if type == "system", object["subtype"] as? String == "compact_boundary" {
                add(.compaction(sidechain: sidechain), at: start)
            } else if type == "assistant", let usage, let counts,
                      let stamp = object["timestamp"] as? String, let at = ClaudeTranscripts.date(stamp) {
                latestUsage = max(latestUsage ?? at, at)
                let id = (message?["id"] as? String) ?? (object["requestId"] as? String)
                let creation = usage["cache_creation"] as? [String: Any]
                let tools = (message?["content"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                ended = !["tool_use", nil].contains(message?["stop_reason"] as? String) || !Self.lastTools.isDisjoint(with: tools)
                add(.request(TranscriptRequest(
                    at: at, burnKey: id ?? (object["uuid"] as? String) ?? stamp, cacheKey: id ?? stamp,
                    sidechain: sidechain, model: message?["model"] as? String, effort: object["effort"] as? String,
                    speed: usage["speed"] as? String, version: object["version"] as? String, counts: counts,
                    write1h: TokenFormat.read(creation?["ephemeral_1h_input_tokens"]),
                    write5m: TokenFormat.read(creation?["ephemeral_5m_input_tokens"])
                )), at: start)
            }
        }
        if let lastText { facts.asksUser = lastText.map(TranscriptFacts.endsOnQuestion) ?? false }
        return lastText ?? nil
    }

    private mutating func add(_ event: TranscriptUsageEvent, at offset: Int) {
        events.append(event)
        offsets.append(offset)
    }

    /// Forgets the events of lines that start before `offset`. Titles and the last text stay.
    mutating func drop(before offset: Int) {
        let old = offsets.firstIndex { $0 >= offset } ?? offsets.count
        guard old > 0 else { return }
        events.removeFirst(old)
        offsets.removeFirst(old)
    }

    /// Streaming writes one row per block. Only the last observed usage for a message in the window counts.
    func counts(since: Date) -> TokenCounts {
        guard let latestUsage, latestUsage >= since else { return TokenCounts() }
        var calls: [String: TokenCounts] = [:]
        for case let .request(request) in events where request.at >= since {
            calls[request.burnKey] = request.counts
        }
        return calls.values.reduce(TokenCounts(), +)
    }
}

enum TranscriptUsageEvent: Sendable {
    case compaction(sidechain: Bool)
    case request(TranscriptRequest)
}

struct TranscriptRequest: Sendable {
    let at: Date
    let burnKey: String
    let cacheKey: String
    let sidechain: Bool
    let model: String?
    let effort: String?
    let speed: String?
    let version: String?
    let counts: TokenCounts
    let write1h: Int
    let write5m: Int
}
