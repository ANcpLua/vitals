import Foundation

/// A point on a display, in points from its top left corner.
public struct SketchPoint: Equatable, Sendable, Codable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The colour of the one pen. Pink is what a new sketch starts with: on the dark ground of a picture without
/// a photo it reads best (Alexander, 2026-12-26). A colour has no meaning of its own; the text names it as a word.
public enum SketchColor: String, Sendable, Codable, CaseIterable {
    case pink, red, blue
    /// What every mark had before there were colours. It cannot be chosen.
    case purple
    /// A glowing orange, like the sun, for the shapes on the sketch pad, so that they stand out from what is drawn (Alexander, 2026-12-27). The pen
    /// cannot take it.
    case orange

    /// The colours the pen can take, in the order a click on the bar's button goes through them.
    public static let choices: [SketchColor] = [.pink, .red, .blue]
    /// The ground of a picture that shows the strokes alone.
    public static let ground = (red: 0.09, green: 0.10, blue: 0.12)

    /// The word on the bar's button.
    public var word: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    public var next: SketchColor {
        guard let index = SketchColor.choices.firstIndex(of: self) else { return .pink }
        return SketchColor.choices[(index + 1) % SketchColor.choices.count]
    }

    /// sRGB, 0 to 1: #FF2D95, #F0302B, #2F80FF, the purple of the first version, and #FFA200.
    public var components: (red: Double, green: Double, blue: Double) {
        switch self {
        case .pink: (1.0, 45.0 / 255, 149.0 / 255)
        case .red: (240.0 / 255, 48.0 / 255, 43.0 / 255)
        case .blue: (47.0 / 255, 128.0 / 255, 1.0)
        case .purple: (0.69, 0.45, 1.0)
        case .orange: (1.0, 162.0 / 255, 0)
        }
    }

    /// How well two colours can be told apart by their brightness, from 1 to 21, as WCAG 2 counts it.
    public static func contrast(_ one: (red: Double, green: Double, blue: Double), _ other: (red: Double, green: Double, blue: Double)) -> Double {
        func luminance(_ color: (red: Double, green: Double, blue: Double)) -> Double {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
        }
        let first = luminance(one), second = luminance(other)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}

/// The one pen: its colour, and how keys and the bar's button change it while the mode is open.
public struct SketchPen: Equatable, Sendable {
    public enum Key: Equatable, Sendable {
        case r, b
    }

    public private(set) var color = SketchColor.pink
    /// True right after an R that made pink: the next R makes red.
    private var redIsNext = false

    public init() {}

    /// R is pink, the colour a sketch starts with. A second R right after it is red, and a third starts at
    /// pink again, from whatever colour the pen had. B is blue. A key that repeats because it is held is no
    /// second press.
    public mutating func press(_ key: Key, isRepeat: Bool) {
        guard !isRepeat else { return }
        switch key {
        case .b:
            color = .blue
            redIsNext = false
        case .r:
            color = redIsNext ? .red : .pink
            redIsNext.toggle()
        }
    }

    /// "Right after" ends with a stroke.
    public mutating func strokeDrawn() {
        redIsNext = false
    }

    /// A click on the bar's button goes on to the next colour: pink, red, blue.
    public mutating func buttonPressed() {
        color = color.next
        redIsNext = false
    }

    /// What the button's help says.
    public static let help = "Control+Option+R is pink, twice is red, Control+Option+B is blue. A click goes to the next colour."
}

/// What a key does while Sketch is on. Every one is held with Control and Option, because the person types in
/// other apps meanwhile. Control+Option+H, which switches Sketch on and off, is not in here.
public enum SketchKey: Equatable, Sendable {
    /// R and B pick the colour.
    case pen(SketchPen.Key)
    /// Z takes the last stroke away, as Undo does.
    case undo
    /// Return and Enter are Done.
    case done

