import Foundation

/// Keeps the open menu on its screen. Closed, the menu knows few agents. They arrive once it is open, the
/// menu grows to the right, and macOS moves it left again by too little: on the built-in display of a
/// MacBook Air, 1470 points wide, a menu of 926 points stood 39 points past the right edge (2026-12-26,
/// seen with a real click on the installed app).
public enum MenuFit {
    /// Room kept between the menu and the screen's right edge.
    public static let margin: Double = 8

    /// Nil while the open menu lies within the screen. Otherwise the width it may have from its left edge
    /// on, where macOS keeps it. Never less than `least`, the width of the menu with one column, which
    /// macOS places by itself.
    public static func widthLimit(menuLeft: Double, menuRight: Double, screenRight: Double, least: Double) -> Double? {
        guard menuRight > screenRight + 0.5 else { return nil }
        return max(least, screenRight - menuLeft - margin)
    }
}
