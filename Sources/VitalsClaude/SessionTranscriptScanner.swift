import Darwin
import Foundation
import os
import VitalsCore

public struct SessionTranscriptSnapshot: Sendable {
    public let burns: [SessionBurn]
    public let caches: [Int32: SessionCache]
    public let autoFix: [Int32: AutoFixSession]
    /// Per-PID raw transcript observations for recording into ``TranscriptEntityLedger``.
    public let observations: [Int32: AgentTranscriptObservation]
    fileprivate let windows: [Int32: BurnWindow]

    /// Reproject only windowed request counters. No paths or transcript text are read.
    public func burns(at now: Date, stickyCustomTitles: [Int32: String] = [:]) -> [Int32: SessionBurn] {
        var result: [Int32: SessionBurn] = [:]
        for burn in burns {
            let projected = windows[burn.pid]?.project(burn, now: now) ?? burn
            if projected.customTitle == nil, let sticky = stickyCustomTitles[burn.pid], !sticky.isEmpty {
                result[burn.pid] = SessionBurn(
                    pid: projected.pid, name: projected.name, cwd: projected.cwd,
                    counts: projected.counts, minutes: projected.minutes,
                    lastContext: projected.lastContext, title: projected.title,
                    customTitle: sticky, asksUser: projected.asksUser
                )
            } else {
                result[burn.pid] = projected
            }
        }
        return result
    }
}

/// Parses Claude Code's `derived-from` header lines (`{"type":"derived-from","sessions":[...]}`).
/// Only continuation relations (`fork`, `compact`, `clear`, `resume`) attach an ancestor transcript
/// to the same human-visible agent lineage; one-shot `subprocess` / `launch` invocations stay separate.
public enum ClaudeTranscriptLineage {
    private static let continuationVias: Set<String> = ["fork", "compact", "clear", "resume"]
    private static let maxHeaderBytes = 32_768

    public static func ancestorSessionIDs(inHeader text: String, excluding currentSessionId: String) -> [String] {
        let excluded = currentSessionId.lowercased()
        var result: [String] = []
        var seen = Set<String>()
        for line in text.utf8.split(separator: 10) {
            let data = Data(line)
            guard data.range(of: Data("\"derived-from\"".utf8)) != nil,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["type"] as? String == "derived-from",
                  let entries = object["sessions"] as? [[String: Any]] else { continue }
            for entry in entries {
                guard let via = (entry["via"] as? String)?.lowercased(),
                      continuationVias.contains(via),
                      let id = entry["id"] as? String else { continue }
                let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                guard !trimmed.isEmpty, lower != excluded, seen.insert(lower).inserted else { continue }
                result.append(trimmed)
            }
        }
        return result
    }

