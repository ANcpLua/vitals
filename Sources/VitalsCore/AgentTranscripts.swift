import Foundation

/// One `.jsonl` transcript file attached to an agent entity.
public struct TranscriptLink: Codable, Equatable, Hashable, Sendable {
    public let sessionId: String
    /// Standardized absolute path to the `.jsonl` file.
    public let path: String
    /// Companion full-output `.jsonl` path when the harness keeps one (for `agy`, `transcript_full.jsonl`).
    public let fullPath: String?
    /// Earliest time Vitals attached this file to the agent entity.
    public let firstSeenAt: Date
    /// Latest modification date seen on disk, if the file existed.
    public let modifiedAt: Date?
    /// Whether `path` existed on disk during the most recent scan.
    public let exists: Bool
    /// Observed title or `/rename` name associated with this file when last active.
    public let knownTitle: String?
    /// True for the entity's currently active transcript.
    public let isCurrent: Bool

    public init(
        sessionId: String,
        path: String,
        fullPath: String? = nil,
        firstSeenAt: Date,
        modifiedAt: Date? = nil,
        exists: Bool = true,
        knownTitle: String? = nil,
        isCurrent: Bool = false
    ) {
        self.sessionId = sessionId
        self.path = URL(fileURLWithPath: path).standardizedFileURL.path
        self.fullPath = fullPath.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed).standardizedFileURL.path
        }
        self.firstSeenAt = AgentTranscriptFormat.wholeSecond(firstSeenAt)
        self.modifiedAt = modifiedAt.map(AgentTranscriptFormat.wholeSecond).map(AgentTranscriptFormat.wholeSecond)
        self.exists = exists
        self.knownTitle = knownTitle.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.isCurrent = isCurrent
    }

    public var fileName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    public var shortFileName: String {
        let name = fileName
        guard name.hasSuffix(".jsonl") else { return name }
        let stem = String(name.dropLast(".jsonl".count))
        if stem.count == 36, stem.contains("-") {
            return String(stem.prefix(8)) + "….jsonl"
        }
        return name
    }

    public func abbreviatedPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        AgentTranscriptFormat.abbreviate(path, homeDirectory: homeDirectory)
    }

    public func abbreviatedFullPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String? {
        fullPath.map { AgentTranscriptFormat.abbreviate($0, homeDirectory: homeDirectory) }
    }
}

/// One subagent transcript attached to a parent agent entity.
public struct SubagentTranscript: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let parentSessionId: String
    /// Standardized absolute path to the subagent's `.jsonl` file.
    public let path: String
    /// Companion full-output `.jsonl` path when present (`agy` `transcript_full.jsonl`).
    public let fullPath: String?
    /// Nesting depth below the top-level agent (`1` for direct subagents).
    public let depth: Int
    /// Optional status label (for example `working` or `idle` for `agy` subagents).
    public let status: String?
    public let modifiedAt: Date?
    public let exists: Bool

    public init(
        id: String,
        label: String,
        parentSessionId: String,
        path: String,
        fullPath: String? = nil,
        depth: Int = 1,
        status: String? = nil,
        modifiedAt: Date? = nil,
        exists: Bool = true
    ) {
        self.id = id
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? id : label
        self.parentSessionId = parentSessionId
        self.path = URL(fileURLWithPath: path).standardizedFileURL.path
        self.fullPath = fullPath.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed).standardizedFileURL.path
        }
        self.depth = max(1, depth)
        self.status = status.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.modifiedAt = modifiedAt.map(AgentTranscriptFormat.wholeSecond)
        self.exists = exists
    }

    public func abbreviatedPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        AgentTranscriptFormat.abbreviate(path, homeDirectory: homeDirectory)
    }

    public func abbreviatedFullPath(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String? {
        fullPath.map { AgentTranscriptFormat.abbreviate($0, homeDirectory: homeDirectory) }
    }
}

