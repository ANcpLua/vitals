import AppKit
import VitalsCore

/// "YOU n" in the menu bar: a status item of its own, there exactly while checklist items wait
/// for the person, and one click on it opens them.
///
/// Until 2026-12-09 the count was part of the readings' title, and a local event monitor
/// hit-tested the click against the text. On macOS 27.2 that click opened the menu instead
/// (seen with a real click on the installed app). The button's own target and action take it now.
@MainActor
final class WaitingStatusItem: NSObject {
    static let autosaveName = "dev.ancplua.vitals.waiting"

    private let statusBar: NSStatusBar
    private let open: () -> Void
    private var item: NSStatusItem?
    private(set) var badge: WaitingBadge?

    /// How far the readings' left edge is from the screen's right edge, and whether they are drawn. With it
    /// the item looks for a place where macOS draws it when it was folded away (`WaitingPlace`). Nil in
    /// checks, which have no readings.
    var readings: (() -> (left: Double, drawn: Bool)?)?
    private let defaults: UserDefaults
    /// AppKit keeps an item's place under this name, and reads it when the item is made.
    private static let placeKey = "NSStatusItem Preferred Position \(autosaveName)"
    /// The place tried last while the item is still folded.
    private var tried: Double?
    private var searched = false
    private var look: Timer?
    private var screens: (any NSObjectProtocol)?

    init(statusBar: NSStatusBar = .system, defaults: UserDefaults = .standard, open: @escaping () -> Void) {
        self.statusBar = statusBar
        self.defaults = defaults
        self.open = open
        super.init()
        // A display that comes or goes changes what fits into the menu bar. On 2026-12-26 the item was made at
        // the desk, on a wide display, and folded away when the laptop was opened alone.
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.item != nil else { return }
                self.searched = false
                self.tried = nil
                self.lookAtPlace(after: 2)
            }
        }
    }

    var button: NSStatusBarButton? { item?.button }

    func update(waiting: Int) {
        let badge = WaitingBadge(waiting: waiting)
        guard badge != self.badge else { return }
        self.badge = badge
        guard let badge else {
            if let item { statusBar.removeStatusItem(item) }
            item = nil
            look?.invalidate()
            look = nil
            tried = nil
            return
        }
        let made = self.item == nil
        let item = self.item ?? makeItem()
        Self.show(badge, on: item.button)
        if made { lookAtPlace(after: 0.8) }
    }

    /// macOS needs a moment to put a new item into the menu bar.
    private func lookAtPlace(after seconds: TimeInterval) {
        look?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeStep() }
        }
        look = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// One look at whether the item is drawn. Folded away while the readings show, it is made again with a
    /// saved place further right, until it is drawn or no place is left. One search per run of the app.
    private func placeStep() {
        look = nil
        guard let item, let badge, let window = item.button?.window, let readings = readings?(), readings.drawn,
              !window.occlusionState.contains(.visible) else {
            tried = nil
            return
        }
        let place: Double
        if let tried {
            guard let next = WaitingPlace.next(after: tried) else { return }
            place = next
        } else {
            guard !searched else { return }
            searched = true
            place = WaitingPlace.first(readingsLeft: readings.left)
        }
        tried = place
        defaults.set(place, forKey: Self.placeKey)
        statusBar.removeStatusItem(item)
        self.item = nil
        Self.show(badge, on: makeItem().button)
        lookAtPlace(after: 0.7)
    }

    private func makeItem() -> NSStatusItem {
        let item = statusBar.statusItem(withLength: NSStatusItem.variableLength)
        // The saved name keeps the place the person drags it to across the times it comes and goes.
        item.autosaveName = Self.autosaveName
        item.button?.target = self
        item.button?.action = #selector(pressed)
        self.item = item
        return item
    }

    /// A filled capsule with the count cut out of it. As a template image it takes the menu bar's
    /// own ink, dark on a light bar and light on a dark one, which is none of the readings' colours,
    /// and the shape says button. No tooltip: one that changed while shown stayed stuck on macOS 27.2.
    static func show(_ badge: WaitingBadge, on button: NSStatusBarButton?) {
        guard let button else { return }
        button.image = capsule(badge.title)
        button.imagePosition = .imageOnly
        button.toolTip = nil
        button.setAccessibilityLabel(badge.accessibilityLabel)
    }

    static func capsule(_ text: String) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.black
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let size = NSSize(width: ceil(textSize.width) + 14, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            NSGraphicsContext.current?.cgContext.setBlendMode(.destinationOut)
            (text as NSString).draw(at: NSPoint(x: (rect.width - textSize.width) / 2,
                                                y: (rect.height - textSize.height) / 2),
                                    withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func pressed() { open() }
}
