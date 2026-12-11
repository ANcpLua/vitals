import Foundation
import VitalsCore

// Numbers that still look plausible when the unit is wrong. Each table names the
// wrong answer a mixed-up unit would give, so a failure says which mistake it is.

private func frame(
    nanos: UInt64, busy: UInt64, idle: UInt64, cores: Int32, processNanos: [Int32: UInt64] = [:]
) -> Frame {
    Frame(
        monotonicNanos: nanos,
        cpu: CpuFrame(user: busy, system: 0, idle: idle, nice: 0, cores: cores),
        memory: MemoryFrame(
            pageSize: 16_384, total: 16 * 1_073_741_824, freePages: 1_000, activePages: 0, inactivePages: 0,
            wiredPages: 0, compressedPages: 0, externalPages: 0, purgeablePages: 0, internalPages: 0,
            swapins: 0, swapouts: 0, swapUsed: 0, swapTotal: 0, pressureLevel: 1),
        disk: DiskFrame(freeBytes: 1, importantUsageBytes: 1, totalBytes: 2),
        processes: processNanos.sorted { $0.key < $1.key }.map {
            ProcessFrame(pid: $0.key, ppid: 1, name: "p\($0.key)", cpuNanos: $0.value, residentBytes: 1, footprintBytes: 1)
        })
}