    static func readHeader(of url: URL, maxBytes: Int = maxHeaderBytes) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        if data.count == maxBytes, let lastNewline = data.lastIndex(of: 10) {
            return String(decoding: data[..<lastNewline], as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Resolves `<projects>/<slug(cwd)>/<sessionId>.jsonl`, falling back to any sibling project folder
    /// containing `<sessionId>.jsonl` when symlinks or `cd` shifted the slug.
    public static func resolveTranscriptURL(sessionId: String, cwd: String, home: ClaudeHome) -> URL {
        let projectsRoot = home.root.appendingPathComponent("projects", isDirectory: true)
        let preferred = projectsRoot
            .appendingPathComponent(ClaudeTranscripts.slug(cwd), isDirectory: true)
            .appendingPathComponent("\(sessionId).jsonl")
        let fm = FileManager.default
        if fm.fileExists(atPath: preferred.path) { return preferred }
        if let dirs = try? fm.contentsOfDirectory(
            at: projectsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let candidate = dir.appendingPathComponent("\(sessionId).jsonl")
                if fm.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return preferred
    }
}

/// One reader for the monitor's lifetime. Quiet transcripts keep their parsed facts while the
/// burn window and cache expiry continue to advance. Closed sessions release their entries.
public final class SessionTranscriptScanner: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Bytes read from transcripts so far, for the checks.
    package static let bytesRead = OSAllocatedUnfairLock(initialState: 0)

    public init() {}

    /// Drops cached transcript tails and prompt-cache facts once no UI surface is open.
    public func clearCache() {
        state.withLock { $0 = State() }
    }

    public func scan(
        _ sessions: [ClaudeSession],
        autoFix: [Int32: AutoFixSession],
        home: ClaudeHome,
        now: Date,
        earlierSessionIds: [Int32: [String]] = [:]
    ) -> SessionTranscriptSnapshot {
        let settings = try? Data(contentsOf: home.settingsURL)
        let ttl = CacheTTLConfig.parse(settings: settings, environment: ProcessInfo.processInfo.environment)
        let agentsFiles = PromptCacheScanner.agentsFilesLoaded(settings: settings)
        return state.withLock { state in
            var current = State()
            var burns: [SessionBurn] = []
            var windows: [Int32: BurnWindow] = [:]
            var caches: [Int32: SessionCache] = [:]
            var observations: [Int32: AgentTranscriptObservation] = [:]
            var fixes = autoFix
            let subagentCutoff = now.addingTimeInterval(-max(ClaudeBurn.window, PromptCacheScanner.subagentWindow))
            for session in sessions {
                let extra = earlierSessionIds[session.pid] ?? []
                let files = current.load(
                    session, home: home, previous: state, subagentCutoff: subagentCutoff, extraSessionIds: extra
                )
                windows[session.pid] = BurnWindow(files: files, now: now)
                let burn = files.burn(for: session, now: now, window: ClaudeBurn.window)
                burns.append(burn)
                caches[session.pid] = files.cache(for: session, home: home, agentsFiles: agentsFiles, now: now) { file, subagent in
                    let configured = subagent ? ttl.subagent : ttl.main
                    return current.promptCache(for: file, subagent: subagent, configured: configured, previous: state)
                }
                observations[session.pid] = files.observation(for: session, burn: burn, now: now)
                if let fix = autoFix[session.pid] {
                    let url = files.project.appendingPathComponent("\(fix.cliSessionId ?? session.sessionId).jsonl")
                    var reader = current.events[url] ?? state.events[url] ?? AutoFixEventReader()
                    fixes[session.pid]?.activity = reader.last(at: url)
                    current.events[url] = reader
                }
            }
            state = current
            return SessionTranscriptSnapshot(
                burns: burns, caches: caches, autoFix: fixes, observations: observations, windows: windows
            )
        }
    }

    /// The burn CLI only needs the current window and the main transcript's facts.
    static func burn(for session: ClaudeSession, home: ClaudeHome, now: Date, window: TimeInterval) -> SessionBurn {
        var state = State()
        let subagentCutoff = now.addingTimeInterval(-max(window, PromptCacheScanner.subagentWindow))
        return state.load(session, home: home, previous: State(), subagentCutoff: subagentCutoff)
            .burn(for: session, now: now, window: window)
    }

    private struct CachedAncestors: Sendable {
        let revision: TranscriptRevision
        let sessionIds: [String]
    }

    private struct State: Sendable {
        var tails: [URL: TranscriptFile] = [:]
        var caches: [URL: CachedPromptCache] = [:]
        var events: [URL: AutoFixEventReader] = [:]
        var ancestors: [URL: CachedAncestors] = [:]

        mutating func load(
            _ session: ClaudeSession,
            home: ClaudeHome,
            previous: State,
            subagentCutoff: Date,
            extraSessionIds: [String] = []
        ) -> SessionFiles {
            let mainURL = ClaudeTranscriptLineage.resolveTranscriptURL(
                sessionId: session.sessionId, cwd: session.cwd, home: home
            )
            let project = mainURL.deletingLastPathComponent()
            let nested = project.appendingPathComponent(session.sessionId, isDirectory: true)
            let mainFile = file(at: mainURL, includesFacts: true, previous: previous)
            var children: [(file: TranscriptFile, directSubagent: Bool, depth: Int)] = []
            var staleChildren: [ChildMetadata] = []
            if let files = FileManager.default.enumerator(
                at: nested, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in files where url.pathExtension == "jsonl" {
                    guard let rev = TranscriptRevision(url) else { continue }
                    let direct = files.level == 2 && url.deletingLastPathComponent().lastPathComponent == "subagents"
                    let inferredDepth = max(1, (files.level - 1) / 2 + (direct ? 0 : 1))
                    let depth = direct ? 1 : inferredDepth
                    // Subagent files older than both the burn and cache windows cannot contribute
                    // recent calls or warm subagent caches; keep stat metadata for the transcript
                    // list without reading up to 1 MiB of historical JSONL per file.
                    if rev.modified < subagentCutoff {
                        staleChildren.append(ChildMetadata(url: url, modified: rev.modified, depth: depth))
                    } else if let child = file(at: url, revision: rev, includesFacts: false, previous: previous) {
                        children.append((child, direct, depth))
                    }
                }
            }

            // Walk `derived-from` continuation links (e.g. `fork`), up to depth 8.
            var ancestorLinks: [TranscriptLink] = []
            var visited = Set([session.sessionId.lowercased()])
            var queue: [(id: String, url: URL, rev: TranscriptRevision)] = []
            if let mainFile {
                queue.append((session.sessionId, mainFile.url, mainFile.revision))
            }
            var hops = 0
            while !queue.isEmpty, hops < 8 {
                let current = queue.removeFirst()
                hops += 1
                let parents = ancestorIDs(for: current.url, sessionId: current.id, revision: current.rev, previous: previous)
                for parentId in parents where visited.insert(parentId.lowercased()).inserted {
                    let parentURL = ClaudeTranscriptLineage.resolveTranscriptURL(
                        sessionId: parentId, cwd: session.cwd, home: home
                    )
                    let rev = TranscriptRevision(parentURL)
                    ancestorLinks.append(TranscriptLink(
                        sessionId: parentId,
                        path: parentURL.path,
                        firstSeenAt: rev?.modified ?? session.startedAt,
                        modifiedAt: rev?.modified,
                        exists: rev != nil,
                        isCurrent: false
                    ))
                    if let rev {
                        queue.append((parentId, parentURL, rev))
                    }
                }
            }

            // Collect subagent transcripts from all earlier/ancestor sessions in this entity without re-reading their tails.
            var extraSubagents: [SubagentTranscript] = []
            var inspectedSessions = Set([session.sessionId.lowercased()])
            let allEarlier = extraSessionIds + ancestorLinks.map(\.sessionId)
            for sid in allEarlier {
                let lower = sid.lowercased()
                guard !lower.isEmpty, inspectedSessions.insert(lower).inserted else { continue }
                let sidURL = ClaudeTranscriptLineage.resolveTranscriptURL(sessionId: sid, cwd: session.cwd, home: home)
                let sidNested = sidURL.deletingLastPathComponent().appendingPathComponent(sid, isDirectory: true)
                if let files = FileManager.default.enumerator(
                    at: sidNested, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                ) {
                    for case let url as URL in files where url.pathExtension == "jsonl" {
                        guard let rev = TranscriptRevision(url) else { continue }
                        let id = url.deletingPathExtension().lastPathComponent
                        let meta = url.deletingPathExtension().appendingPathExtension("meta.json")
                        let info = PromptCacheScanner.metaInfo(meta: meta, id: id)
                        let direct = files.level == 2 && url.deletingLastPathComponent().lastPathComponent == "subagents"
                        let depth = info.depth ?? (direct ? 1 : max(2, files.level - 1))
                        extraSubagents.append(SubagentTranscript(
                            id: id,
                            label: info.label,
                            parentSessionId: sid,
                            path: url.path,
                            depth: depth,
                            modifiedAt: rev.modified,
                            exists: true
                        ))
                    }
                }
            }

            return SessionFiles(
                project: project,
                mainURL: mainURL,
                main: mainFile,
                children: children,
                staleChildren: staleChildren,
                ancestors: ancestorLinks,
                extraSubagents: extraSubagents
            )
        }

        private mutating func ancestorIDs(
            for url: URL, sessionId: String, revision: TranscriptRevision, previous: State
        ) -> [String] {
            if let cached = ancestors[url] ?? previous.ancestors[url],
               cached.revision.device == revision.device,
               cached.revision.inode == revision.inode {
                // `derived-from` is written at the head of a transcript when created; keep cached per inode.
                ancestors[url] = cached
                return cached.sessionIds
            }
            let header = ClaudeTranscriptLineage.readHeader(of: url) ?? ""
            let ids = ClaudeTranscriptLineage.ancestorSessionIDs(inHeader: header, excluding: sessionId)
            ancestors[url] = CachedAncestors(revision: revision, sessionIds: ids)
            return ids
        }

        private mutating func file(
            at url: URL, revision knownRevision: TranscriptRevision? = nil, includesFacts: Bool, previous: State
        ) -> TranscriptFile? {
            guard let revision = knownRevision ?? TranscriptRevision(url) else { return nil }
            let existing = tails[url] ?? previous.tails[url]
            if let existing, existing.revision == revision {
                tails[url] = existing
                return existing
            }
            guard let file = TranscriptFile(url: url, revision: revision, includesFacts: includesFacts, continuing: existing) else { return nil }
            tails[url] = file
            return file
        }

        mutating func promptCache(
            for file: TranscriptFile, subagent: Bool, configured: TimeInterval?, previous: State
        ) -> PromptCache? {
            if let cached = caches[file.url] ?? previous.caches[file.url], cached.revision == file.revision,
               cached.configured == configured {
                caches[file.url] = cached
                return cached.value
            }
            let value = PromptCacheParser.parse(file.tail, subagent: subagent, configured: configured)
            caches[file.url] = CachedPromptCache(revision: file.revision, configured: configured, value: value)
            return value
        }
    }
}

struct TranscriptRevision: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    init?(_ info: stat) {
        guard (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    var modified: Date {
        Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) * 1e-9)
    }
}

/// The last megabyte of a transcript. Claude Code only appends to it, so a changed file is read on
/// from where the last reading ended: a working agent writes a few kilobytes at a time, and reading
/// the whole megabyte again for each of them took most of a scan (2026-12-24).
private struct TranscriptFile: Sendable {
    static let window = 1 << 20

