import Darwin
import Foundation
import os
import SQLite3
import VitalsCore

/// Resolves the local Antigravity CLI (`~/.gemini/antigravity-cli`) directory layout.
public struct GeminiHome: Sendable, Equatable {
    public let root: URL

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = GeminiHome.defaultHomeDirectory()
    ) {
        if let override = environment["ANTIGRAVITY_HOME"], !override.isEmpty {
            root = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            root = homeDirectory.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        }
    }

    public init(root: URL) {
        self.root = root
    }

    /// Honors `HOME` when tests isolate the environment, falling back to `FileManager`.
    public static func defaultHomeDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let raw = environment["HOME"], raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public var presenceDirectory: URL { root.appendingPathComponent("presence", isDirectory: true) }
    public var daemonDirectory: URL { root.appendingPathComponent("daemon", isDirectory: true) }
    public var sharedServerURL: URL { daemonDirectory.appendingPathComponent("cli-server.json") }
    public var annotationsDirectory: URL { root.appendingPathComponent("annotations", isDirectory: true) }
    public var brainDirectory: URL { root.appendingPathComponent("brain", isDirectory: true) }
    public var summariesDatabaseURL: URL { root.appendingPathComponent("conversation_summaries.db") }
    public var settingsURL: URL { root.appendingPathComponent("settings.json") }

    public func annotationURL(for conversationId: String) -> URL {
        annotationsDirectory.appendingPathComponent("\(conversationId).pbtxt")
    }

    public func transcriptURL(for conversationId: String) -> URL {
        brainDirectory.appendingPathComponent("\(conversationId)/.system_generated/logs/transcript.jsonl")
    }

    public func fullTranscriptURL(for conversationId: String) -> URL {
        brainDirectory.appendingPathComponent("\(conversationId)/.system_generated/logs/transcript_full.jsonl")
    }
}

/// Chromium browser definitions checked only while that browser process is running.
public struct ChromiumBrowser: Equatable, Sendable {
    public let displayName: String
    public let processNames: Set<String>
    public let dataDirectory: URL

    public init(displayName: String, processNames: Set<String>, dataDirectory: URL) {
        self.displayName = displayName
        self.processNames = processNames
        self.dataDirectory = dataDirectory
    }

    public static func defaults(homeDirectory: URL = GeminiHome.defaultHomeDirectory()) -> [Self] {
        let support = homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        return [
            Self(displayName: "Chrome", processNames: ["Google Chrome"], dataDirectory: support.appendingPathComponent("Google/Chrome", isDirectory: true)),
            Self(displayName: "Brave", processNames: ["Brave Browser"], dataDirectory: support.appendingPathComponent("BraveSoftware/Brave-Browser", isDirectory: true)),
            Self(displayName: "Arc", processNames: ["Arc"], dataDirectory: support.appendingPathComponent("Arc/User Data", isDirectory: true)),
            Self(displayName: "Vivaldi", processNames: ["Vivaldi"], dataDirectory: support.appendingPathComponent("Vivaldi", isDirectory: true)),
            Self(displayName: "Edge", processNames: ["Microsoft Edge"], dataDirectory: support.appendingPathComponent("Microsoft Edge", isDirectory: true))
        ]
    }
}

/// Reads live Gemini sessions across the two supported Google environments:
/// Antigravity CLI (`agy`) and `gemini.google.com/app/<id>` (`gemini.app`).
public enum GeminiSessionStore {
    private static let maxTranscriptReadBytes = 4 * 1024 * 1024
    private static let maxSessionFileBytes = 32 * 1024 * 1024

    private struct FileRevision: Equatable, Sendable {
        let dev: dev_t
        let ino: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int

        init(info: stat) {
            dev = info.st_dev
            ino = info.st_ino
            size = info.st_size
            mtimeSec = info.st_mtimespec.tv_sec
            mtimeNsec = info.st_mtimespec.tv_nsec
        }

        init?(url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            self.init(info: info)
        }
    }

    private struct CachedTranscript: Sendable {
        let revision: FileRevision
        /// The finished lines before `end`, where the next change is read on.
        let finished: GeminiSessionParser.ParsedAgyTranscript
        let end: off_t
        /// The last bytes before `end`, which tell a file that grew from one that was written anew.
        let mark: Data
        /// `finished` and a last line that has no line feed yet.
        let parsed: GeminiSessionParser.ParsedAgyTranscript

        /// `raw` begins at `offset`, right behind what `earlier` holds.
        init(revision: FileRevision, raw: Data = Data(), offset: off_t = 0,
             after earlier: GeminiSessionParser.ParsedAgyTranscript = .empty, mark: Data = Data()) {
            let split = raw.lastIndex(of: 10).map { raw.index(after: $0) } ?? raw.startIndex
            let lines = raw[..<split], rest = raw[split...]
            var finished = earlier
            if !lines.isEmpty { finished.append(String(decoding: lines, as: UTF8.self)) }
            var parsed = finished
            if !rest.isEmpty { parsed.append(String(decoding: rest, as: UTF8.self)) }
            self.revision = revision
            self.finished = finished
            self.parsed = parsed
            self.end = offset + off_t(lines.count)
            self.mark = lines.isEmpty ? mark : Data(lines.suffix(64))
        }
    }

