import Darwin
import Foundation
import VitalsCore

public enum AgentMailError: LocalizedError, Equatable {
    case unavailable(String), failed(String), invalidResponse, invalidMessage

    public var errorDescription: String? {
        switch self {
        case .unavailable(let path): "Cannot launch executable at \(path)."
        case .failed(let detail): detail
        case .invalidResponse: "agent-mail returned an unreadable response."
        case .invalidMessage: "Enter a message of 1 to 16,000 UTF-8 bytes."
        }
    }
}

public struct AgentMailClient: Sendable {
    private let executable: URL
    /// A mailbox folder of its own for agent-mail (`AGENT_MAIL_STATE`), or nil for the Mac's mailbox.
    private let state: URL?

    /// - Parameter state: The folder of a test mailbox. agent-mail then reads and writes there
    ///   and leaves the Mac's own mailbox alone.
    public init(executable: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agent-mail"),
                state: URL? = nil) {
        self.executable = executable
        self.state = state
    }

    public func roster(snapshot: Bool = false) async throws -> [AgentMailPeer] {
        try await call(snapshot ? ["list", "--json", "--snapshot"] : ["list", "--json"])
    }

    /// The same list with each chat's title, model and prompt cache.
    public func listings() async throws -> [AgentMailListing] {
        try await call(["list", "--json"])
    }

    /// The inboxes that read mail now, read without reconciling turns, for the relay's mirror.
    public func reachableRoster() async throws -> [AgentMailReachablePeer] {
        try await call(["list", "--json", "--snapshot", "--reachable"])
    }

    public func read(retainingReplies: Bool = false) async throws -> [AgentMailMessage] {
        let inbox: Inbox = try await call(retainingReplies ? ["--human", "read", "--retain-replies"] : ["--human", "read"])
        return inbox.messages
    }

    public func pollReplies() async throws -> [AgentMailMessage] {
        let inbox: Inbox = try await call(["--human", "read", "--replies-only"])
        return inbox.messages
    }

    /// What a read of `@human` returns. Beside messages it can hold agent-mail's own records, which have neither
    /// `from` nor `text`: until 2026-12-26 one of them made the whole read unreadable, and agent-mail deletes a
    /// record once it was read. A dead letter is kept as a line from agent-mail, because for a request that its
    /// recipient closed nothing else tells Alexander; any other record is passed over.
    private struct Inbox: Decodable {
        let messages: [AgentMailMessage]

        private struct Record: Decodable {
            let kind: String?
            let recipient: String?
            let dead: String?
            let preview: String?
        }

