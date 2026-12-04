import Darwin
import Foundation
import os

public struct SessionTranscriptSnapshot: Sendable {
    public let burns: [SessionBurn]
    public let caches: [Int32: SessionCache]
    public let autoFix: [Int32: AutoFixSession]
    fileprivate let windows: [Int32: BurnWindow]

    /// Reproject only windowed request counters. No paths or transcript text are read.
    public func burns(at now: Date) -> [Int32: SessionBurn] {
        var result: [Int32: SessionBurn] = [:]
        for burn in burns {
            result[burn.pid] = windows[burn.pid]?.project(burn, now: now) ?? burn
        }
        return result
    }
}

/// One reader for the monitor's lifetime. Quiet transcripts keep their parsed facts while the
/// burn window and cache expiry continue to advance. Closed sessions release their entries.
public final class SessionTranscriptScanner: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let readTail: @Sendable (URL) -> String?

    public convenience init() { self.init(readTail: { ClaudeTranscripts.tail($0) }) }

    package init(readTail: @escaping @Sendable (URL) -> String?) {
        self.readTail = readTail
    }

    /// Drops cached transcript tails and prompt-cache facts once no UI surface is open.
    public func clearCache() {
        state.withLock { $0 = State() }
    }

    public func scan(
        _ sessions: [ClaudeSession], autoFix: [Int32: AutoFixSession], home: ClaudeHome, now: Date
    ) -> SessionTranscriptSnapshot {
        let settings = try? Data(contentsOf: home.settingsURL)
        let ttl = CacheTTLConfig.parse(settings: settings, environment: ProcessInfo.processInfo.environment)
        let agentsFiles = PromptCacheScanner.agentsFilesLoaded(settings: settings)
        return state.withLock { state in
            var current = State()
            var burns: [SessionBurn] = []
            var windows: [Int32: BurnWindow] = [:]
            var caches: [Int32: SessionCache] = [:]
            var fixes = autoFix
            for session in sessions {
                let files = current.load(session, home: home, previous: state, readTail: readTail)
                windows[session.pid] = BurnWindow(files: files, now: now)
                burns.append(files.burn(for: session, now: now, window: ClaudeBurn.window))
                caches[session.pid] = files.cache(for: session, home: home, agentsFiles: agentsFiles, now: now) { file, subagent in
                    let configured = subagent ? ttl.subagent : ttl.main
                    return current.promptCache(for: file, subagent: subagent, configured: configured, previous: state)
                }
                if let fix = autoFix[session.pid] {
                    let url = files.project.appendingPathComponent("\(fix.cliSessionId ?? session.sessionId).jsonl")
                    var reader = current.events[url] ?? state.events[url] ?? AutoFixEventReader()
                    fixes[session.pid]?.activity = reader.last(at: url)
                    current.events[url] = reader
                }
            }
            state = current
            return SessionTranscriptSnapshot(burns: burns, caches: caches, autoFix: fixes, windows: windows)
        }
    }

    /// The burn CLI only needs the current window and the main transcript's facts.
    static func burn(for session: ClaudeSession, home: ClaudeHome, now: Date, window: TimeInterval) -> SessionBurn {
        var state = State()
        return state.load(session, home: home, previous: State(), readTail: { ClaudeTranscripts.tail($0) })
            .burn(for: session, now: now, window: window)
    }

    private struct State: Sendable {
        var tails: [URL: TranscriptFile] = [:]
        var caches: [URL: CachedPromptCache] = [:]
        var events: [URL: AutoFixEventReader] = [:]

        mutating func load(
            _ session: ClaudeSession, home: ClaudeHome, previous: State, readTail: (URL) -> String?
        ) -> SessionFiles {
            let project = home.root.appendingPathComponent("projects/\(ClaudeTranscripts.slug(session.cwd))")
            let main = project.appendingPathComponent("\(session.sessionId).jsonl")
            let nested = project.appendingPathComponent(session.sessionId, isDirectory: true)
            let mainFile = file(at: main, includesFacts: true, previous: previous, readTail: readTail)
            var children: [(file: TranscriptFile, directSubagent: Bool)] = []
            if let files = FileManager.default.enumerator(at: nested, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for case let url as URL in files where url.pathExtension == "jsonl" {
                    if let child = file(at: url, includesFacts: false, previous: previous, readTail: readTail) {
                        let direct = files.level == 2 && url.deletingLastPathComponent().lastPathComponent == "subagents"
                        children.append((child, direct))
                    }
                }
            }
            return SessionFiles(project: project, main: mainFile, children: children)
        }

        private mutating func file(
            at url: URL, includesFacts: Bool, previous: State, readTail: (URL) -> String?
        ) -> TranscriptFile? {
            guard let revision = TranscriptRevision(url) else { return nil }
            if let existing = tails[url] ?? previous.tails[url], existing.revision == revision {
                tails[url] = existing
                return existing
            }
            guard let text = readTail(url) else { return nil }
            let file = TranscriptFile(url: url, revision: revision, tail: TranscriptTail(text, includesFacts: includesFacts))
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

private struct TranscriptFile: Sendable {
    let url: URL
    let revision: TranscriptRevision
    let tail: TranscriptTail
}

private struct CachedPromptCache: Sendable {
    let revision: TranscriptRevision
    let configured: TimeInterval?
    let value: PromptCache?
}

private struct SessionFiles {
    let project: URL
    let main: TranscriptFile?
    let children: [(file: TranscriptFile, directSubagent: Bool)]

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
        for (child, direct) in children where direct && now.timeIntervalSince(child.revision.modified) < PromptCacheScanner.subagentWindow {
            if let cache = promptCache(child, true) {
                recent.append((child.url, cache))
            }
        }
        recent.sort { $0.cache.lastRequestAt > $1.cache.lastRequestAt }
        let subagents = recent.prefix(PromptCacheScanner.maxSubagents).map { file, cache in
            let id = file.deletingPathExtension().lastPathComponent
            let meta = file.deletingPathExtension().appendingPathExtension("meta.json")
            return SubagentCache(id: id, label: PromptCacheScanner.label(meta: meta, id: id), cache: cache)
        }
        let instructions = PromptCacheScanner.instructionFiles(home: home, cwd: session.cwd, agentsFiles: agentsFiles)
        let hint = PromptCacheText.hint(mainCache, runningVersion: session.version,
                                        instructionsEdited: PromptCacheScanner.edited(instructions, after: session.startedAt), now: now)
        return SessionCache(main: mainCache, subagents: subagents, hint: hint)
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