/// All `.jsonl` files kept together for one human-visible agent (one terminal process or resumed lineage).
public struct AgentTranscriptGroup: Codable, Equatable, Sendable {
    public let entityKey: String
    /// Main-thread transcripts, current file first followed by earlier files newest-first.
    public let files: [TranscriptLink]
    /// Subagent transcripts across both the current and earlier sessions of this entity, newest-first.
    public let subagents: [SubagentTranscript]
    /// Latest `/rename` (`custom-title`) remembered for this entity across `/compact` and tail truncation.
    public let stickyCustomTitle: String?

    public init(
        entityKey: String,
        files: [TranscriptLink] = [],
        subagents: [SubagentTranscript] = [],
        stickyCustomTitle: String? = nil
    ) {
        self.entityKey = entityKey
        self.files = files
        self.subagents = subagents
        self.stickyCustomTitle = stickyCustomTitle.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    public var isEmpty: Bool { files.isEmpty && subagents.isEmpty }
    public var current: TranscriptLink? { files.first(where: \.isCurrent) ?? files.first }
    public var earlier: [TranscriptLink] {
        guard let active = current?.path else { return files }
        return files.filter { $0.path != active }
    }

    /// Total distinct `.jsonl` files (including companion `transcript_full.jsonl` files and subagents).
    public var totalFileCount: Int { allPaths.count }

    /// Ordered, deduplicated list of absolute `.jsonl` paths owned by this entity.
    public var allPaths: [String] {
        var seen = Set<String>()
        var result: [String] = []
        func append(_ path: String?) {
            guard let path, !path.isEmpty, seen.insert(path).inserted else { return }
            result.append(path)
        }
        for file in files {
            append(file.path)
            append(file.fullPath)
        }
        for subagent in subagents {
            append(subagent.path)
            append(subagent.fullPath)
        }
        return result
    }

    /// Single-line compact label for a session row in the Agents menu.
    public var compactLine: String? {
        guard let current else {
            guard !subagents.isEmpty else { return nil }
            let word = subagents.count == 1 ? "subagent" : "subagents"
            return "jsonl: \(subagents.count) \(word)"
        }
        var name = current.shortFileName
        if current.fullPath != nil { name += " (+full)" }
        if !current.exists { name += " (missing)" }
        var parts = ["jsonl: \(name)"]
        let earlierCount = earlier.count
        if earlierCount > 0 {
            parts.append("+\(earlierCount) earlier")
        }
        if !subagents.isEmpty {
            let word = subagents.count == 1 ? "subagent" : "subagents"
            parts.append("\(subagents.count) \(word)")
        }
        return parts.joined(separator: " · ")
    }

    /// The chat's own log and what of it the agent still has in its context, without earlier logs and subagents.
    public func currentLogLines(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        compaction: LogCompaction? = nil
    ) -> [String] {
        guard let current else { return [] }
        let suffix = current.exists ? "" : " (missing)"
        return ["jsonl: \(current.abbreviatedPath(homeDirectory: homeDirectory))\(suffix)"] + (compaction?.lines.map { "  " + $0 } ?? [])
    }

    /// Plain lines listing full paths for tooltips and clipboard copies.
    public func detailPathLines(
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        maxSubagents: Int? = nil,
        compaction: LogCompaction? = nil
    ) -> [String] {
        var lines = currentLogLines(homeDirectory: homeDirectory, compaction: compaction)
        if let full = current?.abbreviatedFullPath(homeDirectory: homeDirectory) {
            lines.append("jsonl full: \(full)")
        }
        for old in earlier {
            let suffix = old.exists ? "" : " (missing)"
            lines.append("earlier jsonl: \(old.abbreviatedPath(homeDirectory: homeDirectory))\(suffix)")
            if let full = old.abbreviatedFullPath(homeDirectory: homeDirectory) {
                lines.append("earlier jsonl full: \(full)")
            }
        }
        let shown = maxSubagents.map { Array(subagents.prefix($0)) } ?? subagents
        // A chat with 150 subagents has them in one or two folders: named once, the text is half as long.
        func folder(_ sub: SubagentTranscript) -> String { (sub.path as NSString).deletingLastPathComponent }
        let folders = Dictionary(grouping: shown, by: folder)
        var named = Set<String>()
        for first in shown where named.insert(folder(first)).inserted {
            let together = folders[folder(first)] ?? []
            let isShared = together.count > 1
            if isShared {
                lines.append("\(together.count) subagents in \(AgentTranscriptFormat.abbreviate(folder(first), homeDirectory: homeDirectory)):")
            }
            for sub in together {
                let indent = String(repeating: "  ", count: min(max(sub.depth - 1, 0), 4) + (isShared ? 1 : 0))
                let suffix = sub.exists ? "" : " (missing)"
                let state = sub.status.map { " (\($0))" } ?? ""
                let file = isShared ? (sub.path as NSString).lastPathComponent : sub.abbreviatedPath(homeDirectory: homeDirectory)
                lines.append("\(indent)↳ \(sub.label)\(state): \(file)\(suffix)")
                if let full = sub.abbreviatedFullPath(homeDirectory: homeDirectory) {
                    lines.append("\(indent)  full: \(full)")
                }
            }
        }
        if let maxSubagents, subagents.count > maxSubagents {
            lines.append("↳ +\(subagents.count - maxSubagents) more in Transcripts submenu")
        }
        return lines
    }
}

public enum AgentTranscriptFormat {
    public static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    public static func abbreviate(
        _ path: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        if path == homeDirectory { return "~" }
        if path.hasPrefix(homeDirectory + "/") {
            return "~" + path.dropFirst(homeDirectory.count)
        }
        return path
    }

