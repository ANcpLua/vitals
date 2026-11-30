import Foundation
import VitalsClaude
import VitalsCore

enum Notifier {
    static func deliver(_ kind: AlarmKind, snapshot: Snapshot) {
        let message: String
        switch kind {
        case .diskLow:
            message = "Disk available \(Format.gb(snapshot.disk.available))"
        case .memoryRed:
            message = "Memory pressure red, \(Format.gib(snapshot.memory.available)) available"
        }
        deliver(message: message, title: "Vitals")
    }

    static func deliver(_ alert: ClaudeAlert) {
        deliver(message: alert.message, title: alert.title)
    }

    /// A banner for new checklist items, off the main thread because osascript takes a moment.
    static func deliverWaiting(title: String, message: String) {
        Task.detached(priority: .utility) { deliver(message: message, title: title) }
    }

    private static func deliver(message: String, title: String) {
        let script = "display notification \"\(escape(message))\" with title \"\(escape(title))\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        do {
            try process.run()
        } catch {
            FileHandle.standardError.write(Data("vitals: notification failed: \(error)\n".utf8))
            return
        }
        process.waitUntilExit()
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
