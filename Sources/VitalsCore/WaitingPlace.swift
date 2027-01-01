/// Where **For you** stands in the menu bar, and the search for a place beside the readings at which macOS draws it.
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
/// there is some. One search serves a run of the app until a display comes or goes, and it moves the light a few times at
/// most, so nothing can make the menu bar blink for long.
public struct WaitingPlace: Sendable {
    private static let most = 12
    /// Nil while the light has no saved place. Then it stands at the left end.
    public private(set) var place: Double?
    /// Somebody put it there. It stays, on the right too, while there is room for the readings.
    private var isDragged = false
    /// The places nearest to the readings so far: on their left, where the light is folded, and on their right.
    private var left: Double?
    private var right = 0.0
    private var moves = 0
    /// The light stands beside the readings. When macOS folds it there, it only waits for room.
    private var isFound = false

    /// - Parameter place: Below 2 a search found none, and the next one begins anew.
    public init(at place: Double?) { self.place = place.flatMap { $0 < 2 ? nil : $0 } }

    /// Somebody dragged the light. The moves still count.
    public mutating func drag(to place: Double) {
        (self.place, isDragged, isFound, left, right) = (place, true, false, nil, 0)
    }

    /// A display came or went, so other places may be right.
    public mutating func beginAnew() {
        (moves, isFound, left, right) = (0, false, nil, 0)
    }

    /// Takes a look at the menu bar.
    /// - Parameters:
    ///   - light: How far the light's left edge stands from the screen's right edge, and nil while macOS does not draw it.
    ///   - readings: The same for the readings.
    /// - Returns: Whether the light has to be made again, at the new ``place``.
    public mutating func look(light: Double?, readings: Double?) -> Bool {
        // Nobody sees the menu bar, as with an app in full screen.
        if light == nil, readings == nil { return false }
        if let light, let readings, light > readings || isDragged {
            isFound = place != nil && !isDragged
            return false
        }
        if light != nil {
            right = place ?? 0
            // The look that took this place for one on the left came too early.
            if isFound { (isFound, left) = (false, nil) }
        } else if isFound {
            return false
        } else {
            left = place
        }
        let next: Double
        if let left, moves >= Self.most || right > left * 0.8 {
            isFound = true
            next = left
        } else if moves < Self.most {
            next = left.map { ($0 + right) / 2 } ?? (right > 0 ? right * 2 : (readings ?? 0) + 100)
        } else {
            return false
        }
        guard next != place else { return false }
        (place, isDragged) = (next, false)
        moves += 1
        return true
    }
}