    /// Stable process token rounding `processStartedAt` to whole seconds to match `sessions/<pid>.json`.
    /// Tolerance matching (<= 2 s) prevents jitter between `ps -o lstart` and `proc_bsdinfo`.
    public static func processIdentity(harness: String, pid: Int32, startedAt: Date) -> String {
        "\(harness):pid:\(pid)@\(Int64(startedAt.timeIntervalSince1970.rounded()))"
    }
}

/// One live observation fed into ``TranscriptEntityLedger``.
public struct AgentTranscriptObservation: Equatable, Sendable {
    public let harness: String
    public let pid: Int32?
    public let processStartedAt: Date?
    public let hostSessionId: String?
    public let sessionId: String
    public let currentFile: TranscriptLink?
    /// Ancestor sessions recovered from transcript lineage (for example Claude `derived-from` with `via: "fork"`).
    public let ancestorFiles: [TranscriptLink]
    /// All currently observed subagent transcripts for this session (and any known earlier session IDs).
    public let subagents: [SubagentTranscript]
    public let customTitle: String?
    public let observedAt: Date
    /// The process has other chats too, as the shared `agy` server does, so it says nothing about which files
    /// belong together. Then `pid` and `processStartedAt` are nil.
    public let sharesProcess: Bool

    public init(
        harness: String,
        pid: Int32? = nil,
        processStartedAt: Date? = nil,
        hostSessionId: String? = nil,
        sessionId: String,
        currentFile: TranscriptLink? = nil,
        ancestorFiles: [TranscriptLink] = [],
        subagents: [SubagentTranscript] = [],
        customTitle: String? = nil,
        observedAt: Date,
        sharesProcess: Bool = false
    ) {
        self.harness = harness.lowercased()
        self.sharesProcess = sharesProcess
        self.pid = sharesProcess ? nil : pid
        self.processStartedAt = sharesProcess ? nil : processStartedAt
        self.hostSessionId = hostSessionId.flatMap { $0.isEmpty ? nil : $0 }
        self.sessionId = sessionId
        self.currentFile = currentFile
        self.ancestorFiles = ancestorFiles
        self.subagents = subagents
        self.customTitle = customTitle.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.observedAt = observedAt
    }