    /// The keys by their places on the keyboard. Z and Y change places between an English and a German
    /// keyboard, so both places are Undo.
    public static let places: [(code: UInt32, key: SketchKey)] = [
        (15, .pen(.r)), (11, .pen(.b)), (6, .undo), (16, .undo), (36, .done), (76, .done)
    ]
}

/// One mark of a sketch: a stroke, or the strokes of a word or an arrow. Its number is drawn at its start and
/// names it in the text.
public struct SketchMark: Equatable, Sendable, Codable {
    public let number: Int
    /// Which of the sketch's displays it was drawn on.
    public let screen: Int
    /// The points of all its strokes, in the order they were drawn.
    public let points: [SketchPoint]
    public let color: SketchColor
    /// Where in `points` each stroke after the first one begins.
    public let breaks: [Int]

    public init(number: Int, screen: Int, points: [SketchPoint], color: SketchColor = .pink, breaks: [Int] = []) {
        self.breaks = breaks
        self.number = number
        self.screen = screen
        self.points = points
        self.color = color
    }

    private enum CodingKeys: String, CodingKey {
        case number, screen, points, color, breaks
    }

    /// A mark kept before there were colours has none in its file: it was purple.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        number = try values.decode(Int.self, forKey: .number)
        screen = try values.decode(Int.self, forKey: .screen)
        points = try values.decode([SketchPoint].self, forKey: .points)
        let count = points.count
        color = try values.decodeIfPresent(SketchColor.self, forKey: .color) ?? .purple
        // One kept before strokes were put together is a single stroke.
        breaks = try (values.decodeIfPresent([Int].self, forKey: .breaks) ?? []).filter { $0 > 0 && $0 < count }.sorted()
    }

    public var strokes: [ArraySlice<SketchPoint>] {
        zip([0] + breaks, breaks + [points.count]).map { points[$0..<$1] }
    }

    public var start: SketchPoint { points.first ?? SketchPoint(x: 0, y: 0) }
    public var end: SketchPoint { points.last ?? start }

    /// The smallest rectangle around its strokes.
    public var box: (x: Double, y: Double, width: Double, height: Double) {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return (0, 0, 0, 0) }
        return (left, top, right - left, bottom - top)
    }
}

/// A rectangle on a display, in points from its top left corner.
public struct SketchRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func contains(_ point: SketchPoint) -> Bool {
        point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
    }
}

/// The white pill with a mark's number. Its place is worked out here alone, for drawing it and for telling
/// a click on it from a stroke.
public enum SketchPill {
    public static let height = 20.0
    /// Room between the pill and the line of its own stroke, and more of it to where the stroke ended:
    /// a number never comes up where the pointer just was (Alexander, 2026-12-26).
    public static let clearance = 8.0
    public static let clearanceToEnd = 24.0
    /// Points that never leave the start by more than this are a dot and no line.
    static let dot = 3.0

