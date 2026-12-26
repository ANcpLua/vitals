import AppKit
import VitalsCore
import VitalsKernel

/// A photo of one display, or why there is none.
enum SketchPhoto: Sendable {
    case png(Data)
    case failed(SketchPhotoAnswer)
}

/// Where a photo of a display comes from. Vitals takes none by itself: the app is signed ad hoc, so a
/// screen recording right of its own would be lost with every install. It asks a program that has the right.
protocol SketchPhotoSource: Sendable {
    /// Whether a photo could be taken now, without taking one. Asked once when the mode opens.
    func check() async -> SketchPhotoAnswer
    /// The display as it stands now, the strokes on it included.
    func photo(display: CGDirectDisplayID) async -> SketchPhoto
}

/// `lootpov still`: lootpov holds the right to record the screen and shows on its eye that Vitals took a
/// picture. It is started as a process of its own and not through a shell, so that lootpov sees who asks.
/// A lootpov that does not know the command yet ends with 64, which reads as "no photo yet".
struct LootpovSketchPhotoSource: SketchPhotoSource {
    var program = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/lootpov")

    func check() async -> SketchPhotoAnswer {
        await SketchPhotoProcess.run(program, ["still", "--check"], seconds: 1).answer
    }

    func photo(display: CGDirectDisplayID) async -> SketchPhoto {
        let result = await SketchPhotoProcess.run(program, ["still", "--display", String(display)], seconds: 2)
        guard result.answer == .exit(0) else { return .failed(result.answer) }
        // One line: the absolute path of a PNG that lootpov deletes after two minutes, so it is read at once.
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else {
            return .failed(.noPicture)
        }
        return .png(data)
    }
}

enum SketchPhotoProcess {
    /// Runs the program off the main thread and ends it when it takes longer than `seconds`.
    static func run(_ program: URL, _ arguments: [String], seconds: Double) async -> (answer: SketchPhotoAnswer, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard FileManager.default.isExecutableFile(atPath: program.path) else {
                    continuation.resume(returning: (.missingProgram, ""))
                    return
                }
                let process = Process()
                process.executableURL = program
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                let ended = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in ended.signal() }
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: (.missingProgram, ""))
                    return
                }
                guard ended.wait(timeout: .now() + seconds) == .success else {
                    process.terminate()
                    continuation.resume(returning: (.timedOut, ""))
                    return
                }
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                continuation.resume(returning: (.exit(process.terminationStatus), output))
            }
        }
    }
}

/// Sketch: draw over every display with the mouse. Each stroke gets a number near its start, and Done puts a
/// picture and the same marks in words on the clipboard, so that a paste into a chat gives the picture and a
/// paste into a terminal the text.
///
/// Sketch is off, ready or drawing (`SketchState`). The menu's button switches it on, straight into drawing,
/// and off again. Done and Cancel end one picture and leave Sketch on: a small bar with Draw and Off stands
/// above the Dock, and the screen is the person's until Draw. Nothing runs while Sketch is off, and in no
/// state does it have a timer or a system-wide hot key.
@MainActor
final class SketchMode: NSObject {
    private let store: SketchStore
    private let photoSource: any SketchPhotoSource
    private(set) var state = SketchState.off
    private var panels: [SketchPanel] = []
    private var screens: [NSScreen] = []
    private var readyBar: SketchReadyBar?
    private var board = SketchBoard()
    private var pen = SketchPen()
    private var barSwitch = SketchBarSwitch()
    private var photoAvailability = SketchPhotoAvailability.unknown
    /// Counts the pictures begun, so that an answer meant for an earlier one is dropped.
    private var session = 0
    private var finishing = false

    init(store: SketchStore = SketchStore(), photoSource: any SketchPhotoSource = LootpovSketchPhotoSource()) {
        self.store = store
        self.photoSource = photoSource
        super.init()
    }

