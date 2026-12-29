import Darwin
import Foundation
import Network
import OSLog
import VitalsCore
import VitalsKernel

private typealias Wire = HostedAgentsProtocol

struct HostedAgentsConfiguration: Equatable {
    static let urlPreference = "HostedAgentsURL"
    static let defaultEndpoint = "wss://agents.otel.cc/link"
    static let keyName = "Agents Relay Link Token"
    static let passphraseKeyName = "Agents Relay owner passphrase"

    let url: URL
    let token: String

    static func load(endpoint: String?,
                     registry: URL = KeyRegisterStore.url()) -> Self? {
        guard let parsed = URLComponents(string: endpoint ?? defaultEndpoint), let url = parsed.url,
              let host = parsed.host?.lowercased(), !host.isEmpty, parsed.path == "/link",
              parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              parsed.scheme == "wss" || (parsed.scheme == "ws" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              let token = fileSecret(named: keyName, registry: registry) else { return nil }
        return Self(url: url, token: token)
    }

    /// The relay login passphrase, read only when the owner clicks Copy relay passphrase.
    static func ownerPassphrase(registry: URL = KeyRegisterStore.url()) -> String? {
        fileSecret(named: passphraseKeyName, registry: registry)
    }

    private static func fileSecret(named name: String, registry: URL) -> String? {
        guard case .success(let register?) = KeyRegisterStore.load(from: registry),
              case .file(let path)? = register.keys.first(where: { $0.name == name })?.storage else { return nil }
        return readToken(path: (path as NSString).expandingTildeInPath)
    }

    private static func readToken(path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_size <= 4096,
              let data = try? file.read(upToCount: 4097), data.count <= 4096,
              let contents = String(data: data, encoding: .utf8) else { return nil }
        let token = contents.trimmingCharacters(in: .newlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return token
    }
}

private final class NoRelayRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class HostedAgentsLink: HostedAgentsLinkControl {
    fileprivate static let log = Logger(subsystem: "dev.ancplua.vitals", category: "hosted-agents")
    fileprivate struct Dirty: OptionSet {
        let rawValue: Int
        static let checklists = Self(rawValue: 1)
        static let roster = Self(rawValue: 2)
        static let mailBridge = Self(rawValue: 4)
        static let rules = Self(rawValue: 8)
        static let states = Self(rawValue: 16)
    }

    /// How often one connection hands the relay's answer about a mail taken back to agent-mail
    /// before it stops asking the relay for it.
    static let retractRecordAttempts = 3

    static func nextOutboundRetryDelay(after current: Double) -> Double {
        min(30.0, max(2.0, current * 2.0))
    }

    /// The outbound queue with long messages' texts. agent-mail at dotfiles 008855e or earlier
    /// refuses `--blobs`, and so does any failure, and the plain list follows. A plain list never
    /// holds a long message's short body: since 2026-12-11 agent-mail keeps such a row in state
    /// `outbound_blob`, which its plain list and 008855e's leave out, so the row waits for a later
    /// drain instead of going out without its text. A row that still names a blob it does not
    /// carry is refused by the relay (`missing_blob`) and comes back to its sender.
    static func outboundRows(_ mail: AgentMailClient) async throws -> Data {
        do {
            return try await mail.outboundList(blobs: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return try await mail.outboundList()
        }
    }

    private let configuration: HostedAgentsConfiguration
    private let store: ChecklistStore
    private let mail: AgentMailClient
    private let database: MailDatabase
    private let linkStore: AgentMailLinkStore
    private let retracts: MailRetractCenter
    private lazy var bridge = AgentMailBridge(store: store, mail: mail, linkStore: linkStore)
    private let monitor = NWPathMonitor()
    private var checklistWatch: DispatchSourceFileSystemObject?
    private lazy var rosterWatch = AgentMailObservation(
        database: database, includeInbox: false, includeBridgeChanges: true, coalesce: .milliseconds(250),
        apart: min(ScanPace.mail, rosterPause)
    ) { [weak self] roster, bridgeChanged in
        guard let self else { return }
        switch roster {
        case .names: self.namesPace.request()
        case .states: self.statesPace.request()
        case nil: break
        }
        guard bridgeChanged else { return }
        if let connection = self.connection {
            connection.mark(.mailBridge)
        } else {
            self.scheduleOfflineBridgeSync()
        }
    }
    /// Both run all day. agent-mail is started for a name, a role or a sign-out only; who works and who waits is read
    /// from its database. Mail waits for neither, only for the next reading, a second at most.
    private lazy var namesPace = Paced { [rosterPause] in min(ScanPace.names, rosterPause) } action: { [weak self] in
        self?.connection?.mark(.roster)
    }
    private lazy var statesPace = Paced { [rosterPause] in rosterPause } action: { [weak self] in self?.connection?.mark(.states) }
    private let rosterPause: Duration
    private var loop: Task<Void, Never>?
    private var backoff: Task<Void, Never>?
    private var offlineBridgeTask: Task<Void, Never>?
    private var offlineBridgeNeedsRerun = false
    private let mirror = Wire.ChecklistMirror()
    private var connection: HostedAgentsConnection?
    private var previousPath: NWPath?

    init(configuration: HostedAgentsConfiguration, store: ChecklistStore = ChecklistStore(),
         mail: AgentMailClient = AgentMailClient(), database: MailDatabase = .local,
         linkStore: AgentMailLinkStore = AgentMailLinkStore(), rosterPause: Duration = ScanPace.window,
         retracts: MailRetractCenter = .shared) {
        self.retracts = retracts
        self.rosterPause = rosterPause
        self.configuration = configuration
        self.store = store
        self.mail = mail
        self.database = database
        self.linkStore = linkStore
    }

    func start(onStatus: @escaping (Date?) -> Void) {
        guard loop == nil else { return }
        retracts.wakeLink = { [weak self] in self?.connection?.mark(.mailBridge) }
        rosterWatch.start()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, let old = self.previousPath else {
                    self?.previousPath = path
                    return
                }
                guard old != path else { return }
                self.previousPath = path
                self.networkChanged()
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.ancplua.vitals.hosted-agents.network"))
        loop = Task { [weak self] in await self?.reconnect(onStatus: onStatus) }
    }

    /// A hotspot often changes its path without breaking the link, so a live link is checked
    /// before it is replaced. A link that is waiting to reconnect retries at once.
    func networkChanged() {
        backoff?.cancel()
        connection?.verify()
    }

    func stop() {
        retracts.wakeLink = nil
        retracts.linkSaid(retract: false)
        monitor.cancel()
        rosterWatch.stop()
        namesPace.reset()
        statesPace.reset()
        checklistWatch?.cancel()
        checklistWatch = nil
        backoff?.cancel()
        offlineBridgeTask?.cancel()
        offlineBridgeTask = nil
        offlineBridgeNeedsRerun = false
        connection?.close("stopped")
        loop?.cancel()
        loop = nil
    }

    private func scheduleOfflineBridgeSync() {
        guard connection == nil else { return }
        if offlineBridgeTask != nil {
            offlineBridgeNeedsRerun = true
            return
        }
        offlineBridgeTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.offlineBridgeNeedsRerun = false
                guard !Task.isCancelled, self.connection == nil else { break }
                do {
                    let lists = try await Task.detached(priority: .utility) { [store = self.store] in
                        try store.lists()
                    }.value
                    _ = try await self.bridge.handleChecklistEvents(in: lists, emitFrame: nil)
                } catch {
                    Self.log.error("Offline checklist bridge action failed: \(error.localizedDescription, privacy: .public)")
                }
                do {
                    try await self.bridge.drainLocalNotices(emitFrame: nil)
                } catch {
                    Self.log.debug("Offline agent-mail notices drain failed")
                }
            } while self.offlineBridgeNeedsRerun && !Task.isCancelled && self.connection == nil
            self.offlineBridgeTask = nil
        }
    }

    private func watchChecklists() throws {
        checklistWatch?.cancel()
        checklistWatch = try store.observe(on: .main) { [weak self] in
            MainActor.assumeIsolated { self?.checklistChanged() }
        }
    }

    private func checklistChanged() {
        guard let watch = checklistWatch else { return }
        var path = stat()
        var descriptor = stat()
        guard stat(store.directory.path, &path) == 0, fstat(Int32(watch.handle), &descriptor) == 0,
              path.st_ino == descriptor.st_ino, path.st_dev == descriptor.st_dev else {
            if let connection {
                connection.close("checklist directory replaced")
            } else {
                try? watchChecklists()
                scheduleOfflineBridgeSync()
            }
            return
        }
        if let connection {
            connection.mark(.checklists)
        } else {
            scheduleOfflineBridgeSync()
        }
    }

    private func reconnect(onStatus: @escaping (Date?) -> Void) async {
        var delay = 1.0
        while !Task.isCancelled {
            do {
                try watchChecklists()
                while let pending = offlineBridgeTask {
                    await pending.value
                }
                var request = URLRequest(url: configuration.url)
                request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
                let connected = HostedAgentsConnection(request: request, store: store, mail: mail,
                                                       bridge: bridge, linkStore: linkStore, database: database, mirror: mirror,
                                                       retracts: retracts,
                                                       states: { [weak self] in self?.rosterWatch.states },
                                                       onReady: { onStatus($0) })
                connection = connected
                let activeSince = ContinuousClock.now
                await connected.run()
                connection = nil
                // The next relay says for itself whether it takes `retract`.
                retracts.linkSaid(retract: false)
                if !Task.isCancelled { onStatus(nil) }
                if ContinuousClock.now - activeSince > .seconds(30) { delay = 1 }
            } catch {
                Self.log.error("Checklist observation could not start")
            }
            guard !Task.isCancelled else { break }
            let pause = delay + Double.random(in: 0...(delay / 4))
            let waiting = Task<Void, Never> { try? await Task.sleep(for: .seconds(pause)) }
            backoff = waiting
            await waiting.value
            backoff = nil
            delay = waiting.isCancelled ? 1 : min(60, delay * 2)
        }
    }
}

@MainActor
private final class HostedAgentsConnection {
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private let store: ChecklistStore
    private let mail: AgentMailClient
    private let bridge: AgentMailBridge
    private let linkStore: AgentMailLinkStore
    /// Read on each heartbeat: the outbound rows of the mailbox database, without agent-mail.
    private let outboundReader: MailDatabaseReader
    /// The outbound rows the latest heartbeat read; a different non-empty set wakes one drain.
    private var heartbeatOutbound: [String] = []
    private var readingOutbound = false
    private let signals = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var dirty: HostedAgentsLink.Dirty = []
    private var results: [String] = []
    private var inFlightOutboundKeys: Set<String> = []
    private let retracts: MailRetractCenter
    /// The `retract` frames this connection sent and has no answer for. A new connection starts
    /// empty, so what still waits is asked again with the same key.
    private var inFlightRetractKeys: Set<String> = []
    /// How often agent-mail failed to record the relay's answer for a key on this connection.
    private var retractRecordFailures: [String: Int] = [:]
    private var outboundRetryAfter: [String: ContinuousClock.Instant] = [:]
    private var outboundRetryTask: Task<Void, Never>?
    private var outboundRetryDelay = 2.0
    /// The largest blob the relay of this connection takes, from its latest hosted_roster frame;
    /// nil before that frame and for a relay that names none.
    private var relayBlobMax: Int?
    private var lastRoster: [AgentMailReachablePeer]?
    private var roster = MailReachableRoster()
    private let states: () -> [MailInboxState]?
    private var lastRules: HostedRules?
    private var rulesSignature: [String] = []
    private var lastInbound = ContinuousClock.now
    private let mirror: Wire.ChecklistMirror
    /// What this relay has of the checklists.
    private enum RelayLists {
        /// The snapshot named the lists by these tags, and the relay has not answered yet.
        case asked([String: String])
        /// It has these, by tag, and takes changes.
        case has([String: String])
        /// It is from before 2026-12-27 and takes all lists at once. It has them in these revisions.
        case whole([String: Int])
    }
    private var relayLists = RelayLists.asked([:])
    private var onReady: ((Date) -> Void)?
    private var mailWaits: [String: Task<Void, Never>] = [:]
    private var closed = false
    private var verifying = false
    private var ended: CheckedContinuation<Void, Never>?
    private var receiving: CheckedContinuation<URLSessionWebSocketTask.Message, any Error>?

