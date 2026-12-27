import AppKit
import VitalsCore
import VitalsKernel

/// Notes when a key last went to a window of Vitals, for the installer that waits for a pause in the typing
/// before it restarts the app (`TypingPause`). It keeps that moment and nothing of what was typed, and writes it
/// every two seconds at most. Between keys it does nothing.
@MainActor
final class TypingWatch {
    private let mark: TypingMark
    private var monitor: Any?
    private var written = Date.distantPast

    init(mark: TypingMark = TypingMark()) {
        self.mark = mark
    }

    func start() {
        guard monitor == nil else { return }
        // AppKit calls a local monitor on the main thread, for keys that go to this app's own windows only.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.keyWentDown() }
            return event
        }
    }

    /// Seconds since a key last went down anywhere on the Mac, in whichever app, and nothing of what was typed.
    /// A window that returns after a restart asks it before it takes the keyboard.
    nonisolated static func secondsSinceKeyAnywhere() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    func keyWentDown(at now: Date = .now) {
        guard now.timeIntervalSince(written) >= 2 else { return }
        written = now
        mark.touch(at: now)
    }
}

/// `vitals typing-pause [FILE]`: returns once nobody has typed in a window of Vitals for half a minute, which is at
/// once when nobody types. Exit 75 says that somebody typed on for five minutes. `install.sh` asks it before it
/// swaps the app; FILE is another mark than the app's, for checks.
enum TypingPauseCommand {
    static func run(_ arguments: [String]) throws -> Int32 {
        guard arguments.count <= 1 else { throw CommandError.usage("typing-pause [FILE]") }
        let mark = arguments.first.map { TypingMark(url: URL(fileURLWithPath: $0)) } ?? TypingMark()
        let start = Date()
        var said = false
        while true {
            let now = Date()
            switch TypingPause.step(lastKey: mark.last, now: now, waited: now.timeIntervalSince(start)) {
            case .go:
                return 0
            case .stillTyping:
                Printer.err("Somebody has typed in Vitals for \(Int(TypingPause.patience / 60)) minutes without a pause.")
                return 75
            case .wait(let seconds):
                if !said {
                    Printer.err("Somebody is typing in Vitals. Waiting for a pause of \(Int(TypingPause.quiet)) seconds.")
                    said = true
                }
                Thread.sleep(forTimeInterval: seconds)
            }
        }
    }
}