    /// A dot has its number beside it, a little above. A stroke has it at the first of a short, fixed list
    /// of places that is clear of the stroke's line and of its end: beside the start, around the start, then
    /// outside the stroke's box. Where none is clear, the one with the most room. Always inside the display,
    /// and always the same for the same points. It keeps off the numbers in `others`, before it keeps off its
    /// own line. `textWidth` is the width of the number as it is drawn.
    public static func rect(points: [SketchPoint], textWidth: Double, displayWidth: Double, displayHeight: Double,
                            others: [SketchRect] = []) -> SketchRect {
        let width = max(22, textWidth + 12)
        func placed(_ centerX: Double, _ centerY: Double) -> SketchRect {
            SketchRect(x: min(max(centerX - width / 2, 2), displayWidth - width - 2),
                       y: min(max(centerY - height / 2, 2), displayHeight - height - 2), width: width, height: height)
        }
        guard let start = points.first, let end = points.last else { return placed(0, 0) }
        let beside = placed(start.x + 8 + width / 2, start.y - 6 - height / 2)
        func overlaps(_ rect: SketchRect) -> Bool {
            others.contains {
                rect.x < $0.x + $0.width && $0.x < rect.x + rect.width && rect.y < $0.y + $0.height && $0.y < rect.y + rect.height
            }
        }
        let isDot = !points.contains { hypot($0.x - start.x, $0.y - start.y) > dot }
        if isDot, !overlaps(beside) { return beside }

        // From the pill's middle: half its diagonal and the room, so that no corner comes closer.
        let reach = hypot(width, height) / 2 + clearance
        let xs = points.map(\.x), ys = points.map(\.y)
        let left = xs.min() ?? start.x, right = xs.max() ?? start.x, top = ys.min() ?? start.y, bottom = ys.max() ?? start.y
        let step = reach + 4
        let candidates = [
            beside,
            placed(start.x - step, start.y - step), placed(start.x + step, start.y + step), placed(start.x - step, start.y + step),
            placed(start.x, start.y - step - 6), placed(start.x, start.y + step + 6),
            placed(start.x - step - 6, start.y), placed(start.x + step + 6, start.y),
            placed(left + width / 2, top - reach), placed(right - width / 2, top - reach),
            placed(left + width / 2, bottom + reach), placed(right - width / 2, bottom + reach),
            placed(left - reach, (top + bottom) / 2), placed(right + reach, (top + bottom) / 2)
        ]
        /// How much more room a place has than it needs; negative where it is too close.
        func room(_ rect: SketchRect) -> Double {
            let middle = SketchPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
            let line = zip(points, points.dropFirst()).map { distance(middle, $0, $1) }.min() ?? 0
            let toEnd = hypot(middle.x - end.x, middle.y - end.y)
            return min(line - reach, toEnd - reach - (clearanceToEnd - clearance))
        }
        let free = candidates.filter { !overlaps($0) }
        var best = free.first ?? beside
        var most = room(best)
        for candidate in free {
            let free = room(candidate)
            if free >= 0 { return candidate }
            if free > most {
                best = candidate
                most = free
            }
        }
        return best
    }

    /// From a point to the stretch between two points, not only to the points.
    public static func distance(_ point: SketchPoint, _ from: SketchPoint, _ to: SketchPoint) -> Double {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(point.x - from.x, point.y - from.y) }
        let along = min(max(((point.x - from.x) * dx + (point.y - from.y) * dy) / length, 0), 1)
        return hypot(point.x - (from.x + along * dx), point.y - (from.y + along * dy))
    }
}

/// A display as the sketch saw it: its name and its size in points.
public struct SketchScreen: Equatable, Sendable, Codable {
    public let name: String
    public let width: Int
    public let height: Int

    public init(name: String, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
    }
}

/// The marks of a sketch while it is drawn. The mode's panels only show what this decides.
public struct SketchBoard: Equatable, Sendable {
    /// A stroke belongs to the last mark if it begins this soon after it, in seconds, and this near to it, in
    /// points. In Alexander's sketch of 2026-12-27, 18:43, the letters of a word were about 10 points apart and
    /// buttons that were struck out one by one 38 and more.
    public static let pause = 1.5
    public static let nearby = 24.0

    public private(set) var marks: [SketchMark] = []
    /// When the last stroke ended.
    private var ended = -Double.infinity

    public init() {}

    public var isEmpty: Bool { marks.isEmpty }
    public var count: Int { marks.count }

    /// The next number is one more than the last mark's, so a stroke that was taken back leaves no gap.
    /// A stroke without a point is no mark. `began` and `ended` are seconds on any one clock.
    @discardableResult
    public mutating func add(points: [SketchPoint], screen: Int, color: SketchColor = .pink,
                             began: Double = .infinity, ended: Double = -.infinity) -> SketchMark? {
        guard !points.isEmpty else { return nil }
        defer { self.ended = ended }
        if let last = marks.last, last.screen == screen, last.color == color, began - self.ended <= SketchBoard.pause,
           last.strokes.contains(where: { SketchBoard.gap(Array($0), points) <= SketchBoard.nearby }) {
            let mark = SketchMark(number: last.number, screen: screen, points: last.points + points, color: color,
                                  breaks: last.breaks + [last.points.count])
            marks[marks.count - 1] = mark
            return mark
        }
        let mark = SketchMark(number: (marks.last?.number ?? 0) + 1, screen: screen, points: points, color: color)
        marks.append(mark)
        return mark
    }