        init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            var found: [AgentMailMessage] = []
            while !list.isAtEnd {
                if let message = try? list.decode(AgentMailMessage.self) {
                    found.append(message)
                } else {
                    let record = try list.decode(Record.self)
                    if let line = AgentMailMessage.record(kind: record.kind, recipient: record.recipient,
                                                          dead: record.dead, preview: record.preview) {
                        found.append(line)
                    }
                }
            }
            messages = found
        }
    }

    public func send(to address: String, text: String, requestReply: Bool = false,
                     deliveryKey: UUID? = nil, proof: String? = nil) async throws -> AgentMailReceipt {
        var arguments = ["--human", "send"]
        if let proof { arguments += ["--proof", proof] }
        if requestReply { arguments.append("--request-reply") }
        if let deliveryKey { arguments += ["--delivery-key", deliveryKey.uuidString.lowercased()] }
        arguments += ["--", address.hasPrefix("@") ? address : "@\(address)"]
        return try await call(arguments, body: text)
    }

    public func broadcast(text: String, requestReply: Bool = false) async throws -> AgentMailReceipt {
        var arguments = ["--human", "all"]
        if requestReply { arguments.append("--request-reply") }
        return try await call(arguments, body: text)
    }

    public func reply(to replyID: String, text: String, proof: String? = nil) async throws -> AgentMailReceipt {
        try await call(["--human", "reply"] + (proof.map { ["--proof", $0] } ?? []) + ["--", replyID], body: text)
    }

    public enum CloudMail: Sendable {
        /// `urgent` asks one recipient to answer before its next tool call; it implies a request.
        case send(
            to: String,
            text: String,
            requestReply: Bool,
            urgent: Bool = false,
            wakeCold: Bool = false,
            key: UUID? = nil,
            via: String? = nil,
            thread: UUID? = nil,
            hop: Int? = nil,
            queued: Bool = false,
            inReplyTo: String? = nil,
            released: Bool = false,
            /// The relay's request ID, used as the request's tag so its queuedForMac receipt and
            /// the answer's in_reply_to agree (agent-mail `send --request-id`, 2026-12-05).
            requestID: String? = nil
        )
        case read
        case wait(seconds: Int)
        case reply(
            id: String,
            text: String,
            key: UUID? = nil,
            via: String? = nil,
            thread: UUID? = nil,
            hop: Int? = nil,
            queued: Bool = false
        )
    }

    /// Preserve agent-mail's full JSON, including its peer-data notes and delivery receipts.
    public func cloud(_ operation: CloudMail, chat: String, deadline: Date) async throws -> Data {
        let arguments: [String]
        let body: String?
        switch operation {
        case let .send(to, text, requestReply, urgent, wakeCold, key, via, thread, hop, queued, inReplyTo, released,
                       requestID):
            let broadcast = ["all", "@all"].contains(to)
            if urgent && broadcast { throw AgentMailError.failed("urgent needs one address, not all") }
            if wakeCold && broadcast { throw AgentMailError.failed("wake_cold needs one address, not all") }
            var flags: [String] = []
            if urgent { flags.append("--urgent") }
            if requestReply { flags.append("--request-reply") }
            if !broadcast, wakeCold { flags.append("--wake-cold") }
            // The relay confirms a message by this key (agents-relay GET /confirm, 2026-12-21), so a
            // broadcast carries it too, as its message ID: agent-mail has no delivery key for `all`.
            if let key { flags += [broadcast ? "--message-id" : "--delivery-key", key.uuidString.lowercased()] }
            if let via, !via.isEmpty { flags += ["--via", via] }
            if let thread { flags += ["--thread", thread.uuidString.lowercased()] }
            if let hop { flags += ["--hop", String(hop)] }
            if !broadcast, queued { flags.append("--queued") }
            if !broadcast, let inReplyTo, !inReplyTo.isEmpty { flags += ["--in-reply-to", inReplyTo] }
            if !broadcast, released { flags.append("--released") }
            if !broadcast, requestReply || urgent, let requestID, !requestID.isEmpty {
                flags += ["--request-id", requestID]
            }
            arguments = broadcast ? ["all"] + flags : ["send"] + flags + ["--", to]
            body = text
        case .read:
            arguments = ["read"]
            body = nil
        case .wait(let seconds):
            arguments = ["wait", "--seconds", String(seconds)]
            body = nil
        case let .reply(id, text, key, via, thread, hop, queued):
            var flags: [String] = []
            if let key { flags += ["--delivery-key", key.uuidString.lowercased()] }
            if let via, !via.isEmpty { flags += ["--via", via] }
            if let thread { flags += ["--thread", thread.uuidString.lowercased()] }
            if let hop { flags += ["--hop", String(hop)] }
            if queued { flags.append("--queued") }
            arguments = ["reply"] + flags + ["--", id]
            body = text
        }
        let lifetime = CloudProcessLifetime()
        return try await withTaskCancellationHandler {
            try await Self.blocking {
                try run(["--cloud", chat] + arguments, body: body, cloud: (deadline, lifetime))
            }
        } onCancel: {
            lifetime.cancel()
        }
    }

    // MARK: - Internal agent-mail v2 bridge subcommands

    public func syncHosted(_ jsonArray: Data) async throws -> Data {
        try await bridge(["_sync-hosted"], body: String(decoding: jsonArray, as: UTF8.self))
    }

    /// With `blobs`, agent-mail also lists long messages, each with `blob: {sha256, text}`
    /// (2026-12-11); without it they stay queued. An agent-mail from before that exits 2 on the flag.
    public func outboundList(blobs: Bool = false) async throws -> Data {
        try await bridge(blobs ? ["_outbound-list", "--blobs"] : ["_outbound-list"])
    }

    public func outboundAck(key: String, status: String, reason: String? = nil) async throws -> Data {
        var args = ["_outbound-ack", key, "--status", status]
        if let reason, !reason.isEmpty { args += ["--reason", reason] }
        return try await bridge(args)
    }

    public func heldRelease(messageID: String) async throws -> Data {
        try await bridge(["_held-release", messageID])
    }

    public func heldDrop(messageID: String) async throws -> Data {
        try await bridge(["_held-drop", messageID])
    }

    /// Takes one unread mail out of one inbox (agent-mail since 2026-12-24). The answer's `state` is
    /// `removed`, `delivered`, `gone`, or `atRelay` with `chat` and `key` for mail to a web chat,
    /// which agent-mail then holds back until `queueRelayRemoved` records the relay's answer.
    public func queueDrop(messageID: String, recipientID: String) async throws -> Data {
        try await bridge(["_queue-drop", messageID, recipientID])
    }

    /// Puts a mail back that `queueDrop` removed, while agent-mail keeps it (10 minutes; agent-mail
    /// since 2026-12-26). The answer's `state` is `restored` with the `id` and the `recipient` the
    /// mail has from now on, `gone`, `atRelay` or `notRemoved`.
    public func queueRestore(messageID: String, recipientID: String) async throws -> Data {
        try await bridge(["_queue-restore", messageID, recipientID])
    }

    /// Records what the relay's `retract_ack` said: `removed`, `read` or `gone`. It can be repeated.
    public func queueRelayRemoved(key: String, status: String) async throws -> Data {
        try await bridge(["_queue-drop", key, "--relay-removed", status])
    }

    public func stoppedContinue(messageID: String) async throws -> Data {
        try await bridge(["_stopped-continue", messageID])
    }

    public func stoppedDismiss(messageID: String) async throws -> Data {
        try await bridge(["_stopped-dismiss", messageID])
    }

    public func cancelRequest(requestID: String, reason: String = "request expired") async throws -> Data {
        try await bridge(["_cancel-request", requestID, "--reason", reason])
    }

    public func noticesPop() async throws -> Data {
        try await bridge(["_notices-pop"])
    }

    public func noticesAck(_ ids: [String]) async throws -> Data {
        guard !ids.isEmpty else { return Data("{\"acked\":[]}".utf8) }
        return try await bridge(["_notices-ack"] + ids)
    }

    /// Injects a trusted 1-line Vitals UI human checklist event into a reachable local session.
    public func vitalsEvent(to recipient: String, text: String) async throws -> Data {
        let target = recipient.hasPrefix("@") ? recipient : "@\(recipient)"
        return try await bridge(["_vitals-event", "--", target], body: text)
    }

    /// Signs one local `agy` chat out (`agent-mail leave`), so that mail no longer wakes it, until the chat registers
    /// again. Does nothing for a chat that has no inbox or is signed out. Blocks; call it off the main thread.
    public func signOut(agyChat session: String) throws {
        func isTheChat(_ other: String) -> Bool { other.lowercased() == session.lowercased() }
        let peers = try JSONDecoder().decode([AgentMailPeer].self, from: run(["list", "--json", "--snapshot"], body: nil))
        guard let peer = peers.first(where: { $0.harnessKind == .agy && isTheChat($0.session) }), peer.signedOut == nil else { return }
        struct Left: Decodable { let session: String }
        let left = try JSONDecoder().decode(Left.self, from: run(["leave", "@\(peer.name)"], body: nil))
        guard isTheChat(left.session) else { throw AgentMailError.invalidResponse }
    }

    private func bridge(_ arguments: [String], body: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        return try await Self.blocking { try run(arguments, body: body) }
    }

    private func call<Value: Decodable & Sendable>(_ arguments: [String], body: String? = nil) async throws -> Value {
        if let body, body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || body.utf8.count > 16_000 {
            throw AgentMailError.invalidMessage
        }
        try Task.checkCancellation()
        let data = try await Self.blocking { try run(arguments, body: body) }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw AgentMailError.invalidResponse
        }
    }

    // Anonymous files let the child read and write all three streams independently.
    // waitpid observes even a child that exited before the parent started waiting.
    private func run(_ arguments: [String], body: String?,
                     cloud: (deadline: Date, lifetime: CloudProcessLifetime)? = nil) throws -> Data {
        func scratch() throws -> UnsafeMutablePointer<FILE> {
            guard let file = tmpfile() else {
                throw AgentMailError.failed("Could not open temporary agent-mail streams.")
            }
            return file
        }
        let input = try scratch()
        defer { fclose(input) }
        let output = try scratch()
        defer { fclose(output) }
        let diagnostic = try scratch()
        defer { fclose(diagnostic) }

        if let body {
            let stream = FileHandle(fileDescriptor: fileno(input), closeOnDealloc: false)
            try stream.write(contentsOf: Data(body.utf8))
            try stream.seek(toOffset: 0)
        }
        if let cloud {
            guard !cloud.lifetime.isCancelled else { throw CancellationError() }
            guard cloud.deadline > .now else { throw AgentMailError.failed("The agent-mail call expired before launch.") }
        }
        let pid = try spawn(executable.path, arguments, input: fileno(input), output: fileno(output), diagnostic: fileno(diagnostic))
        var status: Int32 = 0
        var waited: pid_t = 0
        var timedOut = false
        if let cloud {
            let wake = cloud.lifetime.wake
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
            source.setEventHandler { wake.signal() }
            source.resume()
            repeat { waited = waitpid(pid, &status, WNOHANG) } while waited < 0 && errno == EINTR
            if waited == 0 {
                let remaining = max(0, cloud.deadline.timeIntervalSinceNow)
                timedOut = wake.wait(timeout: .now() + remaining) == .timedOut
                // This worker owns waitpid. The child PID cannot be reused until it is reaped.
                if timedOut || cloud.lifetime.isCancelled { kill(pid, SIGKILL) }
            }
            source.cancel()
        }
        if waited == 0 {
            repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
        }
        guard waited == pid else {
            throw AgentMailError.failed("Could not confirm that agent-mail finished.")
        }
        if cloud?.lifetime.isCancelled == true { throw CancellationError() }
        if timedOut { throw AgentMailError.failed("agent-mail timed out. Check the inbox before retrying.") }
        let signal = status & 0x7f
        let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        if code != 0 {
            let stream = FileHandle(fileDescriptor: fileno(diagnostic), closeOnDealloc: false)
            try stream.seek(toOffset: 0)
            let detail = String(decoding: try stream.read(upToCount: 2048) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentMailError.failed(detail.isEmpty ? "\(executable.lastPathComponent) exited with status \(code)." : detail)
        }
        let stream = FileHandle(fileDescriptor: fileno(output), closeOnDealloc: false)
        try stream.seek(toOffset: 0)
        return try stream.readToEnd() ?? Data()
    }

    private func spawn(_ path: String, _ arguments: [String], input: Int32, output: Int32, diagnostic: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw AgentMailError.unavailable(path) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, diagnostic, STDERR_FILENO) == 0 else {
            throw AgentMailError.unavailable(path)
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw AgentMailError.unavailable(path) }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            throw AgentMailError.unavailable(path)
        }
        var argv = ([path] + arguments).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard !argv.contains(nil) else { throw AgentMailError.unavailable(path) }
        argv.append(nil)
        var child: pid_t = 0
        guard let state else {
            guard posix_spawn(&child, path, &actions, &attributes, &argv, environ) == 0 else {
                throw AgentMailError.unavailable(path)
            }
            return child
        }
        // A test mailbox: the child gets this process's environment with its own AGENT_MAIL_STATE.
        var variables = ProcessInfo.processInfo.environment
        variables["AGENT_MAIL_STATE"] = state.path
        var envp = variables.map { strdup("\($0.key)=\($0.value)") }
        defer { envp.forEach { free($0) } }
        guard !envp.contains(nil) else { throw AgentMailError.unavailable(path) }
        envp.append(nil)
        guard posix_spawn(&child, path, &actions, &attributes, &argv, &envp) == 0 else {
            throw AgentMailError.unavailable(path)
        }
        return child
    }

    private static func blocking<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result(catching: operation))
            }
        }
    }
}

/// Cancellation wakes the same worker that waits for and reaps the subprocess.
private final class CloudProcessLifetime: @unchecked Sendable {
    let wake = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
        wake.signal()
    }
}
