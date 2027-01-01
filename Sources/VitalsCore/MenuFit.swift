import Foundation

/// Keeps the open menu on its screen. Closed, the menu knows few agents. They arrive once it is open, the
/// menu grows to the right, and macOS moves it left again by too little: on the built-in display of a
/// MacBook Air, 1470 points wide, a menu of 926 points stood 39 points past the right edge (2026-12-26,
/// seen with a real click on the installed app).
public enum MenuFit {
    /// Room kept between the menu and the screen's right edge, as much as macOS 27.3 keeps (a menu of 674 points stood from 790 to
    /// 1464 of 1470 on 2027-01-01). With 8 the menu jumped two points to the left when it was locked.
    public static let margin: Double = 6

    /// The width macOS 27.3 gives a menu at most: three fifths of the screen, 882 of 1470 points (measured on 2027-01-01 with a
    /// test menu of 926). What is drawn wider is cut off, and "Quit Vitals" became "Quit", because the title lost what was too much.
    public static func widest(screen: Double) -> Double { (screen * 0.6).rounded(.down) }

    /// Nil while the open menu lies within the screen and shows all of what was `drawn`. Otherwise the width it may have
    /// from its left edge on, where macOS keeps it. Never less than `least`, the width of the menu with one column,
    /// which macOS places by itself.
    public static func widthLimit(menuLeft: Double, menuRight: Double, screenRight: Double, drawn: Double, least: Double) -> Double? {
        // macOS 27.3 ends the window at the screen's edge and cuts off what is wider: 882 of 926 points on Alexander's
        // picture of 2027-01-01, 14:12.
        let window = menuRight - menuLeft
        if window < drawn - 0.5 { return max(least, window) }
        guard menuRight > screenRight + 0.5 else { return nil }
        return max(least, screenRight - menuLeft - margin)
    }

    /// The width to draw the open menu with. When a column goes, macOS leaves the window as wide as it was, and its
    /// right side stood empty (Alexander's picture of 2027-01-01, 13:42). So the columns that are left share the width.
    /// - Parameters:
    ///   - shown: The width it was drawn with since it opened, 0 before that.
    ///   - limit: The width it may have at most.
    public static func openWidth(wanted: Double, shown: Double, limit: Double) -> Double { min(max(wanted, shown), limit) }

    /// What the menu holds beside its own views: two separators, Quit, and the space macOS keeps above and
    /// below, with some to spare.
    public static let chrome: Double = 84
    /// Less than one agent's card says nothing.
    public static let leastBoard: Double = 120

    /// How high the agents' columns may be so that Quit stays on the screen. Every agent adds to them: with 26,
    /// the menu was higher than a screen with 1121 visible points, and Quit was only reached by scrolling
    /// (2026-12-27, seen on the installed app). `above` is what stands over the columns.
    public static func boardLimit(screenHeight: Double, above: Double) -> Double {
        max(leastBoard, screenHeight - above - chrome)
    }

    /// The lower left corner of the locked menu: where the menu stood, moved so far that all of it is on the screen.
    /// - Parameters:
    ///   - left: The left edge the menu had, or the one of the readings.
    ///   - top: Its upper edge. The menu grows down from there.
    public static func corner(left: Double, top: Double, width: Double, height: Double,
                              screen: (left: Double, right: Double, bottom: Double, top: Double)) -> (x: Double, y: Double) {
        (max(screen.left, min(left, screen.right - margin - width)), max(screen.bottom, min(top, screen.top) - height))
    }
}
