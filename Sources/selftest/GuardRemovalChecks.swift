import Foundation
import VitalsCore

/// Nothing here runs a removal: the steps are compared with the core's own, and the script is only compiled.
func runGuardRemovalChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("guard: \(message)") }
    }
    let report = GuardReport(Data(#"{"menuBar":"slow","windows":"run","adapters":"run","cpuPercent10m":2.5,"ramMB":150}"#.utf8), age: 1)
    let on = GuardState(installed: true, report: report)
    expect(on == report.map(GuardState.on) && GuardState(installed: true, report: nil) == .silent
               && GuardState(installed: false, report: report) == .none, "the state does not follow the files and the report")
    expect(LauncherStatus.guarding(on).tone == .good && LauncherStatus.guarding(.silent).badge == "!"
               && LauncherStatus.guarding(.none).badge == "–", "the button hides whether a guard runs")
    expect(on.detail.contains("2.5 % of one core") && GuardState.none.detail.contains(GuardRemoval.wayBack),
           "the window does not say what the guard measured, or how it comes back")

    let refused = "0:206: execution error: The administrator user name or password was incorrect. (-60007)\n"
    expect(GuardRemoval.outcome(error: "0:206: execution error: Vom Benutzer abgebrochen. (-128)\n", installed: true) == .cancelled,
           "Cancel in a German dialog is an error")
    expect(GuardRemoval.outcome(error: refused, installed: true) == .failed("The administrator user name or password was incorrect. (-60007)"),
           "a refused password is not told in macOS' words")
    expect(GuardRemoval.outcome(error: "", installed: true).text == "Not removed: macOS gave no reason."
               && GuardRemoval.outcome(error: "", installed: false) == .removed, "the files do not decide whether it is gone")

    // The core is sealed and says how its guard is taken out. Vitals does the same and nothing else.
    let core = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../core/install-guard.sh").standardized
    let installer = (try? String(contentsOf: core, encoding: .utf8)) ?? ""
    for line in ["label=\(GuardRemoval.label)\n", "tool=/Library/PrivilegedHelperTools/$label\n", "plist=/Library/LaunchDaemons/$label.plist\n",
                 "    launchctl bootout \"system/$label\" 2>/dev/null || true\n    rm -f \"$plist\" \"$tool\" /var/run/vitals-guard.state\n    echo"] {
        expect(installer.contains(line), "core/install-guard.sh removes the guard in another way than Vitals: no \(line)")
    }
    let script = GuardRemoval.arguments[1]
    expect(script == "do shell script \"/bin/launchctl bootout system/dev.ancplua.vitals-guard 2>/dev/null; /bin/rm -f "
               + "/Library/LaunchDaemons/dev.ancplua.vitals-guard.plist /Library/PrivilegedHelperTools/dev.ancplua.vitals-guard "
               + "/var/run/vitals-guard.state\" with prompt \"Vitals wants to remove its guard. After that nothing limits Vitals from outside.\" "
               + "with administrator privileges", "what runs as root is another text: \(script)")
    let compiled = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-guard-\(UUID().uuidString).scpt")
    defer { try? FileManager.default.removeItem(at: compiled) }
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
    compiler.arguments = ["-o", compiled.path] + GuardRemoval.arguments
    try? compiler.run()
    compiler.waitUntilExit()
    expect(compiler.terminationStatus == 0, "macOS cannot read the script that asks for the password")
    print("ok    guard: its state, what a removal runs as root, and how Cancel and a wrong password read")
}
