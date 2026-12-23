import Foundation

/// One Gemini / Antigravity quota bar parsed from `agy usage --json`.
/// Only Gemini model buckets are admitted; third-party (Claude/GPT) buckets in Antigravity are excluded.
public struct GeminiUsageRow: Sendable, Equatable {
    public let id: String
    public let label: String
    /// Share of the window already used, 0...1 (matches `ClaudeUsageRow.fraction`).
    public let fraction: Double
    /// Compact label matching Claude's bar detail, e.g. `"76% · resets 3d"`.
    public let detail: String
    /// Percentage of the window already used, 0...100.
    public let utilization: Double
    public let resetsAt: Date?

    public init(
        id: String,
        label: String,
        fraction: Double,
        detail: String,
        utilization: Double,
        resetsAt: Date? = nil
    ) {
        self.id = id
        self.label = label
        self.fraction = fraction
        self.detail = detail
        self.utilization = utilization
        self.resetsAt = resetsAt
    }
}

public enum GeminiUsageState: Sendable, Equatable {
    case available([GeminiUsageRow])
    case notInstalled
    case unavailable(String)

    public var rows: [GeminiUsageRow] {
        switch self {
        case let .available(rows): rows
        case .notInstalled, .unavailable: []
        }
    }

    public var unavailableMessage: String? {
        switch self {
        case .available, .notInstalled: nil
        case let .unavailable(message): message
        }
    }
}

public struct GeminiUsageSnapshot: Sendable, Equatable {
    public let usage: GeminiUsageState
    public let capturedAt: Date

    public init(usage: GeminiUsageState, capturedAt: Date) {
        self.usage = usage
        self.capturedAt = capturedAt
    }

    public static let empty = GeminiUsageSnapshot(usage: .notInstalled, capturedAt: .distantPast)

    /// Keeps the last successful Gemini quota reading across transient fetch errors.
    public func keepingUsage(from previous: GeminiUsageSnapshot?) -> GeminiUsageSnapshot {
        guard case .unavailable = usage, let previous, !previous.usage.rows.isEmpty else { return self }
        return previous
    }
}

public struct GeminiUsageAlert: Sendable, Equatable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

public struct GeminiUsageAlertState: Sendable, Equatable {
    public let initialized: Bool
    public let utilization: [String: Double]

    public init(initialized: Bool = false, utilization: [String: Double] = [:]) {
        self.initialized = initialized
        self.utilization = utilization
    }
}

public struct GeminiUsageAlertDecision: Sendable, Equatable {
    public let state: GeminiUsageAlertState
    public let triggered: [GeminiUsageAlert]
}

public enum GeminiUsageAlerts {
    private static let thresholds = [75.0, 90.0, 100.0]

    public static func evaluate(
        snapshot: GeminiUsageSnapshot,
        previous: GeminiUsageAlertState
    ) -> GeminiUsageAlertDecision {
        var triggered: [GeminiUsageAlert] = []
        let rows = snapshot.usage.rows
        guard !rows.isEmpty else {
            return GeminiUsageAlertDecision(state: previous, triggered: [])
        }

        if previous.initialized {
            for row in rows {
                guard let oldValue = previous.utilization[row.id] else { continue }
                if let crossed = thresholds.last(where: { oldValue < $0 && row.utilization >= $0 }) {
                    triggered.append(GeminiUsageAlert(
                        title: "Vitals · Gemini usage",
                        message: "\(row.label) reached \(Int(crossed))%"
                    ))
                }
            }
        }

        return GeminiUsageAlertDecision(
            state: GeminiUsageAlertState(
                initialized: true,
                utilization: Dictionary(rows.map { ($0.id, $0.utilization) }, uniquingKeysWith: { first, _ in first })
            ),
            triggered: triggered
        )
    }
}

public enum GeminiUsageParser {
    private struct Envelope: Decodable {
        struct Command: Decodable {
            struct DataPayload: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let id: String
                        let name: String?
                        let window: String?
                        let remainingFraction: Double?
                        let resetTime: String?
                    }

                    let name: String
                    let buckets: [Bucket]
                }

                let groups: [Group]
            }

            let name: String?
            let data: DataPayload?
        }

        let status: String?
        let command: Command?
    }

    /// Parses `agy usage --json` output into Gemini-only quota rows ordered 5-hour then Weekly.
    public static func parse(_ data: Data, now: Date) throws -> [GeminiUsageRow] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let envelope = try decoder.decode(Envelope.self, from: data)
        if let status = envelope.status, status.uppercased() != "SUCCESS" {
            return []
        }
        guard let groups = envelope.command?.data?.groups else { return [] }

        var parsed: [(order: Int, row: GeminiUsageRow)] = []
        for group in groups {
            let groupLower = group.name.lowercased()
            // Explicitly exclude Antigravity's third-party Claude & GPT quota group.
            if groupLower.contains("claude") || groupLower.contains("gpt") {
                continue
            }
            let isGeminiGroup = groupLower.hasPrefix("gemini")
            for bucket in group.buckets {
                let idLower = bucket.id.lowercased()
                guard idLower.hasPrefix("gemini-") || (isGeminiGroup && !idLower.hasPrefix("3p-")) else {
                    continue
                }
                guard let remainingRaw = bucket.remainingFraction, remainingRaw.isFinite else {
                    continue
                }
                let remaining = min(max(remainingRaw, 0), 1)
                let used = min(max((1.0 - remaining) * 100.0, 0), 100)
                let fraction = used / 100.0
                let windowLower = (bucket.window ?? "").lowercased()
                let label: String
                let order: Int
                if windowLower == "5h" || idLower.contains("5h") {
                    label = "Gemini · 5-hour"
                    order = 0
                } else if windowLower == "weekly" || idLower.contains("weekly") {
                    label = "Gemini · Weekly"
                    order = 1
                } else {
                    label = "Gemini · \(bucket.name ?? bucket.id)"
                    order = 2
                }

                let reset = bucket.resetTime.flatMap(GeminiSessionParser.parseTimestamp)
                var detail = String(format: "%.0f%%", used)
                if let reset {
                    detail += " · resets \(relativeReset(reset, now: now))"
                }
                parsed.append((
                    order,
                    GeminiUsageRow(
                        id: bucket.id,
                        label: label,
                        fraction: fraction,
                        detail: detail,
                        utilization: used,
                        resetsAt: reset
                    )
                ))
            }
        }
        return parsed.sorted {
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.row.id < $1.row.id
        }.map(\.row)
    }

    private static func relativeReset(_ date: Date, now: Date) -> String {
        let seconds = max(0, date.timeIntervalSince(now))
        if seconds < 3_600 {
            return "\(max(1, Int(ceil(seconds / 60))))m"
        }
        if seconds < 172_800 {
            return "\(max(1, Int(ceil(seconds / 3_600))))h"
        }
        return "\(max(1, Int(ceil(seconds / 86_400))))d"
    }
}
