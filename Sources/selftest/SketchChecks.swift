import CoreGraphics
import Foundation
import ImageIO
import VitalsCore
import VitalsKernel

// Sketch mode draws numbered strokes over the screen and hands them over as a picture and as words. The
// numbers name the marks in the text, so a gap or a reused number would point an agent at the wrong stroke.

func runSketchChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("sketch: \(message)") }
    }
    func point(_ x: Double, _ y: Double) -> SketchPoint { SketchPoint(x: x, y: y) }

    var board = SketchBoard()
    expect(board.isEmpty && board.countText == "no marks",
           "an empty sketch must say \"no marks\", it says \(board.countText)")
    let first = board.add(points: [point(10.4, 20.6), point(110, 40), point(60, 5.2)], screen: 0)
    let second = board.add(points: [point(5, 5)], screen: 1)
    expect(first?.number == 1 && second?.number == 2 && board.count == 2 && !board.isEmpty,
           "two strokes must be the marks 1 and 2")
    expect(board.countText == "2 marks", "two marks read \(board.countText)")
    expect(board.add(points: [], screen: 0) == nil && board.count == 2, "a stroke without a point became a mark")
    expect(board.undo()?.number == 2 && board.count == 1 && board.countText == "1 mark", "Undo must take the last stroke away")
    expect(board.add(points: [point(1, 1), point(2, 2)], screen: 0)?.number == 2,
           "after Undo the next stroke must get the number that became free, with no gap")
    expect(board.undo() != nil && board.undo() != nil && board.undo() == nil && board.isEmpty,
           "Undo on an empty sketch must do nothing")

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
    let pasted = SketchText.text(strokesOnly, folder: "/tmp/sketch", together: true, timeZone: utc)
    expect(pasted == expected + "\n\nThe pasted picture shows the displays below each other, from the top: Display 1, Display 2.",
           "the text beside one picture of two displays must say which is where:\n\(pasted)")
    checkStackedPicture()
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

    // The one pen: pink first, R twice is red, B is blue, from whatever colour it had.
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
               "from \(start.rawValue), R must be pink, twice red and three times pink again")
        expect(after([.b], from: start) == .blue && after([.r, .b, .r], from: start) == .pink,
               "from \(start.rawValue), B must be blue, and a R after it starts at pink")
    }
    pen.press(.r, isRepeat: false)
    pen.press(.r, isRepeat: true)
    expect(pen.color == .pink, "a key that repeats because it is held counted as a second press")
    pen.press(.r, isRepeat: false)
    expect(pen.color == .red, "the second press after a held key must still make red")
    pen.strokeDrawn()
    pen.press(.r, isRepeat: false)
    expect(pen.color == .pink, "after a stroke in red, R must be pink")
    pen.buttonPressed()
    pen.press(.r, isRepeat: false)
    expect(pen.color == .pink, "after a click on the button, R must start at pink")
    pen.buttonPressed()
    pen.buttonPressed()
    pen.buttonPressed()
    expect(pen.color == .pink && SketchColor.pink.next == .red && SketchColor.red.next == .blue && SketchColor.blue.next == .pink,
           "the button must go through pink, red and blue")
    expect(Set(SketchKey.places.map(\.code)).count == SketchKey.places.count && !SketchKey.places.contains { [4, 53, 48, 49].contains($0.code) },
           "a key of Sketch has two meanings, or took H, Escape, Tab or Space")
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


    expect(SketchText.confirmation(hasScreenshot: true, reason: "") == "Sketch and screen photo are on the clipboard."
        && SketchText.confirmation(hasScreenshot: false, reason: SketchPhotoAnswer.timedOut.failure)
            == "Sketch is on the clipboard (strokes only: lootpov took too long)."
        && SketchText.confirmation(hasScreenshot: false, reason: SketchPhotoAnswer.exit(7).failure)
            == "Sketch is on the clipboard (strokes only: lootpov did not accept Vitals as the caller)."
        && SketchText.confirmation(hasScreenshot: false, reason: SketchPhotoAnswer.missingProgram.failure)
            == "Sketch is on the clipboard (strokes only: no screen photo yet).",
           "the line after Done must say whether a screen photo is there, and why not")
    expect(LauncherStatus.sketch(.off).tone == .off && LauncherStatus.sketch(.off).text.hasPrefix("off")
        && LauncherStatus.sketch(.blocked).tone == .off && LauncherStatus.sketch(.on).tone == .good && LauncherStatus.sketch(.on).text.hasPrefix("on")
        && LauncherStatus.sketch(.on).badge != nil && LauncherStatus.sketch(.off).badge != nil,
           "the menu's button must say on or off, as a mark and in words")

    // Strokes that belong together are one mark. Letters lie close and follow at once; buttons that are struck
    // out one by one are as quick, but further apart.
    var quick = SketchBoard()
    var clock = 100.0
    @discardableResult
    func draw(_ points: [SketchPoint], after wait: Double = 0.4, color: SketchColor = .red) -> Int? {
        clock += wait
        defer { clock += 0.3 }
        return quick.add(points: points, screen: 0, color: color, began: clock, ended: clock + 0.3)?.number
    }
    for letter in 0..<4 {
        let x = 100 + Double(letter) * 40
        draw([point(x, 100), point(x + 30, 100), point(x + 30, 140), point(x, 140)])
    }
    expect(quick.count == 1 && quick.marks[0].strokes.count == 4 && quick.marks[0].box.width == 150, "a word of four letters must be one mark, it is \(quick.count)")
    for row in 0..<2 {
        for column in 0..<3 {
            let x = 600 + Double(column) * 68, y = 110 + Double(row) * 76
            draw([point(x, y), point(x + 28, y + 24), point(x + 4, y + 20)])
        }
    }
    expect(quick.marks.map(\.number) == Array(1...7), "six buttons struck out one by one must keep six numbers, the marks are \(quick.marks.map(\.number))")
    draw([point(300, 400), point(500, 400)])
    draw([point(480, 385), point(500, 400), point(480, 415)])
    expect(quick.count == 8 && quick.marks[7].strokes.count == 2, "an arrow and its head must be one mark")
    expect(SketchText.text(SketchRecord(number: 1, date: date, screens: screens, marks: [quick.marks[7]], images: [], hasScreenshot: false),
                           folder: "/tmp/sketch", timeZone: utc).contains("8 · red · 2 strokes from (300, 400) to (480, 415), box (300, 385, 200, 30)"),
           "the text must say how many strokes a mark has")
    if let data = try? JSONEncoder().encode(quick.marks[7]) {
        expect((try? JSONDecoder().decode(SketchMark.self, from: data)) == quick.marks[7], "a mark of two strokes must read back as it was written")
    }
    quick.undo()
    expect(quick.count == 8 && quick.marks[7].breaks.isEmpty && quick.marks[7].end == point(500, 400), "Undo must take the head alone")
    quick.undo()
    expect(quick.count == 7, "Undo must take the mark with its last stroke")
    draw([point(300, 400), point(500, 400)])
    draw([point(480, 385), point(500, 400)], after: 2)
    draw([point(480, 415), point(500, 400)], color: .blue)
    expect(quick.count == 10, "a stroke after a pause and one in another colour must be marks of their own")
    var numbers: [SketchRect] = []
    for shift in 0..<5 {
        let x = 200 + Double(shift) * 6
        let place = SketchPill.rect(points: [point(x, 300), point(x + 40, 340)], textWidth: 8, displayWidth: 1470, displayHeight: 956, others: numbers)
        expect(!numbers.contains { abs($0.x - place.x) < 22 && abs($0.y - place.y) < 20 }, "number \(shift + 1) stands on another one")
        numbers.append(place)
    }

    // The pad: a shape is taken by its lines, moved, turned by its end and scaled in any step.
    var pad = SketchPad()
    pad.add(.arrow, width: 600, height: 400)
    expect(pad.selected == 0 && pad.items[0].start == point(240, 240) && pad.items[0].end == point(360, 160),
           "a new arrow must stand in the middle and be selected, it goes from \(pad.items[0].start) to \(pad.items[0].end)")
    expect(!pad.press(point(100, 100), draws: false) && pad.selected == nil, "the left button on empty paper must leave the window to be moved")
    expect(pad.press(point(300, 200), draws: true) && pad.selected == 0, "a press on its line must take the arrow")
    pad.drag(to: point(310, 220))
    pad.drag(to: point(320, 190))
    pad.release()
    pad.drag(to: point(0, 0))
    expect(pad.items[0].start == point(260, 230) && pad.items.count == 1, "a drag must move the arrow until the button is let go")
    expect(pad.press(pad.items[0].end, draws: true), "a press on the end of the selected shape must take its handle")
    pad.drag(to: point(260, 130))
    pad.drag(to: point(262, 228))
    pad.release()
    expect(pad.items[0].start == point(260, 230) && pad.items[0].end == point(260, 130), "the handle must turn the arrow and never make it too small")
    pad.scale(by: 250)
    expect(abs(pad.items[0].length - 25_000) < 0.01, "there must be no largest size, the arrow is \(pad.items[0].length) long")
    pad.scale(by: 0.004)
    expect(abs(pad.items[0].length - 100) < 0.01 && abs(pad.items[0].start.y - 230) < 0.01, "scaling back must give the same arrow")
    pad.scale(by: 0.000_1)
    expect(abs(pad.items[0].length - SketchPad.smallest) < 0.01, "a shape must stay large enough to be taken again")
    pad.scale(by: 0)
    pad.add(.rightAngle, width: 600, height: 400)
    let angle = pad.items[1].lines[0]
    let across = (angle[0].x - angle[1].x) * (angle[2].x - angle[1].x) + (angle[0].y - angle[1].y) * (angle[2].y - angle[1].y)
    expect(angle.count == 3 && abs(across) < 0.001 && angle[2].y < angle[1].y, "a right angle must be one, and open upwards")
    expect(pad.press(point(40, 40), draws: true) && pad.items.count == 2, "a press alone must draw nothing")
    pad.drag(to: point(42, 41))
    expect(pad.items.count == 2, "a trembling hand must draw nothing")
    pad.drag(to: point(60, 40))
    pad.drag(to: point(80, 50))
    pad.release()
    expect(pad.items.count == 3 && pad.items[2].points == [point(40, 40), point(60, 40), point(80, 50)] && pad.shape(at: point(60, 40)) == nil,
           "a drag on empty paper must draw a stroke, and others can be drawn over it")
    expect(pad.text(width: 600, height: 400).hasSuffix("\n3 · pink · stroke from (40, 40) to (80, 50)"), "the words of the pad read\n\(pad.text(width: 600, height: 400))")
    expect(pad.items.map(\.color) == [.orange, .orange, .pink] && pad.words(1).hasPrefix("2 · orange · right angle"),
           "shapes must be orange and strokes pink, on the paper and in words")
    pad.select(1)
    pad.remove()
    expect(pad.items.map(\.kind) == [.arrow, .stroke] && pad.selected == nil, "Remove must take the selected shape")
    pad.remove()
    expect(pad.items.map(\.kind) == [.arrow], "Remove without a selection must take what came last")
    pad.clear()
    pad.remove()
    expect(pad.items.isEmpty, "Clear must empty the paper")
    print("ok    sketch pad: arrow and right angle, moved, turned, scaled without a largest size, removed, strokes beside them")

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
    print("ok    sketch: numbers without gaps, one for a word and one for each of six buttons, Undo, a number clear of its stroke, "
        + "keys with one meaning each, text in points with colour and photo reason, one folder each")
    print("ok    sketch colours: " + contrasts.joined(separator: "; ") + "; pink and red \(Int(apart)) steps apart")
}

