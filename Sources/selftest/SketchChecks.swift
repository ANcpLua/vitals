import Foundation
import VitalsCore
import VitalsKernel

// Sketch mode draws numbered strokes over the screen and hands them over as a picture and as words. The
// numbers name the marks in the text, so a gap or a reused number would point an agent at the wrong stroke,
// and a Done without a stroke must not overwrite the clipboard with an empty sketch.

func runSketchChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("sketch: \(message)") }
    }
    func point(_ x: Double, _ y: Double) -> SketchPoint { SketchPoint(x: x, y: y) }

    var board = SketchBoard()
    expect(board.isEmpty && board.finish == .cancel && board.countText == "no marks",
           "an empty sketch must finish like Cancel and say \"no marks\", it says \(board.countText)")
    let first = board.add(points: [point(10.4, 20.6), point(110, 40), point(60, 5.2)], screen: 0)
    let second = board.add(points: [point(5, 5)], screen: 1)
    expect(first?.number == 1 && second?.number == 2 && board.count == 2 && board.finish == .save,
           "two strokes must be the marks 1 and 2 and make Done save")
    expect(board.countText == "2 marks", "two marks read \(board.countText)")
    expect(board.add(points: [], screen: 0) == nil && board.count == 2, "a stroke without a point became a mark")
    expect(board.undo()?.number == 2 && board.count == 1 && board.countText == "1 mark", "Undo must take the last stroke away")
    expect(board.add(points: [point(1, 1), point(2, 2)], screen: 0)?.number == 2,
           "after Undo the next stroke must get the number that became free, with no gap")
    expect(board.undo() != nil && board.undo() != nil && board.undo() == nil && board.finish == .cancel,
           "Undo on an empty sketch must do nothing, and the sketch must finish like Cancel again")

    let box = SketchMark(number: 1, screen: 0, points: [point(10.4, 20.6), point(110, 40), point(60, 5.2)]).box
    expect(box.x == 10.4 && box.y == 5.2 && abs(box.width - 99.6) < 0.001 && abs(box.height - 34.8) < 0.001,
           "the box must be the smallest rectangle around all points of the stroke, it is \(box)")

    var components = DateComponents()
    components.year = 2026
    components.month = 12
    components.day = 26
    components.hour = 6
    components.minute = 45
    components.timeZone = TimeZone(identifier: "UTC")
    guard let date = Calendar(identifier: .gregorian).date(from: components), let utc = TimeZone(identifier: "UTC") else {
        fail("sketch: no date for the text")
    }
    let marks = [
        SketchMark(number: 1, screen: 0, points: [point(10.4, 20.6), point(110, 40), point(60, 5.2)]),
        SketchMark(number: 2, screen: 1, points: [point(5, 5)])
    ]
    let screens = [SketchScreen(name: "Built-in", width: 1470, height: 956), SketchScreen(name: "Side", width: 2048, height: 1152)]
    let images = [
        SketchImage(screen: 0, file: "display-1.png", pixelWidth: 2940, pixelHeight: 1912),
        SketchImage(screen: 1, file: "display-2.png", pixelWidth: 2048, pixelHeight: 1152)
    ]
    let strokesOnly = SketchRecord(number: 7, date: date, screens: screens, marks: marks, images: images, hasScreenshot: false)
    let expected = """
        Sketch 7 · 2026-12-26 06:45 · Display 1 (1470×956 points, image 2940×1912 px) · 1 mark
        Numbers are points from the top left corner of the display.
        1 · stroke from (10, 21) to (60, 5), box (10, 5, 100, 35)
        Image: /tmp/sketch/display-1.png (strokes only, no screen photo)

        Sketch 7 · 2026-12-26 06:45 · Display 2 (2048×1152 points, image 2048×1152 px) · 1 mark
        Numbers are points from the top left corner of the display.
        2 · stroke from (5, 5) to (5, 5), box (5, 5, 0, 0)
        Image: /tmp/sketch/display-2.png (strokes only, no screen photo)
        """
    let text = SketchText.text(strokesOnly, folder: "/tmp/sketch", timeZone: utc)
    expect(text == expected, "the text of a sketch on two displays reads\n\(text)")
    expect(SketchText.line(strokesOnly, folder: "/tmp/sketch", timeZone: utc) == "Sketch 7 · 2026-12-26 06:45 · 2 marks · /tmp/sketch",
           "the line of a kept sketch reads \(SketchText.line(strokesOnly, folder: "/tmp/sketch", timeZone: utc))")
    let photographed = SketchRecord(number: 8, date: date, screens: screens, marks: [marks[0]], images: [images[0]], hasScreenshot: true)
    let withPhoto = SketchText.text(photographed, folder: "/tmp/sketch", timeZone: utc)
    expect(withPhoto.hasSuffix("Image: /tmp/sketch/display-1.png") && !withPhoto.contains("Display 2"),
           "a sketch with a screen photo must name the image without a remark, and a display without marks has no block:\n\(withPhoto)")

    // The sentence above the bar, from what `lootpov still --check` answers.
    let answers: [(SketchPhotoAnswer, SketchPhotoAvailability, String)] = [
        (.exit(0), .available, "Draw with the mouse. Done puts the sketch and a screen photo on the clipboard, Esc cancels."),
        (.exit(3), .off(reason: "lootpov is off"),
         "Draw with the mouse. No screen photo: lootpov is off. Done saves the strokes only, Esc cancels."),
        (.exit(5), .off(reason: "macOS does not let lootpov record the screen"),
         "Draw with the mouse. No screen photo: macOS does not let lootpov record the screen. Done saves the strokes only, Esc cancels."),
        (.exit(7), .off(reason: "lootpov did not accept Vitals as the caller"),
         "Draw with the mouse. No screen photo: lootpov did not accept Vitals as the caller. Done saves the strokes only, Esc cancels."),
        (.exit(64), .missing, "Draw with the mouse. Done saves the strokes only for now, Esc cancels."),
        (.missingProgram, .missing, "Draw with the mouse. Done saves the strokes only for now, Esc cancels."),
        (.exit(4), .unsure,
         "Draw with the mouse. A screen photo may not be possible right now. Done saves at least the strokes, Esc cancels."),
        (.exit(69), .unsure,
         "Draw with the mouse. A screen photo may not be possible right now. Done saves at least the strokes, Esc cancels."),
        (.timedOut, .unsure,
         "Draw with the mouse. A screen photo may not be possible right now. Done saves at least the strokes, Esc cancels.")
    ]
    for (answer, availability, sentence) in answers {
        expect(SketchPhotoAvailability(answer) == availability && SketchText.hint(availability) == sentence,
               "the answer \(answer) reads \(SketchPhotoAvailability(answer)): \(SketchText.hint(SketchPhotoAvailability(answer)))")
    }
    expect(SketchText.hint(.unknown) == "Draw with the mouse. Esc cancels.", "before the answer the sentence must promise nothing about a photo")
    expect(SketchPhotoAvailability.available.triesPhoto && SketchPhotoAvailability.unsure.triesPhoto
        && SketchPhotoAvailability.unknown.triesPhoto && !SketchPhotoAvailability.missing.triesPhoto
        && !SketchPhotoAvailability.off(reason: "lootpov is off").triesPhoto,
           "Done must ask for a photo unless the answer was a plain no")
    expect(SketchText.confirmation(hasScreenshot: true, reason: "") == "Sketch and screen photo are on the clipboard."
        && SketchText.confirmation(hasScreenshot: false, reason: SketchPhotoAnswer.timedOut.failure)
            == "Sketch is on the clipboard (strokes only: lootpov took too long)."
        && SketchText.confirmation(hasScreenshot: false, reason: SketchPhotoAnswer.exit(7).failure)
            == "Sketch is on the clipboard (strokes only: lootpov did not accept Vitals as the caller)."
        && SketchText.confirmation(hasScreenshot: false, reason: SketchPhotoAvailability.missing.reasonWithoutPhoto)
            == "Sketch is on the clipboard (strokes only: no screen photo yet).",
           "the line after Done must say whether a screen photo is there, and why not")
    expect(LauncherStatus.sketch.tone == .neutral && LauncherStatus.sketch.badge == nil, "the closed sketch mode marks its button")

    // One folder for each sketch, with numbers that go on after a restart.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-sketch-selftest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SketchStore(directory: directory)
    expect(store.nextNumber() == 1 && store.records().isEmpty, "an empty store must start at sketch 1")
    do {
        let kept = SketchRecord(number: store.nextNumber(), date: date, screens: screens, marks: marks, images: [images[0]], hasScreenshot: false)
        let folder = try store.save(kept, pictures: ["display-1.png": Data([0x89, 0x50, 0x4E, 0x47])])
        expect(folder.lastPathComponent == "sketch-0001"
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent("sketch.json").path)
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent("display-1.png").path),
               "a saved sketch must be a folder with sketch.json and its picture")
        let read = store.records()
        expect(read.count == 1 && read[0].record == kept && store.nextNumber() == 2,
               "a saved sketch must read back as it was written, and the next one is sketch 2")
        try FileManager.default.removeItem(at: folder)
        expect(store.records().isEmpty && store.nextNumber() == 2,
               "the number of a deleted sketch must stay free, or an old text would point at a newer picture")
    } catch {
        fail("sketch: the store could not save: \(error)")
    }
    print("ok    sketch: numbers without gaps, Undo, empty is Cancel, text in points, photo sentences, one folder each")
}
