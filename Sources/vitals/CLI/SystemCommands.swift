import Foundation
import VitalsCore
import VitalsKernel

enum SystemCommands {
    static func sample() throws -> Snapshot {
        try SystemObservation.capture().get().snapshot
    }

    static func predict(_ arguments: [String]) throws {
        guard let raw = arguments.first, let pid = Int32(raw) else {
            throw CommandError.usage("predict <pid>")
        }
        let snapshot = try sample()
        guard let prediction = Derive.killPrediction(pid: pid, in: snapshot) else {
            throw CommandError.failure("no such pid \(pid)")
        }
        Printer.prediction(prediction, in: snapshot)
    }

    static func watch(_ arguments: [String]) throws {
        guard arguments.count <= 2 else {
            throw CommandError.usage("watch [s] [diskGB]")
        }
        let interval: Double
        if let raw = arguments.first {
            guard let parsed = Double(raw), parsed.isFinite, parsed > 0 else {
                throw CommandError.usage("watch [s] [diskGB]")
            }
            interval = parsed
        } else {
            interval = 2
        }
        let diskGB: Double
        if let raw = arguments.dropFirst().first {
            guard let parsed = Double(raw), parsed.isFinite, parsed >= 0 else {
                throw CommandError.usage("watch [s] [diskGB]")
            }
            diskGB = parsed
        } else {
            diskGB = 10
        }
        guard let alert = UInt64(exactly: (diskGB * 1e9).rounded(.towardZero)),
              let recover = UInt64(exactly: ((diskGB + 2) * 1e9).rounded(.towardZero)) else {
            throw CommandError.usage("watch [s] [diskGB]")
        }
        let thresholds = Thresholds(diskFreeBytes: alert, diskRecoverFreeBytes: recover)
        var alarms = AlarmState()
        var last: Frame?
        while true {
            let started = ProcessInfo.processInfo.systemUptime
            let (frame, snapshot) = try SystemObservation.capture(previous: last).get()
            last = frame
            let decision = Derive.evaluateAlarms(snapshot: snapshot, thresholds: thresholds, previous: alarms)
            alarms = decision.state
            Printer.dashboard(snapshot, alarms: alarms, top: 15)
            for kind in decision.triggered { Notifier.deliver(kind, snapshot: snapshot) }
            let remaining = interval - (ProcessInfo.processInfo.systemUptime - started)
            if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
        }
    }

    static func awake() {
        let context = PowerSampler.context()
        let mode = AwakeMenu.storedMode
        let floor = AwakeMenu.storedBatteryFloor
        let decision = Awake.decide(mode: mode, context: context, batteryFloor: floor)
        Printer.out("context   \(Awake.describe(context)) · lid-close sleeps: \(context.lidClosesSleep)")
        Printer.out("mode      \(mode.rawValue) · \(decision.reason) · lid-close override \(decision.overrideLidSleep ? "wanted" : "not wanted")")
        Printer.out("battery   \(context.batteryPercent.map { "\($0)%" } ?? "none") · releases on battery \(floor > 0 ? "at or below \(floor)%" : "never") · macOS warning \(context.lowBatteryWarning ? "on" : "off")")
    }
}