func runNumberChecks() {
    // CPU: 100 means one whole core, for the machine and for a process alike.
    // (cores, share of all cores busy, expected percent, the mistake the wrong value would be)
    let machine: [(cores: Int32, busy: UInt64, idle: UInt64, percent: Double, mistake: String)] = [
        (8, 50, 50, 400, "50 would be a share of the whole machine"),
        (1, 50, 50, 50, "one core: both readings agree"),
        (10, 100, 0, 1_000, "100 would cap at one core"),
        (8, 0, 100, 0, "idle")
    ]
    for row in machine {
        let before = frame(nanos: 0, busy: 0, idle: 0, cores: row.cores)
        let after = frame(nanos: 1_000_000_000, busy: row.busy, idle: row.idle, cores: row.cores)
        let percent = Derive.snapshot(previous: before, current: after).cpuPercent
        guard let percent, abs(percent - row.percent) < 0.001 else {
            fail("machine CPU on \(row.cores) cores, \(row.busy) of \(row.busy + row.idle) ticks busy: got \(String(describing: percent)), want \(row.percent) (\(row.mistake))")
        }
    }
    // A process: CPU nanoseconds over wall nanoseconds, never divided by the core count.
    let processes: [(wall: UInt64, cpu: UInt64, percent: Double, mistake: String)] = [
        (1_000_000_000, 1_000_000_000, 100, "one core for one second"),
        (1_000_000_000, 2_500_000_000, 250, "31.25 would be divided by 8 cores"),
        (2_000_000_000, 1_000_000_000, 50, "100 would ignore the two-second interval"),
        (500_000_000, 50_000_000, 10, "5 would assume a one-second interval")
    ]
    for row in processes {
        let before = frame(nanos: 10, busy: 0, idle: 0, cores: 8, processNanos: [42: 7])
        let after = frame(nanos: 10 + row.wall, busy: 1, idle: 1, cores: 8, processNanos: [42: 7 + row.cpu, 43: 5])
        let snapshot = Derive.snapshot(previous: before, current: after)
        let views = Dictionary(uniqueKeysWithValues: snapshot.processes.map { ($0.pid, $0) })
        guard let percent = views[42]?.cpuPercent, abs(percent - row.percent) < 0.001 else {
            fail("process CPU, \(row.cpu) ns over \(row.wall) ns: got \(String(describing: views[42]?.cpuPercent)), want \(row.percent) (\(row.mistake))")
        }
        guard views[43]?.cpuPercent == nil, abs(snapshot.attributedCpuPercent - row.percent) < 0.001 else {
            fail("a process first seen in this frame has no rate yet and adds nothing to the attributed sum")
        }
    }
    let backwards = Derive.snapshot(
        previous: frame(nanos: 0, busy: 0, idle: 0, cores: 8, processNanos: [42: 900]),
        current: frame(nanos: 1_000_000_000, busy: 1, idle: 1, cores: 8, processNanos: [42: 100]))
    guard backwards.processes.first?.cpuPercent == nil else {
        fail("a CPU counter that went backwards (pid reuse) must give no rate, not a huge one")
    }
    print("ok    cpu: 100 per core for the machine and per process, over the measured interval")

    // Upload: bytes per second into megabits per second, decimal.
    // 1 250 000 B/s is 10 Mbit/s; 1.25 would be megabytes, 9.54 binary megabits.
    let uploads: [(bytes: Int64, seconds: Double, mbit: Double, mistake: String)] = [
        (1_250_000, 1, 10, "1.25 would be MB/s, 9.54 Mibit/s"),
        (125_000, 1, 1, "0.125 would be MB/s"),
        (6_250_000, 1, 50, "6.25 would be MB/s"),
        (1_048_576, 1, 8.388_608, "8 would count a megabyte as 1 048 576 bytes"),
        (2_500_000, 2, 10, "20 would ignore the two-second window")
    ]
    for row in uploads {
        var window = UploadWindow(seconds: row.seconds)
        _ = window.adding(time: 100, bytes: 0)
        let mbit = window.adding(time: 100 + row.seconds, bytes: row.bytes)
        guard abs(mbit - row.mbit) < 0.000_1 else {
            fail("upload of \(row.bytes) bytes in \(row.seconds) s: got \(mbit) Mbit/s, want \(row.mbit) (\(row.mistake))")
        }
    }
    // What the panel's footer says about data use.
    let plans: [(mbit: Double, perMinute: Double)] = [(5, 37.5), (10, 75), (20, 150), (50, 375)]
    for row in plans {
        guard Placement.megabytesPerMinute(mbit: row.mbit) == row.perMinute else {
            fail("\(row.mbit) Mbit/s uses \(row.perMinute) MB a minute (× 60 s ÷ 8 bit), got \(Placement.megabytesPerMinute(mbit: row.mbit)); \(row.mbit * 60) would forget bits to bytes")
        }
    }
    guard Placement.limits == plans.map(\.mbit) else { fail("the data-use table must cover every upload limit: \(Placement.limits)") }
    // A minute at 10 Mbit/s, measured both ways, must agree.
    var minute = UploadWindow(seconds: 60)
    _ = minute.adding(time: 0, bytes: 0)
    let total: Int64 = 75_000_000
    guard abs(minute.adding(time: 60, bytes: total) - 10) < 0.000_1, Placement.megabytes(bytes: total) == 75,
          Placement.megabytes(bytes: 1_048_576) == 1.048_576 else {
        fail("75 000 000 bytes in a minute are 10 Mbit/s and 75 MB; a megabyte of mobile data is 1 000 000 bytes")
    }

    // Network rates are bytes per second, whatever the sampling interval.
    let intervals: [(nanos: UInt64, bytes: UInt64, perSecond: Double)] = [
        (1_000_000_000, 4_000, 4_000), (2_000_000_000, 4_000, 2_000), (500_000_000, 4_000, 8_000), (250_000_000, 1_000, 4_000)
    ]
    for row in intervals {
        let rate = Network.rates(
            previous: NetworkFrame(monotonicNanos: 5, counters: [7: NetworkCounters(bytesIn: 100, bytesOut: 100)]),
            current: NetworkFrame(monotonicNanos: 5 + row.nanos, counters: [7: NetworkCounters(bytesIn: 100 + row.bytes, bytesOut: 100)]))[7]
        guard rate == NetworkRate(inPerSecond: row.perSecond, outPerSecond: 0) else {
            fail("\(row.bytes) bytes in \(row.nanos) ns are \(row.perSecond) bytes per second, got \(String(describing: rate))")
        }
    }
    print("ok    network: Mbit/s and MB are decimal, a minute at the limit, bytes per second over the interval")

    // Context tokens: percentages use the decimal 1M (1 000 000) base, rounded to the nearest whole percent.
    guard TokenFormat.defaultContextWindow == 1_000_000 else {
        fail("defaultContextWindow must be 1_000_000 (decimal 1M), got \(TokenFormat.defaultContextWindow)")
    }
    let contextShares: [(tokens: Int, percent: Int, short: String, mistake: String)] = [
        (-10, 0, "-10 (0%) ctx", "negative context must clamp to 0%"),
        (0, 0, "0 (0%) ctx", "empty context"),
        (4_999, 0, "5.0k (0%) ctx", "0.4999% rounds down to 0%"),
        (5_000, 1, "5.0k (1%) ctx", "0.5% rounds up to 1%"),
        (46_000, 5, "46k (5%) ctx", "23% would divide by 200k instead of 1M"),
        (180_000, 18, "180k (18%) ctx", "90% would divide by 200k instead of 1M"),
        (250_000, 25, "250k (25%) ctx", "125% would divide by 200k instead of 1M"),
        (356_300, 36, "356k (36%) ctx", "178% would be 200k base, 35% would truncate"),
        (500_000, 50, "500k (50%) ctx", "half of 1M"),
        (999_500, 100, "1.0M (100%) ctx", "threshold where token label rolls to 1.0M"),
        (1_000_000, 100, "1.0M (100%) ctx", "95% would divide by binary 1 048 576"),
        (1_250_000, 125, "1.2M (125%) ctx", "100% would hide overflow past 1M")
    ]
    for row in contextShares {
        let gotPercent = TokenFormat.contextPercent(row.tokens)
        let gotShort = TokenFormat.shortContext(row.tokens)
        guard gotPercent == row.percent, gotShort == row.short else {
            fail("context share of \(row.tokens): got percent=\(String(describing: gotPercent)) short=\"\(gotShort)\", "
                + "want percent=\(row.percent) short=\"\(row.short)\" (\(row.mistake))")
        }
    }
    guard TokenFormat.contextPercent(100_000, window: 200_000) == 50,
          TokenFormat.contextPercent(100_000, window: 0) == nil,
          TokenFormat.contextPercent(100_000, window: -1) == nil,
          TokenFormat.contextWithPercent(100_000, window: 0) == "100k" else {
        fail("custom or non-positive context windows did not format cleanly")
    }
    print("ok    tokens: context percent uses decimal 1M base with nearest-integer rounding")

    // Disk: real free space is primary; purgeable is max(0, importantUsage - free), clamped to volume capacity.
    let diskCases: [(
        frame: DiskFrame,
        free: UInt64,
        purgeable: UInt64,
        available: UInt64,
        usedFraction: Double,
        mistake: String
    )] = [
        (
            DiskFrame(freeBytes: 47_000_000_000, importantUsageBytes: 54_000_000_000, totalBytes: 245_000_000_000),
            47_000_000_000, 7_000_000_000, 54_000_000_000,
            Double(245_000_000_000 - 47_000_000_000) / 245_000_000_000.0,
            "usedFraction must follow real free space, not important-usage capacity"
        ),
        (
            DiskFrame(freeBytes: 15_000_000_000, importantUsageBytes: 54_000_000_000, totalBytes: 245_000_000_000),
            15_000_000_000, 39_000_000_000, 54_000_000_000,
            Double(245_000_000_000 - 15_000_000_000) / 245_000_000_000.0,
            "large purgeable cache must not mask high disk usage"
        ),
        (
            DiskFrame(freeBytes: 47_000_000_000, importantUsageBytes: nil, totalBytes: 245_000_000_000),
            47_000_000_000, 0, 47_000_000_000,
            Double(245_000_000_000 - 47_000_000_000) / 245_000_000_000.0,
            "nil important-usage must yield 0 purgeable and available == free"
        ),
        (
            DiskFrame(freeBytes: 47_000_000_000, importantUsageBytes: 40_000_000_000, totalBytes: 245_000_000_000),
            47_000_000_000, 0, 47_000_000_000,
            Double(245_000_000_000 - 47_000_000_000) / 245_000_000_000.0,
            "importantUsage < realFree must clamp purgeable to 0 without underflow"
        ),
        (
            DiskFrame(freeBytes: 47_000_000_000, importantUsageBytes: 47_000_000_000, totalBytes: 245_000_000_000),
            47_000_000_000, 0, 47_000_000_000,
            Double(245_000_000_000 - 47_000_000_000) / 245_000_000_000.0,
            "equal important-usage and real free yields 0 purgeable"
        ),
        (
            DiskFrame(freeBytes: 47_000_000_000, importantUsageBytes: 300_000_000_000, totalBytes: 245_000_000_000),
            47_000_000_000, 198_000_000_000, 245_000_000_000,
            Double(245_000_000_000 - 47_000_000_000) / 245_000_000_000.0,
            "importantUsage > total must clamp available and purgeable to total capacity"
        ),
        (
            DiskFrame(freeBytes: 300_000_000_000, importantUsageBytes: 350_000_000_000, totalBytes: 245_000_000_000),
            245_000_000_000, 0, 245_000_000_000,
            0,
            "free > total must clamp cleanly to total"
        ),
        (
            DiskFrame(freeBytes: 0, importantUsageBytes: 100, totalBytes: 0),
            0, 0, 0,
            0,
            "zero total volume must yield 0 usage without dividing by zero"
        )
    ]
    for row in diskCases {
        let derived = Derive.diskView(row.frame)
        guard derived.free == row.free,
              derived.purgeable == row.purgeable,
              derived.available == row.available,
              derived.total == row.frame.totalBytes,
              abs(derived.usedFraction - row.usedFraction) < 0.000_001 else {
            fail("disk derivation for \(row.frame): got \(derived) usedFraction=\(derived.usedFraction) (\(row.mistake))")
        }
    }
    let clampedFromAvailable = DiskView(free: 47_000_000_000, available: 40_000_000_000, total: 245_000_000_000)
    guard clampedFromAvailable.free == 47_000_000_000,
          clampedFromAvailable.purgeable == 0,
          clampedFromAvailable.available == 47_000_000_000 else {
        fail("DiskView(free:available:total:) did not clamp available < free to 0 purgeable")
    }
    do {
        let view = DiskView(free: 47_000_000_000, purgeable: 7_000_000_000, total: 245_000_000_000)
        let data = try JSONEncoder().encode(view)
        let text = String(decoding: data, as: UTF8.self)
        let decoded = try JSONDecoder().decode(DiskView.self, from: data)
        guard decoded == view,
              text.contains("\"free\""),
              text.contains("\"purgeable\""),
              text.contains("\"available\""),
              text.contains("\"total\"") else {
            fail("DiskView JSON encoding did not preserve free, purgeable, available and total: \(text)")
        }
    } catch {
        fail("DiskView JSON round-trip: \(error)")
    }
    print("ok    disk: real free space, purgeable clamping (nil and < free), usedFraction and JSON round-trip")
}
