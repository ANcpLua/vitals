import Foundation
import VitalsCore
import VitalsKernel

enum PlacementCommand {
    static func run(_ arguments: [String]) throws {
        let seconds = max(1, arguments.first.flatMap(Int.init) ?? 10)
        let limit = max(1, arguments.dropFirst().first.flatMap(Double.init) ?? Placement.defaultLimit)
        let probe = PlacementProbe()
        probe.setLimit(mbit: limit)
        probe.start()
        probe.setUploading(true)
        var window = UploadWindow()
        var recent: [Double?] = []
        var best = 0.0
        let capacity = Placement.bestWindowSeconds * Placement.hz
        for second in 1...seconds {
            var lost = false
            for tick in 1...Placement.hz {
                usleep(UInt32(1_000_000 / Placement.hz))
                let reading = probe.read()
                let mbit = window.adding(time: Date.timeIntervalSinceReferenceDate, bytes: reading.ackedBytes)
                recent.append(mbit)
                if recent.count > capacity { recent.removeFirst() }
                best = Placement.best(previous: best, recent: recent)
                lost = lost || reading.lostPing
                if tick == Placement.hz {
                    let verdict = Placement.decide(
                        uploadMbit: mbit, lostPing: lost, reference: Placement.reference(best: best, limitMbit: limit))
                    let ping = reading.pingMs.map { String(format: "%4.0f ms", $0) } ?? "lost   "
                    Printer.out(String(format: "%3ds  %5.1f Mbit/s  %-7@  ping %@", second, mbit, verdict.grade.rawValue, ping)
                        + (reading.error.map { "  \($0)" } ?? ""))
                }
            }
        }

        let used = Placement.megabytes(bytes: probe.read().ackedBytes)
        let stopped = Date()
        probe.stop()
        while !probe.isFinished, Date().timeIntervalSince(stopped) < 3 { usleep(20_000) }
        guard probe.isFinished else {
            throw CommandError.failure("FAIL  probe threads still running 3 s after stop")
        }
        Printer.out(String(format: "uploaded %.1f MB · stopped, threads and sockets closed in %.0f ms",
                           used, Date().timeIntervalSince(stopped) * 1_000))
    }
}