    /// The launcher button says whether Sketch is on, and a press switches it.
    static func slice(state: @escaping @MainActor () -> SketchState, press: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "sketch") {
            LauncherEntry(id: "sketch", name: "Sketch", caption: "Sketch", face: .symbol("pencil"),
                          status: .sketch(state()), open: press)
        }
    }

    /// The Sketch button in the Vitals menu.
    func menuPressed() {
        go(.menu)
    }

    @objc func drawPressed(_ sender: Any?) {
        go(.draw)
    }

    @objc func offPressed(_ sender: Any?) {
        go(.off)
    }

    @objc func cancelPressed(_ sender: Any?) {
        go(.cancel)
    }

    @objc func donePressed(_ sender: Any?) {
        finish()
    }

    @objc func undoPressed(_ sender: Any?) {
        guard !finishing else { return }
        board.undo()
        refresh()
    }

    @objc func colorPressed(_ sender: Any?) {
        guard !finishing else { return }
        pen.buttonPressed()
        refresh()
    }

    /// Moves to the state the core names for this control, and shows what belongs to that state.
    private func go(_ event: SketchState.Event, saying words: String? = nil) {
        let before = state
        state = state.after(event)
        guard state != before else { return }
        barSwitch.moved(to: state)   // Off brings a hidden bar back
        switch state {
        case .drawing:
            if before == .off { pen = SketchPen() }   // pink each time Sketch is switched on
            readyBar?.orderOut(nil)                   // the small bar is never in a photo
            open()
        case .ready:
            let screen = close()
            let bar = readyBar ?? SketchReadyBar(target: self, screen: screen)
            readyBar = bar
            bar.say(SketchText.ready(words, barHidden: barSwitch.hidden))
            bar.orderFrontRegardless()
        case .off:
            close()
            readyBar?.close()
            readyBar = nil
        }
    }

    /// A panel over every display, empty, with the pen as it was left.
    private func open() {
        session += 1
        finishing = false
        board = SketchBoard()
        photoAvailability = .unknown
        screens = NSScreen.screens
        for (index, screen) in screens.enumerated() {
            let panel = SketchPanel(screen: screen, index: index, hint: SketchText.hint(photoAvailability), target: self)
            panel.canvas.onStroke = { [weak self] points, color in self?.add(points, screen: index, color: color) }
            panel.canvas.onKey = { [weak self] key, isRepeat in self?.press(key, isRepeat: isRepeat) }
            panel.onCancel = { [weak self] in self?.go(.cancel) }
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        // The keyboard goes to the panel under the pointer, so that Esc and Tab work at once. The panels
        // do not activate Vitals: the app in front stays in front.
        let pointer = NSEvent.mouseLocation
        (panels.first { NSMouseInRect(pointer, $0.frame, false) } ?? panels.first)?.makeKey()
        refresh()

        // Whether Done will have a screen photo is asked once, off the main thread. Drawing does not wait.
        let asked = session
        let source = photoSource
        Task { @MainActor [weak self] in
            let answer = await source.check()
            guard let self, self.session == asked, !self.panels.isEmpty, !self.finishing else { return }
            self.photoAvailability = SketchPhotoAvailability(answer)
            self.refresh()
        }
    }

    /// Takes the drawing panels away with what is on them, and says which display was used last.
    @discardableResult
    private func close() -> NSScreen? {
        let screen = (panels.first { $0.isKeyWindow } ?? panels.first)?.screen
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels = []
        screens = []
        board = SketchBoard()
        finishing = false
        return screen
    }

    /// The keys of a picture. They do not go through the bar's buttons, so they work while the bar is hidden.
    private func press(_ key: SketchKey, isRepeat: Bool) {
        switch key {
        case .cancel:
            go(.cancel)
        case .done:
            if !isRepeat { finish() }
        case .undo:
            undoPressed(nil)
        case .pen(let key):
            guard !finishing else { return }
            pen.press(key, isRepeat: isRepeat)
            refresh()
        case .bar:
            guard !finishing else { return }
            barSwitch.press(isRepeat: isRepeat)
            refresh()
        }
    }

    private func add(_ points: [SketchPoint], screen: Int, color: SketchColor) {
        guard !finishing else { return }
        board.add(points: points, screen: screen, color: color)
        pen.strokeDrawn()
        refresh()
    }

    private func refresh() {
        for (index, panel) in panels.enumerated() {
            panel.canvas.marks = board.marks.filter { $0.screen == index }
            panel.canvas.color = pen.color
            panel.bar.show(pen.color)
            panel.bar.hint.stringValue = SketchText.hint(photoAvailability)
            panel.bar.count.stringValue = board.countText
            panel.bar.undo.isEnabled = !board.isEmpty
            panel.bar.isHidden = barSwitch.hidden
            // A hidden button is gone for Tab and for accessibility, and the surface takes the keyboard.
            if barSwitch.hidden, panel.firstResponder !== panel.canvas { panel.makeFirstResponder(panel.canvas) }
        }
    }

    private func finish() {
        guard state == .drawing, !finishing else { return }
        // Done without a stroke is Cancel: nothing is kept and the clipboard stays as it is.
        guard board.finish == .save else {
            go(.cancel)
            return
        }
        finishing = true
        // The bar with its sentence goes first, so that neither a photo nor the picture of the strokes shows it.
        for panel in panels {
            panel.bar.isHidden = true
            panel.displayIfNeeded()
        }
        let asked = session
        Task { @MainActor [weak self] in
            // The time of a few screen refreshes, so that the display no longer shows what was just hidden.
            try? await Task.sleep(for: .milliseconds(150))
            await self?.complete(asked)
        }
    }

    /// Takes the pictures while the panels still stand, hands the sketch over, and leaves Sketch on.
    private func complete(_ asked: Int) async {
        guard session == asked, !panels.isEmpty else { return }
        let marks = board.marks
        let displays = screens.map { SketchScreen(name: $0.localizedName, width: Int($0.frame.width), height: Int($0.frame.height)) }
        let drawn = panels.indices.filter { index in marks.contains { $0.screen == index } }

        // A photo of every display that has marks, or of none: one that fails leaves the strokes alone.
        var photos: [Int: Data] = [:]
        var reason = photoAvailability.reasonWithoutPhoto
        if photoAvailability.triesPhoto {
            for index in drawn {
                guard let display = screens[index].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                    reason = SketchPhotoAnswer.exit(6).failure
                    photos = [:]
                    break
                }
                let photo = await photoSource.photo(display: display)
                // Esc, Cancel or the menu's button may have ended the picture meanwhile.
                guard session == asked, !panels.isEmpty else { return }
                guard case .png(let data) = photo else {
                    if case .failed(let answer) = photo { reason = answer.failure }
                    photos = [:]
                    break
                }
                photos[index] = data
            }
        }
        let photographed = !drawn.isEmpty && photos.count == drawn.count

        var pictures: [String: Data] = [:]
        var images: [SketchImage] = []
        for index in drawn {
            guard let png = photographed ? photos[index] : panels[index].canvas.strokesOnDarkGround(),
                  let rep = NSBitmapImageRep(data: png) else { continue }
            let file = "display-\(index + 1).png"
            pictures[file] = png
            images.append(SketchImage(screen: index, file: file, pixelWidth: rep.pixelsWide, pixelHeight: rep.pixelsHigh))
        }
        let record = SketchRecord(number: store.nextNumber(), date: Date(), screens: displays, marks: marks,
                                  images: images, hasScreenshot: photographed, photoNote: photographed ? nil : reason)
        var words: String
        do {
            let folder = try store.save(record, pictures: pictures)
            let item = NSPasteboardItem()
            if let first = images.first, let png = pictures[first.file] { item.setData(png, forType: .png) }
            item.setString(SketchText.text(record, folder: folder.path), forType: .string)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
            words = SketchText.confirmation(hasScreenshot: photographed, reason: reason)
        } catch {
            words = "Sketch was not saved: \(error.localizedDescription)"
        }
        // The small bar says what Done did, and stands ready for the next picture.
        go(.done, saying: words)
    }
}

