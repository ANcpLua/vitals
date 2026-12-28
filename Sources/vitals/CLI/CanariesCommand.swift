import AppKit
import VitalsCore
import VitalsKernel

enum CanariesCommand {
    @MainActor
    static func run(_ arguments: [String]) throws {
        switch arguments.first {
        case nil: Printer.out(Canaries.report)
        case "tests": try tests()
        case "example": example()
        case "runs":
            let log = TestRunsMenu.read()
            Printer.out(log.summary)
            for line in log.lines { Printer.out("\(line.at.formatted(.iso8601))  \(line.title)\n  \(line.detail)") }
        default: throw CommandError.usage("canaries [tests | runs | example]")
        }
    }

    /// What the bird would see now, over about a second. Whether the load lasts, only the running app knows.
    private static func tests() throws {
        let sample = try SystemCommands.sample()
        let used = sample.cpuPercent ?? 0, heat = ThermalPressure.level
        let runs = TestRunReader.runs(sample)
        let warning = CanaryWarning(load: used / 100 / Double(max(1, sample.cores)), cores: Int(sample.cores), runs: runs)
        Printer.out("\(warning.loadText) Heat \(heat) of 4.")
        for bar in warning.bars { Printer.out("  \(bar.command)  \(bar.percent) %") }
        let busy = Double(warning.percent) > TestWatch.busy * 100 || heat >= TestWatch.hot
        Printer.out(runs.isEmpty ? "No test run is among the busiest processes."
            : !TestWatch.areTheReason(runs, used: used) ? "Tests run, and they are not the reason."
            : busy ? "Tests are the reason. The bird warns when this lasts \(Int(TestWatch.lasting)) seconds, or at once when the heat is \(TestWatch.hot) or more."
            : "Tests are what runs, and the Mac is not busy enough for the bird.")
    }

    /// The bird with invented numbers, until it is closed.
    @MainActor
    private static func example() {
        let application = AccessoryApplication.shared()
        let panel = CanaryWarningPanel()
        panel.onClosed = { NSApp.terminate(nil) }
        panel.show(.example)
        withExtendedLifetime(panel) { application.run() }
    }
}
