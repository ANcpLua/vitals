import AppKit
import VitalsCore
import VitalsKernel

/// A photo of one display, or why there is none.
enum SketchPhoto: Sendable {
    case png(Data)
    case failed(SketchPhotoAnswer)
}

/// Where a photo of a display comes from. Vitals takes none by itself and has no screen recording right: it
/// asks a program that has one.
protocol SketchPhotoSource: Sendable {
    /// The display as it stands now, the strokes on it included.
    func photo(display: CGDirectDisplayID) async -> SketchPhoto
}

/// `lootpov still`: lootpov holds the right to record the screen and shows on its eye that Vitals took a
/// picture. It is started as a process of its own and not through a shell, so that lootpov sees who asks.
/// A lootpov that does not know the command yet ends with 64, which reads as "no photo yet".
struct LootpovSketchPhotoSource: SketchPhotoSource {
    var program = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/lootpov")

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

/// Sketch: draw over every display with the right mouse button. Each stroke gets a number near its start, and
/// Done puts a picture and the same marks in words on the clipboard, so that a paste into a chat gives the
/// picture and a paste into a terminal the text.
///
/// While Sketch is on, the panels with the strokes let every event through, and `SketchTap` takes only the
/// right mouse button and a few keys held with Control and Option. So every app, and the open Vitals menu,
/// can be used and drawn on. Nothing runs while Sketch is off, and in no state does it have a timer.
@MainActor
final class SketchMode: NSObject {
    private let store: SketchStore
    private let photoSource: any SketchPhotoSource
    private(set) var state = SketchState.off {
        didSet { if state != oldValue { onStatusChange?() } }
    }
    var onStatusChange: (@MainActor () -> Void)?
    private var tap: SketchTap?
    private var panels: [SketchPanel] = []
    private var screens: [NSScreen] = []
    private var bar: SketchBar?
    private var board = SketchBoard()
    private var pen = SketchPen()
    /// The stroke that is being drawn, in points of its display.
    private var stroke: (screen: Int, points: [SketchPoint], color: SketchColor)?
    /// Counts the pictures begun, so that an answer meant for an earlier one is dropped.
    private var session = 0
    private var finishing = false

    init(store: SketchStore = SketchStore(), photoSource: any SketchPhotoSource = LootpovSketchPhotoSource()) {
        self.store = store
        self.photoSource = photoSource
        super.init()
    }

    /// The launcher button says whether Sketch is on, and a press switches it. The menu stays open, so that
    /// the menu itself can be drawn on.
    static func slice(state: @escaping @MainActor () -> SketchState, press: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "sketch") {
            LauncherEntry(id: "sketch", name: "Sketch", caption: "Sketch", face: .symbol("pencil"),
                          status: .sketch(state()), keepsMenuOpen: true, open: press)
        }
    }

    /// The Sketch button in the Vitals menu, and Control+Option+H.
    func toggle() {
        let started = state == .on ? nil : SketchTap.start { [weak self] event in self?.take(event) }
        state = state.pressed(allowed: started != nil)
        tap?.stop()
        tap = started
        close()
        switch state {
        case .off:
            bar?.close()
            bar = nil
        case .blocked:
            // macOS shows its own question once. It opens System Settings, where only the person can answer.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            showBar().say(SketchText.blocked)
        case .on:
            pen = SketchPen()
            open()
            showBar().say(SketchText.hint)
        }
        refresh()
    }

    @objc func offPressed(_ sender: Any?) {
        state = .off
        tap?.stop()
        tap = nil
        close()
        bar?.close()
        bar = nil
    }

    @objc func clearPressed(_ sender: Any?) {
        guard !finishing else { return }
        stroke = nil
        board = SketchBoard()
        refresh()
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
        pen.buttonPressed()
        refresh()
    }

    private func take(_ event: SketchTap.Event) {
        guard state == .on else { return }
        switch event {
        case .begin(let from, let to):
            guard !finishing, let index = panels.firstIndex(where: { $0.holds(from) }) else { return }
            stroke = (index, [panels[index].local(from), panels[index].local(to)], pen.color)
            bar?.say(SketchText.hint)
            refresh()
        case .extend(let place):
            guard let screen = stroke?.screen else { return }
            stroke?.points.append(panels[screen].local(place))
            panels[screen].canvas.live = stroke.map { ($0.points, $0.color) }
        case .end:
            guard let stroke else { return }
            self.stroke = nil
            board.add(points: stroke.points, screen: stroke.screen, color: stroke.color)
            pen.strokeDrawn()
            refresh()
        case .key(let key, let isRepeat):
            switch key {
            case .done: if !isRepeat { finish() }
            case .undo: undoPressed(nil)
            case .pen(let key):
                pen.press(key, isRepeat: isRepeat)
                refresh()
            }
        }
    }