    init(request: URLRequest, store: ChecklistStore, mail: AgentMailClient,
         bridge: AgentMailBridge, linkStore: AgentMailLinkStore, database: MailDatabase,
         mirror: Wire.ChecklistMirror, retracts: MailRetractCenter, states: @escaping () -> [MailInboxState]?,
         onReady: @escaping (Date) -> Void) {
        self.retracts = retracts
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = 10
        session = URLSession(configuration: settings, delegate: NoRelayRedirects(), delegateQueue: nil)
        socket = session.webSocketTask(with: request)
        self.store = store
        self.mail = mail
        self.bridge = bridge
        self.linkStore = linkStore
        self.mirror = mirror
        outboundReader = MailDatabaseReader(url: database.url)
        self.states = states
        self.onReady = onReady
    }

    func mark(_ section: HostedAgentsLink.Dirty) {
        dirty.formUnion(section)
        signals.continuation.yield(())
    }

    /// Ping the relay and close only when no pong arrives within five seconds. The timer does
    /// not wait on URLSession, which can keep a callback pending on a dead path.
    func verify() {
        guard !closed, !verifying else { return }
        verifying = true
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.verifying else { return }
            self.verifying = false
            self.close("no pong within five seconds of a network change")
        }
        socket.sendPing { [weak self] error in
            let failed = error != nil
            Task { @MainActor in
                deadline.cancel()
                guard let self, self.verifying else { return }
                self.verifying = false
                if failed {
                    self.close("ping failed after a network change")
                } else {
                    HostedAgentsLink.log.notice("Hosted agents link kept after a network change")
                }
            }
        }
    }