/// Sketch is on and the screen is the person's: a small bar above the Dock with Draw and Off, and what the
/// last Done did. It takes no keyboard from the app in front, has no timer, and can be dragged by its ground.
final class SketchReadyBar: NSPanel {
    static let size = NSSize(width: 560, height: 72)

    private let words = NSTextField(wrappingLabelWithString: "")
    let draw: SketchKeyButton
    let off: SketchKeyButton

    init(target: SketchMode, screen: NSScreen?) {
        draw = SketchKeyButton(title: "Draw", target: target, action: #selector(SketchMode.drawPressed(_:)))
        off = SketchKeyButton(title: "Off", target: target, action: #selector(SketchMode.offPressed(_:)))
        let size = SketchReadyBar.size
        // Above the Dock of the display that was drawn on last.
        let area = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        super.init(contentRect: NSRect(x: area.midX - size.width / 2, y: area.minY + 20, width: size.width, height: size.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Sketch"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        animationBehavior = .none

        let surface = SketchSurface(frame: NSRect(origin: .zero, size: size))
        surface.movesWindow = true
        surface.appearance = NSAppearance(named: .darkAqua)
        words.font = .systemFont(ofSize: 12.5)
        words.textColor = .white
        words.isSelectable = false
        words.lineBreakMode = .byWordWrapping
        words.maximumNumberOfLines = 3
        words.frame = NSRect(x: 18, y: 12, width: size.width - 36 - 176, height: 48)
        surface.addSubview(words)
        draw.bezelStyle = .rounded
        draw.keyEquivalent = "\r"
        draw.frame = NSRect(x: size.width - 16 - 76 - 8 - 84, y: 20, width: 84, height: 32)
        surface.addSubview(draw)
        off.bezelStyle = .rounded
        off.frame = NSRect(x: size.width - 16 - 76, y: 20, width: 76, height: 32)
        surface.addSubview(off)
        contentView = surface
        setAccessibilityLabel("Sketch is on")
        autorecalculatesKeyViewLoop = false
        draw.nextKeyView = off
        off.nextKeyView = draw
        initialFirstResponder = draw
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// One to three lines, in the middle of the bar's height.
    func say(_ text: String) {
        words.stringValue = text
        let width = words.frame.width
        let needed = words.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 200)).height ?? 48
        let height = min(needed, SketchReadyBar.size.height - 16)
        words.frame = NSRect(x: 18, y: (SketchReadyBar.size.height - height) / 2, width: width, height: height)
    }
}

/// One display's drawing surface: transparent, above pop-up menus, and it does not activate Vitals.
final class SketchPanel: NSPanel {
    /// One above the level of pop-up menus (101), measured with a throwaway probe on 2026-12-26.
    static let levelAboveMenus = 102

    let canvas: SketchCanvas
    let bar: SketchBar
    var onCancel: (() -> Void)?

    init(screen: NSScreen, index: Int, hint: String, target: SketchMode) {
        canvas = SketchCanvas(frame: NSRect(origin: .zero, size: screen.frame.size))
        bar = SketchBar(hint: hint, target: target)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Sketch mode"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // The order matters: isFloatingPanel sets the level to floating (3), so the level comes after it.
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: SketchPanel.levelAboveMenus)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        animationBehavior = .none
        contentView = canvas
        // The bar stands above the Dock, not behind it. The canvas counts from the top.
        let dock = screen.visibleFrame.minY - screen.frame.minY
        let size = SketchBar.size
        bar.frame = NSRect(x: (screen.frame.width - size.width) / 2, y: screen.frame.height - dock - 20 - size.height,
                           width: size.width, height: size.height)
        canvas.addSubview(bar)
        setFrame(screen.frame, display: true)
        setAccessibilityLabel("Sketch mode, drawing surface of display \(index + 1)")
        // Tab goes from the surface through the three buttons and back, with Keyboard navigation off too.
        autorecalculatesKeyViewLoop = false
        canvas.nextKeyView = bar.color
        bar.color.nextKeyView = bar.undo
        bar.undo.nextKeyView = bar.cancel
        bar.cancel.nextKeyView = bar.done
        bar.done.nextKeyView = canvas
        initialFirstResponder = canvas
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Draws the strokes and their numbers, and turns the mouse into strokes. It has no frame: the bar on each
/// display shows that the mode is on (Alexander after the first try, 2026-12-26).
final class SketchCanvas: NSView {
    static let ground = NSColor(srgbRed: SketchColor.ground.red, green: SketchColor.ground.green, blue: SketchColor.ground.blue, alpha: 1)

    /// The pen's colour. A stroke keeps the colour it began with.
    var color = SketchColor.pink
    private var currentColor = SketchColor.pink
    var onKey: ((SketchKey, Bool) -> Void)?

    var marks: [SketchMark] = [] {
        didSet { needsDisplay = true }
    }

    var onStroke: (([SketchPoint], SketchColor) -> Void)?
    private var current: [SketchPoint] = []
    private var darkGround = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sketch drawing surface")
        setAccessibilityHelp(SketchText.keys)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The keys of a picture come here while this panel has the keyboard, also when Tab has put it on a
    /// button: a key that the button does not take comes up here. Every other key goes on as before.
    override func keyDown(with event: NSEvent) {
        if !take(event) { super.keyDown(with: event) }
    }

    /// Command+Z and Control+Option+H can be offered as key equivalents before they are keys.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        (window?.isKeyWindow == true && take(event)) || super.performKeyEquivalent(with: event)
    }

    private func take(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard event.type == .keyDown,
              let key = SketchKey.of(event.charactersIgnoringModifiers ?? "", shift: flags.contains(.shift), control: flags.contains(.control),
                                     option: flags.contains(.option), command: flags.contains(.command)) else { return false }
        onKey?(key, event.isARepeat)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        currentColor = color
        current = [point(of: event)]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !current.isEmpty else { return }
        current.append(point(of: event))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !current.isEmpty else { return }
        current.append(point(of: event))
        let stroke = current
        current = []
        needsDisplay = true
        // A bare click on a number is no stroke and no new number.
        guard SketchStroke.counts(stroke, pills: pills) else { return }
        onStroke?(stroke, currentColor)
    }

    private func point(of event: NSEvent) -> SketchPoint {
        let place = convert(event.locationInWindow, from: nil)
        return SketchPoint(x: Double(place.x), y: Double(place.y))
    }

    /// The strokes and their numbers alone, as a PNG: what Done keeps while no photo of the display comes.
    func strokesOnDarkGround() -> Data? {
        darkGround = true
        defer { darkGround = false }
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    override func draw(_ dirtyRect: NSRect) {
        if darkGround {
            SketchCanvas.ground.setFill()
        } else {
            // A trace of white on every point, so that the window server gives this window the mouse everywhere.
            NSColor(white: 1, alpha: 0.01).setFill()
        }
        bounds.fill()

        for mark in marks {
            draw(stroke: mark.points, color: mark.color)
        }
        // A press on a number shows nothing until it is dragged away: no dot flashes up.
        if SketchStroke.counts(current, pills: pills) {
            draw(stroke: current, color: currentColor)
        }
        for mark in marks {
            drawNumber(mark)
        }
    }

    private static let numberAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .bold),
        .foregroundColor: NSColor(white: 0.08, alpha: 1)
    ]

    /// Where a mark's number stands. The core works it out, so that drawing and the click on it agree.
    private func pill(of mark: SketchMark) -> SketchRect {
        let textWidth = ("\(mark.number)" as NSString).size(withAttributes: SketchCanvas.numberAttributes).width
        return SketchPill.rect(points: mark.points, textWidth: Double(textWidth),
                               displayWidth: Double(bounds.width), displayHeight: Double(bounds.height))
    }

    private var pills: [SketchRect] { marks.map(pill(of:)) }

    private func draw(stroke points: [SketchPoint], color: SketchColor) {
        guard let first = points.first else { return }
        color.nsColor.setStroke()
        color.nsColor.setFill()
        let start = NSPoint(x: first.x, y: first.y)
        guard points.count > 1 else {
            NSBezierPath(ovalIn: NSRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5)).fill()
            return
        }
        let path = NSBezierPath()
        path.lineWidth = 3.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: start)
        for point in points.dropFirst() {
            path.line(to: NSPoint(x: point.x, y: point.y))
        }
        path.stroke()
    }

