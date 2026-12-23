import Foundation
import VitalsClaude
import VitalsCore

enum Notifier {
    static func deliver(_ kind: AlarmKind, snapshot: Snapshot) {
        deliver(message: message(for: kind, snapshot: snapshot), title: "Vitals")
    }

    static func message(for kind: AlarmKind, snapshot: Snapshot) -> String {
        switch kind {
        case .diskLow:
            "Disk low, \(diskDetail(snapshot.disk))"
        case .memoryRed:
            "Memory pressure red, \(Format.gib(snapshot.memory.available)) available"
        }
    }

    static func deliver(_ alert: ClaudeAlert) {
        deliver(message: alert.message, title: alert.title)
    }

    static func deliver(_ alert: GeminiUsageAlert) {
        deliver(message: alert.message, title: alert.title)
    }

    /// In the menu app the banner is Vitals' own and a click opens the menu. The command line has
    /// no menu to open and ends too soon, so it sends the banner through osascript.
    private static func deliver(message: String, title: String) {
        if Thread.isMainThread, MainActor.assumeIsolated({ AppNotifications.shared.active }) {
            MainActor.assumeIsolated {
                AppNotifications.shared.announce(title: title, message: message, sound: nil, target: .menu)
            }
        } else {
            script(message: message, title: title)
        }
    }

    private static func script(message: String, title: String) {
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
