import Foundation

/// What the guard outside of the app says about Vitals (`core/guard/main.c`): how much of its limit
/// is used, and whether Vitals has to slow down before the guard does it.
public struct GuardReport: Equatable, Sendable, Decodable {
    public let menuBar: String
    public let windows: String
    public let adapters: String
    /// Mean of the last ten minutes, of one core.
    public let cpuPercent10m: Double
    public let ramMB: Int

    /// The guard writes at least once a minute, so an older file is from one that no longer runs.
    public static let staleAfter: TimeInterval = 150

    public init?(_ data: Data, age: TimeInterval) {
        guard age < Self.staleAfter, let report = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = report
    }

    /// Less than half of what the menu bar or a window may use is left.
    public var isSlowed: Bool { menuBar != "run" || windows != "run" }

    /// The line in the System window.
    public var text: String {
        let cpu = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), cpuPercent10m)
        return "Vitals itself: \(cpu) % of one core over 10 min, \(ramMB) MB" + (isSlowed ? " · slowed down" : "")
    }
}
