/// **For you**, the traffic light in the menu bar: how many items of each colour wait for Alexander on **I have time**.
public struct ForYou: Equatable, Sendable {
    public struct Lamp: Equatable, Sendable {
        public let colour: ChecklistColour
        public let count: Int
    }

    /// Red first, then yellow, then green. A colour of which nothing waits has no lamp.
    public let lamps: [Lamp]

    /// Nil when nothing waits: then there is no light.
    public init?(_ board: ChecklistBoard) {
        lamps = ChecklistColour.allCases.compactMap { colour in
            let count = board.entries(colour).count(where: \.waits)
            return count > 0 ? Lamp(colour: colour, count: count) : nil
        }
        if lamps.isEmpty { return nil }
    }

    /// What VoiceOver reads, in the words that the colours have on the board.
    public var spoken: String {
        "For you: " + lamps.map { lamp in
            switch lamp.colour {
            case .red: "\(lamp.count) stuck"
            case .yellow: "\(lamp.count) ready"
            case .green: "\(lamp.count) if you like"
            }
        }.joined(separator: ", ")
    }
}
