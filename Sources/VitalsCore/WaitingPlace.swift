import Foundation

/// The saved places Vitals tries for **YOU n** until macOS draws it.
///
/// On a display with a notch macOS 27 folds the menu bar items that do not fit behind an arrow, from the left,
/// and a new item lands at the left end. So **YOU n**, made when something starts to wait, was folded away on
/// the built-in display (2026-12-26). An item's place can be saved before it is made; the value orders the items
/// from the right, a larger one standing further left, and is not a distance in points. Measured that day with
/// test items: 430 stayed folded, 215 and 100 were drawn. So each try halves the value, which moves the item
/// to the right, until it is drawn.
public enum WaitingPlace {
    /// The first place to try: a little left of the readings, whose left edge stands `readingsLeft` points
    /// from the screen's right edge.
    public static func first(readingsLeft: Double) -> Double { max(2, readingsLeft + 100) }

    /// The place to try after one at which the item stayed folded, or nil when there is none left.
    public static func next(after folded: Double) -> Double? { folded >= 2 ? folded / 2 : nil }
}
