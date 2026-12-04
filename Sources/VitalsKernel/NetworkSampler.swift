import Darwin
import Foundation
import VitalsCore

/// Per-process network counters. There is no public API for these; the only
/// supported source is `/usr/bin/nettop`, so this is the one place in the
/// kernel that spawns a process. It costs a few hundred milliseconds of CPU
/// per call, which is why the menu keeps it off by default.
public enum NetworkSampler {
    public static let executable = "/usr/bin/nettop"
    private static let queue = DispatchQueue(label: "dev.ancplua.vitals.nettop", qos: .utility)

    private final class CancellationSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var process: Process?

        func attach(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.process = process
            return true
        }

        func clear() {
            lock.lock()
            process = nil
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let running = process
            lock.unlock()
            if let running, running.isRunning { running.terminate() }
        }
    }

    public static func capture() -> Result<NetworkFrame, MetricsError> {
        run(slot: nil)
    }

    /// Runs `nettop` off the Swift cooperative thread pool and terminates the
    /// child immediately if the calling task is cancelled (e.g. menu closed).
    public static func captureAsync() async -> Result<NetworkFrame, MetricsError>? {
        let slot = CancellationSlot()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: run(slot: slot))
                }
            }
        } onCancel: {
            slot.cancel()
        }
    }

    private static func run(slot: CancellationSlot?) -> Result<NetworkFrame, MetricsError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-P", "-L", "1", "-J", "bytes_in,bytes_out"]
        process.environment = ["LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        if let slot, !slot.attach(process) {
            return .failure(.unexpected(name: "nettop cancelled", value: 0))
        }
        defer { slot?.clear() }
        do {
            try process.run()
        } catch {
            return .failure(.missing(name: executable))
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        guard process.terminationStatus == 0 else {
            return .failure(.unexpected(name: "nettop exit status", value: Int(process.terminationStatus)))
        }
        return .success(NetworkFrame(
            monotonicNanos: started,
            counters: Network.parse(String(decoding: data, as: UTF8.self))
        ))
    }
}