    /// One `agy` chat. On the shared server its conversation alone says what belongs to it.
    public init(agy session: GeminiSession, currentFile: TranscriptLink?, observedAt: Date) {
        self.init(
            harness: "agy",
            pid: session.pid,
            processStartedAt: session.processStartedAt,
            sessionId: session.sessionId,
            currentFile: currentFile,
            subagents: session.subagents,
            customTitle: session.title,
            observedAt: observedAt,
            sharesProcess: session.isSharedServer
        )
    }
}

/// Pure, serializable ledger keeping all `.jsonl` files of each terminal agent entity together
/// across `/compact`, `/clear`, `/rename`, `/resume`, `/fork`, and Vitals restarts.
public struct TranscriptEntityLedger: Codable, Equatable, Sendable {
    public struct ProcessStamp: Codable, Equatable, Hashable, Sendable {
        public let pid: Int32
        public let startedAtEpoch: Int64

        public init(pid: Int32, startedAt: Date) {
            self.pid = pid
            self.startedAtEpoch = Int64(startedAt.timeIntervalSince1970.rounded())
        }

        func matches(pid: Int32, startedAt: Date) -> Bool {
            self.pid == pid && abs(Double(startedAtEpoch) - startedAt.timeIntervalSince1970) <= 2.5
        }
    }

    public struct Entity: Codable, Equatable, Sendable {
        public let id: String
        public let harness: String
        public var processes: [ProcessStamp]
        public var hostSessionIds: [String]
        public var sessionIds: [String]
        public var currentSessionId: String
        public var currentPath: String?
        public var files: [TranscriptLink]
        public var subagents: [SubagentTranscript]
        public var stickyCustomTitle: String?
        public var lastSeenAt: Date

        public init(
            id: String,
            harness: String,
            processes: [ProcessStamp] = [],
            hostSessionIds: [String] = [],
            sessionIds: [String] = [],
            currentSessionId: String,
            currentPath: String? = nil,
            files: [TranscriptLink] = [],
            subagents: [SubagentTranscript] = [],
            stickyCustomTitle: String? = nil,
            lastSeenAt: Date
        ) {
            self.id = id
            self.harness = harness
            self.processes = processes
            self.hostSessionIds = hostSessionIds
            self.sessionIds = sessionIds
            self.currentSessionId = currentSessionId
            self.currentPath = currentPath
            self.files = files
            self.subagents = subagents
            self.stickyCustomTitle = stickyCustomTitle
            self.lastSeenAt = AgentTranscriptFormat.wholeSecond(lastSeenAt)
        }
    }

    public static let currentFormatVersion = 1
    public static let retentionSeconds: TimeInterval = 30 * 86_400

    public var formatVersion: Int
    public var entities: [Entity]

    public init(formatVersion: Int = Self.currentFormatVersion, entities: [Entity] = []) {
        self.formatVersion = formatVersion
        self.entities = entities
    }

    /// Returns every known session ID already attached to the matching entity so callers
    /// can also enumerate subagent `.jsonl` files under earlier sessions in the same terminal.
    public func knownSessionIds(
        harness: String,
        pid: Int32?,
        processStartedAt: Date?,
        hostSessionId: String?,
        sessionId: String
    ) -> [String] {
        let lowerHarness = harness.lowercased()
        let lowerSession = sessionId.lowercased()
        var collected: [String] = []
        var seen = Set<String>()
        func add(_ id: String) {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return }
            collected.append(trimmed)
        }
        add(sessionId)
        for entity in entities where entity.harness == lowerHarness {
            let pidMatch = pid.flatMap { p in processStartedAt.map { s in entity.processes.contains { $0.matches(pid: p, startedAt: s) } } } ?? false
            let hostMatch = hostSessionId.map { !$0.isEmpty && entity.hostSessionIds.contains($0) } ?? false
            let sessionMatch = !lowerSession.isEmpty && entity.sessionIds.contains { $0.lowercased() == lowerSession }
            if pidMatch || hostMatch || sessionMatch {
                for existing in entity.sessionIds { add(existing) }
            }
        }
        return collected
    }

