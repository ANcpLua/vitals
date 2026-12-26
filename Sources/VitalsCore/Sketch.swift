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

/// One stroke of a sketch. Its number is drawn at its start and names it in the text.
public struct SketchMark: Equatable, Sendable, Codable {
    public let number: Int
    /// Which of the sketch's displays it was drawn on.
    public let screen: Int
    public let points: [SketchPoint]

    public init(number: Int, screen: Int, points: [SketchPoint]) {
        self.number = number
        self.screen = screen
        self.points = points
    }

    public var start: SketchPoint { points.first ?? SketchPoint(x: 0, y: 0) }
    public var end: SketchPoint { points.last ?? start }

    /// The smallest rectangle around the stroke.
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

    /// A dot has its number beside it, a little above. A stroke has it at the first of a short, fixed list
    /// of places that is clear of the stroke's line and of its end: beside the start, around the start, then
    /// outside the stroke's box. Where none is clear, the one with the most room. Always inside the display,
    /// and always the same for the same points. `textWidth` is the width of the number as it is drawn.
    public static func rect(points: [SketchPoint], textWidth: Double, displayWidth: Double, displayHeight: Double) -> SketchRect {
        let width = max(22, textWidth + 12)
        func placed(_ centerX: Double, _ centerY: Double) -> SketchRect {
            SketchRect(x: min(max(centerX - width / 2, 2), displayWidth - width - 2),
                       y: min(max(centerY - height / 2, 2), displayHeight - height - 2), width: width, height: height)
        }
        guard let start = points.first, let end = points.last else { return placed(0, 0) }
        let beside = placed(start.x + 8 + width / 2, start.y - 6 - height / 2)
        guard points.contains(where: { hypot($0.x - start.x, $0.y - start.y) > SketchStroke.tremor }) else { return beside }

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
        var best = beside
        var most = room(beside)
        for candidate in candidates {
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

/// Whether what the mouse did between down and up is a stroke.
public enum SketchStroke {
    /// A press that never leaves its place by more than this many points is a click, so that a trembling
    /// hand draws nothing.
    public static let tremor = 3.0

    /// A click on a free spot is a dot with a number. A click on a number is nothing: a white pill with a 1
    /// must not get a dot and a 2 of its own (Alexander, 2026-12-26). A press on a number that is dragged
    /// away is a stroke like any other, from where it was pressed.
    public static func counts(_ points: [SketchPoint], pills: [SketchRect]) -> Bool {
        guard let start = points.first else { return false }
        if points.contains(where: { hypot($0.x - start.x, $0.y - start.y) > tremor }) { return true }
        return !pills.contains { $0.contains(start) }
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
    public enum Finish: Equatable, Sendable {
        /// Nothing was drawn: nothing is kept and the clipboard stays as it is.
        case cancel
        case save
    }

    public private(set) var marks: [SketchMark] = []

    public init() {}

    public var isEmpty: Bool { marks.isEmpty }
    public var count: Int { marks.count }

    /// The next number is one more than the last mark's, so a stroke that was taken back leaves no gap.
    /// A stroke without a point is no mark.
    @discardableResult
    public mutating func add(points: [SketchPoint], screen: Int) -> SketchMark? {
        guard !points.isEmpty else { return nil }
        let mark = SketchMark(number: (marks.last?.number ?? 0) + 1, screen: screen, points: points)
        marks.append(mark)
        return mark
    }

    /// Takes the last stroke away.
    @discardableResult
    public mutating func undo() -> SketchMark? {
        marks.popLast()
    }

    /// Done without a stroke does what Cancel does.
    public var finish: Finish { isEmpty ? .cancel : .save }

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
/// Vitals is signed ad hoc and would lose such a right with every install, so it never records by itself.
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

/// Whether Done will have a photo of the display under the strokes. The mode asks once when it opens,
/// never while it is open.
public enum SketchPhotoAvailability: Equatable, Sendable {
    /// Not answered yet.
    case unknown
    case available
    /// A plain no, in words that finish "No screen photo: ".
    case off(reason: String)
    /// No program that could take one, or one that does not know the command yet.
    case missing
    /// It may or may not work at the moment Done is pressed.
    case unsure

    /// From the exit code of `lootpov still --check`.
    public init(_ answer: SketchPhotoAnswer) {
        switch answer {
        case .exit(0): self = .available
        case .exit(3): self = .off(reason: "lootpov is off")
        case .exit(5): self = .off(reason: "macOS does not let lootpov record the screen")
        // lootpov gives a picture to the installed Vitals only, which it knows by its place in the process tree.
        case .exit(7): self = .off(reason: "lootpov did not accept Vitals as the caller")
        case .exit(64), .missingProgram: self = .missing
        default: self = .unsure
        }
    }

    /// Done asks for a photo unless the answer was a plain no.
    public var triesPhoto: Bool {
        switch self {
        case .available, .unsure, .unknown: true
        case .off, .missing: false
        }
    }

    /// Why Done kept the strokes alone without asking for a photo.
    public var reasonWithoutPhoto: String {
        switch self {
        case .off(let reason): reason
        default: "no screen photo yet"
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

    /// The sentence above the bar. It says before the first stroke whether Done will have a photo of the
    /// display under the strokes.
    public static func hint(_ photo: SketchPhotoAvailability) -> String {
        switch photo {
        case .unknown: "Draw with the mouse. Esc cancels."
        case .available: "Draw with the mouse. Done puts the sketch and a screen photo on the clipboard, Esc cancels."
        case .off(let reason): "Draw with the mouse. No screen photo: \(reason). Done saves the strokes only, Esc cancels."
        case .missing: "Draw with the mouse. Done saves the strokes only for now, Esc cancels."
        case .unsure: "Draw with the mouse. A screen photo may not be possible right now. Done saves at least the strokes, Esc cancels."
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
    /// for each mark and the path of the picture.
    public static func text(_ record: SketchRecord, folder: String, timeZone: TimeZone = .current) -> String {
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
                lines.append("\(mark.number) · stroke from (\(whole(mark.start.x)), \(whole(mark.start.y))) to "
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
        return blocks.joined(separator: "\n\n")
    }
}

extension LauncherStatus {
    /// The sketch mode has no state while it is closed. With the button's name the words read
    /// "Sketch, draw on the screen".
    public static var sketch: LauncherStatus {
        LauncherStatus(.neutral, "draw on the screen")
    }
}
