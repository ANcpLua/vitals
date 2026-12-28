import Darwin
import VitalsCore
import notify

/// How hot macOS says the Mac is: 0 normal, 1 warm, 2 hot, up to 4. The reading interoception's thermostat takes.
public enum ThermalPressure {
    private static let token: Int32? = {
        var token: Int32 = 0
        return notify_register_check("com.apple.system.thermalpressurelevel", &token) == NOTIFY_STATUS_OK ? token : nil
    }()

    public static var level: Int {
        var state: UInt64 = 0
        guard let token, notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return 0 }
        return Int(clamping: state)
    }
}

/// The test runs in a sample, with the command lines of the costliest processes and their parents.
public enum TestRunReader {
    public static func runs(_ sample: Snapshot) -> [TestRun] {
        TestLoad.runs(sample.processes, arguments: ProcessArguments.read, age: age)
    }

    private static func age(_ pid: Int32) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return max(0, Double(time(nil)) - Double(info.pbi_start_tvsec))
    }
}