    func close(_ reason: StaticString) {
        guard !closed else { return }
        closed = true
        HostedAgentsLink.log.notice("Hosted agents link closed: \(reason.description, privacy: .public)")
        for wait in mailWaits.values { wait.cancel() }
        mailWaits.removeAll()
        outboundRetryTask?.cancel()
        outboundRetryTask = nil
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        signals.continuation.finish()
        receiving?.resume(throwing: CancellationError())
        receiving = nil
        ended?.resume()
        ended = nil
    }

    /// Ends at close(). On a silent network path a pending receive can outlive cancel()
    /// (reproduced 2026-11-29), so the link must not wait for every task to return.
    func run() async {
        socket.maximumMessageSize = Wire.maxFrameBytes
        socket.resume()
        let tasks = [
            Task {
                await writeFrames()
                close("sending stopped")
            },
            Task {
                await readFrames()
                close("receiving stopped")
            },
            Task {
                await watchHeartbeat()
                close("no frame from the relay for 45 seconds")
            },
        ]
        await withTaskCancellationHandler {
            await withCheckedContinuation { ended in
                if closed { ended.resume() } else { self.ended = ended }
            }
        } onCancel: {
            Task { @MainActor in self.close("stopped") }
        }
        for task in tasks { task.cancel() }
    }

