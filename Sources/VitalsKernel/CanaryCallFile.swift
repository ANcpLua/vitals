import Foundation
import VitalsCore

/// Where interoception reads that tests brought the canary. Only the last one counts.
public enum CanaryCallFile {
    public static func write(_ call: CanaryCall) {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Vitals/canary.json")
        // An agent that isn't told is no reason to disturb the readings.
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(call).write(to: file, options: .atomic)
    }
}
