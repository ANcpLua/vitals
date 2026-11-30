import AppKit
import Foundation
import VitalsCore

/// Pins which unit each number in the menu and the CLI is shown in. Memory is
/// binary, as Activity Monitor counts it; disk space and network rates are
/// decimal, as Finder and providers count them. A row's last column says which
/// mix-up the wrong text would be.
enum NumberFormatChecks {
    private static let gib: UInt64 = 1_073_741_824
    private static let mib: UInt64 = 1_048_576

    static func run() throws {
        try table("Format.gib (memory, CLI)", Format.gib, [
            (16 * gib, " 16.00 GiB", "17.18 would be decimal"),
            (16_000_000_000, " 14.90 GiB", "16.00 would be decimal"),
            (gib / 2, "  0.50 GiB", "0.54 would be decimal")
        ])
        try table("Format.gb (disk, CLI)", Format.gb, [
            (500_000_000_000, "500.00 GB", "465.66 would be binary"),
            (500 * gib, "536.87 GB", "500.00 would be binary"),
            (1_000_000_000, "  1.00 GB", "0.93 would be binary")
        ])
        try table("compactDiskBytes (disk, menu)", compactDiskBytes, [
            (994_662_584_320, "994.7 GB", "926.4 would be binary"),
            (250_000_000_000, "250.0 GB", "232.8 would be binary")
        ])
        try table("compactBytes (memory, menu)", compactBytes, [
            (512 * mib, "512M", "537M would be decimal"),
            (1_500 * mib, "1.46G", "1.57G would be decimal"),
            (16 * gib, "16.0G", "17.2G would be decimal"),
            (1_023 * mib, "1023M", "the last megabyte value"),
            (1_023 * mib + 600_000, "1.00G", "1024M would be the megabyte form past its range"),
            (gib, "1.00G", "1024M would be the megabyte form"),
            (10 * gib - 1, "10.0G", "10.00G would keep two decimals past 9.99")
        ])
        try table("Format.megabytes (session memory)", { Format.megabytes($0) }, [
            (262 * mib, "262 MB", "274 would be decimal"),
            (262 * mib + mib - 1, "262 MB", "a started megabyte is not counted"),
            (999_999, "0 MB", "under one megabyte")
        ])
        guard Format.megabytes(nil) == "-- MB", Format.footprint(nil) == "      -- ", Format.footprint(2 * gib) == Format.gib(2 * gib) else {
            throw CommandError.failure("a missing reading must show dashes, never 0")
        }

        // Network rate: bytes per second with decimal prefixes. Placement shows the same
        // traffic in Mbit/s, eight times the megabyte figure.
        try table("compactRate (network)", compactRate, [
            (0, "0", "idle"), (-5, "0", "never negative"), (820, "820", "bytes"), (999, "999", "bytes"),
            (999.6, "1K", "1000 would be bytes past their range"),
            (12_400, "12K", "12.1K would be binary"),
            (999_600, "1.0M", "1000K would be kilobytes past their range"),
            (1_250_000, "1.2M", "10M would be megabits"),
            (1_300_000, "1.3M", "1.2M would be binary"),
            (999_960_000, "1.0G", "1000.0M would be megabytes past their range"),
            (2_100_000_000, "2.1G", "2.0G would be binary")
        ])

        // CPU: the status item shows a share of the whole machine, the CLI 100 per core.
        let shares: [(percent: Double?, cores: Int32, fraction: Double, mistake: String)] = [
            (400, 8, 0.5, "4.0 would forget the core count"),
            (100, 8, 0.125, "1.0 would read one busy core as a full machine"),
            (800, 8, 1, "all cores busy"),
            (950, 8, 1, "a reading above capacity stays at 100 %"),
            (50, 0, 0.5, "a missing core count counts as one core"),
            (nil, 8, 0, "no reading yet")
        ]
        for row in shares where abs(snapshot(cpu: row.percent, cores: row.cores).cpuFraction - row.fraction) > 0.000_1 {
            throw CommandError.failure("cpuFraction of \(String(describing: row.percent)) on \(row.cores) cores: got \(snapshot(cpu: row.percent, cores: row.cores).cpuFraction), want \(row.fraction) (\(row.mistake))")
        }
        guard Format.percent(400) == " 400.0%", Format.percent(12.34) == "  12.3%", Format.percent(nil) == "    -- " else {
            throw CommandError.failure("Format.percent prints per-core percent with one decimal, and dashes without a reading")
        }

        // Age: whole units, rounded down, so a row never claims to be older than it is.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ages: [(seconds: TimeInterval, text: String)] = [
            (0, "just now"), (4.9, "just now"), (5, "5s"), (59.9, "59s"), (60, "1m"), (119, "1m"), (3_599, "59m"),
            (3_600, "1h"), (86_399, "23h"), (86_400, "1d"), (-30, "just now")
        ]
        for row in ages where Format.age(since: now.addingTimeInterval(-row.seconds), now: now) != row.text {
            throw CommandError.failure("age of \(row.seconds) s: got \(Format.age(since: now.addingTimeInterval(-row.seconds), now: now)), want \(row.text)")
        }
    }

    private static func table<Input>(
        _ name: String, _ format: (Input) -> String, _ rows: [(input: Input, text: String, mistake: String)]
    ) throws {
        for row in rows where format(row.input) != row.text {
            throw CommandError.failure("\(name) of \(row.input): got \"\(format(row.input))\", want \"\(row.text)\" (\(row.mistake))")
        }
    }

    /// The text the menu bar shows for a snapshot, with the number of checklist items that wait.
    @MainActor
    static func statusTitle(waiting: Int) -> String {
        let button = NSStatusBarButton()
        button.updateTitle(snapshot(cpu: 50, cores: 1), waiting: waiting)
        return button.attributedTitle.string
    }

    /// Clicks along the menu bar item: (on the count, on the last reading left of it, with nothing waiting).
    @MainActor
    static func statusClicks() -> (count: Bool, reading: Bool, bare: Bool, start: CGFloat) {
        let button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 400, height: 22))
        button.updateTitle(snapshot(cpu: 50, cores: 1), waiting: 2)
        let title = button.attributedTitle
        let left = button.cell?.titleRect(forBounds: button.bounds).minX ?? 0
        let end = left + title.size().width
        let countWidth = NSAttributedString(string: "YOU 2", attributes: title.attributes(at: 0, effectiveRange: nil)).size().width
        let onCount = button.hitsWaiting(NSPoint(x: end - countWidth / 2, y: 11))
        let onReading = button.hitsWaiting(NSPoint(x: end - countWidth * 1.5, y: 11))
        button.updateTitle(snapshot(cpu: 50, cores: 1), waiting: 0)
        return (onCount, onReading, button.hitsWaiting(NSPoint(x: end - countWidth / 2, y: 11)),
                NSStatusBarButton.waitingStart(titleWidth: 200, countWidth: 40, gapWidth: 8))
    }

    private static func snapshot(cpu: Double?, cores: Int32) -> Snapshot {
        let memory = MemoryView(
            total: 16 * gib, wired: 0, compressed: 0, app: 0, cachedFiles: 0, free: gib, available: gib, used: gib,
            swapRate: 0, swapUsed: 0, swapTotal: 0, pressure: .green)
        return Snapshot(cpuPercent: cpu, attributedCpuPercent: 0, cores: cores, memory: memory,
                        disk: DiskView(free: 1, available: 1, total: 2), processes: [])
    }
}
