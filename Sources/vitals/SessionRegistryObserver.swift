import CoreServices
import Darwin
import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

/// FileEvents reports individual paths, including creations below a missing directory.
struct SessionEventPaths: Equatable, Sendable {
    var discoveryTrees: Set<String> = []
    var transcriptTrees: Set<String> = []
    var files: Set<String> = []
    /// Instruction files (`CLAUDE.md`, `AGENTS.md`, etc.) are watched directly via
    /// per-file vnode sources rather than adding broad workspace directories such as
    /// `~/RiderProjects` to the recursive FSEventStream.
    var instructionFiles: Set<String> = []

    init(home: ClaudeHome, desktop: URL, sessions: [ClaudeSession], fixes: [Int32: AutoFixSession],
         geminiHome: GeminiHome? = nil, geminiSessions: [GeminiSession] = [],
         browserSessionDirectories: [URL] = []) {
        var discovery = [home.sessionsDirectory, desktop]
        var inputs = [home.settingsURL]
        var instructions: [URL] = []
        if let geminiHome {
            discovery.append(geminiHome.presenceDirectory)
            discovery.append(geminiHome.daemonDirectory)
            discovery.append(geminiHome.annotationsDirectory)
            inputs.append(geminiHome.settingsURL)
            inputs.append(geminiHome.summariesDatabaseURL)
            inputs.append(URL(fileURLWithPath: geminiHome.summariesDatabaseURL.path + "-wal"))
            for entry in geminiSessions where entry.environment == .antigravity {
                inputs.append(geminiHome.transcriptURL(for: entry.sessionId))
                inputs.append(geminiHome.fullTranscriptURL(for: entry.sessionId))
            }
        }
        discovery.append(contentsOf: browserSessionDirectories)
        discoveryTrees = Self.paths(discovery)
        var nested: [URL] = []
        for session in sessions {
            let project = home.root.appendingPathComponent("projects/\(ClaudeTranscripts.slug(session.cwd))")
            nested.append(project.appendingPathComponent(session.sessionId))
            inputs.append(project.appendingPathComponent("\(session.sessionId).jsonl"))
            if let id = fixes[session.pid]?.cliSessionId { inputs.append(project.appendingPathComponent("\(id).jsonl")) }
            instructions += PromptCacheScanner.instructionFiles(home: home, cwd: session.cwd, agentsFiles: true)
        }
        files = Self.paths(inputs)
        instructionFiles = Self.paths(instructions)
        transcriptTrees = Self.paths(nested)
    }

    private static func paths(_ urls: [URL]) -> Set<String> {
        func physical(_ url: URL) -> String {
            if let path = realpath(url.path, nil) {
                defer { free(path) }
                return String(cString: path)
            }
            let parent = url.deletingLastPathComponent()
            guard parent.path != url.path else { return url.path }
            return (physical(parent) as NSString).appendingPathComponent(url.lastPathComponent)
        }
        return Set(urls.flatMap { [$0.standardizedFileURL.path, physical($0.standardizedFileURL)] })
    }

    /// nil means an unrelated sibling changed. An ancestor rename invalidates its descendants.
    func requiresDiscovery(for path: String) -> Bool? {
        func covers(_ tree: String) -> Bool {
            path == tree || path.hasPrefix(tree + "/") || tree.hasPrefix(path + "/")
        }
        if discoveryTrees.contains(where: covers) { return true }
        if transcriptTrees.contains(where: covers)
            || files.contains(path) || files.contains(where: { $0.hasPrefix(path + "/") })
            || instructionFiles.contains(path) || instructionFiles.contains(where: { $0.hasPrefix(path + "/") }) {
            return false
        }
        return nil
    }

    var roots: [String] {
        let directories = discoveryTrees.union(transcriptTrees).union(files.map {
            URL(fileURLWithPath: $0).deletingLastPathComponent().path
        })
        var roots: [String] = []
        for path in directories {
            var url = URL(fileURLWithPath: path, isDirectory: true)
            while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
                url.deleteLastPathComponent()
            }
            roots.append(url.path)
        }
        // FSEvents already observes descendants. Avoid overlapping streams of events.
        let unique = Set(roots)
        return unique.filter { path in
            !unique.contains { $0 != path && (path.hasPrefix($0 + "/") || $0 == "/") }
        }.sorted()
    }
}

