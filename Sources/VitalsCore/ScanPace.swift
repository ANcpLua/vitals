/// How soon the agent rows are read again after one of the agents' files changed, and how soon
/// agent-mail is asked again for its roster, which starts a program and took 0.14 s of CPU.
///
/// One reading goes over every agent and took about 45 ms of CPU with 17 of them (2026-12-24).
/// Working agents write several times a second, so a reading per change kept the open Agents
/// window at 9 to 10 % of a core. The first change after a quiet while is still shown at once;
/// after that the readings keep their distance.
public enum ScanPace {
    /// Collects the writes of one burst.
    public static let burst: Duration = .milliseconds(200)
    /// The menu is open for a moment and looked at.
    public static let menu: Duration = .seconds(2)
    /// A window can stay open all day.
    public static let window: Duration = .seconds(5)
    /// Somebody signed in, signed out or took another name. That is rare, and the dashboard shows
    /// it within 3 s: up to 1.1 s until agent-mail is asked, its answer, and up to 1.1 s until the
    /// agents' files are read for the new row.
    public static let member: Duration = .seconds(1)

    /// The pause that holds for a change: what a window or the menu asks for, or less.
    public static func pause(_ usual: Duration, for change: RosterChange) -> Duration {
        change == .members ? min(member, usual) : usual
    }

    /// - Parameter sinceLast: Nil when nothing was read yet.
    public static func delay(pause: Duration, sinceLast: Duration?) -> Duration {
        guard let sinceLast else { return burst }
        return max(burst, pause - sinceLast)
    }
}

/// What a reading of agent-mail's database found changed in its roster.
public enum RosterChange: Sendable {
    case none
    /// Somebody began or ended a turn, waits for mail or has another title.
    case turns
    /// Somebody signed in, signed out or has another name.
    case members
}
