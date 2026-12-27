import Foundation

/// The sketch pad behind the launcher's Sketch button: ready-made shapes and freehand strokes on a piece of
/// paper, to show what is meant. Nothing of it is saved. Places are points from the paper's top left corner.
public struct SketchPad: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case arrow = "arrow"
        case rightAngle = "right angle"
        case stroke = "stroke"
    }

    public struct Item: Equatable, Sendable {
        public let kind: Kind
        /// An arrow from its tail to its tip, a right angle from its corner to the end of one leg, or every
        /// point of a stroke.
        public fileprivate(set) var points: [SketchPoint]

        public var color: SketchColor { kind == .stroke ? .pink : .orange }
        public var start: SketchPoint { points.first ?? SketchPoint(x: 0, y: 0) }
        public var end: SketchPoint { points.last ?? start }
        public var length: Double { hypot(end.x - start.x, end.y - start.y) }

        /// The lines to draw. A shape grows as a whole, its head or its corner mark with it.
        public var lines: [[SketchPoint]] {
            let along = SketchPoint(x: end.x - start.x, y: end.y - start.y)
            /// A point counted from the start: `far` lengths along the shape and `aside` lengths to its left.
            func at(_ far: Double, _ aside: Double) -> SketchPoint {
                SketchPoint(x: start.x + along.x * far + along.y * aside, y: start.y + along.y * far - along.x * aside)
            }
            switch kind {
            case .arrow: return [[start, end], [at(0.78, 0.14), end, at(0.78, -0.14)]]
            case .rightAngle: return [[end, start, at(0, 1)], [at(0.22, 0), at(0.22, 0.22), at(0, 0.22)]]
            case .stroke: return [points]
            }
        }

        fileprivate func isNear(_ place: SketchPoint) -> Bool {
            lines.contains { line in
                zip(line, line.dropFirst()).contains { from, to in
                    let x = to.x - from.x, y = to.y - from.y
                    let square = x * x + y * y
                    let part = square == 0 ? 0 : min(max(((place.x - from.x) * x + (place.y - from.y) * y) / square, 0), 1)
                    return hypot(place.x - from.x - part * x, place.y - from.y - part * y) <= SketchPad.reach
                }
            }
        }
    }

    /// How far beside a line or a handle a press still takes it.
    public static let reach = 10.0
    /// A shape stays large enough to be taken again. There is no largest size.
    public static let smallest = 16.0
    /// A press is a drag once it is moved further than this.
    static let slack = 3.0

    public private(set) var items: [Item] = []
    /// The shape that the buttons and keys work on.
    public private(set) var selected: Int?

    private enum Drag: Equatable, Sendable {
        case move(from: SketchPoint)
        case turn
        case waiting(SketchPoint)
        case stroke
    }
    private var drag: Drag?

    public init() {}

    /// Puts a shape in the middle of the paper, each new one a little further, and selects it.
    public mutating func add(_ kind: Kind, width: Double, height: Double) {
        let shift = Double(items.count % 6) * 18
        let x = width / 2 + shift, y = height / 2 + shift
        items.append(Item(kind: kind, points: [SketchPoint(x: x - 60, y: y + 40), SketchPoint(x: x + 60, y: y + (kind == .arrow ? -40 : 40))]))
        selected = items.count - 1
    }

    /// The button goes down. It takes the handle of the selected shape, or a shape by its lines. On empty paper
    /// it begins a stroke with `draws`, and otherwise answers false.
    public mutating func press(_ place: SketchPoint, draws: Bool) -> Bool {
        drag = nil
        if let selected, hypot(place.x - items[selected].end.x, place.y - items[selected].end.y) <= SketchPad.reach {
            drag = .turn
        } else if let index = shape(at: place) {
            selected = index
            drag = .move(from: place)
        } else {
            selected = nil
            if draws { drag = .waiting(place) }
        }
        return drag != nil
    }

    public mutating func drag(to place: SketchPoint) {
        switch drag {
        case .move(let from):
            move(x: place.x - from.x, y: place.y - from.y)
            drag = .move(from: place)
        case .turn:
            guard let selected, hypot(place.x - items[selected].start.x, place.y - items[selected].start.y) >= SketchPad.smallest else { return }
            items[selected].points[1] = place
        case .waiting(let start):
            guard hypot(place.x - start.x, place.y - start.y) > SketchPad.slack else { return }
            items.append(Item(kind: .stroke, points: [start, place]))
            drag = .stroke
        case .stroke:
            items[items.count - 1].points.append(place)
        case nil: break
        }
    }

    public mutating func release() {
        drag = nil
    }

    /// The topmost shape at a place. A stroke cannot be taken, so that others can be drawn over it.
    public func shape(at place: SketchPoint) -> Int? {
        items.indices.last { items[$0].kind != .stroke && items[$0].isNear(place) }
    }

    public mutating func select(_ index: Int) {
        if items.indices.contains(index), items[index].kind != .stroke { selected = index }
    }

    public mutating func move(x: Double, y: Double) {
        guard let selected else { return }
        items[selected].points = items[selected].points.map { SketchPoint(x: $0.x + x, y: $0.y + y) }
    }

    /// Larger or smaller around the shape's middle, in any step.
    public mutating func scale(by factor: Double) {
        guard let selected, factor.isFinite, factor > 0 else { return }
        let item = items[selected]
        let factor = max(factor, min(1, SketchPad.smallest / item.length))
        let x = (item.start.x + item.end.x) / 2, y = (item.start.y + item.end.y) / 2
        items[selected].points = item.points.map { SketchPoint(x: x + ($0.x - x) * factor, y: y + ($0.y - y) * factor) }
    }

    /// Takes the selected shape away, or without one what came last.
    public mutating func remove() {
        guard !items.isEmpty else { return }
        items.remove(at: selected ?? items.count - 1)
        selected = nil
        drag = nil
    }

    public mutating func clear() {
        self = SketchPad()
    }

    /// One item in words, for VoiceOver, an agent and the text that Copy adds to the picture.
    public func words(_ index: Int) -> String {
        let item = items[index]
        func round(_ place: SketchPoint) -> String { "(\(Int(place.x.rounded())), \(Int(place.y.rounded())))" }
        return "\(index + 1) · \(item.color.rawValue) · \(item.kind.rawValue) from \(round(item.start)) to \(round(item.end))"
    }

    public func text(width: Double, height: Double) -> String {
        (["Sketch pad · \(Int(width))×\(Int(height)) points · numbers are points from the top left corner"] + items.indices.map(words))
            .joined(separator: "\n")
    }
}