    /// Takes the last stroke away, and its mark with the last one of it.
    @discardableResult
    public mutating func undo() -> SketchMark? {
        guard let last = marks.popLast() else { return nil }
        if let start = last.breaks.last {
            marks.append(SketchMark(number: last.number, screen: last.screen, points: Array(last.points[..<start]), color: last.color,
                                    breaks: last.breaks.dropLast()))
        }
        return last
    }

    /// The least distance between two strokes, from the points of each to the line of the other.
    private static func gap(_ one: [SketchPoint], _ other: [SketchPoint]) -> Double {
        func least(_ points: [SketchPoint], _ line: [SketchPoint]) -> Double {
            points.map { point in
                zip(line, line.dropFirst()).map { SketchPill.distance(point, $0, $1) }.min()
                    ?? hypot(point.x - line[0].x, point.y - line[0].y)
            }.min() ?? .infinity
        }
        return min(least(one, other), least(other, one))
    }

    /// The count in the mode's bar.
    public var countText: String { SketchText.count(marks.count) }
}

/// The picture of one display beside `sketch.json`. Its size is in pixels, the marks are in points.
public struct SketchImage: Equatable, Sendable, Codable {
    public let screen: Int
    public let file: String
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(screen: Int, file: String, pixelWidth: Int, pixelHeight: Int) {
        self.screen = screen
        self.file = file
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

/// A finished sketch as it is kept in its folder.
public struct SketchRecord: Equatable, Sendable, Codable {
    public let number: Int
    public let date: Date
    public let screens: [SketchScreen]
    public let marks: [SketchMark]
    public let images: [SketchImage]
    /// False while the pictures show the strokes alone, on a dark ground, without what was on the display.
    public let hasScreenshot: Bool
    /// Why there is no photo of the display, in a few words such as "lootpov is off". A sketch kept before
    /// 2026-12-26 has none.
    public let photoNote: String?

    public init(number: Int, date: Date, screens: [SketchScreen], marks: [SketchMark], images: [SketchImage], hasScreenshot: Bool,
                photoNote: String? = nil) {
        self.number = number
        self.date = date
        self.screens = screens
        self.marks = marks
        self.images = images
        self.hasScreenshot = hasScreenshot
        self.photoNote = photoNote
    }
}

/// What `lootpov still` answered, or why there is no answer. lootpov has the right to record the screen;
/// Vitals has no such right and never records by itself.
public enum SketchPhotoAnswer: Equatable, Sendable {
    case exit(Int32)
    /// The program is not on this Mac.
    case missingProgram
    case timedOut
    /// It ended with 0 and left no picture that could be read.
    case noPicture

    /// A photo that did not come, in a few words for the line that confirms Done.
    public var failure: String {
        switch self {
        case .exit(3): "lootpov is off"
        case .exit(4): "not allowed right now"
        case .exit(5): "macOS does not let lootpov record the screen"
        case .exit(6): "the display or the file was not available"
        case .exit(7): "lootpov did not accept Vitals as the caller"
        case .exit(64), .missingProgram: "no screen photo yet"
        case .exit(69): "lootpov did not answer"
        case .timedOut: "lootpov took too long"
        case .noPicture: "lootpov gave no picture"
        case .exit(let code): "lootpov failed with \(code)"
        }
    }
}

/// The sketch in words: what goes to the clipboard beside the picture, so that a paste into a terminal
/// tells an agent what the picture shows a person.
public enum SketchText {
    public static func count(_ marks: Int) -> String {
        switch marks {
        case 0: "no marks"
        case 1: "1 mark"
        default: "\(marks) marks"
        }
    }

    /// What the mode says once Done has put a sketch on the clipboard. Without a photo it says why.
    public static func confirmation(hasScreenshot: Bool, reason: String) -> String {
        hasScreenshot ? "Sketch and screen photo are on the clipboard." : "Sketch is on the clipboard (strokes only: \(reason))."
    }

    /// One line for a list of the kept sketches.
    public static func line(_ record: SketchRecord, folder: String, timeZone: TimeZone = .current) -> String {
        "Sketch \(record.number) · \(stamp(record.date, timeZone)) · \(count(record.marks.count)) · \(folder)"
    }

    private static func stamp(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// One block for each display that has marks: a head line, where the numbers are measured from, a line
    /// for each mark and the path of the picture. `together` says that the picture beside the text holds all
    /// displays, and a last line then names their order.
    public static func text(_ record: SketchRecord, folder: String, together: Bool = false, timeZone: TimeZone = .current) -> String {
        let when = stamp(record.date, timeZone)
        func whole(_ value: Double) -> Int { Int(value.rounded()) }

        var blocks: [String] = []
        for (index, screen) in record.screens.enumerated() {
            let marks = record.marks.filter { $0.screen == index }
            guard !marks.isEmpty else { continue }
            let image = record.images.first { $0.screen == index }
            let size = image.map { "\(screen.width)×\(screen.height) points, image \($0.pixelWidth)×\($0.pixelHeight) px" }
                ?? "\(screen.width)×\(screen.height) points"
            var lines = [
                "Sketch \(record.number) · \(when) · Display \(index + 1) (\(size)) · \(count(marks.count))",
                "Numbers are points from the top left corner of the display."
            ]
            for mark in marks {
                let box = mark.box
                lines.append("\(mark.number) · \(mark.color.rawValue) · \(mark.breaks.isEmpty ? "stroke" : "\(mark.breaks.count + 1) strokes") from (\(whole(mark.start.x)), \(whole(mark.start.y))) to "
                    + "(\(whole(mark.end.x)), \(whole(mark.end.y))), box "
                    + "(\(whole(box.x)), \(whole(box.y)), \(whole(box.width)), \(whole(box.height)))")
            }
            if let image {
                // Without a photo the line says why, where the sketch kept the reason.
                let remark = record.hasScreenshot ? ""
                    : record.photoNote.map { " (strokes only: \($0))" } ?? " (strokes only, no screen photo)"
                lines.append("Image: \(folder)/\(image.file)" + remark)
            }
            blocks.append(lines.joined(separator: "\n"))
        }
        if together {
            blocks.append("The pasted picture shows the displays below each other, from the top: "
                + record.images.map { "Display \($0.screen + 1)" }.joined(separator: ", ") + ".")
        }
        return blocks.joined(separator: "\n\n")
    }
}

/// Whether Sketch is on. While it is on, the right mouse button draws and everything else is as it was, so
/// that Vitals and every other app can be used and drawn on (Alexander, 2026-12-26: "man kann nicht mehr
/// vitals öffnen zum zeichnen").
public enum SketchState: String, Equatable, Sendable, CaseIterable {
    /// No window and no work.
    case off
    /// The right mouse button could not be had. Only the bar stands there and says why.
    case blocked
    case on
}

extension SketchText {
    public static let hint = "Drag with the right mouse button to draw, everywhere. With Control+Option: "
        + "Return is Done, Z is Undo, R and B pick the colour, H is off."

    public static let needsRight = "One right is missing. In System & App Protection Override press +, pick "
        + "Vitals Sketch in the Applications folder of your home, and choose Override System Protections."
}

extension LauncherStatus {
    /// The menu's button says whether Sketch is on, as a mark and in words.
    public static func sketch(_ state: SketchState) -> LauncherStatus {
        switch state {
        case .off: LauncherStatus(.off, "off, opens the sketch pad and draws on the screen")
        case .blocked: LauncherStatus(.off, "off, could not take the right mouse button")
        case .on: LauncherStatus(.good, "on, the right mouse button draws")
        }
    }
}