    private struct CachedAnnotation: Sendable {
        let revision: FileRevision
        let title: String?
    }

    private struct CachedTabs: Sendable {
        let revision: FileRevision
        let tabs: [ChromiumTab]
    }

    private static let transcriptCache = OSAllocatedUnfairLock(initialState: [String: CachedTranscript]())
    private static let annotationCache = OSAllocatedUnfairLock(initialState: [String: CachedAnnotation]())
    private static let chromiumTabsCache = OSAllocatedUnfairLock(initialState: [String: CachedTabs]())
    package static let incrementalTranscriptReads = OSAllocatedUnfairLock(initialState: 0)

    /// Releases cached transcripts, annotation titles and Chromium session tabs when no UI is open.
    public static func clearCaches() {
        transcriptCache.withLock { $0.removeAll() }
        annotationCache.withLock { $0.removeAll() }
        chromiumTabsCache.withLock { $0.removeAll() }
    }

    private static func cachedTranscript(at url: URL) -> GeminiSessionParser.ParsedAgyTranscript {
        let path = url.path
        guard let revision = FileRevision(url: url) else {
            transcriptCache.withLock { _ = $0.removeValue(forKey: path) }
            return .empty
        }
        let existing = transcriptCache.withLock { $0[path] }
        if let existing, existing.revision == revision {
            return existing.parsed
        }
        let entry = existing.flatMap { readOn(url, from: $0) } ?? readTail(url) ?? CachedTranscript(revision: revision)
        transcriptCache.withLock { $0[path] = entry }
        return entry.parsed
    }

    /// Reads only what was written since, however long the file is. Nil when the file is another
    /// one, was cut or written anew, or grew by more than a first reading takes.
    private static func readOn(_ url: URL, from cached: CachedTranscript) -> CachedTranscript? {
        guard let (handle, revision) = openTranscript(url) else { return nil }
        defer { try? handle.close() }
        guard revision.dev == cached.revision.dev, revision.ino == cached.revision.ino,
              revision.size > cached.revision.size, revision.size > cached.end,
              revision.size - cached.end <= off_t(maxTranscriptReadBytes),
              let raw = read(handle, from: cached.end - off_t(cached.mark.count), to: revision.size),
              raw.prefix(cached.mark.count) == cached.mark else { return nil }
        incrementalTranscriptReads.withLock { $0 += 1 }
        return CachedTranscript(revision: revision, raw: raw.dropFirst(cached.mark.count), offset: cached.end,
                                after: cached.finished, mark: cached.mark)
    }

    /// The first reading: the last 4 MiB, from the first line that begins in them.
    private static func readTail(_ url: URL) -> CachedTranscript? {
        guard let (handle, revision) = openTranscript(url) else { return nil }
        defer { try? handle.close() }
        let start = max(0, revision.size - off_t(maxTranscriptReadBytes))
        guard let raw = read(handle, from: start, to: revision.size) else { return nil }
        let skipped = start == 0 ? 0 : raw.firstIndex(of: 10).map { raw.distance(from: raw.startIndex, to: $0) + 1 } ?? 0
        return CachedTranscript(revision: revision, raw: raw.dropFirst(skipped), offset: start + off_t(skipped))
    }

