import Foundation
import VitalsCore
import VitalsKernel

// An adapter is written by anybody, so nothing it prints may stop the menu, and a button must say
// when its adapter is in trouble instead of showing an old answer as if it were new.

@MainActor
func runAdapterChecks() async {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("adapters: \(message)") }
    }
    var board = AdapterBoard()
    expect(LauncherStatus.adapter(board.entries["disk"]).tone == .neutral, "an adapter that was not asked yet looks like an answer")
    expect(board.take("disk\t{\"text\": \"81 % used\", \"state\": \"look\", \"badge\": \"2\", \"rows\": [{\"text\": \"one\", \"detail\": \"more\"}, {\"text\": \"two\"}]}") == "disk",
           "an answer changed nothing")
    let disk = LauncherStatus.adapter(board.entries["disk"])
    expect(disk == LauncherStatus(.attention, "81 % used", count: 2), "an answer reads \(disk)")
    expect(board.entries["disk"]?.answer?.rows == [.init(text: "one", detail: "more"), .init(text: "two")], "the rows were lost")
    expect(board.take("disk\t{\"text\":\"81 % used\",\"state\":\"look\",\"badge\":2,\"rows\":[{\"text\":\"one\",\"detail\":\"more\"},{\"text\":\"two\"}]}") == nil,
           "the same answer counts as a change")
    for trouble in AdapterBoard.Trouble.allCases where trouble.rawValue.hasPrefix("!") {
        board.take("disk\t\(trouble.rawValue)")
        let status = LauncherStatus.adapter(board.entries["disk"])
        expect(status.text == "81 % used · \(trouble.text)" && status.tone != .good && status.badge != nil,
               "\(trouble.rawValue) reads \(status)")
    }
    board.take("disk\t{\"text\": \"80 % used\"}")
    expect(LauncherStatus.adapter(board.entries["disk"]) == LauncherStatus(.neutral, "80 % used"), "an answer does not end the trouble")
    for broken in ["disk\tnot json", "disk\t[1]", "disk\t{\"state\": \"fine\"}", "disk\t"] {
        board.take(broken)
        expect(LauncherStatus.adapter(board.entries["disk"]).tone == .bad, "\(broken) passed as an answer")
    }
    expect(board.take("no tab") == nil && board.take("\t{\"text\": \"nobody\"}") == nil && board.entries.count == 1, "a line without a name was taken")
    board.take("rows\t{\"text\": \"a\", \"rows\": [{\"detail\": \"no text\"}]}")
    expect(board.entries["rows"]?.answer?.text == "a", "a broken row took the answer with it")
    board.hostStopped(["disk", "never"])
    expect(board.entries["disk"]?.trouble == .stopped && board.entries["never"]?.trouble == .stopped, "a stopped host leaves old answers looking current")

    let slow = Data("{\"menuBar\":\"slow\",\"windows\":\"run\",\"adapters\":\"run\",\"cpuPercent10m\":3.14,\"ramMB\":212}\n".utf8)
    let report = GuardReport(slow, age: 1)
    expect(report?.isSlowed == true && report?.text == "Vitals itself: 3.1 % of one core over 10 min, 212 MB · slowed down",
           "the guard's report reads \(report?.text ?? "nothing")")
    expect(GuardReport(slow, age: 600) == nil, "the report of a guard that no longer runs is shown as current")
    expect(GuardReport(Data("{}".utf8), age: 1) == nil, "an empty report is taken")

    let defaults = UserDefaults(suiteName: "vitals.guard.check")!
    defer { defaults.removePersistentDomain(forName: "vitals.guard.check") }
    let usual = GuardReportFile.configured(defaults)
    defaults.set("here/state", forKey: GuardReportFile.pathKey)
    let relative = GuardReportFile.configured(defaults)
    defaults.set("/tmp/example.state", forKey: GuardReportFile.pathKey)
    expect(usual.path == "/var/run/vitals-guard.state" && relative == usual && GuardReportFile.configured(defaults).path == "/tmp/example.state",
           "a trial of the guard cannot say where its report is, or something else than a full path counts")

    await runAdapterHostCheck(expect)
    print("ok    adapters: answers, trouble, a host that ends and starts again, the guard's report")
}

@MainActor
private final class Seen { var texts: [String] = [] }

/// A stand-in for the host that answers once and ends, so that the restart shows. The real host is
/// checked by core/test/enforce.py and, in the packed app, by `vitals adapters`.
@MainActor
private func runAdapterHostCheck(_ expect: @MainActor (Bool, String) -> Void) async {
    let place = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-adapters-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: place) }
    let adapter = place.appendingPathComponent("adapters/disk", isDirectory: true)
    let program = place.appendingPathComponent("host")
    do {
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: place.appendingPathComponent("adapters/notes"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: adapter.appendingPathComponent("run"))
        try Data("Disk\n".utf8).write(to: adapter.appendingPathComponent("title"))
        try Data("""
        #!/bin/sh
        echo x >> "$1/../starts"
        n=$(wc -l < "$1/../starts" | tr -d ' ')
        printf 'disk\\t{"text": "start %s"}\\n' "$n"
        [ "$n" = 1 ] || cat > /dev/null
        echo gone > "$1/../gone"
        """.utf8).write(to: program)
        for file in [adapter.appendingPathComponent("run"), program] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
    } catch { fail("adapters: \(error.localizedDescription)") }

    let host = AdapterHost(program: program, folder: place.appendingPathComponent("adapters"))
    expect(host.adapters == [AdapterHost.Adapter(name: "disk", title: "Disk", symbol: nil)], "found \(host.adapters)")
    let seen = Seen()
    host.onChange = { seen.texts.append(LauncherStatus.adapter(host.board.entries["disk"]).text) }
    host.start(pause: .milliseconds(50))
    for _ in 0..<100 where seen.texts.count < 3 { try? await Task.sleep(for: .milliseconds(50)) }
    expect(seen.texts == ["start 1", "start 1 · is not running at the moment", "start 2"], "a host that ended once was seen as \(seen.texts)")
    let gone = place.appendingPathComponent("gone")
    try? FileManager.default.removeItem(at: gone)
    host.stop()
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: gone.path) { try? await Task.sleep(for: .milliseconds(50)) }
    expect(FileManager.default.fileExists(atPath: gone.path), "the host outlives the app that started it")
}