    /// A small white pill near the stroke's start, clear of the stroke's own line. The number is the mark's
    /// name in the text.
    private func drawNumber(_ mark: SketchMark) {
        let text = "\(mark.number)" as NSString
        let size = text.size(withAttributes: SketchCanvas.numberAttributes)
        let place = pill(of: mark)
        let rect = NSRect(x: place.x, y: place.y, width: place.width, height: place.height)
        let shape = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor.white.setFill()
        shape.fill()
        mark.color.nsColor.setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
        text.draw(at: NSPoint(x: rect.minX + (rect.width - size.width) / 2, y: rect.minY + (rect.height - size.height) / 2),
                  withAttributes: SketchCanvas.numberAttributes)
    }
}

extension SketchColor {
    var nsColor: NSColor {
        NSColor(srgbRed: components.red, green: components.green, blue: components.blue, alpha: 1)
    }
}

/// A dark rounded ground of its own, so that white words on it read the same over any desktop.
class SketchSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let ground = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.97).setFill()
        ground.fill()
        NSColor.white.withAlphaComponent(0.28).setStroke()
        ground.lineWidth = 1
        ground.stroke()
    }

    /// Whether the window can be dragged by this ground: the small bar of Sketch can, the drawing bar cannot.
    var movesWindow = false
    override var mouseDownCanMoveWindow: Bool { movesWindow }

    /// A press on the ground is no stroke on the canvas under it.
    override func mouseDown(with event: NSEvent) {
        if movesWindow { super.mouseDown(with: event) }
    }
}

