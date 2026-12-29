import Foundation
import VitalsCore

public enum GuardRemover {
    public static func isInstalled() -> Bool {
        [GuardRemoval.tool, GuardRemoval.plist].contains(where: FileManager.default.fileExists(atPath:))
    }

    public static func state() -> GuardState {
        GuardState(installed: isInstalled(), report: GuardReportFile.read())
    }

    /// Shows macOS' own password dialog and waits for the answer, off the main thread, so that the menu goes on.
    /// The dialog belongs to macOS and not to osascript: the guard may pause osascript, and the keyboard stays free.
    public static func remove() async -> GuardRemoval.Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), errors = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = GuardRemoval.arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = errors
                do { try process.run() } catch {
                    return continuation.resume(returning: .failed(error.localizedDescription))
                }
                let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                continuation.resume(returning: GuardRemoval.outcome(error: said, installed: isInstalled()))
            }
        }
    }
}
