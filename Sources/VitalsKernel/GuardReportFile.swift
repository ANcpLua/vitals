import Foundation
import VitalsCore

public enum GuardReportFile {
    /// The preference that points Vitals at the file of a guard started by hand with `--only-watch --state`, which may
    /// not write to /var/run. It changes nothing about the guard.
    public static let pathKey = "GuardStateFile"

    public static func configured(_ defaults: UserDefaults = .standard) -> URL {
        let path = defaults.string(forKey: pathKey).flatMap { $0.hasPrefix("/") ? $0 : nil }
        return URL(fileURLWithPath: path ?? "/var/run/vitals-guard.state")
    }

    /// Nil while no guard runs.
    public static func read(_ url: URL = configured(), now: Date = Date()) -> GuardReport? {
        guard let written = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
              let data = try? Data(contentsOf: url) else { return nil }
        return GuardReport(data, age: now.timeIntervalSince(written))
    }
}
