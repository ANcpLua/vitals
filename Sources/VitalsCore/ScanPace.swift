/// How soon the agent rows are read again after one of the agents' files changed, and how soon
/// agent-mail is asked again for its names, which starts a program and took 0.12 to 0.14 s of CPU.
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
    /// How long that moment is. A menu left open for five minutes read every 2 s all the time and took Vitals to
    /// 4.6 % of a core together with an open Agents window (2026-12-26).
    public static let glance: Duration = .seconds(20)
    /// A window can stay open all day.
    public static let window: Duration = .seconds(5)
    /// A name, a role or a sign-out stands in Vitals within three seconds (Alexander, 2026-12-24), agent-mail's
    /// own time included. That is rare, so it may be asked for sooner than the agents' files.
    public static let names: Duration = .seconds(2)

    /// agent-mail's database changes with every tool call of every agent, so its readings keep this distance. They were
    /// half of what Vitals used with a window open (ten minutes on 2026-12-27). A name still shows within three seconds.
    public static let mail: Duration = .seconds(1)

    /// How long after a change the next reading comes: `burst` when the last one is long enough ago, and `apart` after
    /// the last one at the latest, however often something changes meanwhile.
    public static func next(burst: Duration, apart: Duration, sinceLast: Duration?) -> Duration {
        sinceLast.map { max(burst, apart - $0) } ?? burst
    }

    /// The pause while the menu is open for `openFor`, nil when it is closed. After a glance it is a window like the others.
    public static func pause(menuOpenFor openFor: Duration?) -> Duration {
        openFor.map { $0 < glance ? menu : window } ?? window
    }

    /// For an agent that signed in and is not on the board: at once, or as soon as the last reading
    /// is 2 s old. With the roster before it and the reading after it that stays within 3 s.
    public static func hurried(sinceLast: Duration?) -> Duration {
        sinceLast.map { max(.zero, menu - $0) } ?? .zero
    }

    /// - Parameters:
    ///   - sinceLast: Nil when nothing was read yet.
    ///   - slowed: Vitals has used more than half of what it may, so the readings keep three times the distance.
    public static func delay(pause: Duration, sinceLast: Duration?, slowed: Bool = false) -> Duration {
        guard let sinceLast else { return burst }
        return max(burst, pause * (slowed ? 3 : 1) - sinceLast)
    }
}

/// When a button's check that starts other programs runs again: brew, git and chezmoi for **Dotfiles** took 1.2 s of
/// CPU, Python for **API keys** 0.6 s (2026-12-29). Every few openings of the menu brought both, and with the menu's
/// own drawing the guard held Vitals.
public enum ButtonCheckPace {
    public enum Opened: Sendable {
        /// Only the button shows, with a mark.
        case menu
        /// The window lists the results; `reuse` is how long it takes them as they are.
        case window(reuse: Duration)
    }

    /// The mark on a button may be this old.
    public static let menu: Duration = .seconds(60 * 60)

    /// - Parameters:
    ///   - sinceLast: Nil when nothing was checked yet.
    ///   - slowed: Vitals has used more than half of what it may. The window that was asked for is filled all the same.
    public static func isDue(_ opened: Opened, sinceLast: Duration?, slowed: Bool) -> Bool {
        switch opened {
        case .menu: !slowed && (sinceLast ?? menu) >= menu
        case let .window(reuse): (sinceLast ?? reuse) >= reuse
        }
    }
}
