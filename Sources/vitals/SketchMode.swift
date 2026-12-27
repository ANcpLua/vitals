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
/// The panels with the strokes let every event through. Only the right mouse button is taken, by a program of
/// its own (`SketchMouse`). So every app, and the open Vitals menu, can be used and drawn on. Nothing runs while
/// Sketch is off.
@MainActor
final class SketchMode: NSObject {
    private let store: SketchStore
    private let photoSource: any SketchPhotoSource
    private(set) var state = SketchState.off {
        didSet {
            guard state != oldValue else { return }
            onStatusChange?()
            pad?.show(state)
        }
    }
    var onStatusChange: (@MainActor () -> Void)?
    private var mouse: SketchMouse?
    private var menuKeys: (any DispatchSourceTimer)?
    private var keys: [HotKey] = []
    private var panels: [SketchPanel] = []
    private var screens: [NSScreen] = []
    private var bar: SketchBar?
    private var board = SketchBoard()
    private var pen = SketchPen()
    /// The stroke that is being drawn, in points of its display.
    private var stroke: (screen: Int, points: [SketchPoint], color: SketchColor, began: Double)?
    /// Counts the pictures begun, so that an answer meant for an earlier one is dropped.
    private var session = 0
    private var finishing = false
    /// The window behind the launcher's button. A right drag that begins on its paper belongs to it.
    private var pad: SketchPadPanel?
    private var drawsOnPad = false

    init(store: SketchStore = SketchStore(), photoSource: any SketchPhotoSource = LootpovSketchPhotoSource()) {
        self.store = store
        self.photoSource = photoSource
        super.init()
    }

