import Foundation

extension GeminiSessionParser {
    /// Pre-parsed summary of an Antigravity `transcript.jsonl` tail that can be cached by
    /// file revision and re-projected for changing `now` or SQLite summary state without re-reading.
    public struct ParsedAgyTranscript: Sendable {
        private enum StepType: String, Sendable {
            case plannerResponse = "PLANNER_RESPONSE"
            case userInput = "USER_INPUT"
            case generic = "GENERIC"
            case systemMessage = "SYSTEM_MESSAGE"
            case checkpoint = "CHECKPOINT"
        }

        private enum StepStatus: String, Sendable {
            case running = "RUNNING"
            case canceled = "CANCELED"
            case error = "ERROR"
            case invalid = "INVALID"

            var isAborted: Bool {
                switch self {
                case .canceled, .error, .invalid: true
                case .running: false
                }
            }
        }

        private enum SummaryRunStatus: String, Sendable {
            case running = "CASCADE_RUN_STATUS_RUNNING"
            case idle = "CASCADE_RUN_STATUS_IDLE"
        }

        struct PlannerCall: Sendable {
            let createdAt: Date
            let promptTokens: Int
        }

        private var lastModel: String?
        private var lastStepType: StepType?
        private var lastStepStatus: StepStatus?
        private var lastStepToolCalls: Int
        private var lastStepAt: Date?
        private var lastPlannerStatus: StepStatus?
        private var lastPlannerAsksQuestion: Bool
        private var lastActivityAt: Date?
        private var lastContext: Int?
        private var cacheRequests: Int
        private var totalInput: Int
        private var totalCacheRead: Int
        private var lastRequestAt: Date?
        private var cacheMisses: Int
        private var missRepaidTokens: Int
        private var lastMissAt: Date?
        private var compactions: Int
        private var pendingCompaction: Bool
        private var previousUsageModel: String?
        private var lastHitRatio: Double?
        private var lastRequestMissed: Bool
        private var plannerCalls: [PlannerCall]

        public static let empty = ParsedAgyTranscript(
            lastModel: nil,
            lastStepType: nil,
            lastStepStatus: nil,
            lastStepToolCalls: 0,
            lastStepAt: nil,
            lastPlannerStatus: nil,
            lastPlannerAsksQuestion: false,
            lastActivityAt: nil,
            lastContext: nil,
            cacheRequests: 0,
            totalInput: 0,
            totalCacheRead: 0,
            lastRequestAt: nil,
            cacheMisses: 0,
            missRepaidTokens: 0,
            lastMissAt: nil,
            compactions: 0,
            pendingCompaction: false,
            previousUsageModel: nil,
            lastHitRatio: nil,
            lastRequestMissed: false,
            plannerCalls: []
        )

        /// Incrementally folds newly appended complete JSONL lines into this summary.
        public mutating func append(_ text: String) {
            var utf8String = text
            utf8String.withUTF8 { buffer in
                appendUTF8(buffer)
            }
        }

        private enum PendingContent {
            case cleared
            case decoded(String)
            case rawJSONString(Range<Int>)
        }