    let url: URL
    let revision: TranscriptRevision
    let tail: TranscriptTail
    /// What the complete lines say. A last line without its newline counts for `tail` only and is read again.
    private let complete: TranscriptTail
    /// The end of the last complete line.
    private let end: Int
    /// The bytes before `end`. A file that no longer has them there was rewritten and is read anew.
    private let anchor: Data

    init?(url: URL, revision: TranscriptRevision, includesFacts: Bool, continuing previous: TranscriptFile?) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        func read(from start: Int, to end: Int) -> Data? {
            guard end > start else { return Data() }
            guard (try? handle.seek(toOffset: UInt64(start))) != nil,
                  let data = try? handle.read(upToCount: end - start) else { return nil }
            SessionTranscriptScanner.bytesRead.withLock { $0 += data.count }
            return data
        }
        guard let size = (try? handle.seekToEnd()).map(Int.init) else { return nil }

        var complete = TranscriptTail()
        var start = max(0, size - Self.window)
        var anchor = Data()
        var data: Data
        if let previous, previous.revision.device == revision.device, previous.revision.inode == revision.inode,
           previous.end >= start, previous.end <= size,
           read(from: previous.end - previous.anchor.count, to: previous.end) == previous.anchor {
            guard let added = read(from: previous.end, to: size) else { return nil }
            complete = previous.complete
            anchor = previous.anchor
            start = previous.end
            data = added
        } else {
            // The preceding byte tells whether a line starts exactly at the boundary.
            guard let window = read(from: max(0, start - 1), to: size) else { return nil }
            data = window
            if start > 0 {
                let first = window.firstIndex(of: 10).map { $0 + 1 } ?? window.endIndex
                start = start - 1 + (first - window.startIndex)
                data = window[first...]
            }
        }
        let lines = data.lastIndex(of: 10).map { data[...$0] } ?? data.prefix(0)
        complete.append(lines, at: start, includesFacts: includesFacts)
        complete.drop(before: size - Self.window)
        var tail = complete
        let rest = data[lines.endIndex...]
        if !rest.isEmpty { tail.append(rest, at: start + lines.count, includesFacts: includesFacts) }

