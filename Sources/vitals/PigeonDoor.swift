import AppKit
import VitalsCore
import VitalsKernel

/// Opens **Message agents**, which is Pigeon's window since 2026-12-29, with a message to begin or as it was. Vitals
/// only asks: launchd starts Pigeon, so it is no child of Vitals, goes on when Vitals ends, and the guard never holds
/// it. Nothing is sent from here.
@MainActor
enum PigeonDoor {
    static let app = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Pigeon.app")
    /// The first Pigeon held the link and had no window. Vitals updates itself and may be ahead of it.
    static var hasWindow: Bool {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return info["PigeonHasWindow"] as? Bool == true
    }

    /// The text that **Message** on an agent's card begins with, in Alexander's words. The agent answers in its own
    /// chat: a reply through agent-mail would be a tool call.
    static let keepWarm = "Just reply with a dot like so \".\" no summary, no tool calls, to keep your cache warm."

    static func open(_ request: ComposeRequest? = nil) {
        guard hasWindow else { return NSSound.beep() }
        if let request {
            do { try ComposeRequestBox().put(request) } catch { return NSSound.beep() }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { @Sendable _, error in
            if error != nil { DispatchQueue.main.async { NSSound.beep() } }
        }
    }
}
