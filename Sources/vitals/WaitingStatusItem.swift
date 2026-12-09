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

    init(statusBar: NSStatusBar = .system, open: @escaping () -> Void) {
        self.statusBar = statusBar
        self.open = open
    }

    var button: NSStatusBarButton? { item?.button }

    func update(waiting: Int) {
        let badge = WaitingBadge(waiting: waiting)
        guard badge != self.badge else { return }
        self.badge = badge
        guard let badge else {
            if let item { statusBar.removeStatusItem(item) }
            item = nil
            return
        }
        let item = self.item ?? makeItem()
        Self.show(badge, on: item.button)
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
