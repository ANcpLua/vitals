import Foundation
import VitalsCore

/// One-shot CLI lookup using agent-mail's local registered roster.
enum RegisteredRoster {
    static func snapshot() -> [AgentMailPeer] {
        let home = ProcessInfo.processInfo.environment["HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil
        } ?? FileManager.default.homeDirectoryForCurrentUser
        let process = Process()
        process.executableURL = home.appendingPathComponent(".local/bin/agent-mail")
        process.arguments = ["list", "--json", "--snapshot"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        do {
            try process.run()
        } catch { return [] }
        // Drain stdout while the child runs, including rosters larger than a pipe buffer.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return (try? JSONDecoder().decode([AgentMailPeer].self, from: data)) ?? []
    }
}
