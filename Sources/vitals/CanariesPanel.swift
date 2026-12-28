import AppKit
import AVFoundation
import VitalsCore
import VitalsKernel

/// The launcher button and its window, which exists only while it is open.
@MainActor
final class CanariesFeature {
    private(set) var panel: CanariesPanel?
    var onStatusChange: (@MainActor () -> Void)?

    private var watch = TestWatch()
    private let testRuns = TestRunsMenu()
    private(set) var warningPanel: CanaryWarningPanel?

    var slice: LauncherSlice {
        let toggleWindow: @MainActor () -> Void = { [weak self] in self?.toggle() }
        return LauncherSlice(id: "canaries") { [weak self] in
            LauncherEntry(id: "canaries", name: "Canaries", caption: "Canaries", face: .symbol("bird.fill"),
                          status: .canaries(self?.watch.warning), open: toggleWindow)
        }
    }

    /// Closes the window that has the keyboard. One that is closed, or lies behind another, comes to the front.
    /// - Parameter activating: False leaves the application in front where it is and makes no sound; the checks use it.
    func toggle(activating: Bool = true) {
        // Whoever opens the birds has seen the one that warns. This is also the way to close it with the keyboard.
        warningPanel?.close()
        if let panel, panel.isKeyWindow || !activating {
            panel.close()
            return
        }
        let panel = panel ?? CanariesPanel(sound: activating ? CanarySound() : nil)
        self.panel = panel
        panel.openTestRuns = { [testRuns] in testRuns.toggle() }
        panel.onClosed = { [weak self, weak panel] in
            if self?.panel === panel { self?.panel = nil }
        }
        panel.open(activating: activating)
    }
}

extension CanariesFeature {
    /// Every reading of the menu bar passes through here. Command lines are read only once the load has lasted.
    func record(_ sample: Snapshot, now: Double = ProcessInfo.processInfo.systemUptime, heat: Int = ThermalPressure.level,
                runs: (Snapshot) -> [TestRun] = TestRunReader.runs, mayShow: () -> Bool = { CanaryWarningPanel.menuBarIsShown }) {
        guard let used = sample.cpuPercent else { return }
        let before = watch.warning, load = used / 100 / Double(max(1, sample.cores))
        let looks = watch.wantsLook(at: now, load: load, heat: heat)
        let found = looks ? runs(sample) : nil
        let comes = watch.step(at: now, load: load, cores: Int(sample.cores), runs: found, used: used, mayShow: mayShow())
        if let warning = watch.warning {
            if comes {
                let panel = warningPanel ?? CanaryWarningPanel()
                panel.onClosed = { [weak self, weak panel] in if self?.warningPanel === panel { self?.warningPanel = nil } }
                warningPanel = panel
                panel.show(warning)
            } else {
                warningPanel?.update(warning)
            }
        } else {
            warningPanel?.close()
        }
        if (before == nil) != (watch.warning == nil) { onStatusChange?() }
    }
}

/// Five birds on a branch and six pictures of their day. Nothing moves until a bird is pressed, and what
/// it starts ends by itself after two seconds or with the window.
@MainActor
final class CanariesPanel: NSPanel {
    let scene = CanaryScene()
    private(set) var gallery: CanaryGallery?
    private let paintingsFolder: URL
    private let sound: CanarySound?
    private var singing: [Int: Task<Void, Never>] = [:]
    var openTestRuns: @MainActor () -> Void = {}
    fileprivate var onClosed: (@MainActor () -> Void)?