@MainActor
final class SessionRegistryObserver {
    private final class ActiveStream {
        let ref: FSEventStreamRef
        init(_ ref: FSEventStreamRef) { self.ref = ref }
        deinit {
            FSEventStreamStop(ref)
            FSEventStreamInvalidate(ref)
            FSEventStreamRelease(ref)
        }
    }

    private var stream: ActiveStream?
    private var instructionWatches: [String: DispatchSourceFileSystemObject] = [:]
    var isObserving: Bool { stream != nil }
    private var paths: SessionEventPaths?
    private var roots: [String] = []

    private let queue = DispatchQueue(label: "Vitals.session-files", qos: .utility)

    private final class Handler: Sendable {
        let paths: SessionEventPaths
        let receive: @MainActor @Sendable (Bool, Bool) -> Void

        init(paths: SessionEventPaths, receive: @escaping @MainActor @Sendable (Bool, Bool) -> Void) {
            self.paths = paths
            self.receive = receive
        }
    }

    func observe(_ paths: SessionEventPaths, since: FSEventStreamEventId,
                 changed: @escaping @MainActor @Sendable (Bool) -> Void) {
        let roots = paths.roots
        guard self.paths != paths || self.roots != roots || stream == nil else { return }
        stop()
        self.paths = paths
        self.roots = roots
        let handler = Handler(paths: paths) { [weak self] discovery, lost in
            if lost { self?.paths = nil }
            changed(discovery)
        }
        guard let created = Self.create(handler: handler, roots: roots, since: since) else { return }
        FSEventStreamSetDispatchQueue(created, queue)
        if FSEventStreamStart(created) {
            stream = ActiveStream(created)
            installInstructionWatches(paths.instructionFiles, changed: changed)
        } else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
        }
    }

    private func installInstructionWatches(_ paths: Set<String>,
                                           changed: @escaping @MainActor @Sendable (Bool) -> Void) {
        var seenInodes: Set<String> = []
        for path in paths.sorted() {
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            let key = "\(info.st_dev):\(info.st_ino)"
            guard seenInodes.insert(key).inserted else { continue }
            watchInstructionFile(path: path, changed: changed)
        }
    }

    private func watchInstructionFile(path: String, changed: @escaping @MainActor @Sendable (Bool) -> Void) {
        instructionWatches.removeValue(forKey: path)?.cancel()
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .revoke, .attrib],
            queue: .main
        )
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let source, self.isObserving, self.instructionWatches[path] === source else { return }
                let replaced = !source.data.intersection([.delete, .rename, .revoke]).isEmpty
                if replaced {
                    self.watchInstructionFile(path: path, changed: changed)
                }
                changed(false)
            }
        }
        instructionWatches[path] = source
        source.resume()
    }

    private nonisolated static func create(handler: Handler, roots: [String],
                                           since: FSEventStreamEventId) -> FSEventStreamRef? {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Handler>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<Handler>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        return withExtendedLifetime(handler) {
            FSEventStreamCreate(nil, { _, info, count, rawPaths, flags, _ in
                guard let info else { return }
                let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                let names = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                var discovery: Bool?
                var lost = false
                for index in 0..<count {
                    if flags[index] & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                    if flags[index] & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 {
                        lost = true
                        discovery = true
                        break
                    }
                    if let match = handler.paths.requiresDiscovery(for: String(cString: names[index])) {
                        discovery = discovery == true || match
                    }
                }
                if let discovery {
                    DispatchQueue.main.async { [lost] in handler.receive(discovery, lost) }
                }
            }, &context, roots as CFArray, since, 0.3, flags)
        }
    }

    func stop() {
        stream = nil
        for source in instructionWatches.values { source.cancel() }
        instructionWatches.removeAll()
    }
}
