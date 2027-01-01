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
    /// Every `agy` process writes a log of its own here.
    public var logDirectory: URL { root.appendingPathComponent("log", isDirectory: true) }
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
        /// State folded through all complete lines ending at `completeEnd`.
        let complete: GeminiSessionParser.ParsedAgyTranscript
        /// Complete state plus any trailing partial line without a newline.
        let parsed: GeminiSessionParser.ParsedAgyTranscript
        /// Byte offset of the end of the last complete newline-terminated line.
        let completeEnd: off_t
        /// Up to 64 bytes immediately preceding `completeEnd`, proving the file was only appended.
        let anchor: Data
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
    /// How far each window's log was read, and what it said up to there.
    private static let windowLogCache = OSAllocatedUnfairLock(initialState: [String: (inode: ino_t, end: Int, log: AgyWindow.Log)]())
    private static let annotationCache = OSAllocatedUnfairLock(initialState: [String: CachedAnnotation]())
    private static let chromiumTabsCache = OSAllocatedUnfairLock(initialState: [String: CachedTabs]())
    package static let incrementalTranscriptReads = OSAllocatedUnfairLock(initialState: 0)

    /// Releases cached transcripts, annotation titles and Chromium session tabs when no UI is open.
    public static func clearCaches() {
        transcriptCache.withLock { $0.removeAll() }
        windowLogCache.withLock { $0.removeAll() }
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
        if let existing,
           existing.revision.dev == revision.dev,
           existing.revision.ino == revision.ino,
           revision.size > existing.completeEnd,
           revision.size - existing.completeEnd <= off_t(maxTranscriptReadBytes),
           let appended = readAppendedBytes(
               url,
               from: existing.completeEnd,
               expectedAnchor: existing.anchor,
               maxDeltaBytes: maxTranscriptReadBytes,
               expected: existing.revision
           ) {
            var complete = existing.complete
            let completeSlice: Data
            let trailingSlice: Data
            if let lastNewline = appended.data.lastIndex(of: 10) {
                completeSlice = appended.data[...lastNewline]
                trailingSlice = appended.data[appended.data.index(after: lastNewline)...]
            } else {
                completeSlice = Data()
                trailingSlice = appended.data
            }
            if !completeSlice.isEmpty {
                complete.append(String(decoding: completeSlice, as: UTF8.self))
            }
            var parsed = complete
            if !trailingSlice.isEmpty {
                parsed.append(String(decoding: trailingSlice, as: UTF8.self))
            }
            let newCompleteEnd = existing.completeEnd + off_t(completeSlice.count)
            let newAnchor = completeSlice.isEmpty
                ? existing.anchor
                : Data((existing.anchor + completeSlice.suffix(64)).suffix(64))
            let entry = CachedTranscript(
                revision: appended.revision,
                complete: complete,
                parsed: parsed,
                completeEnd: newCompleteEnd,
                anchor: newAnchor
            )
            transcriptCache.withLock { $0[path] = entry }
            incrementalTranscriptReads.withLock { $0 += 1 }
            return parsed
        }
        let snapshot = readTailSnapshot(url, maxBytes: maxTranscriptReadBytes)
        let data = snapshot?.data ?? Data()
        let baseOffset = snapshot?.startOffset ?? 0
        let completeSlice: Data
        let trailingSlice: Data
        if let lastNewline = data.lastIndex(of: 10) {
            completeSlice = data[...lastNewline]
            trailingSlice = data[data.index(after: lastNewline)...]
        } else {
            completeSlice = Data()
            trailingSlice = data
        }
        var complete = GeminiSessionParser.ParsedAgyTranscript.empty
        if !completeSlice.isEmpty {
            complete.append(String(decoding: completeSlice, as: UTF8.self))
        }
        var parsed = complete
        if !trailingSlice.isEmpty {
            parsed.append(String(decoding: trailingSlice, as: UTF8.self))
        }
        let entry = CachedTranscript(
            revision: snapshot?.revision ?? revision,
            complete: complete,
            parsed: parsed,
            completeEnd: baseOffset + off_t(completeSlice.count),
            anchor: Data(completeSlice.suffix(64))
        )
        transcriptCache.withLock { $0[path] = entry }
        return parsed
    }

    private static func readAppendedBytes(
        _ url: URL,
        from offset: off_t,
        expectedAnchor: Data,
        maxDeltaBytes: Int,
        expected: FileRevision
    ) -> (data: Data, revision: FileRevision)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0,
              info.st_dev == expected.dev,
              info.st_ino == expected.ino,
              info.st_size > offset,
              info.st_size - offset <= off_t(maxDeltaBytes) else { return nil }
        if !expectedAnchor.isEmpty {
            let anchorStart = offset - off_t(expectedAnchor.count)
            guard anchorStart >= 0,
                  (try? handle.seek(toOffset: UInt64(anchorStart))) != nil,
                  let actualAnchor = try? handle.read(upToCount: expectedAnchor.count),
                  actualAnchor == expectedAnchor else { return nil }
        } else if offset > 0 {
            return nil
        }
        let delta = Int(info.st_size - offset)
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: delta), data.count == delta else { return nil }
        return (data, FileRevision(info: info))
    }

    private static func readTailSnapshot(
        _ url: URL,
        maxBytes: Int
    ) -> (data: Data, revision: FileRevision, startOffset: off_t)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return nil }
        let revision = FileRevision(info: info)
        guard info.st_size > 0 else {
            return (Data(), revision, 0)
        }
        let truncated = info.st_size > off_t(maxBytes)
        let offset = truncated ? UInt64(info.st_size) - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              let raw = try? handle.read(upToCount: maxBytes), !raw.isEmpty else {
            return (Data(), revision, off_t(offset))
        }
        if truncated, let firstNewline = raw.firstIndex(of: 10) {
            let nextIndex = raw.index(after: firstNewline)
            let skipped = raw.distance(from: raw.startIndex, to: nextIndex)
            return (Data(raw[nextIndex...]), revision, off_t(offset) + off_t(skipped))
        }
        return (raw, revision, off_t(offset))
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

    /// The server that `daemon/cli-server.json` names; nil when it is not running.
    private static func filedServer(home: GeminiHome, agyPIDs: [Int32]) -> (pid: Int32, startedAt: Date)? {
        guard let data = try? Data(contentsOf: home.sharedServerURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (object["pid"] as? NSNumber)?.int32Value, pid > 1, agyPIDs.contains(pid) else { return nil }
        let started = (object["startedAt"] as? NSNumber)?.doubleValue ?? 0
        return (pid, started > 0 ? Date(timeIntervalSince1970: started) : .distantPast)
    }

    /// The server that `agy server stop` ends.
    static func filedServerPID(home: GeminiHome, agyPIDs: [Int32]) -> Int32? { filedServer(home: home, agyPIDs: agyPIDs)?.pid }

    /// The shared local servers among the running `agy` processes, by pid: those whose command says so, and the one
    /// that `daemon/cli-server.json` names, which comes first. The file alone is not enough: it can be gone or old
    /// while the server lives, and a second home can have a server of its own.
    private static func sharedServers(home: GeminiHome, agyPIDs: [Int32]) -> [(pid: Int32, startedAt: Date)] {
        var servers = filedServer(home: home, agyPIDs: agyPIDs).map { [$0] } ?? []
        for pid in agyPIDs where pid != servers.first?.pid {
            let arguments = ProcessArguments.read(pid) ?? []
            // `--hub` and `acp` are no server for windows, but they host many chats in one process as well.
            guard arguments.contains(where: { $0.hasPrefix("--hub") || $0 == "acp" })
                    || zip(arguments, arguments.dropFirst()).contains(where: {
                        $0 == ("server", "run") || $0 == ("remote-control", "serve")
                    }) else { continue }
            servers.append((pid, processStartedAt(pid) ?? .distantPast))
        }
        return servers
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
        let servers = sharedServers(home: home, agyPIDs: agyPIDs)
        let sharedServer = servers.first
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

        // Open conversation_summaries.db at most once per scan instead of three separate opens.
        let summaryState: (
            detachedIDs: [String],
            detachedLower: Set<String>,
            summaries: [String: SummaryRow],
            topLevelIDs: [String],
            childrenByRoot: [String: [DescendantSummary]]
        ) = {
            func collectDetachedFromMail(into detachedIDs: inout [String], seen detachedLower: inout Set<String>) {
                guard sharedServer != nil else { return }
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

            if fm.fileExists(atPath: home.summariesDatabaseURL.path),
               let opened = openSummariesDB(databaseURL: home.summariesDatabaseURL, { db -> ([String], Set<String>, [String: SummaryRow], [String], [String: [DescendantSummary]])? in
                var detachedIDs: [String] = []
                var detachedLower = Set<String>()
                var preloadedSummaries: [String: SummaryRow] = [:]
                guard let ownWork = ownWorkColumn(db: db) else { return nil }
                if let server = sharedServer {
                    let cutoff = server.startedAt.addingTimeInterval(-5)
                    guard let running = readRunningTopLevelSummaries(db: db, ownWork: ownWork) else { return nil }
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
                    collectDetachedFromMail(into: &detachedIDs, seen: &detachedLower)
                }
                let allIDs = activeIDs + detachedIDs
                guard !allIDs.isEmpty else { return (detachedIDs, detachedLower, [:], [], [:]) }
                guard var summaries = readSummaries(db: db, ids: Set(allIDs), ownWork: ownWork) else { return nil }
                for (id, row) in preloadedSummaries where summaries[id] == nil {
                    summaries[id] = row
                }
                let topLevelIDs = allIDs.filter { id in
                    guard let summary = summaries[id] else { return true }
                    return !summary.killed && summary.nestingDepth == 0 && summary.parentId.isEmpty
                }
                guard let childrenByRoot = readDescendantSummaries(db: db, rootIDs: topLevelIDs, ownWork: ownWork) else { return nil }
                return (detachedIDs, detachedLower, summaries, topLevelIDs, childrenByRoot)
            }) {
                return opened
            }

            var detachedIDs: [String] = []
            var detachedLower = Set<String>()
            collectDetachedFromMail(into: &detachedIDs, seen: &detachedLower)
            let allIDs = activeIDs + detachedIDs
            return (detachedIDs, detachedLower, [:], allIDs, [:])
        }()

        let detachedLower = summaryState.detachedLower
        let summaries = summaryState.summaries
        let topLevelIDs = summaryState.topLevelIDs
        let childrenByRoot = summaryState.childrenByRoot
        guard !topLevelIDs.isEmpty else { return [] }

        let settingsModel = (try? Data(contentsOf: home.settingsURL)).flatMap(GeminiSessionParser.parseSettingsModel)
        let windows = servers.isEmpty ? [:] : windowPIDs(home: home, agyPIDs: agyPIDs.filter { pid in !servers.contains { $0.pid == pid } })
        // Subagents have locks too (agy 1.6.4), so only several main chats tell a server. A lock whose chat agy's list
        // does not know counts as one: a window without Exit costs less than a server that is ended.
        let mainChats = Dictionary(grouping: topLevelIDs.compactMap { lockPaths[$0].flatMap { owners[$0] } }, by: \.self)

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
            // A pool of its own, because what `FileHandle` read stays until the pool ends: up to 4 MB for every chat.
            let facts = autoreleasepool {
                cachedTranscript(at: transcriptURL).facts(
                    now: now,
                    summaryStatus: summary?.status,
                    summaryUpdatedAt: summary?.lastModifiedAt,
                    waitsForOwnWork: summary?.ownWorkRuns == true
                )
            }
            let pid: Int32? = isDetached ? sharedServer?.pid : lockPaths[id].flatMap { owners[$0] }
            let isShared = isDetached || pid.map { pid in
                servers.contains { $0.pid == pid } || mainChats[pid, default: []].count > 1
            } == true
            let procStart = pid.flatMap(processStartedAt)
            // A shared-server process intentionally runs headless in the background without a tty.
            let closed = isShared ? false : (pid.map(lostTerminal) ?? false)
            let cwd = summary.flatMap { GeminiSessionParser.parseWorkspacePath($0.workspaceURIs) }
                ?? (isShared ? nil : pid.flatMap(Sampler.workingDirectory))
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
                    status: subagentStatus(child.row),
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
                isDetached: isDetached,
                windowPID: windows[id.lowercased()]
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
                guard let path = openPath(pid, descriptors[i].proc_fd) else { continue }
                if path.hasPrefix(prefix), path.hasSuffix(".lock"), map[path] == nil {
                    map[path] = pid
                }
            }
        }
        return map
    }

    /// The windows of the chats on the shared server, by conversation ID in lower case.
    private static func windowPIDs(home: GeminiHome, agyPIDs: [Int32]) -> [String: Int32] {
        AgyWindow.byConversation(windows(home: home, agyPIDs: agyPIDs))
    }

    /// The open windows in which no chat has begun yet, the newest first. A process without a terminal is no window, and
    /// one that holds a chat's lock has a chat.
    public static func windowsWithoutChat(home: GeminiHome = GeminiHome(), agyPIDs: [Int32]? = nil,
                                          hasTerminal: (Int32) -> Bool = hasTerminal) -> [AgyNewWindow] {
        let running = agyPIDs ?? runningAgyPIDs()
        let servers = Set(sharedServers(home: home, agyPIDs: running).map(\.pid))
        let new = AgyWindow.withoutChat(windows(home: home, agyPIDs: running.filter { !servers.contains($0) })).filter(hasTerminal)
        guard !new.isEmpty else { return [] }
        let withChat = Set(openLockPIDs(for: new, in: home.presenceDirectory).values)
        return new.filter { !withChat.contains($0) }
            .map { AgyNewWindow(pid: $0, cwd: Sampler.workingDirectory($0) ?? "", openedAt: processStartedAt($0)) }
            .sorted { ($0.openedAt ?? .distantPast, $0.pid) > ($1.openedAt ?? .distantPast, $1.pid) }
    }

    private static func windows(home: GeminiHome, agyPIDs: [Int32]) -> [AgyWindow] {
        let logs = canonicalPath(home.logDirectory) + "/"
        // An agy sends its standard error to its own log. It opens other windows' logs too, but only to read them.
        let paths = agyPIDs.compactMap { pid in openPath(pid, STDERR_FILENO).map { (pid, $0) } }.filter { $0.1.hasPrefix(logs) }
        windowLogCache.withLock { cache in cache = cache.filter { known in paths.contains { $0.1 == known.key } } }
        return paths.map { path in AgyWindow(pid: path.0, log: autoreleasepool { windowLog(at: path.1) }) }
    }

    /// Reads only what the log has gained since the last look, up to its last whole line.
    private static func windowLog(at path: String) -> AgyWindow.Log {
        guard let handle = FileHandle(forReadingAtPath: path) else { return AgyWindow.Log() }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return AgyWindow.Log() }
        var known = windowLogCache.withLock { $0[path] } ?? (info.st_ino, 0, AgyWindow.Log())
        if known.inode != info.st_ino || known.end > info.st_size { known = (info.st_ino, 0, AgyWindow.Log()) }
        guard known.end < info.st_size, (try? handle.seek(toOffset: UInt64(known.end))) != nil,
              let data = try? handle.readToEnd(), let newline = data.lastIndex(of: 10) else { return known.log }
        known.log.append(String(decoding: data[...newline], as: UTF8.self))
        known.end += newline + 1
        let result = known
        windowLogCache.withLock { $0[path] = result }
        return result.log
    }

    /// The path behind one open file of a process.
    private static func openPath(_ pid: Int32, _ descriptor: Int32) -> String? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
        guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Path of the detached `/dev/ttys*` held on stdin when `e_tdev` is detached, or nil.
    public static func lostTerminalPath(_ pid: Int32) -> String? {
        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize,
              info.e_tdev == UInt32.max else { return nil }
        return openPath(pid, STDIN_FILENO).flatMap { $0.hasPrefix("/dev/ttys") ? $0 : nil }
    }

    /// Mirrors `ClaudeSessionStore.hasLostTerminal`: stdin is a `/dev/ttys*` while `e_tdev` is detached.
    public static func hasLostTerminal(_ pid: Int32) -> Bool {
        lostTerminalPath(pid) != nil
    }

    /// Whether a terminal shows the process.
    public static func hasTerminal(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return pid > 0 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.e_tdev != UInt32.max
    }

    /// Kernel start time of `pid`, or nil if unavailable.
    public static func processStartedAt(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
    }

    public static func runningAgyPIDs() -> [Int32] { runningProcesses().agy }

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
        /// A subagent or a command in the background that the chat started still runs, whatever `status` says.
        let ownWorkRuns: Bool
        let agentName: String?
    }

    private struct DescendantSummary {
        let id: String
        let depth: Int
        let row: SummaryRow
    }

    private static func subagentStatus(_ row: SummaryRow) -> String? {
        if row.killed { return "stopped" }
        if row.ownWorkRuns { return "working" }
        guard let raw = row.status, !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.contains("running") || lower.contains("working") || lower.contains("in_progress") {
            return "working"
        }
        if lower.contains("idle") || lower.contains("done") || lower.contains("completed") {
            return "idle"
        }
        return nil
    }

    /// The column behind ``SummaryRow/ownWorkRuns``, or 0 for a list without it.
    private static func ownWorkColumn(db: OpaquePointer) -> String? {
        tableHasColumn(db: db, table: "conversation_summaries", column: "not_fully_idle").map { $0 ? "not_fully_idle" : "0" }
    }

    private static func readRunningTopLevelSummaries(db: OpaquePointer, ownWork: String) -> [String: SummaryRow]? {
        let sql = """
            SELECT conversation_id, title, status, workspace_uris, last_modified_time,
                   parent_conversation_id, nesting_depth, killed, \(ownWork)
            FROM conversation_summaries
            WHERE killed = 0 AND nesting_depth = 0
              AND (parent_conversation_id IS NULL OR parent_conversation_id = '')
              AND (status = 'CASCADE_RUN_STATUS_RUNNING' OR \(ownWork) != 0)
            """
        return querySummaries(db: db, sql: sql, bindings: [])
    }

    private static func readSummaries(db: OpaquePointer, ids: Set<String>, ownWork: String) -> [String: SummaryRow]? {
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = """
            SELECT conversation_id, title, status, workspace_uris, last_modified_time,
                   parent_conversation_id, nesting_depth, killed, \(ownWork)
            FROM conversation_summaries
            WHERE conversation_id IN (\(placeholders))
            """
        return querySummaries(db: db, sql: sql, bindings: Array(ids))
    }

    /// Walks child conversations from `conversation_summaries.parent_conversation_id` (and the
    /// optional `conversation_parents` table when populated), grouping descendants under each root.
    private static func readDescendantSummaries(
        db: OpaquePointer,
        rootIDs: [String],
        ownWork: String,
        maxDepth: Int = 8
    ) -> [String: [DescendantSummary]]? {
        guard !rootIDs.isEmpty else { return [:] }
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
                       parent_conversation_id, nesting_depth, killed, \(ownWork)\(agentColumn)
                FROM conversation_summaries
                WHERE parent_conversation_id IN (\(placeholders))
                """
            guard var rows = querySummaries(db: db, sql: directSQL, bindings: frontier, includesAgentName: hasAgentName) else {
                return nil
            }
            if hasParentsTable {
                let linkSQL = """
                    SELECT s.conversation_id, s.title, s.status, s.workspace_uris, s.last_modified_time,
                           p.parent_id, s.nesting_depth, s.killed, \(ownWork)\(hasAgentName ? ", s.agent_name" : "")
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
    }

    /// The conversations that work for another one, in lower case. One read of agy's list, without any transcript.
    public static func subagentIDs(home: GeminiHome = GeminiHome()) -> Set<String> {
        guard FileManager.default.fileExists(atPath: home.summariesDatabaseURL.path) else { return [] }
        return openSummariesDB(databaseURL: home.summariesDatabaseURL) { db -> Set<String>? in
            var stmt: OpaquePointer?
            let sql = "SELECT conversation_id FROM conversation_summaries WHERE nesting_depth > 0 OR parent_conversation_id <> ''"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            var found: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let id = sqlite3_column_text(stmt, 0) { found.insert(String(cString: id).lowercased()) }
            }
            return found
        } ?? []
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
            let agentName = includesAgentName ? columnText(stmt, 9) : ""
            result[id] = SummaryRow(
                title: title.isEmpty ? nil : title,
                status: status.isEmpty ? nil : status,
                workspaceURIs: workspaces,
                lastModifiedAt: modified,
                parentId: parent,
                nestingDepth: depth,
                killed: killed,
                ownWorkRuns: sqlite3_column_int(stmt, 8) != 0,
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