    init(sound: CanarySound?, paintings: URL = CanaryPaintingFile.folder) {
        self.sound = sound
        paintingsFolder = paintings
        super.init(contentRect: NSRect(x: 0, y: 0, width: CanaryScene.design.width * 0.8, height: CanaryScene.design.height * 0.8),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Canaries"
        // The drawing is a sunny day, whatever the Mac's appearance is.
        appearance = NSAppearance(named: .aqua)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentAspectRatio = CanaryScene.design
        // Smaller, and the captions could no longer be read.
        contentMinSize = NSSize(width: CanaryScene.design.width * 0.75, height: CanaryScene.design.height * 0.75)
        autorecalculatesKeyViewLoop = true
        contentView = scene
        for (index, bird) in scene.birds.enumerated() { bird.press = { [weak self] in self?.sing(index) } }
        scene.singAll.target = self
        scene.singAll.action = #selector(singAllPressed)
        scene.testRuns.target = self
        scene.testRuns.action = #selector(testRunsPressed)
        scene.paintings.target = self
        scene.paintings.action = #selector(paintingsPressed)
    }

    override var canBecomeKey: Bool { true }

    func open(activating: Bool) {
        if !isVisible {
            if !setFrameUsingName("VitalsCanaries") { center() }
            // A window that was only made, as for a preview, leaves no place behind.
            if activating { setFrameAutosaveName("VitalsCanaries") }
        }
        if activating {
            NSApp.activate()
            makeKeyAndOrderFront(nil)
            // A choice in the status menu can leave the other application active.
            orderFrontRegardless()
        } else {
            orderFront(nil)
        }
        makeFirstResponder(nil)
    }

    /// The gallery takes the place of the birds, which fall silent, and is let go of on the way back.
    @objc private func paintingsPressed() {
        quiet()
        let gallery = CanaryGallery(folder: paintingsFolder)
        gallery.birds.target = self
        gallery.birds.action = #selector(birdsPressed)
        self.gallery = gallery
        contentView = gallery
        makeFirstResponder(nil)
    }

    @objc private func birdsPressed() {
        gallery = nil
        contentView = scene
        makeFirstResponder(nil)
    }

    override func keyDown(with event: NSEvent) {
        if gallery?.take(event) != true { super.keyDown(with: event) }
    }

    @objc private func testRunsPressed() { openTestRuns() }

    @objc private func singAllPressed() {
        for index in scene.birds.indices { sing(index, after: Canaries.start(ofBird: index)) }
    }

    /// A second press while it sings starts the song again.
    private func sing(_ index: Int, after delay: Double = 0) {
        singing[index]?.cancel()
        singing[index] = Task { [weak self] in
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                self?.scene.birds[index].sing()
                self?.sound?.play(index)
                try await Task.sleep(for: .seconds(Canaries.singingSeconds))
            } catch { return }
            self?.scene.birds[index].stop()
            self?.sound?.stop(index)
            self?.singing[index] = nil
        }
    }

    private func quiet() {
        singing.values.forEach { $0.cancel() }
        singing = [:]
        scene.birds.forEach { $0.stop() }
        sound?.stopAll()
    }

    override func close() {
        let wasVisible = isVisible
        quiet()
        super.close()
        if wasVisible {
            // AppKit still uses the window in the call that closes it.
            DispatchQueue.main.async { [self] in onClosed?() }
        }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A player for each bird that sings now. Without one there is no sound and nothing that could cost.
@MainActor
final class CanarySound {
    private var players: [Int: AVAudioPlayer] = [:]

    func play(_ index: Int) {
        do {
            let player = try AVAudioPlayer(data: CanaryNote.wav(Canaries.birds[index].song))
            players[index]?.stop()
            players[index] = player
            player.play()
        } catch {
            Printer.err("canaries: \(error.localizedDescription)")
        }
    }

    func stop(_ index: Int) { players.removeValue(forKey: index)?.stop() }

    func stopAll() {
        players.values.forEach { $0.stop() }
        players = [:]
    }
}

/// Everything in the window. It is laid out in points of the design and scaled to the window.
@MainActor
final class CanaryScene: NSView {
    static let design = NSSize(width: 1_200, height: 832)
    private static let side: CGFloat = 48
    /// The birds' right or left edge on the branch, their size, and whether they look to the left.
    private static let perches: [(x: CGFloat, scale: CGFloat, looksLeft: Bool)] = [
        (40, 0.98, false), (262, 1.02, false), (500, 1.12, false), (950, 1, true), (1_165, 0.95, true)
    ]

    let birds = zip(Canaries.birds, perches).map { CanaryView($0, looksLeft: $1.looksLeft) }
    let pictures = Canaries.pictures.map { CanaryPictureView($0) }
    let singAll = CanaryButton(title: Canaries.singAll, target: nil, action: nil)
    let testRuns = CanaryButton(title: "Test runs", target: nil, action: nil)
    let paintings = CanaryButton(title: "Pictures", target: nil, action: nil)
    private let headline = CanaryScene.label(Canaries.headline)
    private let hint = CanaryScene.label(Canaries.hint)
    private let dayTitle = CanaryScene.label(Canaries.dayTitle)
    private let captions = Canaries.pictures.map { CanaryScene.label($0.caption) }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.design))
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        for view in [headline, hint, singAll, testRuns, paintings] + birds + [dayTitle] + pictures + captions { addSubview(view) }
        // The picture says its caption itself.
        captions.forEach { $0.alignment = .center; $0.setAccessibilityElement(false) }
        for button in [singAll, testRuns, paintings] {
            button.isBordered = false
            button.focusRingType = .none
        }
    }

    required init?(coder: NSCoder) { nil }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight, _ design: NSFontDescriptor.SystemDesign = .rounded) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.textColor = CanaryArt.ink
        return label
    }

    override func draw(_ dirtyRect: NSRect) {
        CanaryArt.sun.setFill()
        bounds.fill()
        CanaryArt.draw(in: bounds, design: Self.design) { $0.sky() }
    }

    override func layout() {
        super.layout()
        let scale = bounds.width / Self.design.width
        func place(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            view.frame = NSRect(x: x * scale, y: bounds.height - (y + height) * scale, width: width * scale, height: height * scale)
        }
        func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont { Self.font(size * scale, weight) }
        headline.font = font(46, .bold)
        hint.font = font(21, .medium)
        dayTitle.font = font(32, .bold)
        [singAll, testRuns, paintings].forEach { $0.font = font(19, .semibold) }
        captions.forEach { $0.font = font(17, .semibold) }
        place(headline, Self.side - 2, 26, 700, 58)
        place(hint, Self.side, 86, 600, 30)
        place(singAll, Self.side - 6, 126, 226, 60)
        place(testRuns, Self.side + 226, 126, 150, 60)
        place(paintings, Self.side + 382, 126, 150, 60)
        for (bird, perch) in zip(birds, Self.perches) {
            let size = CanaryArt.birdSize
            place(bird, perch.looksLeft ? perch.x - size.width * perch.scale : perch.x, CanaryArt.branch - 184 * perch.scale,
                  size.width * perch.scale, size.height * perch.scale)
        }
        place(dayTitle, Self.side, 552, 700, 42)
        let gap: CGFloat = 18
        let side = (Self.design.width - 2 * Self.side - gap * CGFloat(pictures.count - 1)) / CGFloat(pictures.count)
        for (index, picture) in pictures.enumerated() {
            let x = Self.side + CGFloat(index) * (side + gap)
            place(picture, x, 604, side, side)
            place(captions[index], x - gap / 2, 604 + side + 8, side + gap, 26)
        }
    }
}

