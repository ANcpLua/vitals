import Foundation
import VitalsCore

/// The scolding canary: which commands are tests, who pays for them, and when the bird comes and goes. All processes are invented.
func runTestLoadChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL  test load: \(message)"); exit(1) }
    }
    for (line, command) in [
        ("dotnet test Shop.Tests.csproj", "dotnet test"), ("/usr/local/share/dotnet/dotnet exec --depsfile a.json /x/testhost.dll --port 1", "dotnet test"),
        ("dotnet build", nil), ("dotnet /x/MSBuild.dll /nodemode:1", nil), ("/usr/bin/swift-test --filter A", "swift test"), ("swift build", nil),
        ("/usr/bin/swift-build -c release", nil), ("swift-frontend -c a.swift", nil), ("bun test", "bun test"), ("bun run test", "bun run test"),
        ("bun run dev", nil), ("bash ./pack.sh check", "./pack.sh check"), ("bash ./pack.sh /tmp/out", nil),
        ("/x/python3 /x/bin/heavy ./pack.sh check", "./pack.sh check"), ("python3 /x/bin/heavy dotnet build", nil), ("python3 -m pytest -q", "pytest"),
        ("python3 server.py", nil), ("/x/release/selftest", "selftest"), ("/x/vitals hosted-agents-selftest", "selftest"), ("/x/vitals bar", nil),
        ("/x/bin/Shop.Tests --filter-uid 1", "test program"), ("zsh -c swift test", nil), ("bash", nil), ("", nil)
    ] as [(String, String?)] {
        let found = TestLoad.command(of: line.split(separator: " ").map(String.init))
        expect(found == command, "\"\(line)\" reads as \(found ?? "no test")")
    }

    func process(_ pid: Int32, _ parent: Int32, _ cpu: Double) -> ProcessView {
        ProcessView(pid: pid, ppid: parent, name: "p\(pid)", cpuPercent: cpu, footprintBytes: nil, residentBytes: 0)
    }
    // An agent (10) runs a shell (11), heavy (12), the script (13) and below it a compiler (14) and a selftest (15). 20 is a browser.
    let processes = [process(10, 1, 3), process(11, 10, 0), process(12, 11, 0), process(13, 12, 0), process(14, 13, 300),
                     process(15, 13, 120), process(20, 1, 40), process(30, 30, 5)]
    let lines: [Int32: [String]] = [12: ["python3", "/x/heavy", "./pack.sh", "check"], 13: ["bash", "./pack.sh", "check"], 14: ["swift-frontend"],
                                    15: ["/x/selftest"], 11: ["zsh", "-c", "cd /private/name && ./pack.sh check"]]
    var read: [Int32] = []
    let runs = TestLoad.runs(processes, arguments: { read.append($0); return lines[$0] }, age: { _ in 60 })
    expect(runs == [TestRun(pid: 12, command: "./pack.sh check", cpuPercent: 420, seconds: 60)], "the run and what it started read \(runs)")
    expect(Set(read).count == read.count, "a command line is read twice")
    expect(TestLoad.runs(processes, arguments: { _ in ["swift", "build"] }, age: { _ in 60 }).isEmpty, "a build alone is a test run")
    expect(TestWatch.areTheReason(runs, used: 800) && !TestWatch.areTheReason(runs, used: 900)
               && !TestWatch.areTheReason([TestRun(pid: 1, command: "bun test", cpuPercent: 90, seconds: 60)], used: 100),
           "tests are blamed for the work of others or for less than a core")

    /// Reads every 5 s and returns when the bird came.
    func play(_ watch: inout TestWatch, from: Double, to: Double, load: Double, heat: Int = 0, runs: [TestRun], used: Double = 500,
              mayShow: Bool = true) -> [Double] {
        stride(from: from, to: to, by: 5).filter { now in
            let look = watch.wantsLook(at: now, load: load, heat: heat)
            return watch.step(at: now, load: load, cores: 10, runs: look ? runs : nil, used: used, mayShow: mayShow)
        }
    }
    var watch = TestWatch()
    expect(play(&watch, from: 0, to: 100, load: 0.6, runs: runs) == [30], "the bird does not come once, after 30 s")
    expect(watch.warning?.bars == [CanaryWarning.Bar(command: "./pack.sh check", percent: 42)] && watch.warning?.percent == 60,
           "the bird says \(String(describing: watch.warning))")
    expect(play(&watch, from: 100, to: 110, load: 0.1, runs: []).isEmpty && watch.warning != nil, "a short pause sends the bird away")
    expect(play(&watch, from: 110, to: 130, load: 0.1, runs: []).isEmpty && watch.warning == nil, "the bird stays after the load is gone")
    expect(play(&watch, from: 130, to: 200, load: 0.9, runs: runs).isEmpty && watch.warning != nil, "the bird comes twice for one run")
    let call = CanaryCall(at: Date(timeIntervalSince1970: 2), load: 0.6, cores: 10, runs: runs, processes: processes)
    expect(call.at == 2_000 && call.percent == 60 && call.runs == [CanaryCall.Run(command: "./pack.sh check", percent: 42, pids: [12, 11, 10])],
           "the agent is told \(call)")
    let next = [TestRun(pid: 99, command: "bun test", cpuPercent: 420, seconds: 60)]
    expect(play(&watch, from: 200, to: 220, load: 0.9, runs: next) == [200], "the next run brings no bird")

    var hot = TestWatch(), build = TestWatch(), short = TestWatch(), film = TestWatch(), slept = TestWatch()
    expect(play(&hot, from: 0, to: 20, load: 0.3, heat: 2, runs: runs) == [0], "heat alone does not bring the bird at once")
    expect(play(&build, from: 0, to: 100, load: 0.9, runs: []).isEmpty && build.warning == nil, "a load without tests brings the bird")
    expect(play(&short, from: 0, to: 100, load: 0.9, runs: [TestRun(pid: 5, command: "bun test", cpuPercent: 500, seconds: 4)]).isEmpty,
           "a test of four seconds brings the bird")
    expect(play(&film, from: 0, to: 60, load: 0.9, runs: runs, mayShow: false).isEmpty
               && play(&film, from: 60, to: 80, load: 0.9, runs: runs) == [60], "the bird disturbs a film, or is lost after it")
    var away = TestWatch(), called: [[Int32]] = []
    let small = TestRun(pid: 77, command: "bun test", cpuPercent: 40, seconds: 60)
    for now in stride(from: 0.0, to: 100, by: 5) {
        let look = away.wantsLook(at: now, load: 0.9, heat: 0)
        _ = away.step(at: now, load: 0.9, cores: 10, runs: look ? runs + [small] : nil, used: 500, mayShow: false)
        if !away.calls.isEmpty { called.append(away.calls.map(\.pid)) }
    }
    expect(called == [[12]], "behind a full-screen app, or beside a small test, the agents called are \(called)")
    _ = play(&slept, from: 0, to: 25, load: 0.9, runs: runs)
    expect(!slept.wantsLook(at: 4_000, load: 0.9, heat: 0), "sleep counts as load")
    expect(LauncherStatus.canaries(.example).badge == "!" && LauncherStatus.canaries(nil).badge == nil, "the button hides the warning")
    expect(CanaryWarning.example.spoken.contains("dotnet test uses 48 %."), "VoiceOver reads \(CanaryWarning.example.spoken)")
    print("ok    test load: test commands and builds apart, the topmost run with all it started, once per run after 30 s or when hot")
}