        private mutating func appendUTF8(_ buffer: UnsafeBufferPointer<UInt8>) {
            var pendingPlanner: PendingContent?
            let count = buffer.count
            var lineStart = 0
            while lineStart < count {
                var lineEnd = lineStart
                while lineEnd < count && buffer[lineEnd] != 10 {
                    lineEnd += 1
                }
                if lineEnd > lineStart {
                    switch FastAgyLineScanner.scan(buffer, start: lineStart, end: lineEnd) {
                    case let .parsed(line):
                        fold(
                            rawType: line.rawType,
                            rawStatus: line.rawStatus,
                            toolCalls: line.toolCalls,
                            createdAtRaw: line.createdAt,
                            model: line.model,
                            inputTokens: line.inputTokens,
                            cacheReadTokens: line.cacheReadTokens,
                            content: line.contentRange.map { .rawJSONString($0) },
                            pendingPlanner: &pendingPlanner
                        )
                    case .invalid:
                        break
                    case .fallback:
                        let slice = Data(bytes: buffer.baseAddress! + lineStart, count: lineEnd - lineStart)
                        if let object = try? JSONSerialization.jsonObject(with: slice) as? [String: Any] {
                            let content = (object["content"] as? String).flatMap { $0.isEmpty ? nil : PendingContent.decoded($0) }
                            fold(
                                rawType: object["type"] as? String,
                                rawStatus: object["status"] as? String,
                                toolCalls: (object["tool_calls"] as? [Any])?.count ?? 0,
                                createdAtRaw: object["created_at"] as? String,
                                model: object["model"] as? String,
                                inputTokens: TokenFormat.read(object["input_tokens"]),
                                cacheReadTokens: TokenFormat.read(object["cache_read_tokens"]),
                                content: content,
                                pendingPlanner: &pendingPlanner
                            )
                        }
                    }
                }
                lineStart = lineEnd + 1
            }
            if let pendingPlanner {
                let text: String?
                switch pendingPlanner {
                case .cleared:
                    text = nil
                case let .decoded(value):
                    text = value
                case let .rawJSONString(range):
                    text = FastAgyLineScanner.decodeJSONString(buffer, range: range)
                }
                lastPlannerAsksQuestion = text.map(GeminiSessionParser.endsOnQuestion) ?? false
            }
        }

        private mutating func fold(
            rawType: String?,
            rawStatus: String?,
            toolCalls: Int,
            createdAtRaw: String?,
            model: String?,
            inputTokens: Int,
            cacheReadTokens: Int,
            content: PendingContent?,
            pendingPlanner: inout PendingContent?
        ) {
            let stepType = rawType.flatMap(StepType.init(rawValue:))
            let stepStatus = rawStatus.flatMap(StepStatus.init(rawValue:))
            let createdAt = createdAtRaw.flatMap(GeminiSessionParser.parseTimestamp)
            if let createdAt {
                lastActivityAt = max(lastActivityAt ?? createdAt, createdAt)
            }

            if stepType != .systemMessage && stepType != .checkpoint {
                lastStepType = stepType
                lastStepStatus = stepStatus
                lastStepToolCalls = toolCalls
                lastStepAt = createdAt ?? lastStepAt
            }

            switch stepType {
            case .plannerResponse:
                let stepModel = model.flatMap { $0.isEmpty ? nil : $0 }
                if let stepModel {
                    lastModel = stepModel
                }
                lastPlannerStatus = stepStatus
                if toolCalls > 0 {
                    pendingPlanner = .cleared
                } else if let content {
                    pendingPlanner = content
                }
                recordPromptUsage(
                    input: inputTokens,
                    cacheRead: cacheReadTokens,
                    model: stepModel,
                    createdAt: createdAt
                )
            case .checkpoint:
                compactions += 1
                pendingCompaction = true
            case .userInput:
                pendingPlanner = .cleared
            case .generic, .systemMessage, nil:
                break
            }
        }

        private mutating func recordPromptUsage(input: Int, cacheRead: Int, model: String?, createdAt: Date?) {
            let promptTokens = input + cacheRead
            if promptTokens > 0 {
                let modelSwitched = model != nil && previousUsageModel != nil && model != previousUsageModel
                if pendingCompaction {
                    // Auto-compaction (`CHECKPOINT`) rewrites the prompt by design, not a cache eviction.
                    pendingCompaction = false
                    lastRequestMissed = false
                } else if modelSwitched {
                    lastRequestMissed = false
                } else if let before = lastContext, cacheRead < before / 2, input >= ImplicitCache.missFloor {
                    // Reading less than half the prior context while paying at least `ImplicitCache.missFloor`
                    // fresh tokens indicates an implicit-cache eviction or prefix miss.
                    cacheMisses += 1
                    missRepaidTokens += input
                    lastMissAt = createdAt ?? lastMissAt
                    lastRequestMissed = true
                } else {
                    lastRequestMissed = false
                }
                if let createdAt { lastRequestAt = max(lastRequestAt ?? createdAt, createdAt) }
                lastContext = promptTokens
                lastHitRatio = Double(cacheRead) / Double(promptTokens)
                if let model { previousUsageModel = model }
                cacheRequests += 1
                totalInput += input
                totalCacheRead += cacheRead
            }
            if let createdAt {
                plannerCalls.append(PlannerCall(createdAt: createdAt, promptTokens: promptTokens))
            }
        }