/// Two invented pictures of different size and colour, one display each: both must be in the one that is pasted.
private func checkStackedPicture() {
    func context(_ width: Int, _ height: Int) -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let made = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fail("sketch: no bitmap for the check") }
        return made
    }
    func png(_ width: Int, _ height: Int, red: CGFloat, blue: CGFloat) -> Data {
        let paper = context(width, height)
        paper.setFillColor(CGColor(srgbRed: red, green: 0, blue: blue, alpha: 1))
        paper.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let image = paper.makeImage(), let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            fail("sketch: no picture for the check")
        }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { fail("sketch: the check's picture was not written") }
        return data as Data
    }
    let first = png(40, 20, red: 1, blue: 0)
    let second = png(60, 30, red: 0, blue: 1)
    guard let stacked = SketchPicture.stacked([first, second]),
          let source = CGImageSourceCreateWithData(stacked as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("sketch: two displays gave no picture") }
    let height = 50 + SketchPicture.gap
    guard image.width == 60, image.height == height else {
        fail("sketch: two displays below each other must be 60×\(height) px, not \(image.width)×\(image.height)")
    }
    let read = context(image.width, image.height)
    read.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let bytes = read.data?.assumingMemoryBound(to: UInt8.self) else { fail("sketch: the picture has no pixels") }
    // A bitmap's first row is the top one.
    func colour(_ x: Int, _ y: Int) -> (red: UInt8, blue: UInt8) {
        let at = y * read.bytesPerRow + x * 4
        return (bytes[at], bytes[at + 2])
    }
    let top = colour(20, 10), bottom = colour(50, height - 10), between = colour(20, 20 + SketchPicture.gap / 2)
    guard top.red > 200, top.blue < 50, bottom.blue > 200, bottom.red < 50, between.red < 50, between.blue < 50 else {
        fail("sketch: the first display must be on top and the second below it, with a dark gap: \(top), \(between), \(bottom)")
    }
    guard SketchPicture.stacked([first, Data([1, 2, 3])]) == nil, SketchPicture.stacked([]) == nil else {
        fail("sketch: a picture that cannot be read must not be left out in silence")
    }
    print("ok    sketch: two displays give one picture, the first on top")
}