    private func loadChecklists() async throws -> [WorkChecklist] {
        try await Task.detached(priority: .utility) { [store] in try store.lists() }.value
    }

    /// The inboxes that read mail now. agent-mail runs for `named`, and when one reads mail that it has not named yet.
    private func reachablePeers(named: Bool) async throws -> [AgentMailReachablePeer] {
        if !named, let peers = states().flatMap(roster.current) { return peers }
        let answer = try await mail.reachableRoster()
        return roster.learn(answer)
    }

    private func writeFrames() async {
        do {
            let initialLists = try await loadChecklists()
            do {
                _ = try await bridge.handleChecklistEvents(in: initialLists) { frame in
                    try self.enqueue(frame)
                }
            } catch {
                HostedAgentsLink.log.error("Initial checklist bridge replay failed: \(error.localizedDescription, privacy: .public)")
            }
            let lists = (try? await loadChecklists()) ?? initialLists
            let tags = try await mirror.tags(lists)
            let peers = try await reachablePeers(named: true)
            // The relay serves the Mac's rules to hosted chats (`mac_rules`). They ride in the
            // snapshot, which a relay build without that tool ignores.
            rulesSignature = HostedRules.signature()
            let rules = HostedRules.read()
            relayLists = .asked(tags)
            try await send(Wire.snapshotFrame(tags: tags, roster: try Wire.json(peers), rules: rules.frame))
            lastRoster = peers
            HostedAgentsLink.log.notice("Snapshot pushed to the relay (\(peers.count) reachable)")
            noteRules(rules)
            // Drain pending continue_stopped actions, local notices, and outbound rows on every connect (A5, A12).
            await drainMailBridge()
            for await _ in signals.stream {
                try Task.checkCancellation()
                try await sendResults()
                let changes = dirty
                dirty = []
                var needsOutboundDrain = false
                if changes.contains(.checklists) {
                    let lists = try await loadChecklists()
                    do {
                        needsOutboundDrain = try await bridge.handleChecklistEvents(in: lists) { frame in
                            try self.enqueue(frame)
                        }
                    } catch {
                        HostedAgentsLink.log.error("Checklist bridge action failed: \(error.localizedDescription, privacy: .public)")
                    }
                    // What the bridge changed in a list, the watch reports as the next change.
                    try await sendChecklists(lists)
                }
                if !changes.isDisjoint(with: [.roster, .states]) {
                    let peers = try await reachablePeers(named: changes.contains(.roster))
                    if peers != lastRoster {
                        try await send(Wire.encode("roster", fields: ["roster": try Wire.json(peers)]))
                        lastRoster = peers
                        HostedAgentsLink.log.notice("Roster pushed to the relay (\(peers.count) reachable)")
                    }
                }
                if changes.contains(.rules) {
                    let rules = HostedRules.read()
                    if rules != lastRules {
                        if !rules.frame.isEmpty {
                            try await send(Wire.encode("rules", fields: ["rules": rules.frame]))
                        }
                        noteRules(rules)
                    }
                }
                if changes.contains(.mailBridge) || needsOutboundDrain {
                    await drainMailBridge()
                }
                try await sendResults()
            }
        } catch {
            if !Task.isCancelled { HostedAgentsLink.log.debug("Hosted agents link stopped sending") }
        }
    }