/// A button that Tab reaches while Keyboard navigation is off, which is the macOS default.
final class SketchKeyButton: NSButton {
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

/// The mode's controls at the bottom of each display: the sentence, the name, the count of marks, and
/// the three buttons.
final class SketchBar: SketchSurface {
    /// High enough for a sentence of two lines above the controls.
    static let size = NSSize(width: 700, height: 108)

    let hint: NSTextField
    let title = NSTextField(labelWithString: "Sketch mode")
    let count = NSTextField(labelWithString: SketchText.count(0))
    /// One button for the pen's colour: a dot in the colour and its word, never the colour alone.
    let color: SketchKeyButton
    let undo: SketchKeyButton
    let cancel: SketchKeyButton
    let done: SketchKeyButton

    init(hint text: String, target: SketchMode) {
        hint = NSTextField(wrappingLabelWithString: text)
        color = SketchKeyButton(title: SketchColor.pink.word, target: target, action: #selector(SketchMode.colorPressed(_:)))
        undo = SketchKeyButton(title: "Undo", target: target, action: #selector(SketchMode.undoPressed(_:)))
        cancel = SketchKeyButton(title: "Cancel", target: target, action: #selector(SketchMode.cancelPressed(_:)))
        done = SketchKeyButton(title: "Done", target: target, action: #selector(SketchMode.donePressed(_:)))
        super.init(frame: NSRect(origin: .zero, size: SketchBar.size))
        // The ground is dark whatever the system's appearance is, so the controls are drawn for dark.
        appearance = NSAppearance(named: .darkAqua)
        let width = SketchBar.size.width

        // The longer sentences need two lines. None is cut: "Esc cancels" stands at their end.
        hint.font = .systemFont(ofSize: 12.5)
        hint.textColor = .white
        hint.isSelectable = false
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2
        hint.frame = NSRect(x: 18, y: 56, width: width - 36, height: 40)
        addSubview(hint)

        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        title.frame = NSRect(x: 18, y: 18, width: 100, height: 18)
        addSubview(title)

        count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        count.textColor = NSColor.white.withAlphaComponent(0.8)
        count.frame = NSRect(x: 124, y: 18, width: 110, height: 18)
        addSubview(count)

        done.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        var right = width - 16
        let buttons: [(SketchKeyButton, CGFloat)] = [(done, 84), (cancel, 92), (undo, 84)]
        for (button, buttonWidth) in buttons {
            button.bezelStyle = .rounded
            button.frame = NSRect(x: right - buttonWidth, y: 11, width: buttonWidth, height: 32)
            right -= buttonWidth + 8
            addSubview(button)
        }
        undo.isEnabled = false
        undo.toolTip = "Command+Z"
        undo.setAccessibilityHelp("Command+Z")

        color.bezelStyle = .rounded
        color.frame = NSRect(x: 232, y: 11, width: 96, height: 32)
        color.setAccessibilityLabel("Color")
        color.setAccessibilityHelp(SketchPen.help)
        color.toolTip = SketchPen.help
        addSubview(color)
        show(.pink)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sketch mode")
    }

    /// The button says the colour as a word, with a dot in that colour before it.
    func show(_ pen: SketchColor) {
        let title = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: pen.nsColor, .font: NSFont.systemFont(ofSize: 13)])
        title.append(NSAttributedString(string: pen.word, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13)]))
        color.attributedTitle = title
        color.setAccessibilityValue(pen.word)
    }

    required init?(coder: NSCoder) {
        nil
    }
}
