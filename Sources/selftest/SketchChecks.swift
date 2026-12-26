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

    // Where a number stands. A dot has it beside it; a stroke has it clear of its own line and of its end,
    // so that it never comes up where the pointer just was.
    /// The least distance between a rectangle and a point.
    func gap(_ rect: SketchRect, _ place: SketchPoint) -> Double {
        let dx = max(rect.x - place.x, 0, place.x - (rect.x + rect.width))
        let dy = max(rect.y - place.y, 0, place.y - (rect.y + rect.height))
        return hypot(dx, dy)
    }
    /// The least distance between a rectangle and a line through points, measured along the line.
    func gapToLine(_ rect: SketchRect, _ line: [SketchPoint]) -> Double {
        var least = Double.infinity
        for (from, to) in zip(line, line.dropFirst()) {
            let steps = max(1, Int(hypot(to.x - from.x, to.y - from.y)))
            for step in 0...steps {
                let along = Double(step) / Double(steps)
                least = min(least, gap(rect, point(from.x + (to.x - from.x) * along, from.y + (to.y - from.y) * along)))
            }
        }
        return least
    }
    func number(of line: [SketchPoint], width: Double = 1470, height: Double = 956) -> SketchRect {
        SketchPill.rect(points: line, textWidth: 8, displayWidth: width, displayHeight: height)
    }
    func expectClear(_ line: [SketchPoint], _ what: String) {
        let place = number(of: line)
        expect(gapToLine(place, line) >= SketchPill.clearance - 0.01 && gap(place, line[line.count - 1]) >= SketchPill.clearanceToEnd - 0.01,
               "\(what): the number stands at \(place), \(gapToLine(place, line)) points from its own line and "
                   + "\(gap(place, line[line.count - 1])) from its end")
        expect(place.x >= 2 && place.y >= 2 && place.x + place.width <= 1470 - 2 && place.y + place.height <= 956 - 2,
               "\(what): the number at \(place) left the display")
        expect(place == number(of: line), "\(what): the same points gave two places")
    }
    let pill = number(of: [point(100, 100)])
    expect(pill == SketchRect(x: 108, y: 74, width: 22, height: 20), "the number of a dot at (100, 100) stands at \(pill)")
    let corner = SketchPill.rect(points: [point(1465, 4)], textWidth: 30, displayWidth: 1470, displayHeight: 956)
    expect(corner == SketchRect(x: 1426, y: 2, width: 42, height: 20), "a number at the display's corner must stay inside it, it stands at \(corner)")
    // A shape whose end comes back near its start, as a 3 drawn the wrong way round: not in the gap between them.
    let hook = [point(300, 300), point(360, 300), point(380, 330), point(360, 360), point(300, 345), point(300, 330)]
    expectClear(hook, "a hook that ends near its start")
    expect(gap(number(of: hook), point(300, 315)) >= SketchPill.clearance, "the number stands in the gap between the hook's start and its end")
    let circle = (0...34).map { step -> SketchPoint in
        let angle = Double(step) * 10 * Double.pi / 180
        return point(600 + 60 * cos(angle), 400 + 60 * sin(angle))
    }
    expectClear(circle, "a circle that is almost closed")
    expectClear([point(6, 6), point(200, 6)], "a stroke along the display's edge")
    expectClear([point(300, 300), point(360, 300), point(360, 340), point(310, 310)], "a stroke that curls back to its start")
    expectClear([point(300, 300), point(340, 260)], "a stroke that leaves towards the place beside its start")

    // A click on a number is nothing, a click beside it is a dot, and a press on a number that is dragged away is a stroke.
    let onPill = point(118, 84)
    for _ in 0..<15 {
        expect(!SketchStroke.counts([onPill, onPill], pills: [pill]), "a click on a number became a mark")
    }
    expect(!SketchStroke.counts([onPill, point(120, 85.5), point(117, 83), onPill], pills: [pill]),
           "a trembling press on a number became a mark")
    expect(SketchStroke.counts([onPill, point(119, 85), point(140, 120)], pills: [pill]),
           "a press on a number that is dragged away must be a stroke")
    expect(SketchStroke.counts([point(300, 300), point(200, 150), onPill], pills: [pill]),
           "a stroke that begins elsewhere and ends on a number must be a stroke")
    expect(SketchStroke.counts([point(300, 300), point(300, 300)], pills: [pill]), "a click on a free spot must be a dot with a number")
    expect(!SketchStroke.counts([], pills: [pill]) && SketchStroke.counts([point(300, 300)], pills: []),
           "nothing is no stroke, and a single point on a free spot is a dot")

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
        SketchMark(number: 2, screen: 1, points: [point(5, 5)], color: .red)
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
        1 · pink · stroke from (10, 21) to (60, 5), box (10, 5, 100, 35)
        Image: /tmp/sketch/display-1.png (strokes only, no screen photo)

        Sketch 7 · 2026-12-26 06:45 · Display 2 (2048×1152 points, image 2048×1152 px) · 1 mark
        Numbers are points from the top left corner of the display.
        2 · red · stroke from (5, 5) to (5, 5), box (5, 5, 0, 0)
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

    // Without a photo the last line says why, where the sketch kept the reason. One kept before has none.
    let noted = SketchRecord(number: 9, date: date, screens: screens, marks: [marks[0]], images: [images[0]], hasScreenshot: false,
                             photoNote: SketchPhotoAnswer.exit(3).failure)
    expect(SketchText.text(noted, folder: "/tmp/sketch", timeZone: utc).hasSuffix("Image: /tmp/sketch/display-1.png (strokes only: lootpov is off)"),
           "a sketch without a photo must say why:\n\(SketchText.text(noted, folder: "/tmp/sketch", timeZone: utc))")
    let old = #"{"number":3,"date":"2026-12-26T06:45:00Z","screens":[{"name":"Built-in","width":1470,"height":956}],"marks":[{"number":1,"screen":0,"points":[{"x":1,"y":2}]}],"images":[{"screen":0,"file":"display-1.png","pixelWidth":2940,"pixelHeight":1912}],"hasScreenshot":false}"#
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let before = try? decoder.decode(SketchRecord.self, from: Data(old.utf8)) else { fail("sketch: a sketch.json without photoNote no longer reads") }
    expect(before.photoNote == nil && SketchText.text(before, folder: "/tmp/sketch", timeZone: utc).hasSuffix("(strokes only, no screen photo)"),
           "a sketch kept without a reason must read as before")
    expect(before.marks.first?.color == .purple && SketchText.text(before, folder: "/tmp/sketch", timeZone: utc).contains("1 · purple · stroke from"),
           "a mark kept before there were colours must read as purple")

    // The one pen: pink first, Shift+R twice is red, Shift+B is blue, from whatever colour it had.
    var pen = SketchPen()
    expect(pen.color == .pink, "a sketch must start with pink")
    func after(_ keys: [SketchPen.Key], from start: SketchColor) -> SketchColor {
        var pen = SketchPen()
        while pen.color != start { pen.buttonPressed() }
        for key in keys { pen.press(key, isRepeat: false) }
        return pen.color
    }
    for start in SketchColor.choices {
        expect(after([.r], from: start) == .pink && after([.r, .r], from: start) == .red && after([.r, .r, .r], from: start) == .pink,
               "from \(start.rawValue), Shift+R must be pink, twice red and three times pink again")
        expect(after([.b], from: start) == .blue && after([.r, .b, .r], from: start) == .pink,
               "from \(start.rawValue), Shift+B must be blue, and a Shift+R after it starts at pink")
    }
    pen.press(.r, isRepeat: false)
    pen.press(.r, isRepeat: true)
    expect(pen.color == .pink, "a key that repeats because it is held counted as a second press")
    pen.press(.r, isRepeat: false)
    expect(pen.color == .red, "the second press after a held key must still make red")
    pen.strokeDrawn()
    pen.press(.r, isRepeat: false)
    expect(pen.color == .pink, "after a stroke in red, Shift+R must be pink")
    pen.buttonPressed()
    pen.press(.r, isRepeat: false)
    expect(pen.color == .pink, "after a click on the button, Shift+R must start at pink")
    pen.buttonPressed()
    pen.buttonPressed()
    pen.buttonPressed()
    expect(pen.color == .pink && SketchColor.pink.next == .red && SketchColor.red.next == .blue && SketchColor.blue.next == .pink,
           "the button must go through pink, red and blue")
    // The keys of a picture, read from the key without Control, Option and Command.
    func key(_ character: String, shift: Bool = false, control: Bool = false, option: Bool = false, command: Bool = false) -> SketchKey? {
        SketchKey.of(character, shift: shift, control: control, option: option, command: command)
    }
    expect(key("R", shift: true) == .pen(.r) && key("b", shift: true) == .pen(.b) && key("r") == nil
        && key("r", shift: true, command: true) == nil && key("r", shift: true, control: true) == nil && key("s", shift: true) == nil,
           "only Shift+R and Shift+B are colour keys")
    expect(key("h", control: true, option: true) == .bar && key("H", control: true, option: true) == .bar,
           "Control+Option+H must hide and show the bar")
    expect(key("h", shift: true) == nil && key("h") == nil && key("h", control: true) == nil && key("h", option: true) == nil
        && key("h", shift: true, control: true, option: true) == nil && key("h", control: true, option: true, command: true) == nil,
           "Shift+H, H alone and H with one or with more modifiers must be nothing")
    expect(key("z", command: true) == .undo && key("z") == nil && key("z", shift: true, command: true) == nil && key("z", control: true) == nil,
           "only Command+Z is Undo")
    expect(key("\r") == .done && key("\u{3}") == .done && key("\u{1b}") == .cancel && key("\r", shift: true) == nil
        && key("\r", command: true) == nil && key("\u{1b}", option: true) == nil && key("\t") == nil && key(" ") == nil && key("") == nil,
           "Return and Enter are Done and Esc is Cancel, and Tab and Space stay what they were")

    // The bar can be hidden while Sketch is on: it holds from picture to picture, and Off brings it back.
    var bar = SketchBarSwitch()
    expect(!bar.hidden, "the bar must be there when Sketch is switched on")
    bar.press(isRepeat: false)
    bar.press(isRepeat: true)
    expect(bar.hidden, "a key that repeats because it is held brought the bar back at once")
    for state in [SketchState.ready, .drawing, .ready, .drawing] { bar.moved(to: state) }
    expect(bar.hidden, "the bar must stay hidden for the next pictures")
    bar.press(isRepeat: false)
    expect(!bar.hidden, "the second press must bring the bar back")
    bar.press(isRepeat: false)
    bar.moved(to: .off)
    expect(!bar.hidden && SketchBarSwitch() == bar, "Off must bring a hidden bar back, as a restart does")
    expect(SketchText.ready(barHidden: false) == "Sketch is on. Draw starts a picture, Off ends Sketch."
        && SketchText.ready(barHidden: true) == "Sketch is on. Draw starts a picture, Off ends Sketch. The bar is hidden while you draw: Control+Option+H shows it."
        && SketchText.ready("Sketch and screen photo are on the clipboard.", barHidden: true)
            == "Sketch and screen photo are on the clipboard. The bar is hidden while you draw: Control+Option+H shows it."
        && SketchText.ready("Sketch and screen photo are on the clipboard.", barHidden: false) == "Sketch and screen photo are on the clipboard.",
           "the small bar must name the way back while the bar is hidden, and only then")
    expect(SketchText.keys.contains("Control+Option+H") && SketchText.keys.contains("Command+Z") && SketchText.keys.contains("Return")
        && SketchText.keys.contains("Esc") && !SketchText.keys.contains("Shift+H"),
           "the surface's help must name the keys of a picture")
    var coloured = SketchBoard()
    expect(coloured.add(points: [point(1, 1)], screen: 0, color: .blue)?.color == .blue, "a stroke lost the pen's colour")

    // Each colour can be told from white and from the dark ground of a picture without a photo.
    let white = (red: 1.0, green: 1.0, blue: 1.0)
    var contrasts: [String] = []
    for color in SketchColor.choices {
        let onWhite = SketchColor.contrast(color.components, white), onGround = SketchColor.contrast(color.components, SketchColor.ground)
        contrasts.append("\(color.rawValue) \(String(format: "%.2f", onWhite)) on white and \(String(format: "%.2f", onGround)) on the dark ground")
        expect(onWhite >= 3 && onGround >= 3, "\(color.rawValue) reaches \(onWhite) to 1 on white and \(onGround) to 1 on the dark ground, under 3")
    }
    let pink = SketchColor.pink.components, red = SketchColor.red.components
    let apart = (abs(pink.red - red.red) + abs(pink.green - red.green) + abs(pink.blue - red.blue)) * 255
    expect(apart >= 80, "pink and red differ by \(apart) of 765 steps only, they must be easy to tell apart")
    expect(SketchColor.pink.word == "Pink" && SketchColor.red.word == "Red" && SketchColor.blue.word == "Blue", "the button's words changed")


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
        // Every sentence ends with the key that hides the bar. At 158 characters the longest still takes
        // two lines of the bar (measured with the bar's font and width, 2026-12-26).
        let whole = SketchText.hint(availability)
        expect(SketchPhotoAvailability(answer) == availability && whole == sentence + " Control+Option+H hides this bar." && whole.count <= 160,
               "the answer \(answer) reads \(SketchPhotoAvailability(answer)) in \(whole.count) characters: \(whole)")
    }
    expect(SketchText.hint(.unknown) == "Draw with the mouse. Esc cancels. Control+Option+H hides this bar.",
           "before the answer the sentence must promise nothing about a photo")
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
    // Sketch stays on between pictures: off, ready or drawing, and what each control does in each.
    typealias State = SketchState
    let steps: [(State, State.Event, State)] = [
        (.off, .menu, .drawing), (.off, .draw, .off), (.off, .done, .off), (.off, .cancel, .off), (.off, .off, .off),
        (.drawing, .done, .ready), (.drawing, .cancel, .ready), (.drawing, .menu, .off), (.drawing, .off, .off), (.drawing, .draw, .drawing),
        (.ready, .draw, .drawing), (.ready, .menu, .off), (.ready, .off, .off), (.ready, .done, .ready), (.ready, .cancel, .ready)
    ]
    expect(steps.count == State.allCases.count * State.Event.allCases.count, "a state or a control of Sketch has no step in this check")
    for (from, event, to) in steps {
        expect(from.after(event) == to, "Sketch \(from.rawValue) and \(event) gives \(from.after(event).rawValue), not \(to.rawValue)")
    }
    var three = State.off
    var presses = 0
    for event in [State.Event.menu, .done, .draw, .done, .draw, .done, .off] {
        three = three.after(event)
        presses += 1
    }
    expect(three == .off && presses == 7, "three pictures must take one press on the menu, three on Done, two on Draw and one on Off")
    expect(State.drawing.discards(.cancel) && State.drawing.discards(.menu) && State.drawing.discards(.off)
        && !State.drawing.discards(.done) && !State.ready.discards(.off) && !State.off.discards(.menu),
           "only a picture that is being drawn can be thrown away, and Done never does")
    expect(LauncherStatus.sketch(.off).tone == .off && LauncherStatus.sketch(.off).text.hasPrefix("off")
        && LauncherStatus.sketch(.ready).tone == .good && LauncherStatus.sketch(.drawing).text.hasPrefix("on")
        && LauncherStatus.sketch(.ready).badge != nil && LauncherStatus.sketch(.off).badge != nil,
           "the menu's button must say on or off, as a mark and in words")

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
    print("ok    sketch: numbers without gaps, Undo, empty is Cancel, a click on a number is nothing, a number clear of its stroke, "
        + "the keys of a picture, a bar that hides until Off, on and off, text in points with colour and photo reason, photo sentences, "
        + "one folder each")
    print("ok    sketch colours: " + contrasts.joined(separator: "; ") + "; pink and red \(Int(apart)) steps apart")
}
