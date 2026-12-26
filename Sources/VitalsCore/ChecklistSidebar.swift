/// How wide the column with the blocks is in the checklists window.
public enum ChecklistSidebar {
    public static let least = 240.0
    /// What the open list keeps beside it.
    public static let leastDetail = 340.0
    static let standard = 520.0

    /// The width that was chosen by hand, or half the window up to the standard one, so far as the window has room.
    public static func width(chosen: Double?, window: Double) -> Double {
        max(least, min(chosen ?? min(standard, window / 2), window - leastDetail))
    }
}
