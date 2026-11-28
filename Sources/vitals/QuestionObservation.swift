import CoreServices
import Darwin
import Foundation
import VitalsClaude
import VitalsCore

/// FSEvents covers descendants, including date directories and transcripts
/// created after registration. Install the stream before taking the snapshot.
final class QuestionObservation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Vitals.questions.transcripts", qos: .utility)
    private let projects: URL
    private let sessions: URL
    private let publish: @Sendable (Int, [AgentQuestion]) -> Void

    // All mutable state below is confined to queue.
    private var generation = 0
    private var peers: [AgentMailPeer] = []
    private var files: [String: URL] = [:]
    private var readers: [String: QuestionFileReader] = [:]
    private struct FileWatch {
        let source: DispatchSourceFileSystemObject
        let descriptor: Int32
        let device: dev_t
        let inode: ino_t
    }

    private var watches: [URL: FileWatch] = [:]
    private var lastPublished: (generation: Int, questions: [AgentQuestion])?
    private var stream: FSEventStreamRef?
    private var streamGeneration = 0

    init(projects: URL = ClaudeHome().root.appendingPathComponent("projects"),
         sessions: URL = QuestionObservation.codexSessions,
         publish: @escaping @Sendable (Int, [AgentQuestion]) -> Void) {
        self.projects = Self.physicalURL(projects)
        self.sessions = Self.physicalURL(sessions)
        self.publish = publish
    }

    // FSEvents reports physical paths, including /private/var on macOS.
    private static func physicalURL(_ url: URL) -> URL {
        if let path = realpath(url.path, nil) {
            defer { free(path) }
            return URL(fileURLWithPath: String(cString: path))
        }
        let parent = url.deletingLastPathComponent()
        guard parent.path != url.path else { return url }
        return physicalURL(parent).appendingPathComponent(url.lastPathComponent)
    }

    static var codexSessions: URL {
        let override = ProcessInfo.processInfo.environment["CODEX_HOME"]
        let root = override.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return root.appendingPathComponent("sessions")
    }

    func update(peers: [AgentMailPeer], generation: Int) {
        queue.async { [self] in
            self.generation = generation
            self.peers = Self.valid(peers)
            if stream == nil { start() }
            snapshot(discover: true)
        }
    }

    func refresh() {
        queue.async { [self] in
            let restart = stream == nil
            if restart { start() }
            snapshot(discover: restart)
        }
    }

    func pause() {
        queue.async { [self] in stop() }
    }

    private final class Listener {
        weak var owner: QuestionObservation?
        let generation: Int
        init(_ owner: QuestionObservation) {
            self.owner = owner
            generation = owner.streamGeneration
        }
    }

    private func start() {
        let listener = Listener(self)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(listener).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Listener>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<Listener>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        // Watch the nearest existing ancestors as either harness can start later.
        let roots = Set([projects, sessions].map { url in
            var ancestor = url.deletingLastPathComponent()
            while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
                ancestor = ancestor.deletingLastPathComponent()
            }
            return ancestor.path
        })
        stream = FSEventStreamCreate(nil, { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let listener = Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue()
            guard let owner = listener.owner, listener.generation == owner.streamGeneration else { return }
            let paths = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var discover = false
            var changed = Set<URL>()
            for i in 0..<count {
                if flags[i] & UInt32(kFSEventStreamEventFlagRootChanged) != 0 {
                    let revision = owner.streamGeneration
                    owner.queue.async {
                        guard owner.streamGeneration == revision else { return }
                        owner.stop()
                        owner.start()
                        owner.snapshot(discover: true)
                    }
                    return
                }
                let loss = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
                if flags[i] & UInt32(loss) != 0 {
                    discover = true
                    continue
                }
                let path = String(cString: paths[i])
                if owner.requiresDiscovery(path: path, flags: flags[i]) { discover = true }
                changed.formUnion(owner.files.values.filter { $0.path == path || $0.path.hasPrefix(path + "/") })
            }
            if discover || !changed.isEmpty {
                owner.snapshot(discover: discover, changed: discover ? nil : changed)
            }
        }, &context, Array(roots) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            if !FSEventStreamStart(stream) {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
        withExtendedLifetime(listener) {}
    }

    private func requiresDiscovery(path: String, flags: FSEventStreamEventFlags) -> Bool {
        if path.hasPrefix(projects.path + "/"), peers.contains(where: {
            $0.harness == "claude" && $0.cwd.isEmpty && path.hasSuffix("/" + $0.session + ".jsonl")
        }) { return true }
        guard peers.contains(where: { $0.harness == "codex" }),
              path == sessions.path || path.hasPrefix(sessions.path + "/") || sessions.path.hasPrefix(path + "/")
        else { return false }
        if flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 { return true }
        guard let session = Self.rolloutSession(URL(fileURLWithPath: path)),
              peers.contains(where: { $0.harness == "codex" && $0.session == session }) else { return false }
        return !files.values.contains(where: { $0.path == path })
            || flags & UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
    }

    private static func rolloutSession(_ file: URL) -> String? {
        guard file.pathExtension == "jsonl" else { return nil }
        let name = file.deletingPathExtension().lastPathComponent
        // rollout-YYYY-MM-DDTHH-mm-ss-SESSION.jsonl
        guard let stamp = name.range(of: #"^rollout-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}-"#,
                                     options: .regularExpression) else { return nil }
        return String(name[stamp.upperBound...])
    }

    deinit { stop() }

    private func stop() {
        streamGeneration += 1
        for watch in watches.values { watch.source.cancel() }
        watches.removeAll()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    // Directory events discover paths. Vnode events also report writes while
    // the harness keeps its transcript descriptor open.
    private func watchFile(_ url: URL) {
        var pathInfo = stat()
        if let watch = watches[url], stat(url.path, &pathInfo) == 0,
           watch.device == pathInfo.st_dev, watch.inode == pathInfo.st_ino { return }

        watches.removeValue(forKey: url)?.source.cancel()
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return } // FSEvents will announce creation.
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .revoke], queue: queue)
        watches[url] = FileWatch(source: source, descriptor: fd, device: info.st_dev, inode: info.st_ino)
        source.setCancelHandler { close(fd) }
        source.setRegistrationHandler { [weak self] in
            // Registration is asynchronous. Catch writes between the
            // initial snapshot and the kernel arming the source.
            guard let self, watches[url]?.descriptor == fd else { return }
            snapshot(discover: false, changed: [url])
        }
        source.setEventHandler { [weak self] in
            guard let self, let watch = watches[url], watch.descriptor == fd else { return }
            let replaced = !watch.source.data.intersection([.delete, .rename, .revoke]).isEmpty
            if replaced { watches.removeValue(forKey: url)?.source.cancel() }
            snapshot(discover: replaced, changed: replaced ? nil : [url])
        }
        source.resume()
    }

    private static func valid(_ peers: [AgentMailPeer]) -> [AgentMailPeer] {
        peers.filter {
            $0.name != "human" && ["claude", "codex"].contains($0.harness)
                && !$0.session.isEmpty && !$0.session.contains("/") && ![".", ".."].contains($0.session)
        }
    }

    private static func discoverFiles(for peers: [AgentMailPeer], projects: URL, sessions: URL) -> [String: URL] {
        let codex = peers.filter { $0.harness == "codex" }
        var found: [String: URL] = [:]
        if !codex.isEmpty, let entries = FileManager.default.enumerator(at: sessions, includingPropertiesForKeys: nil,
                                                                        options: [.skipsHiddenFiles]) {
            // Only inspect filenames during discovery. Only roster files are opened.
            for case let file as URL in entries where file.lastPathComponent.hasPrefix("rollout-") {
                guard let session = rolloutSession(file) else { continue }
                for peer in codex where peer.session == session {
                    if found[peer.name].map({ $0.path < file.path }) ?? true { found[peer.name] = file }
                }
            }
        }
        var projectFolders: [URL]?
        for peer in peers where peer.harness == "claude" {
            let leaf = peer.session + ".jsonl"
            if !peer.cwd.isEmpty {
                found[peer.name] = projects.appendingPathComponent(ClaudeTranscripts.slug(peer.cwd)).appendingPathComponent(leaf)
            } else {
                // A legacy ballot can outlive its roster row. Match only its exact
                // session filename and decline ambiguous locations.
                if projectFolders == nil {
                    projectFolders = (try? FileManager.default.contentsOfDirectory(at: projects,
                        includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                }
                let candidates = (projectFolders ?? []).map { $0.appendingPathComponent(leaf) }
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                if candidates.count == 1 { found[peer.name] = candidates[0] }
            }
        }
        return found
    }

    static func transcriptURL(for source: AgentMailPeer, projects: URL, sessions: URL) -> URL? {
        guard let file = discoverFiles(for: valid([source]), projects: projects, sessions: sessions)[source.name],
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    /// One local replay at launch. Does not install watchers or read other sessions.
    static func unresolved(in sources: [AgentMailPeer], projects: URL, sessions: URL) -> [AgentQuestion] {
        let peers = valid(sources)
        let files = discoverFiles(for: peers, projects: projects, sessions: sessions)
        return peers.flatMap { peer -> [AgentQuestion] in
            guard let url = files[peer.name] else { return [] }
            var reader = QuestionFileReader(peer: peer)
            do { try reader.update(url); return reader.pending }
            catch { return [] }
        }
    }

    private func snapshot(discover: Bool, changed: Set<URL>? = nil) {
        if discover {
            let found = Self.discoverFiles(for: peers, projects: projects, sessions: sessions)
            readers = readers.filter { name, reader in
                files[name] == found[name] && peers.contains(reader.peer)
            }
            let wanted = Set(found.values)
            for url in watches.keys where !wanted.contains(url) {
                watches.removeValue(forKey: url)?.source.cancel()
            }
            files = found
        }

        var questions: [AgentQuestion] = []
        for peer in peers {
            guard let url = files[peer.name] else { continue }
            if let changed, !changed.contains(url) {
                questions += readers[peer.name]?.pending ?? []
                continue
            }
            watchFile(url)
            var reader = readers.removeValue(forKey: peer.name) ?? QuestionFileReader(peer: peer)
            do {
                try reader.update(url)
                questions += reader.pending
                readers[peer.name] = reader
            } catch {
                // On removal or replacement the next event starts a fresh reader.
            }
        }
        guard lastPublished?.generation != generation || lastPublished?.questions != questions else { return }
        lastPublished = (generation, questions)
        publish(generation, questions)
    }
}
