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

    public init(executable: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agent-mail")) {
        self.executable = executable
    }

    // GUI launches commonly lack the shell's Homebrew PATH.
    public static var codexExecutable: URL {
        let paths = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex").path,
                     "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "/Applications/Codex.app/Contents/Resources/codex"]
        return URL(fileURLWithPath: paths.first(where: FileManager.default.isExecutableFile(atPath:)) ?? paths[1])
    }

    public func queueInstruction(thread: UUID, text: String, codex: URL) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 16_000 else { throw AgentMailError.invalidMessage }
        guard !text.utf8.contains(0) else { throw AgentMailError.failed("Codex instructions cannot contain a null character.") }
        let arguments = ["queue", "--thread", thread.uuidString.lowercased(), "--message=" + text]
        _ = try await Self.blocking { try run(arguments, body: nil, command: codex) }
    }

    public func roster(snapshot: Bool = false) async throws -> [AgentMailPeer] {
        try await call(snapshot ? ["list", "--json", "--snapshot"] : ["list", "--json"])
    }

    public func read(retainingReplies: Bool = false) async throws -> [AgentMailMessage] {
        try await call(retainingReplies ? ["--human", "read", "--retain-replies"] : ["--human", "read"])
    }

    public func pollReplies() async throws -> [AgentMailMessage] {
        try await call(["--human", "read", "--replies-only"])
    }

    public func send(to address: String, text: String, requestReply: Bool = false,
                     deliveryKey: UUID? = nil) async throws -> AgentMailReceipt {
        var arguments = ["--human", "send"]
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

    public func reply(to replyID: String, text: String) async throws -> AgentMailReceipt {
        try await call(["--human", "reply", "--", replyID], body: text)
    }

    public enum CloudMail: Sendable {
        /// `urgent` asks one recipient to answer before its next tool call; it implies a request.
        case send(to: String, text: String, requestReply: Bool, urgent: Bool = false)
        case read
        case wait(seconds: Int)
        case reply(id: String, text: String)
    }

    /// Preserve agent-mail's full JSON, including its peer-data notes and delivery receipts.
    public func cloud(_ operation: CloudMail, chat: String, deadline: Date) async throws -> Data {
        let arguments: [String]
        let body: String?
        switch operation {
        case let .send(to, text, requestReply, urgent):
            let broadcast = ["all", "@all"].contains(to)
            if urgent && broadcast { throw AgentMailError.failed("urgent needs one address, not all") }
            let flags = (urgent ? ["--urgent"] : []) + (requestReply ? ["--request-reply"] : [])
            arguments = broadcast ? ["all"] + flags : ["send"] + flags + ["--", to]
            body = text
        case .read:
            arguments = ["read"]
            body = nil
        case .wait(let seconds):
            arguments = ["wait", "--seconds", String(seconds)]
            body = nil
        case let .reply(id, text):
            arguments = ["reply", "--", id]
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
    private func run(_ arguments: [String], body: String?, command: URL? = nil,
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
        let program = command ?? executable
        if let cloud {
            guard !cloud.lifetime.isCancelled else { throw CancellationError() }
            guard cloud.deadline > .now else { throw AgentMailError.failed("The agent-mail call expired before launch.") }
        }
        let pid = try spawn(program.path, arguments, input: fileno(input), output: fileno(output), diagnostic: fileno(diagnostic))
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
            throw AgentMailError.failed(detail.isEmpty ? "\(program.lastPathComponent) exited with status \(code)." : detail)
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
        guard posix_spawn(&child, path, &actions, &attributes, &argv, environ) == 0 else {
            throw AgentMailError.unavailable(path)
        }
        return child
    }

    private static func blocking<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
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
