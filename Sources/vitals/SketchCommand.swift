import Foundation
import VitalsCore
import VitalsKernel

/// `vitals sketch`: the sketches that Sketch mode kept, for an agent that was not handed the clipboard.
/// It reads the folders once, prints and ends.
enum SketchCommand {
    private static let help = """
    Usage: vitals sketch            the kept sketches, one line each, oldest first
           vitals sketch show [N]   the text of sketch N, or of the newest one

    A sketch is drawn in Sketch mode, behind the Sketch button of the Vitals menu. Done keeps it in a
    folder of its own: sketch.json and a PNG for each display with marks. `show` prints what Done put
    on the clipboard beside the picture: each mark by its number, with its start, its end and its box
    in points from the top left corner of the display, and the path of the image.
    """

    static func run(_ arguments: [String]) throws {
        switch arguments.first {
        case "--help", "-h", "help":
            Printer.out(help)
        case nil:
            let kept = SketchStore().records()
            guard !kept.isEmpty else {
                Printer.out("No sketches yet. The Sketch button in the Vitals menu starts one.")
                return
            }
            for sketch in kept {
                Printer.out(SketchText.line(sketch.record, folder: sketch.folder.path))
            }
        case "show":
            let kept = SketchStore().records()
            let number = arguments.dropFirst().first
            let wanted = number.flatMap { Int($0) }
            if number != nil, wanted == nil {
                throw CommandError.failure("vitals sketch show takes the number of a sketch.")
            }
            let sketch = wanted == nil ? kept.last : kept.last { $0.record.number == wanted }
            guard let sketch else {
                throw CommandError.failure(wanted.map { "There is no sketch \($0)." } ?? "No sketches yet.")
            }
            Printer.out(SketchText.text(sketch.record, folder: sketch.folder.path))
        default:
            throw CommandError.failure(help)
        }
    }
}