    /// Records a live agent observation, merging any matching entities (same live process,
    /// same desktop `hostSessionId`, same `sessionId`, or explicit fork ancestor) without dropping
    /// any previously tracked `.jsonl` file.
    @discardableResult
    public mutating func record(
        _ observation: AgentTranscriptObservation,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> AgentTranscriptGroup {
        let normalizedSession = observation.sessionId.lowercased()
        let ancestorSessionIds = Set(observation.ancestorFiles.map { $0.sessionId.lowercased() }.filter { !$0.isEmpty })
        if observation.sharesProcess { separate(observation) }

        var matchIndices: [Int] = []
        for (index, entity) in entities.enumerated() where entity.harness == observation.harness {
            let pidMatch: Bool
            if let pid = observation.pid, let started = observation.processStartedAt {
                pidMatch = entity.processes.contains { $0.matches(pid: pid, startedAt: started) }
            } else {
                pidMatch = false
            }
            let hostMatch = observation.hostSessionId.map { entity.hostSessionIds.contains($0) } ?? false
            let sessionMatch = !normalizedSession.isEmpty
                && entity.sessionIds.contains { $0.lowercased() == normalizedSession }
            let ancestorMatch = !ancestorSessionIds.isEmpty
                && entity.sessionIds.contains { ancestorSessionIds.contains($0.lowercased()) }
            if pidMatch || hostMatch || sessionMatch || ancestorMatch {
                matchIndices.append(index)
            }
        }

        let targetIndex: Int
        if let first = matchIndices.first {
            targetIndex = first
            for extra in matchIndices.dropFirst().reversed() {
                let merged = entities.remove(at: extra)
                merge(merged, into: &entities[targetIndex])
            }
        } else {
            let key: String
            if let pid = observation.pid, let started = observation.processStartedAt {
                key = AgentTranscriptFormat.processIdentity(harness: observation.harness, pid: pid, startedAt: started)
            } else if let host = observation.hostSessionId {
                key = "\(observation.harness):host:\(host)"
            } else {
                key = "\(observation.harness):session:\(normalizedSession)"
            }
            entities.append(Entity(
                id: key,
                harness: observation.harness,
                currentSessionId: observation.sessionId,
                lastSeenAt: observation.observedAt
            ))
            targetIndex = entities.count - 1
        }

        var entity = entities[targetIndex]
        let snapshotBefore = entity
        let observedSecond = AgentTranscriptFormat.wholeSecond(observation.observedAt)
        if let pid = observation.pid, let started = observation.processStartedAt,
           !entity.processes.contains(where: { $0.matches(pid: pid, startedAt: started) }) {
            entity.processes.append(ProcessStamp(pid: pid, startedAt: started))
        }
        if let host = observation.hostSessionId, !entity.hostSessionIds.contains(host) {
            entity.hostSessionIds.append(host)
        }
        appendUniqueSessionId(observation.sessionId, to: &entity.sessionIds)
        for ancestor in observation.ancestorFiles {
            appendUniqueSessionId(ancestor.sessionId, to: &entity.sessionIds)
            upsertFile(ancestor, into: &entity.files, markCurrent: false)
        }
        if let currentFile = observation.currentFile {
            upsertFile(currentFile, into: &entity.files, markCurrent: true)
            entity.currentPath = currentFile.path
        }
        for subagent in observation.subagents {
            appendUniqueSessionId(subagent.parentSessionId, to: &entity.sessionIds)
            upsertSubagent(subagent, into: &entity.subagents)
        }
        if let customTitle = observation.customTitle {
            entity.stickyCustomTitle = customTitle
        }
        entity.currentSessionId = observation.sessionId

        // Refresh `exists` flags on older remembered files without deleting their entries.
        let activePath = observation.currentFile?.path ?? entity.currentPath
        entity.files = entity.files.map { file in
            let present = (file.path == observation.currentFile?.path)
                ? (observation.currentFile?.exists ?? file.exists)
                : fileExists(file.path)
            let fullPresent = file.fullPath.flatMap { fileExists($0) ? $0 : nil } ?? (file.path == observation.currentFile?.path ? observation.currentFile?.fullPath : nil)
            return TranscriptLink(
                sessionId: file.sessionId,
                path: file.path,
                fullPath: fullPresent ?? file.fullPath,
                firstSeenAt: file.firstSeenAt,
                modifiedAt: file.modifiedAt,
                exists: present,
                knownTitle: file.knownTitle,
                isCurrent: file.path == activePath
            )
        }
        let observedSubPaths = Set(observation.subagents.map(\.path))
        entity.subagents = entity.subagents.map { sub in
            if observedSubPaths.contains(sub.path) { return sub }
            return SubagentTranscript(
                id: sub.id,
                label: sub.label,
                parentSessionId: sub.parentSessionId,
                path: sub.path,
                fullPath: sub.fullPath,
                depth: sub.depth,
                status: nil,
                modifiedAt: sub.modifiedAt,
                exists: fileExists(sub.path)
            )
        }

        // Order: current first, then earlier files newest-first (by modifiedAt, then firstSeenAt, then path).
        entity.files.sort { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            let lDate = lhs.modifiedAt ?? lhs.firstSeenAt
            let rDate = rhs.modifiedAt ?? rhs.firstSeenAt
            if lDate != rDate { return lDate > rDate }
            if lhs.firstSeenAt != rhs.firstSeenAt { return lhs.firstSeenAt > rhs.firstSeenAt }
            return lhs.path < rhs.path
        }
        entity.subagents.sort { lhs, rhs in
            let lActive = lhs.status == "working"
            let rActive = rhs.status == "working"
            if lActive != rActive { return lActive }
            let lDate = lhs.modifiedAt ?? .distantPast
            let rDate = rhs.modifiedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
            return lhs.path < rhs.path
        }
        // Only advance lastSeenAt on structural edits or every 5 minutes so idle scans skip disk writes.
        if entity != snapshotBefore || observedSecond.timeIntervalSince(entity.lastSeenAt) >= 300 {
            entity.lastSeenAt = max(entity.lastSeenAt, observedSecond)
        }

        entities[targetIndex] = entity
        return AgentTranscriptGroup(
            entityKey: entity.id,
            files: entity.files,
            subagents: entity.subagents,
            stickyCustomTitle: entity.stickyCustomTitle
        )
    }

    /// Whether nothing was added, renamed or dropped since `earlier`: only times, the order of files
    /// and what a subagent does right now may differ. Files are only ever added to an entity.
    public func recordsTheSame(as earlier: Self) -> Bool {
        formatVersion == earlier.formatVersion && entities.count == earlier.entities.count
            && zip(entities, earlier.entities).allSatisfy { now, before in
                now.id == before.id && now.processes == before.processes && now.hostSessionIds == before.hostSessionIds
                    && now.sessionIds == before.sessionIds && now.currentSessionId == before.currentSessionId
                    && now.currentPath == before.currentPath && now.stickyCustomTitle == before.stickyCustomTitle
                    && now.files.count == before.files.count && now.subagents.count == before.subagents.count
            }
    }

    /// Removes retired entities only after `retention` passes AND every tracked `.jsonl` file is gone.
    public mutating func prune(
        now: Date,
        retention: TimeInterval = Self.retentionSeconds,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        entities.removeAll { entity in
            guard now.timeIntervalSince(entity.lastSeenAt) > retention else { return false }
            let anyMain = entity.files.contains { fileExists($0.path) }
            let anySub = entity.subagents.contains { fileExists($0.path) }
            return !anyMain && !anySub
        }
    }

    /// Until 2026-12-27 all chats of a shared server were one entity. Moves what belongs to the observed chat into
    /// an entity of its own. The rest stays where it is, so no file is lost.
    private mutating func separate(_ observation: AgentTranscriptObservation) {
        let session = observation.sessionId.lowercased()
        guard !session.isEmpty else { return }
        for index in entities.indices where entities[index].harness == observation.harness
            && entities[index].sessionIds.contains(where: { $0.lowercased() == session })
            && entities[index].files.contains(where: { $0.sessionId.lowercased() != session }) {
            var rest = entities[index]
            var family: Set<String> = [session]
            var own: [SubagentTranscript] = []
            let observed = Set(observation.subagents.map(\.path))
            while true {
                let next = rest.subagents.filter { observed.contains($0.path) || family.contains($0.parentSessionId.lowercased()) }
                if next.isEmpty { break }
                own += next
                family.formUnion(next.map { $0.id.lowercased() })
                rest.subagents.removeAll { next.contains($0) }
            }
            let files = rest.files.filter { $0.sessionId.lowercased() == session }
            let ids = rest.sessionIds.filter { family.contains($0.lowercased()) }
            rest.files.removeAll { $0.sessionId.lowercased() == session }
            rest.sessionIds.removeAll { family.contains($0.lowercased()) }
            // The title was that of the chat seen last, which can be any of them.
            rest.stickyCustomTitle = rest.files.first?.knownTitle
            if rest.currentSessionId.lowercased() == session, let first = rest.files.first {
                rest.currentSessionId = first.sessionId
                rest.currentPath = first.path
            }
            entities[index] = rest
            entities.append(Entity(
                id: "\(observation.harness):session:\(session)",
                harness: observation.harness,
                sessionIds: ids,
                currentSessionId: observation.sessionId,
                currentPath: files.first?.path,
                files: files,
                subagents: own,
                stickyCustomTitle: files.first?.knownTitle,
                lastSeenAt: rest.lastSeenAt
            ))
        }
    }

    private func merge(_ source: Entity, into target: inout Entity) {
        for proc in source.processes {
            if !target.processes.contains(where: { $0.pid == proc.pid && abs($0.startedAtEpoch - proc.startedAtEpoch) <= 2 }) {
                target.processes.append(proc)
            }
        }
        for host in source.hostSessionIds where !target.hostSessionIds.contains(host) {
            target.hostSessionIds.append(host)
        }
        for sid in source.sessionIds {
            appendUniqueSessionId(sid, to: &target.sessionIds)
        }
        for file in source.files {
            upsertFile(file, into: &target.files, markCurrent: false)
        }
        for sub in source.subagents {
            upsertSubagent(sub, into: &target.subagents)
        }
        if target.stickyCustomTitle == nil {
            target.stickyCustomTitle = source.stickyCustomTitle
        }
        target.lastSeenAt = max(target.lastSeenAt, source.lastSeenAt)
    }

    private func appendUniqueSessionId(_ id: String, to list: inout [String]) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !list.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        list.append(trimmed)
    }