    /// A panel over every display. A display that comes, goes or changes its size begins a new picture, since
    /// the old marks have lost their places.
    private func open() {
        screens = NSScreen.screens
        for (index, screen) in screens.enumerated() {
            let panel = SketchPanel(screen: screen, index: index)
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged(_ note: Notification) {
        // The Dock and the menu bar send this too, and the displays are as they were.
        guard state == .on, NSScreen.screens.map(\.frame) != panels.map(\.frame) else { return }
        close()
        open()
        refresh()
    }

    private func close() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels = []
        screens = []
        board = SketchBoard()
        stroke = nil
        finishing = false
        session += 1
    }

    private func showBar() -> SketchBar {
        let pointer = NSEvent.mouseLocation
        let shown = bar ?? SketchBar(target: self, screen: NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) })
        bar = shown
        shown.orderFrontRegardless()
        return shown
    }

    private func refresh() {
        for (index, panel) in panels.enumerated() {
            panel.canvas.marks = board.marks.filter { $0.screen == index }
            panel.canvas.live = stroke.flatMap { $0.screen == index ? ($0.points, $0.color) : nil }
        }
        bar?.show(pen.color, count: board.countText, empty: board.isEmpty, on: state == .on)
    }

    private func finish() {
        guard state == .on, !finishing else { return }
        guard !board.isEmpty else {
            bar?.say("Nothing is drawn yet. " + SketchText.hint)
            return
        }
        finishing = true
        stroke = nil
        refresh()
        bar?.orderOut(nil)   // never in a photo
        let asked = session
        Task { @MainActor [weak self] in
            // The time of a few screen refreshes, so that the display no longer shows what was just hidden.
            try? await Task.sleep(for: .milliseconds(150))
            await self?.complete(asked)
        }
    }

    /// Takes the pictures while the strokes still stand, hands the sketch over, and begins the next picture.
    private func complete(_ asked: Int) async {
        // Off or a changed display may end the picture at any time.
        guard session == asked else { return }
        let marks = board.marks
        let displays = screens.map { SketchScreen(name: $0.localizedName, width: Int($0.frame.width), height: Int($0.frame.height)) }
        let drawn = panels.indices.filter { index in marks.contains { $0.screen == index } }

        // A photo of every display that has marks, or of none: one that fails leaves the strokes alone.
        var photos: [Int: Data] = [:]
        var reason = SketchPhotoAnswer.exit(6).failure
        for index in drawn {
            guard let display = screens[index].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                photos = [:]
                break
            }
            let photo = await photoSource.photo(display: display)
            guard session == asked else {
                bar?.orderFrontRegardless()
                return
            }
            guard case .png(let data) = photo else {
                if case .failed(let answer) = photo { reason = answer.failure }
                photos = [:]
                break
            }
            photos[index] = data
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
        finishing = false
        do {
            let folder = try store.save(record, pictures: pictures)
            let item = NSPasteboardItem()
            if let first = images.first, let png = pictures[first.file] { item.setData(png, forType: .png) }
            item.setString(SketchText.text(record, folder: folder.path), forType: .string)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
            board = SketchBoard()
            bar?.say(SketchText.confirmation(hasScreenshot: photographed, reason: reason))
        } catch {
            // The strokes stay, so that Done can be pressed again.
            bar?.say("Sketch was not saved: \(error.localizedDescription)")
        }
        refresh()
        bar?.orderFrontRegardless()
    }
}

/// Takes the right mouse button and Sketch's keys before any app gets them, also while a menu is open. macOS
/// allows it only with the Accessibility right. The tap has a thread of its own, so that a busy main thread
/// never holds up the mouse or the keyboard of the other apps. Of a key it looks at the place and at the
/// modifiers, takes the few that are Sketch's, and keeps nothing.
///
/// `@unchecked Sendable`: `gesture` and `held` belong to the tap's thread, and the rest is set before it runs.
final class SketchTap: @unchecked Sendable {
    /// Places are points from the top left corner of the main display.
    enum Event: Sendable {
        case begin(SketchPoint, SketchPoint)
        case extend(SketchPoint)
        case end
        case key(SketchKey, isRepeat: Bool)
    }