        public func facts(
            now: Date,
            window: TimeInterval = 15 * 60,
            summaryStatus: String? = nil,
            summaryUpdatedAt: Date? = nil
        ) -> AgyTranscriptFacts {
            let cutoff = now.addingTimeInterval(-window)
            var recentCalls = 0
            var recentContextSum = 0
            var recentContextCount = 0
            for call in plannerCalls where call.createdAt >= cutoff {
                recentCalls += 1
                if call.promptTokens > 0 {
                    recentContextSum += call.promptTokens
                    recentContextCount += 1
                }
            }

            let summary = summaryStatus.flatMap(SummaryRunStatus.init(rawValue:))
            let summaryNewer: Bool = {
                guard let summaryUpdatedAt else { return lastActivityAt == nil }
                guard let lastActivityAt else { return true }
                return summaryUpdatedAt > lastActivityAt
            }()

            let status = resolveStatus(now: now, summary: summary, summaryNewer: summaryNewer)
            let asksUser = status == .idle && lastPlannerAsksQuestion
            let averageContext = recentContextCount > 0 ? recentContextSum / recentContextCount : nil
            let denominator = totalInput + totalCacheRead
            let cache = lastRequestAt.flatMap { at -> ImplicitCache? in
                guard denominator > 0, let lastContext else { return nil }
                return ImplicitCache(
                    lastRequestAt: at, requests: cacheRequests, misses: cacheMisses,
                    missRepaidTokens: missRepaidTokens, lastMissAt: lastMissAt,
                    hitRatio: Double(totalCacheRead) / Double(denominator), recacheTokens: lastContext,
                    compactions: compactions, lastHitRatio: lastHitRatio, lastRequestMissed: lastRequestMissed
                )
            }
            let activity: Date?
            if let lastActivityAt, let summaryUpdatedAt {
                activity = max(lastActivityAt, summaryUpdatedAt)
            } else {
                activity = lastActivityAt ?? summaryUpdatedAt
            }

            return AgyTranscriptFacts(
                model: lastModel,
                status: status,
                lastActivityAt: activity,
                recentCalls: recentCalls,
                // The size before a compaction says nothing about the chat after it.
                lastContext: pendingCompaction ? nil : lastContext,
                averageContext: pendingCompaction ? nil : averageContext,
                cache: cache,
                asksUser: asksUser
            )
        }

        private func resolveStatus(
            now: Date,
            summary: SummaryRunStatus?,
            summaryNewer: Bool
        ) -> GeminiSession.Status {
            if summaryNewer, summary == .running { return .working }
            if lastStepStatus == .running { return .working }
            if lastStepStatus?.isAborted == true { return .idle }
            switch lastStepType {
            case .plannerResponse:
                return lastStepToolCalls > 0 ? .working : .idle
            case .generic:
                return lastPlannerStatus?.isAborted == true ? .idle : .working
            case .userInput:
                // A rejected prompt or quota error leaves USER_INPUT at the tail while SQLite stays IDLE.
                let staleUserInput = lastStepAt.map { now.timeIntervalSince($0) > 600 } ?? false
                if summary == .idle && (summaryNewer || staleUserInput) { return .idle }
                return staleUserInput ? .unknown : .working
            case .systemMessage, .checkpoint, nil:
                return summary == .running ? .working : .idle
            }
        }
    }

    /// Parses the static body of an Antigravity `transcript.jsonl` once for caching.
    public static func parseAgyTranscriptBody(_ text: String) -> ParsedAgyTranscript {
        var parsed = ParsedAgyTranscript.empty
        parsed.append(text)
        return parsed
    }