    private static func openTranscript(_ url: URL) -> (FileHandle, FileRevision)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else {
            try? handle.close()
            return nil
        }
        return (handle, FileRevision(info: info))
    }

    private static func read(_ handle: FileHandle, from start: off_t, to end: off_t) -> Data? {
        let count = Int(end - start)
        guard count > 0 else { return Data() }
        guard (try? handle.seek(toOffset: UInt64(start))) != nil,
              let raw = try? handle.read(upToCount: count), raw.count == count else { return nil }
        return raw
    }

    private static func cachedAnnotationTitle(at url: URL) -> String? {
        let path = url.path
        guard let revision = FileRevision(url: url) else {
            annotationCache.withLock { _ = $0.removeValue(forKey: path) }
            return nil
        }
        if let hit = annotationCache.withLock({ $0[path] }), hit.revision == revision {
            return hit.title
        }
        let title = (try? String(contentsOf: url, encoding: .utf8))
            .flatMap(GeminiSessionParser.parseAnnotationTitle)
        annotationCache.withLock { $0[path] = CachedAnnotation(revision: revision, title: title) }
        return title
    }

    private static func cachedChromiumTabs(at url: URL) -> [ChromiumTab]? {
        let path = url.path
        guard let revision = FileRevision(url: url),
              revision.size >= 8,
              revision.size <= off_t(maxSessionFileBytes) else {
            return nil
        }
        if let hit = chromiumTabsCache.withLock({ $0[path] }), hit.revision == revision {
            return hit.tabs
        }
        guard let data = try? Data(contentsOf: url),
              let parsed = ChromiumSessionParser.parseTabs(data) else {
            return nil
        }
        chromiumTabsCache.withLock { $0[path] = CachedTabs(revision: revision, tabs: parsed) }
        return parsed
    }

    /// Live metadata for the shared local CLI server (`~/.gemini/antigravity-cli/daemon/cli-server.json`).
    public struct SharedServerInfo: Equatable, Sendable {
        public let pid: Int32
        public let port: Int
        public let startedAt: Date
        public let version: String?

        public init(pid: Int32, port: Int, startedAt: Date, version: String? = nil) {
            self.pid = pid
            self.port = port
            self.startedAt = startedAt
            self.version = version
        }
    }

    /// Reads `daemon/cli-server.json` and verifies its PID belongs to a live `agy` process.
    public static func liveSharedServer(
        home: GeminiHome = GeminiHome(),
        agyPIDs: [Int32]? = nil
    ) -> SharedServerInfo? {
        guard let data = try? Data(contentsOf: home.sharedServerURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawPID = object["pid"] as? NSNumber,
              let rawPort = object["port"] as? NSNumber else {
            return nil
        }
        let pid = rawPID.int32Value
        let port = rawPort.intValue
        guard pid > 1, port > 0 else { return nil }
        if let agyPIDs {
            guard agyPIDs.contains(pid) else { return nil }
        } else {
            guard isLiveAgyProcess(pid) else { return nil }
        }
        let startedEpoch = (object["startedAt"] as? NSNumber)?.doubleValue ?? 0
        let startedAt = startedEpoch > 0 ? Date(timeIntervalSince1970: startedEpoch) : .distantPast
        let version = (object["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SharedServerInfo(pid: pid, port: port, startedAt: startedAt, version: version)
    }

    public static func isLiveAgyProcess(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) != 0 && errno != EPERM { return false }
        var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let len = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        if len > 0 {
            let raw = nameBuf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
            if String(decoding: raw, as: UTF8.self) == "agy" { return true }
        }
        if let exe = Sampler.executablePath(pid) {
            return URL(fileURLWithPath: exe).lastPathComponent == "agy"
        }
        return false
    }

    public static func load(
        home: GeminiHome = GeminiHome(),
        browsers: [ChromiumBrowser] = ChromiumBrowser.defaults(),
        agyPIDs: [Int32]? = nil,
        runningProcessNames: Set<String>? = nil,
        detachedSharedIDs: Set<String> = [],
        now: Date = Date(),
        isLockHeld: (URL) -> Bool = fileIsFlocked,
        pidsByLockPath: ([Int32], URL) -> [String: Int32] = openLockPIDs,
        lostTerminal: (Int32) -> Bool = hasLostTerminal
    ) -> GeminiSessionsSnapshot {
        let resolvedProcesses: (agy: [Int32], names: Set<String>)
        if let agyPIDs, let runningProcessNames {
            resolvedProcesses = (agyPIDs, runningProcessNames)
        } else {
            let live = runningProcesses()
            resolvedProcesses = (agyPIDs ?? live.agy, runningProcessNames ?? live.names)
        }
        let agy = loadAntigravity(
            home: home,
            agyPIDs: resolvedProcesses.agy,
            detachedSharedIDs: detachedSharedIDs,
            now: now,
            isLockHeld: isLockHeld,
            pidsByLockPath: pidsByLockPath,
            lostTerminal: lostTerminal
        )
        let web = loadGeminiApp(browsers: browsers, runningProcessNames: resolvedProcesses.names)
        return GeminiSessionsSnapshot(sessions: GeminiSessionParser.sorted(agy + web), capturedAt: now)
    }

    private static func usableModel(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.lowercased() != "auto" else {
            return nil
        }
        return trimmed
    }

    /// Resolves the current model identifier for one local Antigravity conversation UUID.
    /// Precedence: hook `modelName` > latest transcript model > CLI `--model` > `settings.json`.
    /// Every source, the hints included, counts only for a conversation that exists on disk
    /// (transcript, `brain/<id>`, `presence/<id>.lock` or annotation), so a hint can't vouch for
    /// a made-up ID. agy creates the lock and `brain/<id>` when a window opens, before any hook.
    public static func antigravityModel(
        for conversationID: String,
        hookModel: String? = nil,
        cliModel: String? = nil,
        home: GeminiHome = GeminiHome(),
        now: Date = Date()
    ) -> String? {
        guard let uuid = UUID(uuidString: conversationID) else { return nil }
        let id = uuid.uuidString.lowercased()
        let fm = FileManager.default
        let transcriptURL = home.transcriptURL(for: id)
        let brainDir = home.brainDirectory.appendingPathComponent(id, isDirectory: true)
        let lockFile = home.presenceDirectory.appendingPathComponent("\(id).lock")
        let annotationFile = home.annotationURL(for: id)
        let transcriptExists = fm.fileExists(atPath: transcriptURL.path)
        let exists = transcriptExists
            || fm.fileExists(atPath: brainDir.path)
            || fm.fileExists(atPath: lockFile.path)
            || fm.fileExists(atPath: annotationFile.path)
        guard exists else { return nil }
        if let hook = usableModel(hookModel) {
            return hook
        }
        if transcriptExists {
            let facts = cachedTranscript(at: transcriptURL).facts(now: now, summaryStatus: nil, summaryUpdatedAt: nil)
            if let model = facts.model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                return model
            }
        }
        if let cli = usableModel(cliModel) {
            return cli
        }
        let settingsModel = (try? Data(contentsOf: home.settingsURL)).flatMap(GeminiSessionParser.parseSettingsModel)
        let trimmed = settingsModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    /// Profile `Sessions` directories for browsers that are currently running, used for FSEvents watching.
    public static func activeBrowserSessionDirectories(
        browsers: [ChromiumBrowser] = ChromiumBrowser.defaults(),
        runningProcessNames: Set<String>
    ) -> [URL] {
        var directories: [URL] = []
        for browser in browsers where !browser.processNames.isDisjoint(with: runningProcessNames) {
            directories.append(contentsOf: profileSessionDirectories(in: browser.dataDirectory))
        }
        return directories
    }

    /// Reads currently open Antigravity CLI conversations via the `presence/<uuid>.lock` files that a
    /// running agy has open and holds an `flock` on,
    /// plus active or agent-mail-tracked detached conversations hosted by a live shared local CLI server.
    public static func loadAntigravity(
        home: GeminiHome = GeminiHome(),
        agyPIDs: [Int32],
        detachedSharedIDs: Set<String> = [],
        now: Date = Date(),
        isLockHeld: (URL) -> Bool = fileIsFlocked,
        pidsByLockPath: ([Int32], URL) -> [String: Int32] = openLockPIDs,
        lostTerminal: (Int32) -> Bool = hasLostTerminal
    ) -> [GeminiSession] {
        let fm = FileManager.default
        let sharedServer = liveSharedServer(home: home, agyPIDs: agyPIDs)
        // A lock is held through an open file, so only what a running agy has open can be a conversation.
        // agy leaves the files of ended ones behind: 361 on the Mac on 2026-12-24, and opening each of them
        // in every scan was an eighth of all that Vitals cost.
        let owners = agyPIDs.isEmpty ? [:] : pidsByLockPath(agyPIDs, home.presenceDirectory)
        var activeIDs: [String] = []
        var lockedLower = Set<String>()
        var lockDates: [String: Date] = [:]
        var lockPaths: [String: String] = [:]
        for path in owners.keys.sorted() {
            let file = URL(fileURLWithPath: path)
            let id = file.deletingPathExtension().lastPathComponent
            guard !id.isEmpty, !id.hasPrefix("."), isLockHeld(file) else { continue }
            activeIDs.append(id)
            lockedLower.insert(id.lowercased())
            lockPaths[id] = path
            if let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                lockDates[id] = mtime
            }
        }

        var detachedIDs: [String] = []
        var detachedLower = Set<String>()
        var preloadedSummaries: [String: SummaryRow] = [:]
        if let server = sharedServer {
            let cutoff = server.startedAt.addingTimeInterval(-5)
            let running = readRunningTopLevelSummaries(databaseURL: home.summariesDatabaseURL)
            for (id, row) in running {
                let lower = id.lowercased()
                guard !lockedLower.contains(lower) else { continue }
                if let modified = row.lastModifiedAt, modified >= cutoff {
                    if detachedLower.insert(lower).inserted {
                        detachedIDs.append(id)
                        preloadedSummaries[id] = row
                    }
                }
            }
            for rawID in detachedSharedIDs.sorted() {
                let lower = rawID.lowercased()
                guard !lower.isEmpty, !lockedLower.contains(lower), !detachedLower.contains(lower) else { continue }
                // Only surface detached IDs that actually correspond to a conversation on disk.
                let hasArtifact = fm.fileExists(atPath: home.transcriptURL(for: lower).path)
                    || fm.fileExists(atPath: home.presenceDirectory.appendingPathComponent("\(lower).lock").path)
                    || fm.fileExists(atPath: home.annotationURL(for: lower).path)
                guard hasArtifact else { continue }
                detachedLower.insert(lower)
                detachedIDs.append(lower)
            }
        }

        let allIDs = activeIDs + detachedIDs
        guard !allIDs.isEmpty else { return [] }

        var summaries = readSummaries(databaseURL: home.summariesDatabaseURL, ids: Set(allIDs))
        for (id, row) in preloadedSummaries where summaries[id] == nil {
            summaries[id] = row
        }
        let topLevelIDs = allIDs.filter { id in
            guard let summary = summaries[id] else { return true }
            return !summary.killed && summary.nestingDepth == 0 && summary.parentId.isEmpty
        }
        let childrenByRoot = readDescendantSummaries(databaseURL: home.summariesDatabaseURL, rootIDs: topLevelIDs)
        let settingsModel = (try? Data(contentsOf: home.settingsURL)).flatMap(GeminiSessionParser.parseSettingsModel)

        var sessions: [GeminiSession] = []
        var liveTranscriptPaths: Set<String> = []
        var liveAnnotationPaths: Set<String> = []
        for id in topLevelIDs {
            let isDetached = detachedLower.contains(id.lowercased())
            let summary = summaries[id]
            let annotationURL = home.annotationURL(for: id)
            let transcriptURL = home.transcriptURL(for: id)
            let fullTranscriptURL = home.fullTranscriptURL(for: id)
            liveAnnotationPaths.insert(annotationURL.path)
            liveTranscriptPaths.insert(transcriptURL.path)
            let annotationTitle = cachedAnnotationTitle(at: annotationURL)
            let summaryTitle = summary?.title.flatMap { $0.isEmpty ? nil : $0 }
            let facts = cachedTranscript(at: transcriptURL).facts(
                now: now,
                summaryStatus: summary?.status,
                summaryUpdatedAt: summary?.lastModifiedAt
            )
            let pid: Int32? = isDetached ? sharedServer?.pid : lockPaths[id].flatMap { owners[$0] }
            let isShared = isDetached || (sharedServer != nil && pid == sharedServer?.pid)
            let procStart = pid.flatMap(processStartedAt)
            // A shared-server process intentionally runs headless in the background without a tty.
            let closed = isShared ? false : (pid.map(lostTerminal) ?? false)
            let cwd = summary.flatMap { GeminiSessionParser.parseWorkspacePath($0.workspaceURIs) }
                ?? (isShared ? nil : pid.flatMap(processWorkingDirectory))
            let transcriptExists = fm.fileExists(atPath: transcriptURL.path)
            let fullExists = fm.fileExists(atPath: fullTranscriptURL.path)
            let subagents: [SubagentTranscript] = (childrenByRoot[id] ?? []).map { child in
                let childAnnotationURL = home.annotationURL(for: child.id)
                liveAnnotationPaths.insert(childAnnotationURL.path)
                let childAnnotation = cachedAnnotationTitle(at: childAnnotationURL)
                let childTranscriptURL = home.transcriptURL(for: child.id)
                let childFullURL = home.fullTranscriptURL(for: child.id)
                let childRev = FileRevision(url: childTranscriptURL)
                let childExists = childRev != nil
                let childFullExists = fm.fileExists(atPath: childFullURL.path)
                let shortId = String(child.id.prefix(8))
                let label = childAnnotation
                    ?? child.row.title
                    ?? child.row.agentName.flatMap { $0.isEmpty ? nil : "\($0) (\(shortId))" }
                    ?? shortId
                let modified = childRev.map { Date(timeIntervalSince1970: TimeInterval($0.mtimeSec)) }
                    ?? child.row.lastModifiedAt
                return SubagentTranscript(
                    id: child.id,
                    label: label,
                    parentSessionId: child.row.parentId.isEmpty ? id : child.row.parentId,
                    path: childTranscriptURL.path,
                    fullPath: childFullExists ? childFullURL.path : nil,
                    depth: max(1, child.depth),
                    status: subagentStatus(child.row.status, killed: child.row.killed),
                    modifiedAt: modified,
                    exists: childExists
                )
            }
            sessions.append(GeminiSession(
                environment: .antigravity,
                sessionId: id,
                pid: pid,
                title: annotationTitle ?? summaryTitle,
                model: facts.model ?? settingsModel,
                status: facts.status,
                cwd: cwd,
                terminalClosed: closed,
                lastActiveAt: facts.lastActivityAt ?? lockDates[id],
                recentCalls: facts.recentCalls,
                lastContext: facts.lastContext,
                averageContext: facts.averageContext,
                cache: facts.cache,
                asksUser: facts.asksUser,
                processStartedAt: procStart,
                transcriptPath: (transcriptExists || fullExists) ? transcriptURL.path : nil,
                fullTranscriptPath: fullExists ? fullTranscriptURL.path : nil,
                subagents: subagents,
                isSharedServer: isShared,
                isDetached: isDetached
            ))
        }
        let keptTranscripts = liveTranscriptPaths
        transcriptCache.withLock { cache in
            for key in cache.keys where !keptTranscripts.contains(key) { cache.removeValue(forKey: key) }
        }
        let keptAnnotations = liveAnnotationPaths
        annotationCache.withLock { cache in
            for key in cache.keys where !keptAnnotations.contains(key) { cache.removeValue(forKey: key) }
        }
        return GeminiSessionParser.sorted(sessions)
    }

    /// Reads open `https://gemini.google.com/app/<id>` tabs from running Chromium browsers.
    public static func loadGeminiApp(
        browsers: [ChromiumBrowser] = ChromiumBrowser.defaults(),
        runningProcessNames: Set<String>
    ) -> [GeminiSession] {
        var all: [GeminiSession] = []
        var liveSessionPaths: Set<String> = []
        for browser in browsers where !browser.processNames.isDisjoint(with: runningProcessNames) {
            var tabs: [ChromiumTab] = []
            for sessionsDir in profileSessionDirectories(in: browser.dataDirectory) {
                for file in sessionFilesNewestFirst(in: sessionsDir) {
                    guard let parsed = cachedChromiumTabs(at: file) else { continue }
                    liveSessionPaths.insert(file.path)
                    tabs.append(contentsOf: parsed)
                    break
                }
            }
            all.append(contentsOf: GeminiSessionParser.geminiAppSessions(from: tabs, browser: browser.displayName))
        }
        let keptSessions = liveSessionPaths
        chromiumTabsCache.withLock { cache in
            for key in cache.keys where !keptSessions.contains(key) { cache.removeValue(forKey: key) }
        }
        return GeminiSessionParser.sorted(all)
    }

    /// All browser process names monitored for `gemini.app` detection.
    public static let watchedBrowserProcessNames: Set<String> = Set(
        ChromiumBrowser.defaults().flatMap(\.processNames)
    )

    /// True when another process holds an `flock` on `url` (opens read-only, never writes).
    public static func fileIsFlocked(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// Maps canonical lock file paths inside `presenceDirectory` to the live `agy` PID holding them.
    public static func openLockPIDs(for pids: [Int32], in presenceDirectory: URL) -> [String: Int32] {
        let prefix = canonicalPath(presenceDirectory) + "/"
        var map: [String: Int32] = [:]
        for pid in pids where pid > 0 {
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var descriptors = Array(repeating: proc_fdinfo(), count: Int(needed) / stride + 8)
            let actual = descriptors.withUnsafeMutableBytes { buffer in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
            }
            guard actual > 0 else { continue }
            let count = Int(actual) / stride
            for i in 0..<count where descriptors[i].proc_fdtype == PROX_FDTYPE_VNODE {
                var info = vnode_fdinfowithpath()
                let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
                guard proc_pidfdinfo(pid, descriptors[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) == infoSize else {
                    continue
                }
                let path = withUnsafeBytes(of: info.pvip.vip_path) {
                    String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
                }
                if path.hasPrefix(prefix), path.hasSuffix(".lock"), map[path] == nil {
                    map[path] = pid
                }
            }
        }
        return map
    }

    /// Path of the detached `/dev/ttys*` held on stdin when `e_tdev` is detached, or nil.
    public static func lostTerminalPath(_ pid: Int32) -> String? {
        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize,
              info.e_tdev == UInt32.max else { return nil }
        var input = vnode_fdinfowithpath()
        let inputSize = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
        guard proc_pidfdinfo(pid, STDIN_FILENO, PROC_PIDFDVNODEPATHINFO, &input, inputSize) == inputSize else {
            return nil
        }
        let path = withUnsafeBytes(of: input.pvip.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.hasPrefix("/dev/ttys") ? path : nil
    }

    /// Mirrors `ClaudeSessionStore.hasLostTerminal`: stdin is a `/dev/ttys*` while `e_tdev` is detached.
    public static func hasLostTerminal(_ pid: Int32) -> Bool {
        lostTerminalPath(pid) != nil
    }

    /// Kernel start time of `pid`, or nil if unavailable.
    public static func processStartedAt(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
    }

    /// Current working directory of a running process via `libproc`, used when SQLite has no row yet.
    public static func processWorkingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let infoSize = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, infoSize) == infoSize else {
            return nil
        }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    private static func runningProcesses() -> (agy: [Int32], names: Set<String>) {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return ([], []) }
        var pids = Array(repeating: pid_t(0), count: Int(count) + 64)
        let returned = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard returned > 0 else { return ([], []) }
        var agy: [Int32] = []
        var names: Set<String> = []
        let watched = watchedBrowserProcessNames
        for pid in pids.prefix(Int(returned)) where pid > 0 {
            var nameBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let len = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            let name: String
            if len > 0 {
                let raw = nameBuf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
                name = String(decoding: raw, as: UTF8.self)
            } else if let exe = Sampler.executablePath(pid) {
                name = URL(fileURLWithPath: exe).lastPathComponent
            } else {
                continue
            }
            if name == "agy" {
                agy.append(pid)
                names.insert(name)
            } else if watched.contains(name) {
                names.insert(name)
            }
        }
        return (agy, names)
    }

    private struct SummaryRow {
        let title: String?
        let status: String?
        let workspaceURIs: String
        let lastModifiedAt: Date?
        let parentId: String
        let nestingDepth: Int
        let killed: Bool
        let agentName: String?
    }

    private struct DescendantSummary {
        let id: String
        let depth: Int
        let row: SummaryRow
    }

    private static func subagentStatus(_ raw: String?, killed: Bool) -> String? {
        if killed { return "stopped" }
        guard let raw, !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.contains("running") || lower.contains("working") || lower.contains("in_progress") {
            return "working"
        }
        if lower.contains("idle") || lower.contains("done") || lower.contains("completed") {
            return "idle"
        }
        return nil
    }

    private static func readRunningTopLevelSummaries(databaseURL: URL) -> [String: SummaryRow] {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [:] }
        return openSummariesDB(databaseURL: databaseURL) { db in
            let hasNotFullyIdle = tableHasColumn(db: db, table: "conversation_summaries", column: "not_fully_idle") ?? false
            let runningClause = hasNotFullyIdle
                ? "(status = 'CASCADE_RUN_STATUS_RUNNING' OR not_fully_idle != 0)"
                : "status = 'CASCADE_RUN_STATUS_RUNNING'"
            let sql = """
                SELECT conversation_id, title, status, workspace_uris, last_modified_time,
                       parent_conversation_id, nesting_depth, killed
                FROM conversation_summaries
                WHERE killed = 0 AND nesting_depth = 0
                  AND (parent_conversation_id IS NULL OR parent_conversation_id = '')
                  AND \(runningClause)
                """
            return querySummaries(db: db, sql: sql, bindings: [])
        } ?? [:]
    }

    private static func readSummaries(databaseURL: URL, ids: Set<String>) -> [String: SummaryRow] {
        guard !ids.isEmpty, FileManager.default.fileExists(atPath: databaseURL.path) else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = """
            SELECT conversation_id, title, status, workspace_uris, last_modified_time,
                   parent_conversation_id, nesting_depth, killed
            FROM conversation_summaries
            WHERE conversation_id IN (\(placeholders))
            """
        return openSummariesDB(databaseURL: databaseURL) { db in
            querySummaries(db: db, sql: sql, bindings: Array(ids))
        } ?? [:]
    }

    /// Walks child conversations from `conversation_summaries.parent_conversation_id` (and the
    /// optional `conversation_parents` table when populated), grouping descendants under each root.
    private static func readDescendantSummaries(
        databaseURL: URL,
        rootIDs: [String],
        maxDepth: Int = 8
    ) -> [String: [DescendantSummary]] {
        guard !rootIDs.isEmpty, FileManager.default.fileExists(atPath: databaseURL.path) else { return [:] }
        return openSummariesDB(databaseURL: databaseURL) { db in
            guard let hasAgentName = tableHasColumn(db: db, table: "conversation_summaries", column: "agent_name"),
                  let hasParentsTable = tableExists(db: db, name: "conversation_parents") else {
                return nil
            }
            let agentColumn = hasAgentName ? ", agent_name" : ""
            var rootOf: [String: String] = [:]
            var frontier: [String] = []
            for root in rootIDs where rootOf[root] == nil {
                rootOf[root] = root
                frontier.append(root)
            }
            var grouped: [String: [DescendantSummary]] = [:]
            var depth = 1
            while !frontier.isEmpty, depth <= maxDepth {
                let placeholders = Array(repeating: "?", count: frontier.count).joined(separator: ",")
                let directSQL = """
                    SELECT conversation_id, title, status, workspace_uris, last_modified_time,
                           parent_conversation_id, nesting_depth, killed\(agentColumn)
                    FROM conversation_summaries
                    WHERE parent_conversation_id IN (\(placeholders))
                    """
                guard var rows = querySummaries(db: db, sql: directSQL, bindings: frontier, includesAgentName: hasAgentName) else {
                    return nil
                }
                if hasParentsTable {
                    let linkSQL = """
                        SELECT s.conversation_id, s.title, s.status, s.workspace_uris, s.last_modified_time,
                               p.parent_id, s.nesting_depth, s.killed\(hasAgentName ? ", s.agent_name" : "")
                        FROM conversation_parents p
                        JOIN conversation_summaries s ON s.conversation_id = p.conversation_id
                        WHERE p.parent_id IN (\(placeholders))
                        """
                    guard let linked = querySummaries(db: db, sql: linkSQL, bindings: frontier, includesAgentName: hasAgentName) else {
                        return nil
                    }
                    for (cid, row) in linked where rows[cid] == nil {
                        rows[cid] = row
                    }
                }
                var nextFrontier: [String] = []
                for (cid, row) in rows where rootOf[cid] == nil {
                    guard let root = rootOf[row.parentId] else { continue }
                    rootOf[cid] = root
                    grouped[root, default: []].append(DescendantSummary(
                        id: cid,
                        depth: max(depth, row.nestingDepth),
                        row: row
                    ))
                    nextFrontier.append(cid)
                }
                frontier = nextFrontier
                depth += 1
            }
            return grouped
        } ?? [:]
    }

    private static func openSummariesDB<T>(databaseURL: URL, _ body: (OpaquePointer) -> T?) -> T? {
        func run(path: String, flags: Int32, queryOnly: Bool) -> T? {
            var db: OpaquePointer?
            guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
                if let db { sqlite3_close(db) }
                return nil
            }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 250)
            if queryOnly {
                _ = sqlite3_exec(db, "PRAGMA query_only = ON", nil, nil, nil)
            }
            return body(db)
        }
        if let value = run(path: databaseURL.path, flags: SQLITE_OPEN_READONLY, queryOnly: false) {
            return value
        }
        // A cleanly checkpointed WAL database has no `-shm` file, which makes plain SQLITE_OPEN_READONLY
        // fail with SQLITE_CANTOPEN (14) on prepare. Use `immutable=1` when no non-empty `-wal` exists;
        // otherwise open read-write with `PRAGMA query_only = ON` so live WAL frames are still read.
        let walPath = databaseURL.path + "-wal"
        let walSize = ((try? FileManager.default.attributesOfItem(atPath: walPath))?[.size] as? NSNumber)?.intValue ?? 0
        if walSize == 0 {
            let uri = databaseURL.absoluteString + "?mode=ro&immutable=1"
            if let value = run(path: uri, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, queryOnly: false) {
                return value
            }
        }
        return run(path: databaseURL.path, flags: SQLITE_OPEN_READWRITE, queryOnly: true)
    }

    private static func tableExists(db: OpaquePointer, name: String) -> Bool? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, name, -1, transient)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private static func tableHasColumn(db: OpaquePointer, table: String, column: String) -> Bool? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if columnText(stmt, 1) == column { return true }
        }
        return false
    }

    private static func querySummaries(
        db: OpaquePointer,
        sql: String,
        bindings: [String],
        includesAgentName: Bool = false
    ) -> [String: SummaryRow]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, id) in bindings.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), id, -1, transient)
        }

        var result: [String: SummaryRow] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, 0)
            guard !id.isEmpty else { continue }
            let title = columnText(stmt, 1)
            let status = columnText(stmt, 2)
            let workspaces = columnText(stmt, 3)
            let modified = GeminiSessionParser.parseTimestamp(columnText(stmt, 4))
            let parent = columnText(stmt, 5)
            let depth = Int(sqlite3_column_int(stmt, 6))
            let killed = sqlite3_column_int(stmt, 7) != 0
            let agentName = includesAgentName ? columnText(stmt, 8) : ""
            result[id] = SummaryRow(
                title: title.isEmpty ? nil : title,
                status: status.isEmpty ? nil : status,
                workspaceURIs: workspaces,
                lastModifiedAt: modified,
                parentId: parent,
                nestingDepth: depth,
                killed: killed,
                agentName: agentName.isEmpty ? nil : agentName
            )
        }
        return result
    }

    private static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let raw = sqlite3_column_text(stmt, index) else { return "" }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return String(decoding: UnsafeBufferPointer(start: raw, count: count), as: UTF8.self)
    }

    private static func profileSessionDirectories(in browserDataDirectory: URL) -> [URL] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: browserDataDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var dirs: [URL] = []
        for child in children {
            let name = child.lastPathComponent
            guard name == "Default" || name.hasPrefix("Profile ") else { continue }
            let sessions = child.appendingPathComponent("Sessions", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: sessions.path, isDirectory: &isDir), isDir.boolValue {
                dirs.append(sessions)
            }
        }
        return dirs.sorted { $0.path < $1.path }
    }

    private static func sessionFilesNewestFirst(in sessionsDirectory: URL) -> [URL] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let candidates = children.filter { $0.lastPathComponent.hasPrefix("Session_") }
        return candidates.sorted { left, right in
            let lStamp = UInt64(left.lastPathComponent.dropFirst("Session_".count))
            let rStamp = UInt64(right.lastPathComponent.dropFirst("Session_".count))
            if let lStamp, let rStamp, lStamp != rStamp { return lStamp > rStamp }
            let lDate = (try? left.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let rDate = (try? right.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return lDate > rDate
        }
    }

    public static func canonicalPath(_ url: URL) -> String {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return url.standardizedFileURL.path
    }
}
