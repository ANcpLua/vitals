import Foundation
import os
import VitalsCore

/// Fetches Gemini quota bars asynchronously by invoking `agy usage --json`.
/// `agy usage` is a standalone utility subcommand and never attaches to a shared server.
public actor GeminiUsageClient {
    /// Background cadence: `agy usage` hits Google's quota endpoint and takes ~1-2 s, so
    /// automatic polls stay at 5 minutes while manual Refresh runs immediately.
    public static let pollInterval: TimeInterval = 300

    private let executableOverride: String?
    private let timeout: TimeInterval

    public init(executablePath: String? = nil, timeout: TimeInterval = 15) {
        self.executableOverride = executablePath
        self.timeout = timeout
    }

    public static func resolveExecutable(
        homeDirectory: URL = GeminiHome.defaultHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let fm = FileManager.default
        var candidates = [
            homeDirectory.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
        if let rawPath = environment["PATH"] {
            for entry in rawPath.split(separator: ":") where !entry.isEmpty {
                candidates.append(URL(fileURLWithPath: String(entry), isDirectory: true).appendingPathComponent("agy").path)
            }
        }
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public func fetch(now: Date = Date()) async -> GeminiUsageSnapshot {
        guard let executable = executableOverride ?? Self.resolveExecutable() else {
            return GeminiUsageSnapshot(usage: .notInstalled, capturedAt: now)
        }
        let result = await OneAtATime.largePrograms.run { [timeout] in await Self.runUsageCommand(executable: executable, timeout: timeout) }
        switch result {
        case let .success(data):
            do {
                let rows = try GeminiUsageParser.parse(data, now: now)
                guard !rows.isEmpty else {
                    return GeminiUsageSnapshot(usage: .unavailable("No Gemini usage limits"), capturedAt: now)
                }
                return GeminiUsageSnapshot(usage: .available(rows), capturedAt: now)
            } catch {
                return GeminiUsageSnapshot(usage: .unavailable("Gemini usage could not be parsed"), capturedAt: now)
            }
        case let .failure(message):
            return GeminiUsageSnapshot(usage: .unavailable(message), capturedAt: now)
        }
    }

    private enum CommandResult: Sendable {
        case success(Data)
        case failure(String)
    }

    private static func runUsageCommand(executable: String, timeout: TimeInterval) async -> CommandResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["usage", "--json"]
            var env = ProcessInfo.processInfo.environment
            // Keep `agy usage` isolated from any parent agy session's loopback LS credentials.
            for key in env.keys where key.hasPrefix("ANTIGRAVITY_") {
                env.removeValue(forKey: key)
            }
            process.environment = env
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice

            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (CommandResult) -> Void = { value in
                let shouldResume = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume { continuation.resume(returning: value) }
            }

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if process.isRunning { process.terminate() }
                finish(.failure("Gemini usage timed out"))
            }
            timer.resume()

            process.terminationHandler = { proc in
                timer.cancel()
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                guard proc.terminationStatus == 0 else {
                    finish(.failure("Gemini usage is unavailable"))
                    return
                }
                finish(.success(data))
            }

            do {
                try process.run()
            } catch {
                timer.cancel()
                finish(.failure("Gemini usage is unavailable"))
            }
        }
    }
}