    private func sendResults() async throws {
        while !results.isEmpty { try await send(results.removeFirst()) }
    }

    private func sendChecklists(_ lists: [WorkChecklist]) async throws {
        switch relayLists {
        case .asked:
            // The relay's answer marks the lists again.
            break
        case .has(let tags):
            let changes = try await mirror.changes(lists, relayHas: tags)
            for frame in changes.frames {
                // A web chat waits for its answer while many lists go out.
                try await sendResults()
                try await send(frame)
            }
            relayLists = .has(changes.tags)
        case .whole(let sent):
            let revisions = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0.revision) })
            guard revisions != sent else { return }
            try await send(mirror.whole(lists))
            relayLists = .whole(revisions)
        }
    }

    private func readFrames() async {
        do {
            while !Task.isCancelled, !closed {
                let frame = try await receive()
                guard !closed else { return }
                guard case .string(let text) = frame else { throw Wire.RelayError.invalidFrame }
                let message = try JSONDecoder().decode(Wire.Frame.self, from: Data(text.utf8))
                lastInbound = .now
                onReady?(Date())
                onReady = nil
                switch message.type {
                case .heartbeat:
                    // The relay's heartbeat (every 15 s) is the clock for the two rules files:
                    // two stat calls, and a read only after one of them changed.
                    let signature = HostedRules.signature()
                    if signature != rulesSignature {
                        rulesSignature = signature
                        mark(.rules)
                    }
                    checkOutboundOnHeartbeat()
                    continue
                case .hostedRoster:
                    let inboxes = message.inboxes ?? []
                    relayBlobMax = message.blobMax
                    retracts.linkSaid(retract: message.retract == true)
                    if case .asked = relayLists, message.checklistChanges != true {
                        relayLists = .whole([:])
                        mark(.checklists)
                    }
                    if let payload = try? Wire.syncPayload(inboxes, relayBlobMax: relayBlobMax) {
                        _ = try? await mail.syncHosted(payload)
                    }
                    // Also sends the long messages the drain at connect held back.
                    mark(.mailBridge)
                case .checklistsWanted:
                    guard case .asked(var tags) = relayLists else { continue }
                    // It has these under another tag or not at all, and waits for each of them.
                    let wanted = Set((message.ids ?? []).map { $0.lowercased() })
                    for id in tags.keys where wanted.contains(id.lowercased()) { tags[id] = "" }
                    relayLists = .has(tags)
                    mark(.checklists)
                case .outboundAck:
                    guard let key = message.key, let status = message.status else { continue }
                    inFlightOutboundKeys.remove(key)
                    if status == "stored" || status == "rejected" {
                        outboundRetryAfter.removeValue(forKey: key)
                        if outboundRetryAfter.isEmpty { outboundRetryDelay = 2.0 }
                        let reason = message.reason ?? message.errorCode
                        _ = try? await mail.outboundAck(key: key, status: status, reason: reason)
                        if status == "rejected" { mark(.mailBridge) }
                    } else if status == "retry" {
                        scheduleOutboundRetry(for: key)
                    }
                case .retractAck:
                    // A status this Vitals does not know stays asked for this connection, so that
                    // the question does not go out again with every drain.
                    guard let key = message.key, let raw = message.status,
                          let status = RelayRetractStatus(rawValue: raw) else { continue }
                    // agent-mail records the answer first. If that fails the question stays; the
                    // relay repeats its answer for 30 days.
                    do {
                        _ = try await mail.queueRelayRemoved(key: key, status: status.rawValue)
                        inFlightRetractKeys.remove(key)
                        retractRecordFailures.removeValue(forKey: key)
                        if outboundRetryAfter.isEmpty { outboundRetryDelay = 2.0 }
                        retracts.answered(key: key, status: status)
                    } catch {
                        let failures = retractRecordFailures[key, default: 0] + 1
                        retractRecordFailures[key] = failures
                        if failures < HostedAgentsLink.retractRecordAttempts {
                            inFlightRetractKeys.remove(key)
                            scheduleOutboundRetry()
                        } else {
                            // agent-mail keeps refusing, as one without the command would. This
                            // connection stops asking; the next one asks again.
                            if outboundRetryAfter.isEmpty { outboundRetryDelay = 2.0 }
                            retracts.unrecorded(key: key, status: status, detail: error.localizedDescription)
                        }
                    }
                case .notices:
                    let items = message.items ?? []
                    if !items.isEmpty {
                        try bridge.projectRelayNotices(items)
                        try enqueue(Wire.noticesAckFrame(noticeIDs: items.map(\.noticeID)))
                        mark(.checklists)
                    }
                case .cancelRequest:
                    if let requestID = message.requestID, !requestID.isEmpty {
                        _ = try? await mail.cancelRequest(
                            requestID: requestID,
                            reason: message.reason ?? "request expired"
                        )
                    }
                case .call:
                    guard let id = message.id, let deadlineMS = message.deadlineMS, let operation = message.operation else {
                        throw Wire.RelayError.invalidFrame
                    }
                    let deadline = Date(timeIntervalSince1970: Double(deadlineMS) / 1_000)
                    if operation.name == .mailWait {
                        try startWait(operation, id: id, deadline: deadline)
                    } else {
                        try await answer(operation, id: id, deadline: deadline)
                    }
                }
            }
        } catch {
            if !Task.isCancelled { HostedAgentsLink.log.debug("Hosted agents link stopped receiving") }
        }
    }

    /// close() fails a receive that URLSession still holds, so the reader ends with the link.
    private func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            guard !closed else { return continuation.resume(throwing: CancellationError()) }
            receiving = continuation
            socket.receive { [weak self] result in
                Task { @MainActor in
                    guard let self, let receiving = self.receiving else { return }
                    self.receiving = nil
                    receiving.resume(with: result)
                }
            }
        }
    }

    private func noteRules(_ rules: HostedRules) {
        lastRules = rules
        for problem in rules.problems {
            HostedAgentsLink.log.error("Rules not pushed to the relay: \(problem, privacy: .public)")
        }
        let pushed = rules.files.filter { $0.text != nil }.map { "~/" + $0.path }.joined(separator: ", ")
        if !pushed.isEmpty {
            HostedAgentsLink.log.notice("Rules pushed to the relay: \(pushed, privacy: .public)")
        }
    }

    private func startWait(_ operation: Wire.Operation, id: UUID, deadline: Date) throws {
        let chat = operation.arguments.chat
        guard mailWaits.count < 16, mailWaits[chat] == nil else {
            try enqueue(Wire.errorFrame(id: id, message: "The inbox already has an active wait or the Mac is busy."))
            return
        }
        // Keep receiving heartbeats and other calls during the inbox wait.
        mailWaits[chat] = Task { [weak self] in
            guard let self else { return }
            defer { mailWaits[chat] = nil }
            do { try await answer(operation, id: id, deadline: deadline) }
            catch { close("an inbox wait failed") }
        }
    }

    private func answer(_ operation: Wire.Operation, id: UUID, deadline: Date) async throws {
        guard !closed else { return }
        let reply: String
        do {
            let outcome = try await operation.run(store: store, mail: mail, deadline: deadline,
                                                  mailItemKind: { [linkStore] in linkStore.kind(of: $0) })
            reply = try outcome.frame(id: id)
        } catch {
            reply = try Wire.errorFrame(id: id, for: error)
        }
        try Task.checkCancellation()
        try enqueue(reply)
        mark(.mailBridge)
    }

    /// The heartbeat is also the clock for mail queued to hosted chats, so a row leaves within
    /// one heartbeat even when no file event or hosted call wakes the drain (a long message's row
    /// waited four minutes for a hosted call on 2026-12-11). It reads the mailbox database, which
    /// costs no agent-mail process, and wakes the drain only for a set of rows the previous
    /// heartbeat did not see, so a row held back by Wire.mayDeliver does not start agent-mail
    /// every 15 s.
    private func checkOutboundOnHeartbeat() {
        guard !readingOutbound, !closed else { return }
        readingOutbound = true
        Task { [weak self] in
            let outbound = await self?.waitingInStore()?.outbound
            guard let self else { return }
            readingOutbound = false
            guard let outbound, !closed else { return }
            if !outbound.isEmpty, outbound != heartbeatOutbound {
                mark(.mailBridge)
            }
            heartbeatOutbound = outbound
        }
    }

    /// What agent-mail's store holds for the relay, nil when it can't be read.
    private func waitingInStore() async -> MailDatabase.BridgeSignature? {
        await Task.detached(priority: .utility) { [reader = outboundReader] in
            reader.signature(includeInbox: false, includeBridge: true, allowCachedVersion: true)?.bridge
        }.value
    }

    private func scheduleOutboundRetry(for key: String? = nil) {
        guard !closed else { return }
        let delay = outboundRetryDelay
        if let key {
            outboundRetryAfter[key] = ContinuousClock.now + .seconds(delay)
        }
        guard outboundRetryTask == nil else { return }
        outboundRetryDelay = HostedAgentsLink.nextOutboundRetryDelay(after: delay)
        outboundRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.closed else { return }
            self.outboundRetryTask = nil
            self.mark(.mailBridge)
        }
    }

    private func drainMailBridge() async {
        // Mail to hosted chats that Alexander took back: ask this relay once per connection.
        if retracts.relayTakesRetract {
            for asked in retracts.underway where !inFlightRetractKeys.contains(asked.key) {
                guard !closed else { return }
                do {
                    try enqueue(Wire.retractFrame(key: asked.key, toChat: asked.chat))
                    inFlightRetractKeys.insert(asked.key)
                } catch {
                    HostedAgentsLink.log.debug("Pending retract flush failed")
                    scheduleOutboundRetry()
                    break
                }
            }
        }
        do {
            try bridge.flushPendingStopped { frame in
                try self.enqueue(frame)
            }
        } catch {
            HostedAgentsLink.log.debug("Pending continue_stopped flush failed")
            scheduleOutboundRetry()
        }
        // A drain follows every call and every changed inbox of a web chat, and mostly nothing waits. Each question to
        // agent-mail starts a program of about 0.1 s of CPU: 272 in four hours for 21 mails (2026-12-28). So the store is
        // read first.
        let waiting = await waitingInStore()
        if waiting.map({ !$0.notices.isEmpty || !$0.cancellations.isEmpty }) ?? true {
            do {
                try await bridge.drainLocalNotices { frame in
                    try self.enqueue(frame)
                }
            } catch {
                HostedAgentsLink.log.debug("Local agent-mail notices drain failed")
                scheduleOutboundRetry()
            }
        }
        guard waiting.map({ !$0.outbound.isEmpty }) ?? true else { return }
        do {
            let data = try await HostedAgentsLink.outboundRows(mail)
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            let now = ContinuousClock.now
            outboundRetryAfter = outboundRetryAfter.filter { $0.value > now }
            for row in rows {
                guard !closed else { return }
                guard let key = row["key"] as? String, !key.isEmpty,
                      !inFlightOutboundKeys.contains(key),
                      outboundRetryAfter[key] == nil else { continue }
                let kind = (row["kind"] as? String) ?? "message"
                let frame: String
                if kind == "dead_letter" || kind == "released",
                   let toChat = row["to_chat"] as? String,
                   let record = row["record"] as? [String: Any] {
                    frame = try Wire.senderRecordFrame(key: key, toChat: toChat, record: record)
                } else {
                    // A long message waits, unacked and not in flight, until this relay takes it.
                    guard Wire.mayDeliver(row, relayBlobMax: relayBlobMax) else { continue }
                    frame = try Wire.outboundDeliverFrame(from: row)
                }
                try enqueue(frame)
                inFlightOutboundKeys.insert(key)
            }
            if let earliest = outboundRetryAfter.values.min(), outboundRetryTask == nil, !closed {
                outboundRetryTask = Task { [weak self] in
                    try? await ContinuousClock().sleep(until: earliest)
                    guard !Task.isCancelled, let self, !self.closed else { return }
                    self.outboundRetryTask = nil
                    self.mark(.mailBridge)
                }
            }
        } catch {
            HostedAgentsLink.log.debug("Local agent-mail outbound drain failed")
            scheduleOutboundRetry()
        }
    }

    private func enqueue(_ reply: String) throws {
        guard !closed else { return }
        guard results.count < 128 else { throw Wire.RelayError.invalidFrame }
        results.append(reply)
        signals.continuation.yield(())
    }

    private func send(_ text: String) async throws {
        try await socket.send(.string(text))
    }

    private func watchHeartbeat() async {
        do {
            while !Task.isCancelled {
                let deadline = lastInbound + .seconds(45)
                try await ContinuousClock().sleep(until: deadline)
                if lastInbound + .seconds(45) <= .now { return }
            }
        } catch {}
    }
}