        self.url = url
        self.revision = revision
        self.tail = tail
        self.complete = complete
        self.end = start + lines.count
        self.anchor = Data((anchor + lines.suffix(64)).suffix(64))
    }
}

private struct CachedPromptCache: Sendable {
    let revision: TranscriptRevision
    let configured: TimeInterval?
    let value: PromptCache?
}

private struct ChildMetadata: Sendable {
    let url: URL
    let modified: Date
    let depth: Int
}

private struct SessionFiles {
    let project: URL
    let mainURL: URL
    let main: TranscriptFile?
    let children: [(file: TranscriptFile, directSubagent: Bool, depth: Int)]
    let staleChildren: [ChildMetadata]
    let ancestors: [TranscriptLink]
    let extraSubagents: [SubagentTranscript]

    func burn(for session: ClaudeSession, now: Date, window: TimeInterval) -> SessionBurn {
        let since = now.addingTimeInterval(-window)
        let counts = children.reduce(main?.tail.counts(since: since) ?? TokenCounts()) { $0 + $1.file.tail.counts(since: since) }
        let facts = main?.tail.facts ?? TranscriptFacts()
        return SessionBurn(pid: session.pid, name: session.name, cwd: session.cwd, counts: counts, minutes: window / 60,
                           lastContext: facts.lastContext, title: facts.title, customTitle: facts.customTitle, asksUser: facts.asksUser)
    }