    private let handler: @MainActor @Sendable (Event) -> Void
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var gesture = SketchGesture()
    private var held: CGEvent?

    private init(handler: @escaping @MainActor @Sendable (Event) -> Void) {
        self.handler = handler
    }

    /// Nil when macOS does not let Vitals take events.
    static func start(handler: @escaping @MainActor @Sendable (Event) -> Void) -> SketchTap? {
        let tap = SketchTap(handler: handler)
        let types: [CGEventType] = [.rightMouseDown, .rightMouseDragged, .rightMouseUp, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { proxy, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                return Unmanaged<SketchTap>.fromOpaque(info).takeUnretainedValue().take(proxy, type, event)
            },
            userInfo: Unmanaged.passUnretained(tap).toOpaque()
        ) else { return nil }
        tap.port = port
        // The thread holds the tap for as long as events can come.
        let running = DispatchSemaphore(value: 0)
        let thread = Thread {
            tap.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap.port, 0), .commonModes)
            running.signal()
            CFRunLoopRun()
        }
        thread.name = "Sketch"
        thread.qualityOfService = .userInteractive
        thread.start()
        running.wait()
        return tap
    }

    func stop() {
        guard let port, let loop else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        CFRunLoopStop(loop)
    }

    private func report(_ event: Event) {
        let handler = handler
        // The main queue also runs while a menu of Vitals is open.
        DispatchQueue.main.async { handler(event) }
    }

    private func take(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let place = SketchPoint(x: Double(event.location.x), y: Double(event.location.y))
        let step: SketchGesture.Step
        switch type {
        case .rightMouseDown:
            held = event.copy()
            step = gesture.down(place)
        case .rightMouseDragged: step = gesture.dragged(place)
        case .rightMouseUp: step = gesture.up()
        case .keyDown:
            let flags = event.flags
            guard let key = SketchKey.of(code: event.getIntegerValueField(.keyboardEventKeycode),
                                         shift: flags.contains(.maskShift), control: flags.contains(.maskControl),
                                         option: flags.contains(.maskAlternate), command: flags.contains(.maskCommand))
            else { return Unmanaged.passUnretained(event) }
            report(.key(key, isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0))
            return nil
        default:
            // macOS switches a tap off that it found too slow. The next press begins afresh.
            if let port, type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if case .end = gesture.up() { report(.end) }
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        switch step {
        case .hold: return nil
        case .begin(let from, let to): report(.begin(from, to))
        case .extend(let place): report(.extend(place))
        case .end: report(.end)
        case .click:
            // The press that was held back goes on now, just before its release.
            held?.timestamp = event.timestamp
            held?.tapPostEvent(proxy)
            return Unmanaged.passUnretained(event)
        case .pass: return Unmanaged.passUnretained(event)
        }
        return nil
    }
}

/// One display's strokes: transparent, above pop-up menus, and it lets every event through.
final class SketchPanel: NSPanel {
    /// One above the level of pop-up menus (101), measured with a throwaway probe on 2026-12-26.
    static let levelAboveMenus = 102

    let canvas: SketchCanvas
    /// The display as the events count: from the top left corner of the main display.
    private let area: CGRect

    init(screen: NSScreen, index: Int) {
        canvas = SketchCanvas(frame: NSRect(origin: .zero, size: screen.frame.size))
        let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        area = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Sketch"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // The order matters: isFloatingPanel sets the level to floating (3), so the level comes after it.
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: SketchPanel.levelAboveMenus)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        contentView = canvas
        setFrame(screen.frame, display: true)
        setAccessibilityLabel("Sketch, strokes on display \(index + 1)")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func holds(_ place: SketchPoint) -> Bool {
        area.contains(CGPoint(x: place.x, y: place.y))
    }

    func local(_ place: SketchPoint) -> SketchPoint {
        SketchPoint(x: place.x - Double(area.minX), y: place.y - Double(area.minY))
    }
}

/// Draws the strokes and their numbers. It has no frame: the bar shows that Sketch is on (Alexander after the
/// first try, 2026-12-26).
final class SketchCanvas: NSView {
    static let ground = NSColor(srgbRed: SketchColor.ground.red, green: SketchColor.ground.green, blue: SketchColor.ground.blue, alpha: 1)

