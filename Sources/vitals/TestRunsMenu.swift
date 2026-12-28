import AppKit
import VitalsCore

/// The window behind **Test runs** in Canaries: who ran a whole test suite, and what they would be told.
@MainActor
final class TestRunsMenu {
    private let window = WindowSlot()

    static func read() -> TestRunLog {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/interoception/suites.jsonl")
        return TestRunLog((try? String(contentsOf: file, encoding: .utf8)) ?? "")
    }

    func toggle(activating: Bool = true, log: @escaping @MainActor () -> TestRunLog = TestRunsMenu.read) {
        window.toggle(activating: activating) {
            MenuListPanel(title: "Test runs", autosaveName: "VitalsTestRunsPanel", width: 560, height: 420, source: { Self.menu(log()) })
        }
    }

    static func menu(_ log: TestRunLog, calendar: Calendar = .current) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(.label(log.summary))
        if !log.lines.contains(where: \.told) { menu.addItem(.label("Agents are told nothing yet. This list shows whether it would help.")) }
        var day = ""
        for line in log.lines.prefix(100) {
            let itsDay = line.at.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "en_GB")))
            if itsDay != day {
                menu.addItem(.separator())
                menu.addItem(.label(itsDay))
                day = itsDay
            }
            let time = line.at.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "en_GB")))
            let item = NSMenuItem.label("\(time) · \(line.title)", color: line.again ? Palette.primary : Palette.secondary)
            item.toolTip = line.detail
            menu.addItem(item)
        }
        return menu
    }
}
