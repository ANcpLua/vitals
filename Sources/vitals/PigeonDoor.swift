import AppKit
import VitalsCore
import VitalsKernel

/// Opens **Message agents**, which is Pigeon's window since 2026-12-29, with a message to begin or as it was. Vitals
/// only asks: launchd starts Pigeon, so it is no child of Vitals, goes on when Vitals ends, and the guard never holds
/// it. Nothing is sent from here.
@MainActor
enum PigeonDoor {
    static let app = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Pigeon.app")
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: app.path) }

    /// The text that **Message** on an agent's card begins with, in Alexander's words. The agent answers in its own
    /// chat: a reply through agent-mail would be a tool call.
    static let keepWarm = "Just reply with a dot like so \".\" no summary, no tool calls, to keep your cache warm."

    static func open(_ request: ComposeRequest? = nil) {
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
