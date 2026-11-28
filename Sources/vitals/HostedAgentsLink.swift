import Darwin
import Foundation
import Network
import OSLog
import VitalsCore
import VitalsKernel

private typealias Wire = HostedAgentsProtocol

struct HostedAgentsConfiguration {
    static let preference = "HostedAgentsURL"
    static let keyName = "Agents Relay Link Token"

    let url: URL
    let token: String

    static func load(endpoint: String? = UserDefaults.standard.string(forKey: preference),
                     registry: URL = KeyRegisterStore.url()) -> Self? {
        guard let endpoint, let parsed = URLComponents(string: endpoint), let url = parsed.url,
              let host = parsed.host?.lowercased(), !host.isEmpty, parsed.path == "/link",
              parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              parsed.scheme == "wss" || (parsed.scheme == "ws" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              case .success(let register?) = KeyRegisterStore.load(from: registry),
              case .file(let path)? = register.keys.first(where: { $0.name == keyName })?.storage,
              let token = readToken(path: (path as NSString).expandingTildeInPath) else { return nil }
        return Self(url: url, token: token)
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
final class HostedAgentsLink {
    fileprivate static let log = Logger(subsystem: "dev.ancplua.vitals", category: "hosted-agents")
    fileprivate struct Dirty: OptionSet {
        let rawValue: Int
        static let checklists = Self(rawValue: 1)
        static let roster = Self(rawValue: 2)
    }

    private let configuration: HostedAgentsConfiguration
    private let store: ChecklistStore
    private let mail: AgentMailClient
    private let monitor = NWPathMonitor()
    private var checklistWatch: DispatchSourceFileSystemObject?
    private lazy var rosterWatch = AgentMailObservation(database: .local) { [weak self] roster, _ in
        if roster { self?.connection?.mark(.roster) }
    }
    private var loop: Task<Void, Never>?
    private var backoff: Task<Void, Never>?
    private var connection: HostedAgentsConnection?
    private var previousPath: NWPath?

    init(configuration: HostedAgentsConfiguration, store: ChecklistStore = ChecklistStore(),
         mail: AgentMailClient = AgentMailClient()) {
        self.configuration = configuration
        self.store = store
        self.mail = mail
    }

    func start() {
        guard loop == nil else { return }
        rosterWatch.start()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, let old = self.previousPath else {
                    self?.previousPath = path
                    return
                }
                guard old != path else { return }
                self.previousPath = path
                self.backoff?.cancel()
                self.connection?.close()
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.ancplua.vitals.hosted-agents.network"))
        loop = Task { [weak self] in await self?.reconnect() }
    }

    func stop() {
        monitor.cancel()
        rosterWatch.stop()
        checklistWatch?.cancel()
        checklistWatch = nil
        backoff?.cancel()
        connection?.close()
        loop?.cancel()
        loop = nil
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
            connection?.close()
            return
        }
        connection?.mark(.checklists)
    }

    private func reconnect() async {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: settings, delegate: NoRelayRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var delay = 1.0
        while !Task.isCancelled {
            do {
                try watchChecklists()
                var request = URLRequest(url: configuration.url)
                request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
                let connected = HostedAgentsConnection(socket: session.webSocketTask(with: request), store: store, mail: mail)
                connection = connected
                let activeSince = ContinuousClock.now
                await connected.run()
                connection = nil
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
    private let socket: URLSessionWebSocketTask
    private let store: ChecklistStore
    private let mail: AgentMailClient
    private let signals = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var dirty: HostedAgentsLink.Dirty = []
    private var results: [String] = []
    private var lastRoster: [AgentMailPeer]?
    private var lastInbound = ContinuousClock.now
    private var sentRevisions: [String: Int] = [:]

    init(socket: URLSessionWebSocketTask, store: ChecklistStore, mail: AgentMailClient) {
        self.socket = socket
        self.store = store
        self.mail = mail
    }

    func mark(_ section: HostedAgentsLink.Dirty) {
        dirty.formUnion(section)
        signals.continuation.yield(())
    }

    func close() {
        socket.cancel(with: .goingAway, reason: nil)
        signals.continuation.finish()
    }

    func run() async {
        socket.maximumMessageSize = Wire.maxFrameBytes
        socket.resume()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.writeFrames() }
            group.addTask { await self.readFrames() }
            group.addTask { await self.watchHeartbeat() }
            await group.next()
            close()
            group.cancelAll()
        }
    }

    private func loadChecklists() async throws -> [WorkChecklist] {
        try await Task.detached(priority: .utility) { [store] in try store.lists() }.value
    }

    private func writeFrames() async {
        do {
            let lists = try await loadChecklists()
            let peers = try await mail.roster(snapshot: true)
            try await send(Wire.encode("snapshot", fields: [
                "version": Wire.version, "checklists": try Wire.json(lists),
                "roster": try Wire.rosterJSON(peers)
            ]))
            sentRevisions = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0.revision) })
            lastRoster = peers
            for await _ in signals.stream {
                try Task.checkCancellation()
                let replies = results
                results.removeAll()
                for reply in replies { try await send(reply) }
                let changes = dirty
                dirty = []
                if changes.contains(.checklists) {
                    let lists = try await loadChecklists()
                    let revisions = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0.revision) })
                    if revisions != sentRevisions {
                        try await send(Wire.encode("checklists", fields: ["checklists": try Wire.json(lists)]))
                        sentRevisions = revisions
                    }
                }
                if changes.contains(.roster) {
                    let peers = try await mail.roster(snapshot: true)
                    if peers != lastRoster {
                        try await send(Wire.encode("roster", fields: ["roster": try Wire.rosterJSON(peers)]))
                        lastRoster = peers
                    }
                }
            }
        } catch {
            if !Task.isCancelled { HostedAgentsLink.log.debug("Hosted agents link stopped sending") }
        }
    }

    private func readFrames() async {
        do {
            while !Task.isCancelled {
                guard case .string(let text) = try await socket.receive() else { throw Wire.RelayError.invalidFrame }
                lastInbound = .now
                let message = try JSONDecoder().decode(Wire.Frame.self, from: Data(text.utf8))
                guard message.type == .call else { continue }
                guard let id = message.id, let deadline = message.deadlineMS, let operation = message.operation else {
                    throw Wire.RelayError.invalidFrame
                }
                let reply: String
                do {
                    let outcome = try await operation.run(store: store, mail: mail,
                                                          deadline: Date(timeIntervalSince1970: Double(deadline) / 1000))
                    reply = try outcome.frame(id: id)
                } catch {
                    reply = try Wire.errorFrame(id: id, message: error.localizedDescription)
                }
                try Task.checkCancellation()
                guard results.count < 32 else { throw Wire.RelayError.invalidFrame }
                results.append(reply)
                signals.continuation.yield(())
            }
        } catch {
            if !Task.isCancelled { HostedAgentsLink.log.debug("Hosted agents link stopped receiving") }
        }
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