    /// Extracts model, turn state, recent call burn and implicit cache hit ratio from `transcript.jsonl`.
    public static func parseAgyTranscript(
        _ text: String,
        now: Date,
        window: TimeInterval = 15 * 60,
        summaryStatus: String? = nil,
        summaryUpdatedAt: Date? = nil
    ) -> AgyTranscriptFacts {
        parseAgyTranscriptBody(text).facts(
            now: now,
            window: window,
            summaryStatus: summaryStatus,
            summaryUpdatedAt: summaryUpdatedAt
        )
    }
}

/// Zero-allocation top-level JSON scanner for Antigravity `transcript.jsonl` lines.
/// Skips `content`, `thinking`, and `tool_calls` payloads (~75–95% of bytes) without
/// building Foundation dictionaries/strings, falling back to `JSONSerialization` on unusual forms.
private enum FastAgyLineScanner {
    struct ParsedLine {
        var rawType: String?
        var rawStatus: String?
        var createdAt: String?
        var model: String?
        var inputTokens = 0
        var cacheReadTokens = 0
        var toolCalls = 0
        var contentRange: Range<Int>?
    }

    enum Result {
        case parsed(ParsedLine)
        case invalid
        case fallback
    }

    private enum SkipResult {
        case ok
        case invalid
        case fallback
    }

    private static let maxDepth = 64
    private static let tokenClamp = 1_000_000_000_000