    private func upsertFile(_ incoming: TranscriptLink, into list: inout [TranscriptLink], markCurrent: Bool) {
        if let idx = list.firstIndex(where: { $0.path == incoming.path }) {
            let old = list[idx]
            list[idx] = TranscriptLink(
                sessionId: incoming.sessionId.isEmpty ? old.sessionId : incoming.sessionId,
                path: old.path,
                fullPath: incoming.fullPath ?? old.fullPath,
                firstSeenAt: min(old.firstSeenAt, incoming.firstSeenAt),
                modifiedAt: incoming.modifiedAt ?? old.modifiedAt,
                exists: incoming.exists,
                knownTitle: incoming.knownTitle ?? old.knownTitle,
                isCurrent: markCurrent || old.isCurrent
            )
        } else {
            list.append(TranscriptLink(
                sessionId: incoming.sessionId,
                path: incoming.path,
                fullPath: incoming.fullPath,
                firstSeenAt: incoming.firstSeenAt,
                modifiedAt: incoming.modifiedAt,
                exists: incoming.exists,
                knownTitle: incoming.knownTitle,
                isCurrent: markCurrent
            ))
        }
    }

    private func upsertSubagent(_ incoming: SubagentTranscript, into list: inout [SubagentTranscript]) {
        if let idx = list.firstIndex(where: { $0.path == incoming.path }) {
            let old = list[idx]
            let betterLabel = incoming.label == incoming.id && old.label != old.id ? old.label : incoming.label
            list[idx] = SubagentTranscript(
                id: old.id,
                label: betterLabel,
                parentSessionId: incoming.parentSessionId.isEmpty ? old.parentSessionId : incoming.parentSessionId,
                path: old.path,
                fullPath: incoming.fullPath ?? old.fullPath,
                depth: min(old.depth, incoming.depth),
                status: incoming.status,
                modifiedAt: incoming.modifiedAt ?? old.modifiedAt,
                exists: incoming.exists
            )
        } else {
            list.append(incoming)
        }
    }
}