/// One bird: a button that sings.
@MainActor
final class CanaryView: CanaryPressView {
    private let bird: Canary
    private let looksLeft: Bool
    private let figure = CALayer()
    private let notes = [CALayer(), CALayer()]
    private var images: [Bool: CGImage] = [:]
    private var drawnScale: CGFloat = 0
    private(set) var isSinging = false

    init(_ bird: Canary, looksLeft: Bool) {
        self.bird = bird
        self.looksLeft = looksLeft
        super.init(label: bird.name, help: "Press to hear it sing.")
        // The hop starts at the feet.
        figure.anchorPoint = CGPoint(x: 0.5, y: 0)
        ([figure] + notes).forEach { layer?.addSublayer($0) }
        notes.forEach { $0.opacity = 0 }
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Singing

    func sing() {
        show(singing: true)
        notes.forEach { $0.removeAllAnimations() }
        figure.removeAllAnimations()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            unanimated { notes.forEach { $0.opacity = 1 } }
            return
        }
        let unit = bounds.width / CanaryArt.birdSize.width
        let hop = CAKeyframeAnimation(keyPath: "transform")
        hop.values = [CATransform3DIdentity, CATransform3DScale(CATransform3DMakeTranslation(0, 9 * unit, 0), 0.98, 1.04, 1), CATransform3DIdentity]
        hop.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        hop.duration = 0.42
        hop.repeatCount = 4
        figure.add(hop, forKey: "hop")
        for (index, note) in notes.enumerated() {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]
            fade.keyTimes = [0, 0.25, 1]
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = -16 * unit
            rise.toValue = 44 * unit
            let both = CAAnimationGroup()
            both.animations = [fade, rise]
            both.duration = 1.7
            both.beginTime = note.convertTime(CACurrentMediaTime(), from: nil) + Double(index) * 0.35
            both.timingFunction = CAMediaTimingFunction(name: .easeOut)
            note.add(both, forKey: "rise")
        }
    }

    func stop() {
        guard isSinging else { return }
        show(singing: false)
        figure.removeAllAnimations()
        notes.forEach { $0.removeAllAnimations() }
        unanimated { notes.forEach { $0.opacity = 0 } }
    }

    private func show(singing: Bool) {
        let changed = isSinging != singing
        isSinging = singing
        unanimated { figure.contents = images[singing] }
        if changed { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    // MARK: Drawing

    override func layout() {
        super.layout()
        let size = CanaryArt.birdSize
        let unit = bounds.width / size.width
        let scale = unit * (window?.backingScaleFactor ?? 2)
        guard scale > 0 else { return }
        unanimated {
            figure.bounds = bounds
            figure.position = CGPoint(x: bounds.midX, y: 0)
            let noteSize = CanaryArt.noteSize
            for (note, place) in zip(notes, [CGPoint(x: 173, y: 14), CGPoint(x: 197, y: 36)]) {
                note.bounds = CGRect(x: 0, y: 0, width: noteSize.width * unit, height: noteSize.height * unit)
                note.position = CGPoint(x: (looksLeft ? size.width - place.x : place.x) * unit, y: (size.height - place.y) * unit)
            }
            layer?.cornerRadius = 30 * unit
            guard scale != drawnScale else { return }
            drawnScale = scale
            for singing in [false, true] {
                images[singing] = CanaryArt.image(design: size, scale: scale) { art in
                    if looksLeft {
                        art.context.translateBy(x: size.width, y: 0)
                        art.context.scaleBy(x: -1, y: 1)
                    }
                    art.bird(bird.plumage, singing ? .singing : .sitting)
                }
            }
            figure.contents = images[isSinging]
            let note = CanaryArt.image(design: noteSize, scale: scale) { $0.note() }
            notes.forEach { $0.contents = note }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func accessibilityValue() -> Any? { Canaries.state(singing: isSinging) }
}

/// Something drawn that is pressed: by a click, by Space or Return, by VoiceOver.
@MainActor
class CanaryPressView: NSView {
    var focusWidth: CGFloat { 4 }
    var press: @MainActor () -> Void = {}

    init(label: String, help: String) {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityHelp(help)
    }

    required init?(coder: NSCoder) { nil }

    func unanimated(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func showFocus(_ focused: Bool) {
        unanimated {
            layer?.borderColor = CanaryArt.ink.cgColor
            layer?.borderWidth = focused ? focusWidth : 0
        }
    }

    /// A click needs no ring; the keyboard and VoiceOver do.
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown }
    /// Also while Keyboard navigation is off in System Settings, as macOS has it.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func becomeFirstResponder() -> Bool { showFocus(true); return true }
    override func resignFirstResponder() -> Bool { showFocus(false); return true }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    override func keyDown(with event: NSEvent) {
        guard ["\r", " ", "\u{3}"].contains(event.charactersIgnoringModifiers) else { return super.keyDown(with: event) }
        if !event.isARepeat { press() }
    }

    override func accessibilityPerformPress() -> Bool { press(); return true }
}

/// The dark button on the sky.
@MainActor
final class CanaryButton: NSButton {
    /// White with a dark line, where the picture beside it should be what one sees first.
    var isQuiet = false { didSet { needsDisplay = true } }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func keyDown(with event: NSEvent) {
        if ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers) { performClick(nil) } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let gap = bounds.height * 0.1
        let shape = bounds.insetBy(dx: gap, dy: gap)
        let capsule = NSBezierPath(roundedRect: shape, xRadius: shape.height / 2, yRadius: shape.height / 2)
        let isLight = isQuiet && !isHighlighted
        (isLight ? NSColor.white : isHighlighted ? .black : CanaryArt.ink).setFill()
        capsule.fill()
        if isQuiet {
            CanaryArt.ink.setStroke()
            capsule.lineWidth = Palette.increaseContrast ? 2 : 1
            capsule.stroke()
        }
        if window?.firstResponder === self {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            ring.lineWidth = 3
            CanaryArt.ink.setStroke()
            ring.stroke()
        }
        let text = NSAttributedString(string: title, attributes: [.font: font ?? .systemFont(ofSize: 15), .foregroundColor: isLight ? CanaryArt.ink : .white])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// One picture of the day. VoiceOver reads its caption and what it shows.
@MainActor
final class CanaryPictureView: NSView {
    private let picture: CanaryPicture

    init(_ picture: CanaryPicture) {
        self.picture = picture
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("\(picture.caption). \(picture.text)")
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.width * 22 / 300
        // Under Increase contrast an edge parts the picture from the yellow ground.
        layer?.borderColor = CanaryArt.ink.cgColor
        layer?.borderWidth = Palette.increaseContrast ? 2 : 0
    }

    override func draw(_ dirtyRect: NSRect) {
        CanaryArt.draw(in: bounds, design: CanaryArt.pictureSize) { $0.picture(picture.scene) }
    }
}