    /// The launcher button opens the pad, and says whether drawing on the screen is on.
    static func slice(state: @escaping @MainActor () -> SketchState, press: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "sketch") {
            LauncherEntry(id: "sketch", name: "Sketch", caption: "Sketch", face: .symbol("pencil"),
                          status: .sketch(state()), open: press)
        }
    }

    /// The Sketch button in the Vitals menu.
    func togglePad() {
        let pad = pad ?? SketchPadPanel(toggleDrawing: { [weak self] in self?.toggle() })
        self.pad = pad
        pad.show(state)
        pad.toggle()
    }

    /// Control+Option+H, and Draw on screen on the pad.
    func toggle() {
        guard state != .on else {
            offPressed(nil)
            return
        }
        offPressed(nil)
        state = .on
        pen = SketchPen()
        open()
        keys = SketchKey.places.enumerated().compactMap { index, place in
            HotKey(keyCode: place.code, modifiers: [.control, .option], id: UInt32(10 + index)) { [weak self] in
                self?.press(place.key)
            }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuOpened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuClosed(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
        // The menu may be open already: that is where the button is.
        if RunLoop.current.currentMode == .eventTracking { menuOpened(nil) }
        let pointer = NSEvent.mouseLocation
        let shown = SketchBar(target: self, screen: NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) })
        bar = shown
        shown.say(SketchText.hint)
        refresh()
        shown.orderFrontRegardless()
        mouse = SketchMouse { [weak self] event in self?.take(event) }
    }

    @objc func offPressed(_ sender: Any?) {
        leave(to: .off)
        bar?.close()
        bar = nil
    }

    private func leave(to next: SketchState) {
        state = next
        mouse?.stop()
        mouse = nil
        for key in keys { key.remove() }
        keys = []
        NotificationCenter.default.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
        menuClosed(nil)
        close()
    }

    /// While a menu of Vitals is open it takes the events from the queue by itself and would keep a hot key
    /// until it closes, so the hot keys are fetched meanwhile.
    @objc private func menuOpened(_ note: Notification?) {
        menuClosed(nil)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { MainActor.assumeIsolated { HotKey.deliverPending() } }
        menuKeys = timer
        timer.activate()
    }

    @objc private func menuClosed(_ note: Notification?) {
        menuKeys?.cancel()
        menuKeys = nil
    }

    @objc func settingsPressed(_ sender: Any?) {
        // System & App Protection Override keeps the address that Accessibility had before macOS 27.3.
        guard let page = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(page)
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

    private func take(_ event: SketchMouse.Event) {
        guard state == .on else { return }
        switch event {
        case .failed(let words):
            leave(to: .blocked)
            bar?.say(words)
            refresh()
            bar?.orderFrontRegardless()
        case .begin(let place):
            drawsOnPad = pad?.rightPressed(NSPoint(x: place.x, y: place.y)) == true
            guard !drawsOnPad, !finishing, let index = panels.firstIndex(where: { $0.holds(place) }) else { return }
            stroke = (index, [panels[index].local(place)], pen.color, ProcessInfo.processInfo.systemUptime)
            bar?.say(SketchText.hint)
            refresh()
        case .extend(let place):
            if drawsOnPad { pad?.rightDragged(NSPoint(x: place.x, y: place.y)) }
            guard let screen = stroke?.screen else { return }
            stroke?.points.append(panels[screen].local(place))
            panels[screen].canvas.live = stroke.map { ($0.points, $0.color) }
        case .end:
            if drawsOnPad { pad?.rightReleased() }
            endStroke()
        }
    }

    private func endStroke() {
        guard let stroke else { return }
        self.stroke = nil
        board.add(points: stroke.points, screen: stroke.screen, color: stroke.color,
                  began: stroke.began, ended: ProcessInfo.processInfo.systemUptime)
        pen.strokeDrawn()
        refresh()
    }

    private func press(_ key: SketchKey) {
        guard state == .on else { return }
        endStroke()   // the key counts for a stroke that is still being drawn
        switch key {
        case .done: finish()
        case .undo: undoPressed(nil)
        case .pen(let key):
            pen.press(key, isRepeat: false)
            refresh()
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

/// The right mouse button while Sketch is on. `Vitals Sketch.app` (sketch-mouse/) takes it and says over a socket
/// where it drags. It is an app of its own and is opened like one, because macOS counts the programs that an app
/// starts itself as that app, and Vitals must not have the right that taking a mouse button needs.
@MainActor
final class SketchMouse {
    enum Event {
        /// Places are counted from the bottom left of the main display, as AppKit does.
        case begin(SketchPoint)
        case extend(SketchPoint)
        case end
        /// Why there is no mouse button, for the bar.
        case failed(String)
    }

    static let app = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Vitals Sketch.app")
    private static let address = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Vitals/sketch.sock").path

    private let handler: (Event) -> Void
    private var listening: (any DispatchSourceRead)?
    private var reading: (any DispatchSourceRead)?
    private var bytes: [UInt8] = []
    private var ready = false
    private var stopped = false

    init(handler: @escaping (Event) -> Void) {
        self.handler = handler
        guard FileManager.default.fileExists(atPath: Self.app.path) else {
            fail("Vitals Sketch is not in the Applications folder of your home. The next update of Vitals puts it there.")
            return
        }
        guard listen() else {
            fail("Sketch could not open its connection.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Self.app, configuration: configuration) { @Sendable [weak self] _, error in
            guard let words = error?.localizedDescription else { return }
            DispatchQueue.main.async { self?.fail("Vitals Sketch did not start: \(words)") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !self.ready else { return }
            self.fail("Vitals Sketch did not answer. Press Control+Option+H to try again.")
        }
    }

    /// Closing the connection ends the program, and with it its hold on the mouse button.
    func stop() {
        stopped = true
        listening?.cancel()
        listening = nil
        reading?.cancel()
        reading = nil
        unlink(Self.address)
    }

    /// Not at once, because the first failure comes while the owner still makes this.
    private func fail(_ words: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.stop()
            self.handler(.failed(words))
        }
    }

    private func listen() -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        try? FileManager.default.createDirectory(atPath: (Self.address as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(Self.address)
        var name = sockaddr_un()
        name.sun_family = sa_family_t(AF_UNIX)
        let path = Array(Self.address.utf8) + [0]
        guard path.count <= MemoryLayout.size(ofValue: name.sun_path) else {
            Darwin.close(descriptor)
            return false
        }
        withUnsafeMutableBytes(of: &name.sun_path) { $0.copyBytes(from: path) }
        let bound = withUnsafePointer(to: &name) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(Self.address, 0o600) == 0, Darwin.listen(descriptor, 1) == 0 else {
            Darwin.close(descriptor)
            return false
        }
        // The main queue also runs while a menu of Vitals is open.
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.accept(descriptor) } }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.activate()
        listening = source
        return true
    }

    private func accept(_ descriptor: Int32) {
        let connection = Darwin.accept(descriptor, nil, nil)
        guard connection >= 0 else { return }
        guard reading == nil else {
            Darwin.close(connection)
            return
        }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        _ = fcntl(connection, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: connection, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.read(connection) } }
        source.setCancelHandler { Darwin.close(connection) }
        source.activate()
        reading = source
    }

    private func read(_ connection: Int32) {
        var chunk = [UInt8](repeating: 0, count: 6_144)
        let count = Darwin.read(connection, &chunk, chunk.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else {
            fail("Vitals Sketch ended. Press Control+Option+H to start it again.")
            return
        }
        bytes += chunk[0..<count]
        // A record is three doubles: the kind and the place from the top left of the main display.
        let size = 3 * MemoryLayout<Double>.size
        let whole = bytes.count / size
        let values = bytes.withUnsafeBytes { raw in
            (0..<whole * 3).map { raw.loadUnaligned(fromByteOffset: $0 * MemoryLayout<Double>.size, as: Double.self) }
        }
        bytes.removeFirst(whole * size)
        let top = Double(NSScreen.screens.first?.frame.maxY ?? 0)
        for record in 0..<whole where !stopped {
            let place = SketchPoint(x: values[record * 3 + 1], y: top - values[record * 3 + 2])
            switch values[record * 3] {
            case 0:
                stop()
                handler(.failed(SketchText.needsRight))
            case 1: ready = true
            case 2: handler(.begin(place))
            case 3: handler(.extend(place))
            case 4: handler(.end)
            default: break
            }
        }
    }
}

/// One display's strokes: transparent, above pop-up menus, and it lets every event through.
final class SketchPanel: NSPanel {
    /// One above the level of pop-up menus (101), measured with a throwaway probe on 2026-12-26.
    static let levelAboveMenus = 102

    let canvas: SketchCanvas

    init(screen: NSScreen, index: Int) {
        canvas = SketchCanvas(frame: NSRect(origin: .zero, size: screen.frame.size))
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

    /// Whether the pointer, counted from the bottom left as AppKit does, is on this display.
    func holds(_ place: SketchPoint) -> Bool {
        NSMouseInRect(NSPoint(x: place.x, y: place.y), frame, false)
    }

    /// The same place from the top left corner of this display.
    func local(_ place: SketchPoint) -> SketchPoint {
        SketchPoint(x: place.x - Double(frame.minX), y: Double(frame.maxY) - place.y)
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
            for stroke in mark.strokes { draw(stroke: Array(stroke), color: mark.color) }
        }
        if let live { draw(stroke: live.0, color: live.1) }
        var numbers: [SketchRect] = []
        for mark in marks {
            let place = pill(of: mark, others: numbers)
            numbers.append(place)
            drawNumber(mark, at: place)
        }
    }

    private static let numberAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .bold),
        .foregroundColor: NSColor(white: 0.08, alpha: 1)
    ]

    /// Where a mark's number stands. The core works it out.
    private func pill(of mark: SketchMark, others: [SketchRect]) -> SketchRect {
        let textWidth = ("\(mark.number)" as NSString).size(withAttributes: SketchCanvas.numberAttributes).width
        return SketchPill.rect(points: mark.points, textWidth: Double(textWidth),
                               displayWidth: Double(bounds.width), displayHeight: Double(bounds.height), others: others)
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
    private func drawNumber(_ mark: SketchMark, at place: SketchRect) {
        let text = "\(mark.number)" as NSString
        let size = text.size(withAttributes: SketchCanvas.numberAttributes)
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
/// Done did, the count, the colour and the buttons. It takes no keyboard from the app in front and can be
/// dragged by its ground.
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
    /// Only while the mouse button could not be had.
    private let settings: NSButton

    init(target: SketchMode, screen: NSScreen?) {
        color = NSButton(title: SketchColor.pink.word, target: target, action: #selector(SketchMode.colorPressed(_:)))
        undo = NSButton(title: "Undo", target: target, action: #selector(SketchMode.undoPressed(_:)))
        clear = NSButton(title: "Clear", target: target, action: #selector(SketchMode.clearPressed(_:)))
        done = NSButton(title: "Done", target: target, action: #selector(SketchMode.donePressed(_:)))
        off = NSButton(title: "Turn off", target: target, action: #selector(SketchMode.offPressed(_:)))
        settings = NSButton(title: "Open System Settings", target: target, action: #selector(SketchMode.settingsPressed(_:)))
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
        settings.frame = NSRect(x: 14, y: 10, width: 200, height: 32)
        for button in [color, undo, clear, done, off, settings] {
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
        settings.isHidden = on
    }
}
