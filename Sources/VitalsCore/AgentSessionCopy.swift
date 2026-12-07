import Foundation

/// Labeled, unambiguous multi-line plain-text summary of an agent row for clipboard copies and hover tooltips.
public struct AgentSessionCopy: Equatable, Sendable {
    public struct LabeledValue: Equatable, Sendable {
        public let label: String
        public let value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    public var primary: String
    public var isAddress: Bool
    public var harness: String?
    public var originalAddress: String?
    public var earlierNames: [String]
    public var model: String?
    public var hasEffort: Bool
    public var state: String?
    public var pid: Int32?
    public var workspace: String?
    public var conversationId: String?
    public var sessionId: String?
    public var url: String?
    public var titles: [LabeledValue]
    public var contextBurn: String?
    public var autoFixLines: [String]
    public var cacheStats: String?
    public var cacheDetailLines: [String]
    public var cacheHint: String?
    public var transcriptPaths: [String]

    public init(
        primary: String,
        isAddress: Bool,
        harness: String? = nil,
        originalAddress: String? = nil,
        earlierNames: [String] = [],
        model: String? = nil,
        hasEffort: Bool = false,
        state: String? = nil,
        pid: Int32? = nil,
        workspace: String? = nil,
        conversationId: String? = nil,
        sessionId: String? = nil,
        url: String? = nil,
        titles: [LabeledValue] = [],
        contextBurn: String? = nil,
        autoFixLines: [String] = [],
        cacheStats: String? = nil,
        cacheDetailLines: [String] = [],
        cacheHint: String? = nil,
        transcriptPaths: [String] = []
    ) {
        self.primary = primary
        self.isAddress = isAddress
        self.harness = Self.nonEmpty(harness)
        self.originalAddress = Self.nonEmpty(originalAddress)
        self.earlierNames = earlierNames.compactMap(Self.nonEmpty)
        self.model = Self.nonEmpty(model)
        self.hasEffort = hasEffort
        self.state = Self.nonEmpty(state)
        self.pid = pid
        self.workspace = Self.nonEmpty(workspace)
        self.conversationId = Self.nonEmpty(conversationId)
        self.sessionId = Self.nonEmpty(sessionId)
        self.url = Self.nonEmpty(url)
        self.titles = titles.compactMap { entry in
            guard let label = Self.nonEmpty(entry.label), let value = Self.nonEmpty(entry.value) else { return nil }
            return LabeledValue(label: label, value: value)
        }
        self.contextBurn = Self.nonEmpty(contextBurn)
        self.autoFixLines = autoFixLines.compactMap(Self.nonEmpty)
        self.cacheStats = Self.nonEmpty(cacheStats)
        self.cacheDetailLines = cacheDetailLines.compactMap(Self.nonEmpty)
        self.cacheHint = Self.nonEmpty(cacheHint)
        self.transcriptPaths = transcriptPaths.compactMap(Self.nonEmpty)
    }

    /// True when a compact display model label includes a thinking-effort tier (for example `neon xhigh`).
    public static func hasEffort(forDisplayModel model: String) -> Bool {
        let parts = model.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard parts.count >= 2, let last = parts.last else { return false }
        return ["xhigh", "high", "medium", "low"].contains(last)
    }

    public func lines() -> [String] {
        var result: [String] = []
        let subject = isAddress ? "Address" : "Name"
        if let primaryText = Self.nonEmpty(primary) {
            if let harness {
                result.append("\(subject) & harness: \(primaryText) · \(harness)")
            } else {
                result.append("\(subject): \(primaryText)")
            }
        } else if let harness {
            result.append("Harness: \(harness)")
        }

        if let originalAddress {
            result.append("Original address: \(originalAddress)")
        }
        if !earlierNames.isEmpty {
            let label = earlierNames.count == 1 ? "Earlier name" : "Earlier names"
            result.append("\(label): \(earlierNames.joined(separator: ", "))")
        }

        if let model {
            let label = hasEffort ? "Model & effort" : "Model"
            result.append("\(label): \(model)")
        }

        if let state, let pid {
            result.append("State & PID: \(state) · pid \(pid)")
        } else if let state {
            result.append("State: \(state)")
        } else if let pid {
            result.append("PID: \(pid)")
        }

        if let workspace {
            result.append("Workspace: \(workspace)")
        }
        if let conversationId {
            result.append("Conversation: \(conversationId)")
        }
        if let sessionId {
            result.append("Session: \(sessionId)")
        }
        if let url {
            result.append("URL: \(url)")
        }
        for entry in titles where entry.value != primary {
            result.append("\(Self.headerLabel(entry.label)): \(entry.value)")
        }

        if let contextBurn {
            result.append("Context & burn: \(contextBurn)")
        }

        if let first = autoFixLines.first {
            result.append("Auto-fix: \(first)")
            for extra in autoFixLines.dropFirst() {
                result.append("  \(extra)")
            }
        }

        if let cacheStats {
            result.append("Cache stats: \(cacheStats)")
            for detail in cacheDetailLines {
                result.append("  \(detail)")
            }
        } else if let first = cacheDetailLines.first {
            result.append("Cache stats: \(first)")
            for detail in cacheDetailLines.dropFirst() {
                result.append("  \(detail)")
            }
        }
        if let cacheHint {
            result.append("Cache hint: \(cacheHint)")
        }

        if !transcriptPaths.isEmpty {
            result.append("Transcript paths:")
            for pathLine in transcriptPaths {
                result.append("  \(pathLine)")
            }
        }

        return result
    }

    public var text: String {
        lines().joined(separator: "\n")
    }

    /// Joins multiple copied agent blocks with a blank line between entries and a trailing newline.
    public static func joinBlocks(_ blocks: [String]) -> String {
        let nonEmpty = blocks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else { return "" }
        return nonEmpty.joined(separator: "\n\n") + "\n"
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func headerLabel(_ raw: String) -> String {
        guard let first = raw.first else { return raw }
        return String(first).uppercased() + raw.dropFirst()
    }
}
