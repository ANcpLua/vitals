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
    /// The banner carries the sound, so a Focus that silences notifications silences it too.
    static func deliverWaiting(title: String, message: String, sound: String?) {
        Task.detached(priority: .utility) { deliver(message: message, title: title, sound: sound) }
    }

    static func script(message: String, title: String, sound: String? = nil) -> String {
        "display notification \"\(escape(message))\" with title \"\(escape(title))\""
            + (sound.map { " sound name \"\(escape($0))\"" } ?? "")
    }

    private static func deliver(message: String, title: String, sound: String? = nil) {
        let script = script(message: message, title: title, sound: sound)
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
