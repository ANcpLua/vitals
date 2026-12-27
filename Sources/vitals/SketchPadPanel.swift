import AppKit
import VitalsCore

/// The window behind the launcher's Sketch button (Alexander, 2026-12-26: "quasi wie ein scratchpad für
/// zeichner"). A button puts an arrow or a right angle on the paper, and the right mouse button moves it or
/// draws beside it. It stays open until it is closed and does nothing by itself. Nothing is saved: what is on
/// the paper lasts until Clear or until Vitals ends.
@MainActor
final class SketchPadPanel: NSPanel {
    private let paper = SketchPadView()
    private let lock = NSButton(title: "Lock position", target: nil, action: nil)
    private let draw = NSButton(title: "Draw on screen", target: nil, action: nil)
    private let toggleDrawing: @MainActor () -> Void
    private var itemButtons: [NSButton] = []
    private var shapeButtons: [NSButton] = []

    init(toggleDrawing: @escaping @MainActor () -> Void) {
        self.toggleDrawing = toggleDrawing
        super.init(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Sketch pad"
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
        build()
        center()
        setFrameAutosaveName("SketchPad")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func toggle() {
        if isVisible {
            close()
        } else {
            makeKeyAndOrderFront(nil)
            makeFirstResponder(paper)
        }
    }

    /// Whether drawing on the screen is on, for the button that switches it.
    func show(_ state: SketchState) {
        draw.state = state == .on ? .on : .off
    }

    /// While Sketch is on, its program takes the right mouse button from every window, so a drag that begins on
    /// the paper comes from there. `place` is counted from the bottom left of the main display.
    func rightPressed(_ place: NSPoint) -> Bool {
        guard isVisible, NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: 0) == windowNumber,
              paper.bounds.contains(paper.place(onScreen: place)) else { return false }
        paper.press(paper.place(onScreen: place), draws: true)
        return true
    }

    func rightDragged(_ place: NSPoint) { paper.drag(to: paper.place(onScreen: place)) }
    func rightReleased() { paper.release() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func build() {
        func button(_ title: String, _ key: String, _ help: String, _ action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            button.keyEquivalent = key
            button.keyEquivalentModifierMask = []
            button.toolTip = help
            button.setAccessibilityHelp(help)
            return button
        }
        let smaller = button("Smaller", "-", "Makes the selected shape smaller (−). So do scrolling and pinching over it.", #selector(smallerPressed(_:)))
        let bigger = button("Bigger", "+", "Makes the selected shape bigger (+). So do scrolling and pinching over it.", #selector(biggerPressed(_:)))
        let remove = button("Remove", "", "Takes away the selected shape, or what came last (⌫).", #selector(removePressed(_:)))
        let clear = button("Clear", "", "Empties the paper.", #selector(clearPressed(_:)))
        let copy = button("Copy", "", "Puts the paper on the clipboard, as a picture and in words.", #selector(copyPressed(_:)))
        shapeButtons = [smaller, bigger]
        itemButtons = [remove, clear, copy]
        for (toggle, help, action) in [(lock, "Keeps the window in its place. Its size can still be changed.", #selector(lockPressed(_:))),
                                       (draw, "The right mouse button draws everywhere (⌃⌥H).", #selector(drawPressed(_:)))] {
            toggle.setButtonType(.pushOnPushOff)
            toggle.bezelStyle = .rounded
            toggle.target = self
            toggle.action = action
            toggle.toolTip = help
            toggle.setAccessibilityHelp(help)
        }

        func row(_ leading: [NSButton], _ trailing: [NSButton]) -> NSStackView {
            let row = NSStackView()
            row.setViews(leading, in: .leading)
            row.setViews(trailing, in: .trailing)
            return row
        }
        let rows = NSStackView(views: [
            row([button("Arrow", "a", "Puts an arrow on the paper (A).", #selector(arrowPressed(_:))),
                 button("Right angle", "r", "Puts a right angle on the paper (R).", #selector(anglePressed(_:)))],
                [smaller, bigger, remove]),
            row([draw, lock], [clear, copy])
        ])
        rows.orientation = .vertical
        rows.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        rows.setHuggingPriority(.required, for: .vertical)
        let content = NSView()
        for view in [paper, rows] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor).isActive = true
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            paper.topAnchor.constraint(equalTo: content.topAnchor),
            paper.bottomAnchor.constraint(equalTo: rows.topAnchor),
            rows.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            paper.heightAnchor.constraint(greaterThanOrEqualToConstant: 160)
        ])
        for row in rows.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -24).isActive = true
        }
        contentView = content
        paper.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        for button in shapeButtons { button.isEnabled = paper.pad.selected != nil }
        for button in itemButtons { button.isEnabled = !paper.pad.items.isEmpty }
    }

    private func add(_ kind: SketchPad.Kind) {
        paper.pad.add(kind, width: Double(paper.bounds.width), height: Double(paper.bounds.height))
        makeFirstResponder(paper)
    }

    @objc private func arrowPressed(_ sender: Any?) { add(.arrow) }
    @objc private func anglePressed(_ sender: Any?) { add(.rightAngle) }
    @objc private func smallerPressed(_ sender: Any?) { paper.pad.scale(by: 1 / 1.15) }
    @objc private func biggerPressed(_ sender: Any?) { paper.pad.scale(by: 1.15) }
    @objc private func removePressed(_ sender: Any?) { paper.pad.remove() }
    @objc private func clearPressed(_ sender: Any?) { paper.pad.clear() }
    @objc private func drawPressed(_ sender: Any?) { toggleDrawing() }

    @objc private func lockPressed(_ sender: Any?) {
        isMovable = lock.state == .off
        // A push button never shows its alternateTitle (seen on the installed app, 2026-12-27).
        lock.title = isMovable ? "Lock position" : "Position locked"
    }

    @objc private func copyPressed(_ sender: Any?) {
        guard let png = paper.picture() else { return }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString(paper.pad.text(width: Double(paper.bounds.width), height: Double(paper.bounds.height)), forType: .string)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }
}

/// The paper. The right button takes a shape or draws, the left one takes a shape or moves the window.
final class SketchPadView: NSView {
    var pad = SketchPad() {
        didSet {
            guard pad != oldValue else { return }
            elements = []
            needsDisplay = true
            onChange?()
            if pad.items.count != oldValue.items.count { NSAccessibility.post(element: self, notification: .layoutChanged) }
        }
    }
    var onChange: (() -> Void)?
    private var showsSelection = true
    private var elements: [SketchPadElement] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func place(onScreen place: NSPoint) -> NSPoint {
        guard let window else { return .zero }
        return convert(window.convertPoint(fromScreen: place), from: nil)
    }

    @discardableResult
    func press(_ place: NSPoint, draws: Bool) -> Bool {
        pad.press(SketchPoint(x: place.x, y: place.y), draws: draws)
    }

    func drag(to place: NSPoint) { pad.drag(to: SketchPoint(x: place.x, y: place.y)) }
    func release() { pad.release() }

    private func place(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    override func rightMouseDown(with event: NSEvent) { press(place(event), draws: true) }
    override func rightMouseDragged(with event: NSEvent) { drag(to: place(event)) }
    override func rightMouseUp(with event: NSEvent) { release() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if !press(place(event), draws: false), window?.isMovable == true { window?.performDrag(with: event) }
    }
    override func mouseDragged(with event: NSEvent) { drag(to: place(event)) }
    override func mouseUp(with event: NSEvent) { release() }

    override func scrollWheel(with event: NSEvent) {
        // A wheel counts lines and a trackpad points.
        scale(by: exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.005 : 0.05)), event)
    }

    override func magnify(with event: NSEvent) {
        scale(by: 1 + Double(event.magnification), event)
    }

    /// Scales the shape under the pointer, or the selected one.
    private func scale(by factor: Double, _ event: NSEvent) {
        let at = place(event)
        if let index = pad.shape(at: SketchPoint(x: at.x, y: at.y)) { pad.select(index) }
        pad.scale(by: factor)
    }

    override func keyDown(with event: NSEvent) {
        let step = event.modifierFlags.contains(.shift) ? 20.0 : 4.0
        switch event.specialKey {
        case .leftArrow: pad.move(x: -step, y: 0)
        case .rightArrow: pad.move(x: step, y: 0)
        case .upArrow: pad.move(x: 0, y: -step)
        case .downArrow: pad.move(x: 0, y: step)
        case .delete, .backspace, .deleteForward: pad.remove()
        default: super.keyDown(with: event)
        }
    }

    /// The paper as a PNG, without the handle of the selected shape.
    func picture() -> Data? {
        showsSelection = false
        defer { showsSelection = true }
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    override func draw(_ dirtyRect: NSRect) {
        SketchCanvas.ground.setFill()
        bounds.fill()
        for item in pad.items {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            item.color.nsColor.setStroke()
            if item.kind != .stroke {
                let glow = NSShadow()
                glow.shadowColor = item.color.nsColor
                glow.shadowBlurRadius = 9
                glow.set()
            }
            for line in item.lines {
                let path = NSBezierPath()
                path.lineWidth = 3.5
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                for (index, point) in line.enumerated() {
                    let point = NSPoint(x: point.x, y: point.y)
                    if index == 0 { path.move(to: point) } else { path.line(to: point) }
                }
                path.stroke()
            }
        }
        if showsSelection, let selected = pad.selected {
            let end = pad.items[selected].end
            let handle = NSBezierPath(ovalIn: NSRect(x: end.x - 6, y: end.y - 6, width: 12, height: 12))
            NSColor.white.setFill()
            handle.fill()
            pad.items[selected].color.nsColor.setStroke()
            handle.lineWidth = 2
            handle.stroke()
        }
        if pad.items.isEmpty {
            let hint = "Press Arrow or Right angle. The right mouse button moves a shape and draws on empty paper.\n"
                + "Scroll over a shape to change its size, drag its white dot to turn it."
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            (hint as NSString).draw(in: bounds.insetBy(dx: 30, dy: max(0, bounds.height / 2 - 30)), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white.withAlphaComponent(0.75), .paragraphStyle: style
            ])
        }
    }

    // Every shape and stroke is an element of its own, so that VoiceOver and an agent can read and select it.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .layoutArea }
    override func accessibilityLabel() -> String? {
        pad.items.isEmpty ? "Paper, empty" : "Paper, \(pad.items.count) drawn"
    }
    override func accessibilityChildren() -> [Any]? {
        if elements.isEmpty { elements = pad.items.indices.map { SketchPadElement(paper: self, index: $0) } }
        return elements
    }

    /// Where an item stands on the screen.
    fileprivate func frame(of index: Int) -> NSRect {
        guard let window, pad.items.indices.contains(index) else { return .zero }
        let points = pad.items[index].lines.flatMap { $0 }
        let xs = points.map(\.x), ys = points.map(\.y)
        let left = xs.min() ?? 0, top = ys.min() ?? 0
        let box = NSRect(x: left, y: top, width: max(8, (xs.max() ?? left) - left), height: max(8, (ys.max() ?? top) - top))
        return window.convertToScreen(convert(box, to: nil))
    }
}

/// One item on the paper. A press selects a shape. AppKit declares an accessibility element's methods without
/// an actor and calls them on the main thread, so the class has none either and its answers take the main actor.
private final class SketchPadElement: NSAccessibilityElement {
    private weak var paper: SketchPadView?
    private let index: Int

    @MainActor
    init(paper: SketchPadView, index: Int) {
        self.paper = paper
        self.index = index
        super.init()
        setAccessibilityParent(paper)
        setAccessibilityRole(paper.pad.items[index].kind == .stroke ? .image : .button)
        setAccessibilityLabel(paper.pad.words(index))
        setAccessibilityValue(paper.pad.selected == index ? "selected" : "")
    }

    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { [paper, index] in paper?.frame(of: index) ?? .zero }
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [paper, index] in
            paper?.pad.select(index)
            return paper?.pad.selected == index
        }
    }
}