    var marks: [SketchMark] = [] {
        didSet { needsDisplay = true }
    }
    /// The stroke under the pen. It gets its number when the button is let go.
    var live: ([SketchPoint], SketchColor)? {
        didSet { needsDisplay = true }
    }
    private var darkGround = false

    override var isFlipped: Bool { true }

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
            bounds.fill()
        }
        for mark in marks {
            draw(stroke: mark.points, color: mark.color)
        }
        if let live { draw(stroke: live.0, color: live.1) }
        for mark in marks {
            drawNumber(mark)
        }
    }

    private static let numberAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .bold),
        .foregroundColor: NSColor(white: 0.08, alpha: 1)
    ]

    /// Where a mark's number stands. The core works it out.
    private func pill(of mark: SketchMark) -> SketchRect {
        let textWidth = ("\(mark.number)" as NSString).size(withAttributes: SketchCanvas.numberAttributes).width
        return SketchPill.rect(points: mark.points, textWidth: Double(textWidth),
                               displayWidth: Double(bounds.width), displayHeight: Double(bounds.height))
    }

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
final class SketchSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let ground = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.97).setFill()
        ground.fill()
        NSColor.white.withAlphaComponent(0.28).setStroke()
        ground.lineWidth = 1
        ground.stroke()
    }

    override var mouseDownCanMoveWindow: Bool { true }
}

/// The one bar of Sketch, above the Dock of the display with the pointer: what the keys do or what the last
/// Done did, the count, the colour and the buttons. It takes no keyboard from the app in front, has no timer,
/// and can be dragged by its ground.
final class SketchBar: NSPanel {
    static let size = NSSize(width: 700, height: 100)

    private let words = NSTextField(wrappingLabelWithString: "")
    private let count = NSTextField(labelWithString: SketchText.count(0))
    /// One button for the pen's colour: a dot in the colour and its word, never the colour alone.
    private let color: NSButton
    private let undo: NSButton
    private let clear: NSButton
    private let done: NSButton
    private let off: NSButton

    init(target: SketchMode, screen: NSScreen?) {
        color = NSButton(title: SketchColor.pink.word, target: target, action: #selector(SketchMode.colorPressed(_:)))
        undo = NSButton(title: "Undo", target: target, action: #selector(SketchMode.undoPressed(_:)))
        clear = NSButton(title: "Clear", target: target, action: #selector(SketchMode.clearPressed(_:)))
        done = NSButton(title: "Done", target: target, action: #selector(SketchMode.donePressed(_:)))
        off = NSButton(title: "Off", target: target, action: #selector(SketchMode.offPressed(_:)))
        let size = SketchBar.size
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
        surface.appearance = NSAppearance(named: .darkAqua)
        words.font = .systemFont(ofSize: 12.5)
        words.textColor = .white
        words.isSelectable = false
        words.maximumNumberOfLines = 2
        words.frame = NSRect(x: 18, y: 50, width: size.width - 36, height: 38)
        surface.addSubview(words)
        count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        count.textColor = NSColor.white.withAlphaComponent(0.8)
        count.frame = NSRect(x: 18, y: 17, width: 100, height: 18)
        surface.addSubview(count)
        color.frame = NSRect(x: 124, y: 10, width: 96, height: 32)
        color.setAccessibilityLabel("Color")
        color.setAccessibilityHelp(SketchPen.help)
        color.toolTip = SketchPen.help
        var right = size.width - 16
        for button in [off, done, clear, undo] {
            button.frame = NSRect(x: right - 84, y: 10, width: 84, height: 32)
            right -= 92
        }
        for button in [color, undo, clear, done, off] {
            button.bezelStyle = .rounded
            surface.addSubview(button)
        }
        contentView = surface
        setAccessibilityLabel("Sketch")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func say(_ text: String) {
        words.stringValue = text
    }

    func show(_ pen: SketchColor, count text: String, empty: Bool, on: Bool) {
        let title = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: pen.nsColor, .font: NSFont.systemFont(ofSize: 13)])
        title.append(NSAttributedString(string: pen.word, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13)]))
        color.attributedTitle = title
        color.setAccessibilityValue(pen.word)
        count.stringValue = text
        for button in [undo, clear, done] { button.isEnabled = !empty }
        for view in [count, color, undo, clear, done] { view.isHidden = !on }
    }
}
