import AppKit
import VitalsCore

/// The canary that warns: a small window below the menu bar that comes by itself while tests keep the Mac busy.
/// It makes no sound, takes no keyboard from the app in front, stands still and ends nothing.
@MainActor
final class CanaryWarningPanel: NSPanel {
    private static let size = NSSize(width: 440, height: 218)
    let closeButton = CanaryButton(title: "Close", target: nil, action: nil)
    private let scene = CanaryWarningView()
    var onClosed: (@MainActor () -> Void)?

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Canary warning"
        appearance = NSAppearance(named: .aqua)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace]
        autorecalculatesKeyViewLoop = true
        scene.frame = NSRect(origin: .zero, size: Self.size)
        contentView = scene
        closeButton.isBordered = false
        closeButton.focusRingType = .none
        closeButton.font = .systemFont(ofSize: 13, weight: .semibold)
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        closeButton.frame = NSRect(x: Self.size.width - 108, y: 20, width: 84, height: 34)
        scene.addSubview(closeButton)
    }

    /// Only after a click in it, so that Escape works then. It never asks for the keyboard itself.
    override var canBecomeKey: Bool { true }

    /// Whether the display with the menu bar shows it. A full-screen app hides it, and a film is not disturbed.
    static var menuBarIsShown: Bool {
        guard let screen = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return true }
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let place = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { return false }
            return place.minX == 0 && place.minY == 0 && place.width == screen.frame.width
        }
    }

    func update(_ warning: CanaryWarning) { scene.warning = warning }

    func show(_ warning: CanaryWarning) {
        update(warning)
        if let visible = NSScreen.screens.first?.visibleFrame {
            setFrameOrigin(NSPoint(x: visible.maxX - frame.width - 12, y: visible.maxY - frame.height - 8))
        }
        orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: warning.spoken, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
    }

    @objc private func closePressed() { close() }
    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        super.close()
        // AppKit still uses the window in the call that closes it.
        DispatchQueue.main.async { [self] in onClosed?() }
    }

    func png() throws -> Data {
        scene.layoutSubtreeIfNeeded()
        guard let rep = scene.bitmapImageRepForCachingDisplay(in: scene.bounds) else { throw CocoaError(.fileWriteUnknown) }
        scene.cacheDisplay(in: scene.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }
}

/// The bird on the left and its speech bubble. Drawn anew only when what it says changes.
@MainActor
private final class CanaryWarningView: NSView {
    var warning = CanaryWarning.example {
        didSet {
            guard warning != oldValue else { return }
            needsDisplay = true
            setAccessibilityLabel(warning.spoken)
        }
    }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(warning.spoken)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let ground = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 20, yRadius: 20)
        CanaryArt.color(0xff9480).setFill()
        ground.fill()
        if Palette.increaseContrast {
            CanaryArt.ink.setStroke()
            ground.lineWidth = 2
            ground.stroke()
        }
        // With room above the head for the raised feathers.
        CanaryArt.draw(in: NSRect(x: 6, y: 12, width: 150, height: 168), design: NSSize(width: 200, height: 224)) { art in
            art.context.translateBy(x: 0, y: 16)
            art.bird(.lemon, .scolding)
        }

        let bubble = NSRect(x: 160, y: 14, width: bounds.width - 174, height: bounds.height - 28)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: bubble, xRadius: 14, yRadius: 14).fill()
        let tip = NSBezierPath()
        tip.move(to: NSPoint(x: bubble.minX + 2, y: 146))
        tip.line(to: NSPoint(x: bubble.minX - 16, y: 130))
        tip.line(to: NSPoint(x: bubble.minX + 2, y: 124))
        tip.fill()

        let left = bubble.minX + 14, width = bubble.width - 28
        var top = bubble.maxY - 10
        func write(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, x: CGFloat = left, width: CGFloat = width, right: Bool = false) -> CGFloat {
            let style = NSMutableParagraphStyle()
            style.alignment = right ? .right : .left
            let words = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                                      .foregroundColor: CanaryArt.ink, .paragraphStyle: style])
            let height = words.boundingRect(with: NSSize(width: width, height: 200), options: .usesLineFragmentOrigin).height.rounded(.up)
            words.draw(with: NSRect(x: x, y: top - height, width: width, height: height), options: .usesLineFragmentOrigin)
            return height
        }
        top -= write(CanaryWarning.headline, 17, .bold) + 2
        top -= write(warning.loadText, 13, .medium) + 5
        for bar in warning.bars {
            _ = write("\(bar.percent) %", 12, .semibold, right: true)
            let height = write(bar.command, 12, .medium, width: 104)
            let track = NSRect(x: left + 106, y: top - height + 3, width: width - 106 - 42, height: height - 6)
            CanaryArt.color(0xe3dfd0).setFill()
            NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
            CanaryArt.color(0xd8412b).setFill()
            let share = NSRect(origin: track.origin, size: NSSize(width: max(8, track.width * CGFloat(min(100, bar.percent)) / 100), height: track.height))
            NSBezierPath(roundedRect: share, xRadius: 4, yRadius: 4).fill()
            top -= height + 3
        }
        top -= 3
        _ = write(CanaryWarning.question, 12, .medium, width: width - 76)
    }
}
