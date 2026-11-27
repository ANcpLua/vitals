import Darwin
import Foundation
import VitalsCore

public enum AgentMailError: LocalizedError, Equatable {
    case unavailable(String), failed(String), invalidResponse, invalidMessage

    public var errorDescription: String? {
        switch self {
        case .unavailable(let path): "Cannot launch agent-mail at \(path)."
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

    public func roster() async throws -> [AgentMailPeer] {
        try await call(["list", "--json"])
    }

    public func read() async throws -> [AgentMailMessage] {
        try await call(["--human", "read"])
    }

    public func send(to address: String, text: String, requestReply: Bool = false) async throws -> AgentMailReceipt {
        var arguments = ["--human", "send"]
        if requestReply { arguments.append("--request-reply") }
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
    private func run(_ arguments: [String], body: String?) throws -> Data {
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
        let pid = try spawn(arguments, input: fileno(input), output: fileno(output), diagnostic: fileno(diagnostic))
        var status: Int32 = 0
        var waited: pid_t
        repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
        guard waited == pid else {
            throw AgentMailError.failed("Could not confirm that agent-mail finished.")
        }
        let signal = status & 0x7f
        let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        if code != 0 {
            let stream = FileHandle(fileDescriptor: fileno(diagnostic), closeOnDealloc: false)
            try stream.seek(toOffset: 0)
            let detail = String(decoding: try stream.read(upToCount: 2048) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentMailError.failed(detail.isEmpty ? "agent-mail exited with status \(code)." : detail)
        }
        let stream = FileHandle(fileDescriptor: fileno(output), closeOnDealloc: false)
        try stream.seek(toOffset: 0)
        return try stream.readToEnd() ?? Data()
    }

    private func spawn(_ arguments: [String], input: Int32, output: Int32, diagnostic: Int32) throws -> pid_t {
        let path = executable.path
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