    func cache(
        for session: ClaudeSession, home: ClaudeHome, agentsFiles: Bool, now: Date,
        promptCache: (TranscriptFile, Bool) -> PromptCache?
    ) -> SessionCache {
        let mainCache = main.flatMap { promptCache($0, false) }
        var recent: [(file: URL, cache: PromptCache)] = []
        for (child, direct, _) in children where direct && now.timeIntervalSince(child.revision.modified) < PromptCacheScanner.subagentWindow {
            if let cache = promptCache(child, true) {
                recent.append((child.url, cache))
            }
        }
        recent.sort { $0.cache.lastRequestAt > $1.cache.lastRequestAt }
        let subagents = recent.prefix(PromptCacheScanner.maxSubagents).map { file, cache in
            let id = file.deletingPathExtension().lastPathComponent
            let meta = file.deletingPathExtension().appendingPathExtension("meta.json")
            return SubagentCache(id: id, label: PromptCacheScanner.label(meta: meta, id: id), cache: cache, path: file.path)
        }
        let instructions = PromptCacheScanner.instructionFiles(home: home, cwd: session.cwd, agentsFiles: agentsFiles)
        let hint = PromptCacheText.hint(mainCache, runningVersion: session.version,
                                        instructionsEdited: PromptCacheScanner.edited(instructions, after: session.startedAt), now: now)
        return SessionCache(main: mainCache, subagents: subagents, hint: hint)
    }

    func observation(for session: ClaudeSession, burn: SessionBurn, now: Date) -> AgentTranscriptObservation {
        let currentLink = main.map { file in
            TranscriptLink(
                sessionId: session.sessionId,
                path: file.url.path,
                firstSeenAt: min(session.startedAt, file.revision.modified),
                modifiedAt: file.revision.modified,
                exists: true,
                knownTitle: burn.customTitle ?? session.registryName ?? burn.title,
                isCurrent: true
            )
        }
        let currentSubs = children.map { entry -> SubagentTranscript in
            let url = entry.file.url
            let id = url.deletingPathExtension().lastPathComponent
            let meta = url.deletingPathExtension().appendingPathExtension("meta.json")
            let info = PromptCacheScanner.metaInfo(meta: meta, id: id)
            return SubagentTranscript(
                id: id,
                label: info.label,
                parentSessionId: session.sessionId,
                path: url.path,
                depth: info.depth ?? entry.depth,
                modifiedAt: entry.file.revision.modified,
                exists: true
            )
        } + staleChildren.map { entry -> SubagentTranscript in
            let url = entry.url
            let id = url.deletingPathExtension().lastPathComponent
            let meta = url.deletingPathExtension().appendingPathExtension("meta.json")
            let info = PromptCacheScanner.metaInfo(meta: meta, id: id)
            return SubagentTranscript(
                id: id,
                label: info.label,
                parentSessionId: session.sessionId,
                path: url.path,
                depth: info.depth ?? entry.depth,
                modifiedAt: entry.modified,
                exists: true
            )
        }
        let procStart = session.processStartedAt ?? ClaudeSessionStore.processStartedAt(session.pid)
        return AgentTranscriptObservation(
            harness: "claude",
            pid: session.pid,
            processStartedAt: procStart,
            hostSessionId: session.hostSessionId,
            sessionId: session.sessionId,
            currentFile: currentLink,
            ancestorFiles: ancestors,
            subagents: currentSubs + extraSubagents,
            customTitle: burn.customTitle,
            observedAt: now
        )
    }
}


private struct BurnWindow: Sendable {
    private struct Call: Sendable {
        let at: Date
        let key: String
        let counts: TokenCounts
    }

    private let files: [[Call]]
    private let firstExpiry: Date
    private let lastExpiry: Date

    init(files: SessionFiles, now: Date) {
        let since = now.addingTimeInterval(-ClaudeBurn.window)
        let tails = [files.main].compactMap { $0 } + files.children.map(\.file)
        self.files = tails.map { file in
            file.tail.events.compactMap {
                guard case let .request(request) = $0, request.at >= since else { return nil }
                return Call(at: request.at, key: request.burnKey, counts: request.counts)
            }
        }
        let times = self.files.joined().map(\.at)
        firstExpiry = times.min()?.addingTimeInterval(ClaudeBurn.window) ?? .distantFuture
        lastExpiry = times.max()?.addingTimeInterval(ClaudeBurn.window) ?? .distantPast
    }

    func project(_ burn: SessionBurn, now: Date) -> SessionBurn {
        guard now > firstExpiry else { return burn }
        let since = now.addingTimeInterval(-ClaudeBurn.window)
        var total = TokenCounts()
        for file in files where now <= lastExpiry {
            var calls: [String: TokenCounts] = [:]
            for call in file where call.at >= since { calls[call.key] = call.counts }
            total = calls.values.reduce(total, +)
        }
        return SessionBurn(pid: burn.pid, name: burn.name, cwd: burn.cwd, counts: total, minutes: burn.minutes,
                           lastContext: burn.lastContext, title: burn.title, customTitle: burn.customTitle, asksUser: burn.asksUser)
    }
}
