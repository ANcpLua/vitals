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
            var pendingPlannerText: String?
            var plannerTextUpdated = false
            for slice in text.utf8.split(separator: 10) {
                guard !slice.isEmpty,
                      let object = try? JSONSerialization.jsonObject(with: Data(slice)) as? [String: Any] else {
                    continue
                }
                let rawType = object["type"] as? String
                let stepType = rawType.flatMap(StepType.init(rawValue:))
                let stepStatus = (object["status"] as? String).flatMap(StepStatus.init(rawValue:))
                let toolCalls = (object["tool_calls"] as? [Any])?.count ?? 0
                let createdAt = (object["created_at"] as? String).flatMap(GeminiSessionParser.parseTimestamp)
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
                    let stepModel = (object["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if let stepModel {
                        lastModel = stepModel
                    }
                    lastPlannerStatus = stepStatus
                    if toolCalls > 0 {
                        pendingPlannerText = nil
                        plannerTextUpdated = true
                    } else if let content = object["content"] as? String, !content.isEmpty {
                        pendingPlannerText = content
                        plannerTextUpdated = true
                    }
                    recordPromptUsage(
                        input: TokenFormat.read(object["input_tokens"]),
                        cacheRead: TokenFormat.read(object["cache_read_tokens"]),
                        model: stepModel,
                        createdAt: createdAt
                    )
                case .checkpoint:
                    compactions += 1
                    pendingCompaction = true
                case .userInput:
                    pendingPlannerText = nil
                    plannerTextUpdated = true
                case .generic, .systemMessage, nil:
                    break
                }
            }
            if plannerTextUpdated {
                lastPlannerAsksQuestion = pendingPlannerText.map(GeminiSessionParser.endsOnQuestion) ?? false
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
                lastContext: lastContext,
                averageContext: averageContext,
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