    static func scan(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Result {
        var i = start
        skipWS(buf, &i, end)
        guard i < end else { return .invalid }
        guard buf[i] == 0x7B else { return .invalid } // '{'
        i += 1
        skipWS(buf, &i, end)
        var parsed = ParsedLine()
        if i < end, buf[i] == 0x7D { // '}'
            i += 1
            skipWS(buf, &i, end)
            return i == end ? .parsed(parsed) : .invalid
        }
        while true {
            guard i < end, buf[i] == 0x22 else { return .invalid } // '"'
            guard let (keyRange, keyEscaped) = scanString(buf, &i, end) else { return .invalid }
            if keyEscaped { return .fallback }
            skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return .invalid } // ':'
            i += 1
            skipWS(buf, &i, end)
            guard i < end else { return .invalid }

            let keyStart = keyRange.lowerBound + 1
            let keyLen = keyRange.count - 2
            if equals(buf, keyStart, keyLen, "type") {
                switch readOptionalString(buf, &i, end) {
                case let .value(v): parsed.rawType = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "status") {
                switch readOptionalString(buf, &i, end) {
                case let .value(v): parsed.rawStatus = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "created_at") {
                switch readOptionalString(buf, &i, end) {
                case let .value(v): parsed.createdAt = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "model") {
                switch readOptionalString(buf, &i, end) {
                case let .value(v): parsed.model = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "input_tokens") {
                switch readNonNegInt(buf, &i, end) {
                case let .value(v): parsed.inputTokens = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "cache_read_tokens") {
                switch readNonNegInt(buf, &i, end) {
                case let .value(v): parsed.cacheReadTokens = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "tool_calls") {
                switch readToolCallsCount(buf, &i, end) {
                case let .value(v): parsed.toolCalls = v
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            } else if equals(buf, keyStart, keyLen, "content") {
                if buf[i] == 0x22 { // '"'
                    guard let (valRange, _) = scanString(buf, &i, end) else { return .invalid }
                    parsed.contentRange = valRange.count > 2 ? valRange : nil
                } else {
                    switch skipValue(buf, &i, end, depth: 0) {
                    case .ok: parsed.contentRange = nil
                    case .invalid: return .invalid
                    case .fallback: return .fallback
                    }
                }
            } else {
                switch skipValue(buf, &i, end, depth: 0) {
                case .ok: break
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
            }

            skipWS(buf, &i, end)
            guard i < end else { return .invalid }
            let sep = buf[i]
            if sep == 0x2C { // ','
                i += 1
                skipWS(buf, &i, end)
                continue
            }
            if sep == 0x7D { // '}'
                i += 1
                skipWS(buf, &i, end)
                return i == end ? .parsed(parsed) : .invalid
            }
            return .invalid
        }
    }

    static func decodeJSONString(_ buf: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> String? {
        guard range.count >= 2 else { return nil }
        let innerStart = range.lowerBound + 1
        let innerEnd = range.upperBound - 1
        var hasEscape = false
        for idx in innerStart..<innerEnd where buf[idx] == 0x5C { // '\'
            hasEscape = true
            break
        }
        if !hasEscape {
            return String(decoding: UnsafeBufferPointer(start: buf.baseAddress! + innerStart, count: innerEnd - innerStart), as: UTF8.self)
        }
        let data = Data(bytes: buf.baseAddress! + range.lowerBound, count: range.count)
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? String
    }

    private enum FieldResult<T> {
        case value(T)
        case invalid
        case fallback
    }

    private static func readOptionalString(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> FieldResult<String?> {
        guard i < end else { return .invalid }
        if buf[i] == 0x22 {
            guard let (range, escaped) = scanString(buf, &i, end) else { return .invalid }
            if escaped { return .fallback }
            let start = range.lowerBound + 1
            let len = range.count - 2
            return .value(String(decoding: UnsafeBufferPointer(start: buf.baseAddress! + start, count: len), as: UTF8.self))
        }
        switch skipValue(buf, &i, end, depth: 0) {
        case .ok: return .value(nil)
        case .invalid: return .invalid
        case .fallback: return .fallback
        }
    }

    private static func readNonNegInt(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> FieldResult<Int> {
        guard i < end else { return .invalid }
        let first = buf[i]
        guard first >= 0x30 && first <= 0x39 else { return .fallback }
        var j = i
        if first == 0x30 {
            j += 1
            if j < end {
                let next = buf[j]
                if (next >= 0x30 && next <= 0x39) || next == 0x2E || next == 0x65 || next == 0x45 {
                    return .fallback
                }
            }
            i = j
            return .value(0)
        }
        var value = 0
        while j < end {
            let b = buf[j]
            if b >= 0x30 && b <= 0x39 {
                let digit = Int(b - 0x30)
                if value > (Int.max - digit) / 10 { return .fallback }
                value = value * 10 + digit
                j += 1
            } else if b == 0x2E || b == 0x65 || b == 0x45 { // '.', 'e', 'E'
                return .fallback
            } else {
                break
            }
        }
        i = j
        return .value(min(value, tokenClamp))
    }

    private static func readToolCallsCount(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> FieldResult<Int> {
        guard i < end else { return .invalid }
        if buf[i] != 0x5B { // '['
            switch skipValue(buf, &i, end, depth: 0) {
            case .ok: return .value(0)
            case .invalid: return .invalid
            case .fallback: return .fallback
            }
        }
        i += 1
        skipWS(buf, &i, end)
        if i < end, buf[i] == 0x5D { // ']'
            i += 1
            return .value(0)
        }
        var count = 0
        while true {
            switch skipValue(buf, &i, end, depth: 1) {
            case .ok: count += 1
            case .invalid: return .invalid
            case .fallback: return .fallback
            }
            skipWS(buf, &i, end)
            guard i < end else { return .invalid }
            let sep = buf[i]
            if sep == 0x2C {
                i += 1
                skipWS(buf, &i, end)
                continue
            }
            if sep == 0x5D {
                i += 1
                return .value(count)
            }
            return .invalid
        }
    }

    private static func scanString(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (Range<Int>, Bool)? {
        let start = i
        guard i < end, buf[i] == 0x22 else { return nil }
        i += 1
        var escaped = false
        while i < end {
            let b = buf[i]
            if b == 0x22 {
                i += 1
                return (start..<i, escaped)
            }
            if b == 0x5C {
                escaped = true
                i += 1
                guard i < end else { return nil }
                let esc = buf[i]
                if esc == 0x75 { // 'u'
                    guard i + 4 < end else { return nil }
                    for k in 1...4 {
                        let h = buf[i + k]
                        let isHex = (h >= 0x30 && h <= 0x39) || (h >= 0x41 && h <= 0x46) || (h >= 0x61 && h <= 0x66)
                        guard isHex else { return nil }
                    }
                    i += 5
                } else {
                    switch esc {
                    case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                        i += 1
                    default:
                        return nil
                    }
                }
            } else if b < 0x20 {
                return nil
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func skipValue(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int, depth: Int) -> SkipResult {
        guard depth <= maxDepth else { return .fallback }
        guard i < end else { return .invalid }
        switch buf[i] {
        case 0x22: // '"'
            return scanString(buf, &i, end) != nil ? .ok : .invalid
        case 0x7B: // '{'
            i += 1
            skipWS(buf, &i, end)
            if i < end, buf[i] == 0x7D { i += 1; return .ok }
            while true {
                guard i < end, buf[i] == 0x22, scanString(buf, &i, end) != nil else { return .invalid }
                skipWS(buf, &i, end)
                guard i < end, buf[i] == 0x3A else { return .invalid }
                i += 1
                skipWS(buf, &i, end)
                switch skipValue(buf, &i, end, depth: depth + 1) {
                case .ok: break
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
                skipWS(buf, &i, end)
                guard i < end else { return .invalid }
                if buf[i] == 0x2C { i += 1; skipWS(buf, &i, end); continue }
                if buf[i] == 0x7D { i += 1; return .ok }
                return .invalid
            }
        case 0x5B: // '['
            i += 1
            skipWS(buf, &i, end)
            if i < end, buf[i] == 0x5D { i += 1; return .ok }
            while true {
                switch skipValue(buf, &i, end, depth: depth + 1) {
                case .ok: break
                case .invalid: return .invalid
                case .fallback: return .fallback
                }
                skipWS(buf, &i, end)
                guard i < end else { return .invalid }
                if buf[i] == 0x2C { i += 1; skipWS(buf, &i, end); continue }
                if buf[i] == 0x5D { i += 1; return .ok }
                return .invalid
            }
        case 0x74: // 't' true
            guard i + 4 <= end, buf[i + 1] == 0x72, buf[i + 2] == 0x75, buf[i + 3] == 0x65 else { return .invalid }
            i += 4
            return .ok
        case 0x66: // 'f' false
            guard i + 5 <= end, buf[i + 1] == 0x61, buf[i + 2] == 0x6C, buf[i + 3] == 0x73, buf[i + 4] == 0x65 else { return .invalid }
            i += 5
            return .ok
        case 0x6E: // 'n' null
            guard i + 4 <= end, buf[i + 1] == 0x75, buf[i + 2] == 0x6C, buf[i + 3] == 0x6C else { return .invalid }
            i += 4
            return .ok
        case 0x2D, 0x30...0x39: // '-' or digit
            if buf[i] == 0x2D { i += 1 }
            guard i < end else { return .invalid }
            if buf[i] == 0x30 {
                i += 1
            } else if buf[i] >= 0x31 && buf[i] <= 0x39 {
                while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i += 1 }
            } else {
                return .invalid
            }
            if i < end && buf[i] == 0x2E {
                i += 1
                guard i < end && buf[i] >= 0x30 && buf[i] <= 0x39 else { return .invalid }
                while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i += 1 }
            }
            if i < end && (buf[i] == 0x65 || buf[i] == 0x45) {
                i += 1
                if i < end && (buf[i] == 0x2B || buf[i] == 0x2D) { i += 1 }
                guard i < end && buf[i] >= 0x30 && buf[i] <= 0x39 else { return .invalid }
                while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i += 1 }
            }
            return .ok
        default:
            return .invalid
        }
    }

    private static func skipWS(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) {
        while i < end {
            let b = buf[i]
            if b == 0x20 || b == 0x09 || b == 0x0D || b == 0x0A {
                i += 1
            } else {
                break
            }
        }
    }

    private static func equals(_ buf: UnsafeBufferPointer<UInt8>, _ start: Int, _ len: Int, _ literal: StaticString) -> Bool {
        guard len == literal.utf8CodeUnitCount else { return false }
        let lit = literal.utf8Start
        for k in 0..<len where buf[start + k] != lit[k] {
            return false
        }
        return true
    }
}
