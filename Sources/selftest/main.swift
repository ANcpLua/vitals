import Darwin
import Foundation
import VitalsCore
import VitalsKernel

// Proves the name memoization: capture A warms the cache, capture B must not
// re-read (no proc_name refetches beyond newborn pids) and must hand back the
// very same String storage capture A produced. CLT-only machines have no
// XCTest/swift-testing, so this is a plain executable: swift run selftest

func fail(_ message: String) -> Never {
    print("FAIL  \(message)")
    exit(1)
}

switch CommandLine.arguments.dropFirst().first {
case "clipboard-bench":
    runClipboardBench(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
case "clipboard-fixture":
    writeClipboardFixture(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
case "mail-queue-fixture":
    writeMailQueueFixture(Array(CommandLine.arguments.dropFirst(2)))
    exit(0)
default:
    break
}

guard case let .success(first) = Sampler.capture() else { fail("capture A errored") }
let fetchesAfterA = Sampler.nameFetches.withLock { $0 }
guard case let .success(second) = Sampler.capture() else { fail("capture B errored") }
let refetched = Sampler.nameFetches.withLock { $0 } - fetchesAfterA

print("ok    capture A: \(first.processes.count) processes, \(fetchesAfterA) name fetches")
print("ok    capture B: \(second.processes.count) processes, \(refetched) name fetches")

guard second.processes.count > 100 else { fail("implausibly few processes sampled") }
guard second.disk.freeBytes <= second.disk.totalBytes else {
    fail("immediate disk capacity exceeds total capacity")
}
guard second.disk.freeBytes <= second.disk.availableBytes,
      second.disk.availableBytes <= second.disk.totalBytes,
      second.disk.purgeableBytes == second.disk.availableBytes - second.disk.freeBytes else {
    fail("important-usage disk capacity out of bounds")
}
guard refetched < second.processes.count / 10 else {
    fail("capture B re-read \(refetched) names — memoization not effective")
}
guard case let .success(lightweight) = Sampler.capture(refreshPurgeableDisk: false, includeProcessFootprint: false) else {
    fail("lightweight capture errored")
}
guard lightweight.processes.count > 100,
      lightweight.processes.allSatisfy({ $0.footprintBytes == nil }),
      second.processes.contains(where: { $0.footprintBytes != nil }) else {
    fail("includeProcessFootprint flag did not toggle proc_pid_rusage footprint reads")
}
// A process that turns into another program is known by its new name: `exec agy` in a shell that has run for
// a while is an agy session (GeminiSessionStore asks only those).
do {
    let shell = Process(), input = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "read -r _; exec /bin/sleep 60"]
    shell.standardInput = input
    do { try shell.run() } catch { fail("a shell did not start: \(error)") }
    defer { shell.terminate() }
    func name() -> String? {
        guard case let .success(frame) = Sampler.capture(refreshPurgeableDisk: false, includeProcessFootprint: false) else { return nil }
        return frame.processes.first { $0.pid == shell.processIdentifier }?.name
    }
    guard let before = name(), before != "sleep" else { fail("the shell is not in the sample") }
    input.fileHandleForWriting.write(Data("go\n".utf8))
    let end = Date().addingTimeInterval(20)
    while name() != "sleep" {
        guard Date() < end else { fail("a shell that became sleep is still called \(name() ?? "nothing")") }
        usleep(50_000)
    }
    print("ok    a process that turned into another program has its new name")
}
print("ok    lightweight capture omits process footprint while keeping process CPU samples")
print(
    "ok    disk: \(second.disk.freeBytes) bytes free now, "
        + "\(second.disk.purgeableBytes) bytes purgeable "
        + "(\(second.disk.availableBytes) bytes available for important usage)"
)

let diskFetchesBefore = Sampler.purgeableDiskFetches.withLock { $0 }
guard case let .success(cachedDisk) = Sampler.disk("/System/Volumes/Data", refreshPurgeable: false) else {
    fail("cached disk read errored")
}
guard cachedDisk.freeBytes <= cachedDisk.availableBytes,
      cachedDisk.availableBytes <= cachedDisk.totalBytes,
      cachedDisk.purgeableBytes == cachedDisk.availableBytes - cachedDisk.freeBytes else {
    fail("cached disk capacity out of bounds")
}
guard Sampler.purgeableDiskFetches.withLock({ $0 }) == diskFetchesBefore else {
    fail("cached disk read did not reuse purgeable capacity within TTL")
}
print("ok    disk purgeable capacity stays cached within TTL")

// Object identity: only observable for heap-backed strings; names within
// Swift's 15-byte small-string limit live inline and never allocate.
let firstNames = Dictionary(
    first.processes.map { ($0.pid, $0.name) },
    uniquingKeysWith: { name, _ in name }
)
var checked = 0
var shared = 0
for process in second.processes where process.name.utf8.count > 15 {
    guard var nameA = firstNames[process.pid] else { continue }
    var nameB = process.name
    let baseA = nameA.withUTF8 { UInt(bitPattern: $0.baseAddress) }
    let baseB = nameB.withUTF8 { UInt(bitPattern: $0.baseAddress) }
    checked += 1
    if baseA == baseB { shared += 1 }
}

guard checked > 0 else { fail("no heap-backed names to compare") }
guard shared == checked else {
    fail("identity: only \(shared)/\(checked) names share storage — copies were made")
}
print("ok    identity: \(shared)/\(checked) heap-backed names are the same object as capture A's")

func process(_ cpu: Double, name: String = "worker") -> ProcessView {
    ProcessView(
        pid: 42,
        ppid: 1,
        name: name,
        cpuPercent: cpu,
        footprintBytes: 1,
        residentBytes: 1
    )
}

var smoother = ProcessCPUSmoother(response: 0.3)
let baseline = smoother.smooth([process(10)])[0].cpuPercent!
let burst = smoother.smooth([process(110)])[0].cpuPercent!
let recovery = smoother.smooth([process(10)])[0].cpuPercent!
guard baseline == 10 else { fail("smoother changed its baseline") }
guard abs(burst - 40) < 0.001 else { fail("smoother did not damp a one-sample burst") }
guard abs(recovery - 31) < 0.001 else { fail("smoother did not decay predictably") }

var multicore = ProcessCPUSmoother(response: 0.3)
guard multicore.smooth([process(180)])[0].cpuPercent == 180 else {
    fail("smoother capped a valid multicore value")
}

_ = smoother.smooth([])
guard smoother.smooth([process(90)])[0].cpuPercent == 90 else {
    fail("smoother retained a terminated process")
}
guard smoother.smooth([process(120, name: "replacement")])[0].cpuPercent == 120 else {
    fail("smoother mixed different process identities")
}
print("ok    process CPU smoothing dampens bursts without capping multicore usage")

// 60 s window: a process idling at 5% that spikes to 300% for one sample
// every 10 samples must keep the spike in its ring, rank above a steady 50%
// worker, and linger for `grace` samples after it exits.
var history = ProcessCPUHistory(capacity: 30, grace: 5)
func worker(_ pid: Int32, _ cpu: Double, name: String) -> ProcessView {
    ProcessView(pid: pid, ppid: 1, name: name, cpuPercent: cpu, footprintBytes: 1, residentBytes: 1)
}
for tick in 0..<30 {
    let bursty = worker(7, tick % 10 == 9 ? 300 : 5, name: "bursty")
    history.record([bursty, worker(8, 50, name: "steady")])
}
let ranked = history.tracks()
guard ranked.map(\.last.name) == ["bursty", "steady"] else {
    fail("history ranked by latest value, not by window peak: \(ranked.map(\.last.name))")
}
guard ranked[0].peak == 300, ranked[0].samples.count == 30,
      ranked[0].samples.filter({ $0 == 300 }).count == 3 else {
    fail("burst samples were lost from the ring")
}
guard ranked[0].samples.last == 300, ranked[0].samples.first == 5 else {
    fail("ring is not ordered oldest to newest")
}
guard ranked[0].isAlive else { fail("live process reported as exited") }
for _ in 0..<5 {
    history.record([worker(8, 50, name: "steady")])
}
guard let lingering = history.track(ProcessCPUHistory.Identity(worker(7, 0, name: "bursty"))),
      !lingering.isAlive, lingering.samples.suffix(5).allSatisfy({ $0 == nil }) else {
    fail("exited process did not linger for the grace period")
}
history.record([worker(8, 50, name: "steady")])
guard history.track(ProcessCPUHistory.Identity(worker(7, 0, name: "bursty"))) == nil else {
    fail("exited process outlived the grace period")
}
let grouped = history.series([
    ProcessCPUHistory.Identity(worker(8, 0, name: "steady")),
    ProcessCPUHistory.Identity(worker(9, 0, name: "absent"))
])
guard grouped.count == 30, grouped.allSatisfy({ $0 == 50 }) else {
    fail("group series did not sum member windows")
}
print("ok    60 s history keeps one-sample bursts visible and ranks by window peak")

// nettop parsing and per-interval rates. Process names may contain dots.
let nettopA = """
,bytes_in,bytes_out,
launchd.1,0,0,
com.apple.WebKit.Networking.4242,1000,500,
Claude.777,20000,3000,
garbage line
"""
let nettopB = """
,bytes_in,bytes_out,
launchd.1,0,0,
com.apple.WebKit.Networking.4242,3000,500,
Claude.777,10000,4000,
"""
let frameA = NetworkFrame(monotonicNanos: 0, counters: Network.parse(nettopA))
let frameB = NetworkFrame(monotonicNanos: 2_000_000_000, counters: Network.parse(nettopB))
guard frameA.counters.count == 3, frameA.counters[4242] == NetworkCounters(bytesIn: 1000, bytesOut: 500) else {
    fail("nettop parser mis-read a dotted process name: \(frameA.counters)")
}
let rates = Network.rates(previous: frameA, current: frameB)
guard rates[4242] == NetworkRate(inPerSecond: 1000, outPerSecond: 0) else {
    fail("network rate is not bytes per second over the interval: \(String(describing: rates[4242]))")
}
guard rates[777] == nil else { fail("a counter that went backwards was reported as a rate") }
guard Network.groupRate(pids: [1, 4242, 9], in: rates) == NetworkRate(inPerSecond: 1000, outPerSecond: 0),
      Network.groupRate(pids: [9], in: rates) == nil else {
    fail("group rate did not sum only the members with readings")
}
print("ok    nettop counters become per-interval rates, resets are dropped")

// Awake policy: holds only when the mode's condition is met, arms the
// lid-close override before the lid closes but never without a display
// unless Always, warns when the lid will still sleep, and is pure.
let docked = PowerContext(lidClosed: true, lidClosesSleep: false, source: .ac, externalDisplays: 1)
let unplugged = PowerContext(lidClosed: true, lidClosesSleep: true, source: .battery, externalDisplays: 0)
let open = PowerContext(lidClosed: false, lidClosesSleep: true, source: .battery, externalDisplays: 0)
let openDocked = PowerContext(lidClosed: false, lidClosesSleep: true, source: .battery, externalDisplays: 2)
guard Awake.decide(mode: .off, context: docked) == AwakeDecision(holdSystem: false, holdDisplay: false, overrideLidSleep: false, reason: "off", warning: false) else {
    fail("off mode must hold nothing")
}
guard Awake.decide(mode: .lidClosed, context: docked) == AwakeDecision(holdSystem: true, holdDisplay: true, overrideLidSleep: true, reason: "holding · lid closed · AC · 1 external display", warning: false) else {
    fail("lid-closed mode did not hold in the docked case: \(Awake.decide(mode: .lidClosed, context: docked))")
}
guard Awake.decide(mode: .lidClosed, context: openDocked) == AwakeDecision(holdSystem: false, holdDisplay: false, overrideLidSleep: true, reason: "armed · lid open · battery · 2 external displays", warning: false) else {
    fail("lid-closed mode must arm the override before the lid closes: \(Awake.decide(mode: .lidClosed, context: openDocked))")
}
guard !Awake.decide(mode: .lidClosed, context: open).holdsAnything,
      Awake.decide(mode: .lidClosed, context: open).reason == "idle · lid open · battery · 0 external displays" else {
    fail("lid-closed mode held with the lid open and no display")
}
let bagged = Awake.decide(mode: .lidClosed, context: unplugged)
guard bagged.holdSystem, !bagged.overrideLidSleep, bagged.warning, bagged.reason.hasSuffix("lid close sleeps without a display") else {
    fail("lid-closed mode without a display must let a bagged Mac sleep: \(bagged)")
}
let headless = Awake.decide(mode: .always, context: unplugged)
guard headless.holdSystem, !headless.holdDisplay, headless.overrideLidSleep, !headless.warning,
      headless.reason == "holding · lid closed · battery · 0 external displays · display may sleep" else {
    fail("always must override lid sleep on battery too: \(headless)")
}
guard Awake.decide(mode: .externalDisplay, context: open).holdsAnything == false,
      Awake.decide(mode: .externalDisplay, context: docked) == AwakeDecision(holdSystem: true, holdDisplay: true, overrideLidSleep: true, reason: "holding · lid closed · AC · 1 external display", warning: false) else {
    fail("external-display mode follows the display count")
}
// Battery rules. The screen is left free only on battery without an external
// display. At the floor everything is released, the lid override included.
func charge(_ percent: Int?, _ source: PowerContext.Source = .battery, displays: Int = 0, lidClosed: Bool = true, warning: Bool = false) -> PowerContext {
    PowerContext(lidClosed: lidClosed, lidClosesSleep: true, source: source, externalDisplays: displays, batteryPercent: percent, lowBatteryWarning: warning)
}
let released = AwakeDecision(holdSystem: false, holdDisplay: false, overrideLidSleep: false, reason: "released · lid closed · battery 10% · 0 external displays · at or below 10%", warning: true)
guard Awake.decide(mode: .always, context: charge(10)) == released else {
    fail("always must release everything at the 10% floor: \(Awake.decide(mode: .always, context: charge(10)))")
}
let above = Awake.decide(mode: .always, context: charge(11))
guard above.holdSystem, above.overrideLidSleep, !above.holdDisplay, !above.warning,
      above.reason == "holding · lid closed · battery 11% · 0 external displays · display may sleep" else {
    fail("always must keep holding one percent above the floor: \(above)")
}
let onPower = Awake.decide(mode: .always, context: charge(5, .ac, warning: true))
guard onPower.holdSystem, onPower.holdDisplay, onPower.overrideLidSleep, !onPower.warning else {
    fail("the battery floor must not apply on AC: \(onPower)")
}
guard Awake.decide(mode: .always, context: charge(5, .unknown)).holdSystem,
      Awake.decide(mode: .always, context: charge(nil)).holdSystem else {
    fail("an unknown power source or a missing battery reading must not release")
}
let warned = Awake.decide(mode: .always, context: charge(18, warning: true))
guard !warned.holdsAnything, warned.warning, warned.reason.hasSuffix("macOS low battery warning") else {
    fail("the macOS low battery warning must release above the floor: \(warned)")
}
guard Awake.decide(mode: .always, context: charge(3, warning: true), batteryFloor: 0).overrideLidSleep,
      Awake.decide(mode: .always, context: charge(25), batteryFloor: 30).holdsAnything == false else {
    fail("a floor of 0 turns the rule off, and another floor moves it")
}
guard Awake.decide(mode: .off, context: charge(3)).reason == "off",
      Awake.decide(mode: .lidClosed, context: charge(3, lidClosed: false)).reason == "idle · lid open · battery 3% · 0 external displays" else {
    fail("a mode that holds nothing must not report a release")
}
let armedLow = Awake.decide(mode: .externalDisplay, context: charge(8, displays: 1))
guard !armedLow.holdsAnything, armedLow.reason.hasPrefix("released") else {
    fail("the floor must clear the lid override of the display modes too: \(armedLow)")
}
let presenting = Awake.decide(mode: .externalDisplay, context: charge(60, displays: 1))
guard presenting.holdSystem, presenting.holdDisplay, presenting.reason == "holding · lid closed · battery 60% · 1 external display" else {
    fail("an external display on battery must keep its screen: \(presenting)")
}
guard Awake.decide(mode: .always, context: charge(60, .ac)).holdDisplay else {
    fail("on AC always holds the screen")
}
guard AwakeAssertions.needsLidSleepCall(wanted: true, current: false, lidClosesSleep: true),
      AwakeAssertions.needsLidSleepCall(wanted: true, current: false, lidClosesSleep: false),
      !AwakeAssertions.needsLidSleepCall(wanted: true, current: true, lidClosesSleep: false),
      AwakeAssertions.needsLidSleepCall(wanted: true, current: true, lidClosesSleep: true),
      AwakeAssertions.needsLidSleepCall(wanted: true, current: true, lidClosesSleep: nil),
      AwakeAssertions.needsLidSleepCall(wanted: false, current: true, lidClosesSleep: false),
      !AwakeAssertions.needsLidSleepCall(wanted: false, current: false, lidClosesSleep: true) else {
    fail("AwakeAssertions.needsLidSleepCall did not skip redundant steady-state kernel calls or self-heal")
}
print("ok    awake lid-sleep override skips redundant steady-state calls and self-heals")
let live = PowerSampler.context()
guard live.batteryPercent.map({ (0...100).contains($0) }) ?? true else { fail("battery percent out of range: \(live)") }
print("ok    awake battery floor: live \(live.batteryPercent.map { "\($0)%" } ?? "no battery"), macOS warning \(live.lowBatteryWarning ? "on" : "off")")
print("ok    awake policy: lid \(live.lidClosed ? "closed" : "open"), \(live.source.rawValue), \(live.externalDisplays) external, lid-sleep \(live.lidClosesSleep)")

let gib: UInt64 = 1_073_741_824
func diskAlarmSnapshot(free: UInt64, purgeable: UInt64, total: UInt64 = 100_000_000_000) -> Snapshot {
    Snapshot(
        cpuPercent: 0,
        attributedCpuPercent: 0,
        cores: 1,
        memory: MemoryView(
            total: gib,
            wired: 0,
            compressed: 0,
            app: 0,
            cachedFiles: 0,
            free: gib,
            available: gib,
            used: 0,
            swapRate: 0,
            swapUsed: 0,
            swapTotal: 0,
            pressure: .green
        ),
        disk: DiskView(
            free: free,
            purgeable: purgeable,
            total: total
        ),
        processes: []
    )
}
let diskThresholds = Thresholds(
    diskFreeBytes: 10_000_000_000,
    diskRecoverFreeBytes: 12_000_000_000
)
let lowDiskDecision = Derive.evaluateAlarms(
    snapshot: diskAlarmSnapshot(free: 5_000_000_000, purgeable: 35_000_000_000),
    thresholds: diskThresholds,
    previous: AlarmState()
)
guard lowDiskDecision.state.diskFiring, lowDiskDecision.triggered == [.diskLow] else {
    fail("disk alarm hid low real free space behind purgeable capacity")
}
let hysteresisDiskDecision = Derive.evaluateAlarms(
    snapshot: diskAlarmSnapshot(free: 11_000_000_000, purgeable: 35_000_000_000),
    thresholds: diskThresholds,
    previous: lowDiskDecision.state
)
guard hysteresisDiskDecision.state.diskFiring, hysteresisDiskDecision.triggered.isEmpty else {
    fail("disk alarm cleared before real free space reached the recovery threshold")
}
let recoveredDiskDecision = Derive.evaluateAlarms(
    snapshot: diskAlarmSnapshot(free: 12_000_000_000, purgeable: 0),
    thresholds: diskThresholds,
    previous: hysteresisDiskDecision.state
)
guard !recoveredDiskDecision.state.diskFiring, recoveredDiskDecision.triggered.isEmpty else {
    fail("disk alarm did not clear at recovery threshold")
}
let calmDiskDecision = Derive.evaluateAlarms(
    snapshot: diskAlarmSnapshot(free: 11_000_000_000, purgeable: 0),
    thresholds: diskThresholds,
    previous: AlarmState()
)
guard !calmDiskDecision.state.diskFiring, calmDiskDecision.triggered.isEmpty else {
    fail("disk alarm tripped above the alert threshold")
}
print("ok    disk alarm follows real free space with recovery hysteresis")

// Signals: Resume brings back a child that somebody has held. Vitals itself holds nothing. Uses a
// real `sleep` so the round trip goes through the kernel, not a mock.
func processStatus(_ pid: pid_t) -> UInt32 {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info.pbi_status : 0
}
func waitStatus(_ pid: pid_t, stopped: Bool) -> Bool {
    for _ in 0..<50 {
        if (processStatus(pid) == UInt32(SSTOP)) == stopped { return true }
        usleep(20_000)
    }
    return false
}
var child: pid_t = 0
var argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
guard posix_spawn(&child, "/bin/sleep", nil, nil, &argv, environ) == 0, child > 0 else {
    fail("could not spawn the signal test child")
}
guard kill(child, SIGSTOP) == 0, waitStatus(child, stopped: true) else {
    fail("could not hold pid \(child) in SSTOP (status \(processStatus(child)))")
}
guard case .success = Signals.send(Signals.resume, to: child), waitStatus(child, stopped: false) else {
    fail("Resume did not bring pid \(child) out of SSTOP (status \(processStatus(child)))")
}
_ = Signals.send(Signals.force, to: child)
var exitStatus: Int32 = 0
waitpid(child, &exitStatus, 0)
argv.forEach { free($0) }
print("ok    signals: Resume releases a held child")

runClipboardChecks()

// Key register: flat JSON round-trips, presence is checked without ever
// reading a value, and only entries that passed get a verifiedAt stamp.
let keysNow = Date(timeIntervalSince1970: 1_800_000_000)
let keysDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vitals-selftest-keys-\(getpid())")
let keysURL = keysDir.appendingPathComponent("keys.json")
do {
    try KeyRegisterStore.save(KeyRegister.example, to: keysURL)
    let mode = (try FileManager.default.attributesOfItem(atPath: keysURL.path)[.posixPermissions] as? Int) ?? 0
    guard mode == 0o600 else { fail("keys.json must be owner-only, got \(String(mode, radix: 8))") }
    guard case let .success(loaded?) = KeyRegisterStore.load(from: keysURL), loaded == KeyRegister.example else {
        fail("keys.json did not round-trip")
    }
    let raw = try String(contentsOf: keysURL, encoding: .utf8)
    guard raw.contains("\"kind\" : \"keychain\""), raw.contains("\"service\" : \"Claude Code-credentials\"") else {
        fail("keys.json must use the flat kind/service format")
    }
    try "not json".write(to: keysURL, atomically: true, encoding: .utf8)
    guard case .failure = KeyRegisterStore.load(from: keysURL) else { fail("a corrupt keys.json must be an error, not empty") }
    guard case .success(nil) = KeyRegisterStore.load(from: keysDir.appendingPathComponent("absent.json")) else {
        fail("an absent keys.json must load as nil")
    }
    guard case .failure = KeyRegisterStore.load(from: keysDir) else {
        fail("an unreadable registry must not be reported as absent")
    }
    // Corruption must not replace the last known good copy or turn init into a reset.
    let backupURL = KeyRegisterStore.backupURL(for: keysURL)
    let originalBackup = try Data(contentsOf: backupURL)
    do { try KeyRegisterStore.backup(from: keysURL); fail("corrupt registry must not be backed up") }
    catch { }
    do { try KeyRegisterStore.createExampleIfMissing(at: keysURL); fail("init must not replace corruption") }
    catch { }
    guard try Data(contentsOf: backupURL) == originalBackup else { fail("corruption replaced the good backup") }
    try KeyRegisterStore.restore(from: keysURL)
    guard case let .success(restored?) = KeyRegisterStore.load(from: keysURL), restored == .example,
          try FileManager.default.contentsOfDirectory(atPath: keysDir.path).contains(where: { $0.contains(".damaged-") }) else {
        fail("restore must recover entries and preserve the corrupt original")
    }
    guard try KeyRegisterStore.createExampleIfMissing(at: keysURL) == false else { fail("init replaced an existing registry") }
    do { try KeyRegisterStore.restore(from: keysURL); fail("restore must not replace a valid registry") }
    catch { }
    try FileManager.default.removeItem(at: keysURL)
    do { try KeyRegisterStore.createExampleIfMissing(at: keysURL); fail("init must offer recovery when a backup exists") }
    catch { }
    try KeyRegisterStore.restore(from: keysURL)
    guard try Data(contentsOf: keysURL) == originalBackup,
          (try FileManager.default.attributesOfItem(atPath: backupURL.path)[.posixPermissions] as? Int) == 0o600 else {
        fail("deletion recovery must preserve the registry and owner-only backup")
    }
    try "broken backup".write(to: backupURL, atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: keysURL)
    do { try KeyRegisterStore.restore(from: keysURL); fail("invalid backup must not be restored") }
    catch { }
    guard !FileManager.default.fileExists(atPath: keysURL.path) else { fail("invalid backup created a registry") }
    let secret = keysDir.appendingPathComponent("token")
    try "x".write(to: secret, atomically: true, encoding: .utf8)
    guard KeyChecks.presence(of: .file(path: secret.path), home: keysDir) == .present,
          KeyChecks.presence(of: .file(path: keysDir.appendingPathComponent("nope").path), home: keysDir) == .missing else {
        fail("file presence follows the file")
    }

    let fixture = """
        {"version":4,"keys":[
          {"name":"example","kind":"env","variable":"EXAMPLE","future":{"revision":1},
           "localCheck":{"provider":"example","newOption":true}},
          {"name":"example","kind":"file","path":"missing","verifiedAt":"2000-01-01T00:00:00Z"},
          {"name":"recent","kind":"file","path":"recent","verifiedAt":"\(ISO8601DateFormatter().string(from: keysNow.addingTimeInterval(-10)))"}
        ]}
        """
    try Data(fixture.utf8).write(to: keysURL)
    guard let checked = try KeyRegisterStore.load(from: keysURL).get() else { fail("missing fixture") }
    let statuses = zip(checked.keys, [KeyPresence.present, .missing, .present]).map {
        KeyStatus(entry: $0.0, presence: $0.1)
    }

    // A newer client edited an unknown field while presence checks were running.
    let edited = fixture.replacingOccurrences(of: #""revision":1"#, with: #""revision":2"#)
    try Data(edited.utf8).write(to: keysURL, options: .atomic)
    guard let stamped = try KeyRegisterStore.stampPresence(checked, statuses: statuses, now: keysNow, at: keysURL),
          stamped.keys.map(\.verifiedAt) == [keysNow, checked.keys[1].verifiedAt, keysNow],
          try KeyRegisterStore.load(from: keysURL).get() == stamped else {
        fail("a due stamp must update all and only present entries, including when names repeat")
    }
    guard var expected = try JSONSerialization.jsonObject(with: Data(edited.utf8)) as? [String: Any],
          var entries = expected["keys"] as? [[String: Any]] else { fail("invalid stamp fixture") }
    for index in [0, 2] { entries[index]["verifiedAt"] = ISO8601DateFormatter().string(from: keysNow) }
    expected["keys"] = entries
    let saved = try Data(contentsOf: keysURL)
    guard let savedObject = try JSONSerialization.jsonObject(with: saved) as? NSDictionary,
          savedObject.isEqual(to: expected), try Data(contentsOf: backupURL) == saved else {
        fail("presence stamping must preserve the full raw registry in the live and recovery copies")
    }

    let fresh = zip(stamped.keys, statuses).map { KeyStatus(entry: $0.0, presence: $0.1.presence) }
    let formatted = saved + Data("\n".utf8)
    try formatted.write(to: keysURL, options: .atomic)
    guard try KeyRegisterStore.stampPresence(stamped, statuses: fresh, now: keysNow.addingTimeInterval(3_599), at: keysURL) == stamped,
          try Data(contentsOf: keysURL) == formatted else { fail("a fresh presence stamp rewrote the registry") }
    let changed = Data(edited.replacingOccurrences(of: #""variable":"EXAMPLE""#, with: #""variable":"REPLACED""#).utf8)
    for replacement in [changed, Data("{".utf8)] {
        try replacement.write(to: keysURL, options: .atomic)
        guard try KeyRegisterStore.stampPresence(checked, statuses: statuses, now: keysNow, at: keysURL) == nil,
              try Data(contentsOf: keysURL) == replacement, try Data(contentsOf: backupURL) == saved else {
            fail("a stale check replaced edited registry bytes or its backup")
        }
    }
    try FileManager.default.removeItem(at: keysURL)
    guard try KeyRegisterStore.stampPresence(checked, statuses: statuses, now: keysNow, at: keysURL) == nil,
          !FileManager.default.fileExists(atPath: keysURL.path),
          try Data(contentsOf: backupURL) == saved else { fail("a stale check recreated a deleted registry") }
    try FileManager.default.removeItem(at: keysDir)
} catch {
    fail("key register store: \(error)")
}
guard KeyChecks.presence(of: .keychain(service: "vitals-selftest-does-not-exist", account: nil), home: keysDir) == .missing else {
    fail("a Keychain item that does not exist must be missing")
}
guard KeyChecks.presence(of: .environment(variable: "VITALS_SELFTEST_KEY"), home: keysDir, environment: ["VITALS_SELFTEST_KEY": "set"]) == .present,
      KeyChecks.presence(of: .environment(variable: "VITALS_SELFTEST_KEY"), home: keysDir, environment: [:]) == .missing,
      KeyChecks.presence(of: .reference("op://vault/item"), home: keysDir) == .unchecked else {
    fail("environment and reference presence")
}
do {
    let rcHome = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-rc-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: rcHome, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rcHome) }
    try "# export VITALS_SELFTEST_KEY=ignored\nexport OTHER_VITALS_SELFTEST_KEY=ignored\nVITALS_EMPTY_KEY=\nexport VITALS_EMPTY_QUOTED=\"\" # placeholder\nVITALS_EMPTY_COMMENT= # unset\nexport VITALS_HASH_KEY=\"a # b\"\n".write(
        to: rcHome.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    guard KeyChecks.presence(of: .environment(variable: "VITALS_SELFTEST_KEY"), home: rcHome, environment: [:]) == .missing,
          KeyChecks.presence(of: .environment(variable: "VITALS_EMPTY_KEY"), home: rcHome, environment: [:]) == .missing,
          KeyChecks.presence(of: .environment(variable: "VITALS_EMPTY_QUOTED"), home: rcHome, environment: [:]) == .missing,
          KeyChecks.presence(of: .environment(variable: "VITALS_EMPTY_COMMENT"), home: rcHome, environment: [:]) == .missing,
          KeyChecks.presence(of: .environment(variable: "VITALS_HASH_KEY"), home: rcHome, environment: [:]) == .present else {
        fail("commented, substring, or empty shell assignments must not count as present")
    }
    try "export VITALS_SELFTEST_KEY=live\nexport VITALS_FIRST_KEY=1 VITALS_SECOND_KEY=2\nVITALS_INLINE_A=1; export VITALS_INLINE_B=2\n".write(
        to: rcHome.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
    guard KeyChecks.presence(of: .environment(variable: "VITALS_SELFTEST_KEY"), home: rcHome, environment: [:]) == .present,
          KeyChecks.presence(of: .environment(variable: "VITALS_SECOND_KEY"), home: rcHome, environment: [:]) == .present,
          KeyChecks.presence(of: .environment(variable: "VITALS_INLINE_B"), home: rcHome, environment: [:]) == .present else {
        fail("active shell exports (including multi-export and semicolon statements) must count as present")
    }
} catch {
    fail("shell rc presence check: \(error)")
}
let keyStatuses = [
    KeyStatus(entry: KeyRegister.example.keys[0], presence: .present),
    KeyStatus(entry: KeyRegister.example.keys[1], presence: .missing)
]
guard Keys.summary(keyStatuses) == "2 registered · 1 present · 1 missing", Keys.summary([]) == "none registered" else {
    fail("key summary: \(Keys.summary(keyStatuses))")
}
var verifiedEntry = KeyRegister.example.keys[0]
verifiedEntry.verifiedAt = keysNow
let verifiedLine = Keys.line(KeyStatus(entry: verifiedEntry, presence: .present), now: keysNow.addingTimeInterval(120))
guard verifiedLine == "Claude Code OAuth · keychain Claude Code-credentials · present · presence checked 2m ago" else {
    fail("key line: \(verifiedLine)")
}
print("ok    key register: flat JSON round-trips, presence without values, verifiedAt only on pass")
print("PASS  memoization verified: nothing re-read")

// New monitoring metadata must survive the hourly presence stamp and JSON rewrite.
let remoteJSON = #"{"keys":[{"name":"remote","kind":"reference","reference":"GitHub","remoteChecks":[{"repository":"owner/repo","secrets":["TOKEN"],"workflow":"credential-health.yml","job":"railway","variables":{"PROJECT_ID":"p1"}}],"localCheck":{"provider":"chrome","clientFile":"~/client.json","options":{"CWS_ITEM_ID":"item"}}}]}"#
do {
    let decoded = try JSONDecoder().decode(KeyRegister.self, from: Data(remoteJSON.utf8))
    let encoded = try JSONEncoder().encode(decoded)
    let roundTrip = try JSONDecoder().decode(KeyRegister.self, from: encoded)
    guard roundTrip == decoded, roundTrip.keys[0].remoteChecks?.first?.job == "railway",
          roundTrip.keys[0].remoteChecks?.first?.variables == ["PROJECT_ID": "p1"],
          String(decoding: encoded, as: UTF8.self).contains("PROJECT_ID") else {
        fail("credential check metadata must survive rewriting the register")
    }
    // A check without variables is rewritten without them: no key, no null.
    let plainJSON = #"{"keys":[{"name":"plain","kind":"reference","reference":"GitHub","remoteChecks":[{"repository":"owner/repo","secrets":["TOKEN"],"workflow":"credential-health.yml","job":"github"}]}]}"#
    let plain = try JSONDecoder().decode(KeyRegister.self, from: Data(plainJSON.utf8))
    let plainEncoded = try JSONEncoder().encode(plain)
    guard plain.keys[0].remoteChecks?.first?.variables == nil,
          !String(decoding: plainEncoded, as: UTF8.self).contains("variables"),
          try JSONDecoder().decode(KeyRegister.self, from: plainEncoded) == plain else {
        fail("a remote check without variables must be rewritten without them")
    }
    let bad = KeyAuthentication(label: "remote", state: "invalid", detail: "Credential rejected", checkedAt: "2026-09-24T00:00:00Z")
    let status = KeyStatus(entry: decoded.keys[0], presence: .present, authentication: [bad])
    guard Keys.line(status, now: keysNow).contains("auth failed"), Keys.summary([status]).contains("need attention") else {
        fail("a present but invalid credential must not look healthy")
    }
} catch { fail("credential metadata: \(error)") }
print("ok    credential monitoring: configuration round-trip and invalid-but-present warning")

// A tool installed as <tool>/versions/<version> gets its tool name back.
guard ProcessName.display(kernelName: "2.1.321", executablePath: "/Users/a/.local/share/claude/versions/2.1.321") == "claude",
      ProcessName.display(kernelName: "2.1.321", executablePath: "/opt/tools/2.1.321") == "2.1.321",
      ProcessName.display(kernelName: "2.1.321", executablePath: "/x/claude/versions/2.1.322") == "2.1.321",
      ProcessName.display(kernelName: "node", executablePath: "/x/node/versions/node") == "node",
      ProcessName.isVersionNumber("10.0"), !ProcessName.isVersionNumber("10"), !ProcessName.isVersionNumber("1..2"),
      !ProcessName.isVersionNumber(".1"), !ProcessName.isVersionNumber("1.2-beta"), !ProcessName.isVersionNumber("") else {
    fail("a version-numbered process name must resolve to its tool only for <tool>/versions/<version>")
}
guard let ownPath = Sampler.executablePath(getpid()), ownPath.hasSuffix("selftest") else {
    fail("the executable path of this process must come back from proc_pidpath")
}
print("ok    process names: versioned executables resolve to their tool")

guard let ownArguments = ProcessArguments.read(getpid()), ownArguments.first?.hasSuffix("selftest") == true else {
    fail("process arguments must come back from KERN_PROCARGS2 with argv[0] first")
}
print("ok    process arguments: argv of this process")

// Placement: the last second against the best reached so far, capped at the limit.
do {
    guard Placement.reference(best: 0, limitMbit: 10) == 10,
          Placement.reference(best: 7.5, limitMbit: 10) == 7.5,
          Placement.reference(best: 14, limitMbit: 10) == 10 else {
        fail("placement reference must be the best so far, the limit before any best, never above the limit")
    }
    guard Placement.decide(uploadMbit: 9, lostPing: false, reference: 10).grade == .good,
          Placement.decide(uploadMbit: 7, lostPing: false, reference: 10).grade == .fair,
          Placement.decide(uploadMbit: 3, lostPing: false, reference: 10).grade == .poor,
          Placement.decide(uploadMbit: 10, lostPing: true, reference: 10) == PlacementVerdict(grade: .dropout, quality: 0) else {
        fail("placement grades: good from 85 %, fair from 60 %, a lost echo is a dropout")
    }
    let full: [Double?] = Array(repeating: 8, count: Placement.hz * Placement.bestWindowSeconds)
    guard Placement.best(previous: 5, recent: full) == 8,
          Placement.best(previous: 9, recent: full) == 9,
          Placement.best(previous: 5, recent: Array(full.dropFirst())) == 5,
          Placement.best(previous: 5, recent: [nil] + full.dropFirst()) == 5 else {
        fail("placement best must need a full window of upload and only ever rise")
    }
    guard Placement.toneHz(quality: 0) == 220, Placement.toneHz(quality: 1) == 880,
          Placement.toneHz(quality: 5) == Placement.toneHz(quality: 1.2) else {
        fail("placement tone must run from 220 Hz to 880 Hz at the reference and stop rising at 120 %")
    }
    var window = UploadWindow(seconds: 1)
    _ = window.adding(time: 0, bytes: 0)
    _ = window.adding(time: 0.5, bytes: 625_000)
    let rate = window.adding(time: 1.0, bytes: 1_250_000)
    let slid = window.adding(time: 2.0, bytes: 1_250_000)
    let restarted = window.adding(time: 2.25, bytes: 100)
    guard abs(rate - 10) < 0.001, slid == 0, restarted == 0 else {
        fail("upload window: \(rate) Mbit/s over a second, \(slid) after a quiet second, \(restarted) after the total dropped")
    }
    print("ok    placement: reference, grades, best window, tone and upload rate")
}

runSealedCoreChecks()
runNumberChecks()
runChecklistChecks()
runChecklistGroupChecks()
runLauncherChecks()
runGuardRemovalChecks()
runCanariesChecks()
runSentenceChecks()
runTestLoadChecks()
runSketchChecks()
runWindowKeyChecks()
runProcessTitleChecks()
runScanPaceChecks()
await runOneAtATimeChecks()
runMailRosterChecks()
runAgentPlaceChecks()
runHandoffChecks()
runChecklistStoreCacheChecks()
runChecklistTextChecks()
runChecklistHandBackChecks()
runChecklistEditChecks()
runChecklistBoardChecks()
runChecklistWebChatChecks()
runChecklistItemHistoryChecks()
runChecklistWordingChecks()
runChecklistMoveChecks()
runChecklistProjectionChecks()
runGeminiSessionChecks()
runWebChatShadowChecks()
runAgentSessionCopyChecks()
runTranscriptLedgerChecks()
runMailQueueChecks()
runMailArchiveChecks()
runMailContactChecks()
runComposeDraftChecks()

do {
    await runAdapterChecks()
    try await runAgentMailChecks()
    await runMailRemovalChecks()
    await runMailLinkChecks()
    await runHumanSignatureChecks()
    try await runXClipChecks()
}
catch { fail("async checks: \(error.localizedDescription)") }
