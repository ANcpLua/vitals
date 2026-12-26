import Foundation
import VitalsCore

public enum GuardReportFile {
    public static let url = URL(fileURLWithPath: "/var/run/vitals-guard.state")

    /// Nil while no guard runs.
    public static func read(_ url: URL = url, now: Date = Date()) -> GuardReport? {
        guard let written = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
              let data = try? Data(contentsOf: url) else { return nil }
        return GuardReport(data, age: now.timeIntervalSince(written))
    }
}
