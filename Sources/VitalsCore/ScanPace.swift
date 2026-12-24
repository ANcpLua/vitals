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

    /// For an agent that signed in and is not on the board: at once, or as soon as the last reading
    /// is 2 s old. With the roster before it and the reading after it that stays within 3 s.
    public static func hurried(sinceLast: Duration?) -> Duration {
        sinceLast.map { max(.zero, menu - $0) } ?? .zero
    }

    /// agent-mail is asked again for a changed name this long after the last time: short helpers sign in and
    /// out all the time, and a new name still shows within 3 s.
    public static let names: Duration = .seconds(2)

    /// - Parameter sinceLast: Nil when nothing was read yet.
    public static func delay(pause: Duration, sinceLast: Duration?) -> Duration {
        guard let sinceLast else { return burst }
        return max(burst, pause - sinceLast)
    }
}
