/// The search for a saved place at which macOS draws **For you**, beside the readings.
///
/// On a display with a notch macOS 27 folds the menu bar items that do not fit behind an arrow, from the left,
/// and a new item lands at the left end. So the light, made when something starts to wait, was folded away on
/// the built-in display (2026-12-26). An item's place can be saved before it is made; the value orders the items
/// from the right, a larger one standing further left, and is not a distance in points. Measured that day with
/// test items: 430 stayed folded, 215 and 100 were drawn. So each try halves the value, which moves the item
/// to the right, until it is drawn. Measured again on 2027-01-01: 536 stayed folded, and 268 was drawn right beside
/// the readings.
///
/// Past the readings the light takes their room, and macOS folds them away in its place. They come first, so the search
/// goes back from there and ends on their left. Without room the light is folded there, and macOS draws it as soon as
/// there is some.
public struct WaitingPlace: Sendable {
    public enum Step: Equatable, Sendable {
        /// Make the light again at this place, and look once more.
        case move(to: Double)
        /// It is drawn, or there is no better place.
        case stay
        /// Nobody sees the menu bar, as with an app in full screen.
        case wait
    }

    private static let most = 12
    private var place: Double?
    /// The places nearest to the readings so far: on their left, where the light is folded, and on their right.
    private var left: Double?
    private var right = 0.0
    public private(set) var moves = 0
    private var isOver = false

    /// - Parameter place: Where the light stands, and nil while it has no saved place. Below 2 a search found none.
    public init(at place: Double?) { self.place = place.flatMap { $0 < 2 ? nil : $0 } }

    /// What to do after a look at the menu bar.
    /// - Parameters:
    ///   - light: How far the light's left edge stands from the screen's right edge, and nil while it is not drawn.
    ///   - readings: The same for the readings.
    public mutating func look(light: Double?, readings: Double?) -> Step {
        if light == nil, readings == nil { return .wait }
        if isOver { return .stay }
        // Where somebody dragged it to, it stays, on the right too while there is room for both.
        if let light, let readings, moves == 0 || light > readings { return .stay }
        if light == nil { left = place } else { right = place ?? 0 }
        if let left, moves >= Self.most || right > left * 0.8 {
            isOver = true
            return place == left ? .stay : move(to: left)
        }
        guard moves < Self.most else { return .stay }
        return move(to: left.map { ($0 + right) / 2 } ?? (right > 0 ? right * 2 : (readings ?? 0) + 100))
    }

    private mutating func move(to next: Double) -> Step {
        place = next
        moves += 1
        return .move(to: next)
    }
}
