import Darwin
import VitalsCore

public enum Signals {
    public static func send(_ signal: Int32, to pid: Int32) -> Result<Void, MetricsError> {
        kill(pid, signal) == 0
            ? .success(())
            : .failure(.syscall(name: "kill(\(pid), \(signal))", code: errno))
    }

    /// There is no `stop`: a held program with the keyboard keeps it, and then nobody can type in any app (2026-12-29).
    public static let resume = SIGCONT
    public static let interrupt = SIGINT
    public static let terminate = SIGTERM
    public static let force = SIGKILL
}
