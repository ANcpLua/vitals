import AppKit
import VitalsCore

/// The window **Guard** with an invented guard. The real one is never read or touched, and no window is shown.
@MainActor
enum GuardMenuChecks {
    static let on = GuardState(installed: true, report: GuardReport(
        Data(#"{"menuBar":"run","windows":"run","adapters":"run","cpuPercent10m":1.4,"ramMB":120}"#.utf8), age: 1))

    @MainActor private final class Fake {
        var state = GuardMenuChecks.on
        var answer = GuardRemoval.Outcome.cancelled
        var asked = 0
        var during: [String] = []
    }

    static func run() async throws {
        let fake = Fake()
        var feature: GuardMenu!
        feature = GuardMenu(read: { fake.state }, remove: {
            fake.asked += 1
            fake.during = feature.menu().items.map(\.title)
            // A second press while macOS asks.
            await feature.removeGuard()
            if fake.answer == .removed { fake.state = .none }
            return fake.answer
        })
        func rows() -> [MenuListRow] {
            let panel = feature.panel()
            panel.reload()
            return panel.rows.compactMap { $0 as? MenuListRow }
        }
        func expect(_ condition: Bool, _ message: String) throws {
            if !condition { throw CommandError.failure("Guard: \(message) \(rows().map(\.title)), asked \(fake.asked) times") }
        }
        try expect(rows().map(\.title) == ["The guard is on.", "Remove the guard…"] && fake.asked == 0, "the window does not open with its state and one button.")
        guard let button = rows().last else { return }
        try expect(button.isActionable && button.canBecomeKeyView && button.accessibilityRole() == .button
                       && (button.accessibilityValue() as? String)?.contains("password") == true, "the button cannot be reached or does not name the password.")
        try expect(feature.slice.entry()?.status.tone == .good, "the button in the menu does not say that the guard is on.")

        await feature.removeGuard()
        try expect(fake.asked == 1 && fake.during == ["The guard is on.", "", "Removing…"], "a second press asked again, or the row does not say that it waits: \(fake.during).")
        try expect(rows().map(\.title) == ["The guard is on.", "Not removed: you cancelled it.", "Remove the guard…"], "a cancelled removal is not told.")

        var told = 0
        feature.onStatusChange = { told += 1 }
        fake.answer = .removed
        guard rows().last?.accessibilityPerformPress() == true else { throw CommandError.failure("Guard: the button takes no press.") }
        for _ in 0..<100 where told == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try expect(fake.asked == 2 && told == 1, "a press did not ask once, or the menu was not told.")
        try expect(rows().map(\.title) == ["There is no guard."] && feature.slice.entry()?.status.badge == "–", "without a guard the window still offers to remove it.")
    }
}
