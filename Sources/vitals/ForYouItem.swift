import AppKit
import VitalsCore

/// **For you** in the menu bar: a traffic light with a number for each colour of **I have time** of which something
/// waits. It is there exactly while that is so, and one click on it opens the board.
///
/// Until 2026-12-09 the count was part of the readings' title, and a local event monitor hit-tested the click against
/// the text. On macOS 27.2 that click opened the menu instead (seen with a real click on the installed app). A status
/// item of its own with its button's own action takes it since.
@MainActor
final class ForYouItem: NSObject {
    private static let name = "dev.ancplua.vitals.for-you"
    private let statusBar: NSStatusBar
    private let defaults: UserDefaults
    /// The app's own item, beside which the light belongs.
    private let readings: NSStatusItem?
    /// How far an item's left edge stands from the screen's right edge, and nil while macOS does not draw the item.
    private let left: (NSStatusItem?) -> Double?
    private let open: () -> Void
    private var item: NSStatusItem?
    private var light: ForYou?
    private var search: Task<Void, Never>?
    /// One search for each run and display. So a light that somebody drags behind the arrow comes out once and then stays.
    private var searched = false

    init(statusBar: NSStatusBar = .system, defaults: UserDefaults = .standard,
         beside readings: NSStatusItem? = nil, left: @escaping (NSStatusItem?) -> Double? = { ForYouItem.left(of: $0) }, open: @escaping () -> Void) {
        self.statusBar = statusBar
        self.defaults = defaults
        self.readings = readings
        self.left = left
        self.open = open
        super.init()
        // On 2026-12-26 the item was made at the desk, on a wide display, and folded away when the laptop was opened alone.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endSearch()
                self?.findPlace()
            }
        }
    }

    var button: NSStatusBarButton? { item?.button }

    func show(_ light: ForYou?) {
        guard light != self.light else { return }
        self.light = light
        if light == nil {
            endSearch()
            remove()
        } else if item == nil {
            make()
            findPlace()
        } else {
            draw()
        }
    }

    private func make() {
        keepPlace()
        let item = statusBar.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.name
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(pressed)
        self.item = item
        draw()
    }

    private func remove() {
        guard let item else { return }
        keepPlace()
        self.item = nil
        statusBar.removeStatusItem(item)
    }

    /// No tooltip: one that changed while it was shown stayed stuck on macOS 27.2.
    private func draw() {
        guard let light, let button else { return }
        button.image = Self.picture(light)
        button.setAccessibilityLabel(light.spoken)
    }

    @objc private func pressed() { open() }

    // MARK: The place

    /// AppKit reads the first when it makes an item and writes it when somebody drags one. With an item that is removed or
    /// hidden it forgets the place (macOS 27.3, 2027-01-01), so Vitals keeps it under the second.
    static let placeKeys = ["NSStatusItem Preferred Position \(name)", "ForYouPlace"]
    private var place: Double? { Self.placeKeys.lazy.compactMap { self.defaults.object(forKey: $0) as? Double }.first }

    private func keepPlace(_ new: Double? = nil) {
        guard let place = new ?? place else { return }
        for key in Self.placeKeys { defaults.set(place, forKey: key) }
    }

    /// Looks whether macOS draws the light, and else makes it again at other places (`WaitingPlace`). Called when the light
    /// comes, and when a window of Vitals comes into view or goes, which the two in the menu bar also do: after an app in
    /// full screen, after a night with the display asleep, and when the readings grow and macOS folds the light away.
    func findPlace() {
        guard light != nil, !searched, search == nil else { return }
        search = Task { [weak self] in
            var places = WaitingPlace(at: self?.place)
            // macOS needs a moment to put a new item into the menu bar.
            while (try? await Task.sleep(for: .seconds(0.8))) != nil, !Task.isCancelled, let self {
                let step = places.look(light: left(item), readings: left(readings))
                guard case .move(let place) = step else {
                    searched = step == .stay && places.moves > 0
                    break
                }
                remove()
                keepPlace(place)
                make()
            }
            if !Task.isCancelled { self?.search = nil }
        }
    }

    private static func left(of item: NSStatusItem?) -> Double? {
        guard let window = item?.button?.window, window.occlusionState.contains(.visible),
              let screen = window.screen ?? NSScreen.main else { return nil }
        return Double(screen.frame.maxX - window.frame.minX)
    }

    private func endSearch() {
        search?.cancel()
        search = nil
        searched = false
    }

    // MARK: The picture

    /// A lamp for each colour with its number on it. The number stands on the lamp's own ground and so can be read on a
    /// dark and on a light menu bar, and beside a notch each point of width counts.
    static func picture(_ light: ForYou) -> NSImage {
        let height: CGFloat = 17, apart: CGFloat = 3
        let lamps = light.lamps.map { (lamp: $0, ground: Palette.ground($0.colour), width: max(height, ceil(number($0).size().width) + 8)) }
        let width = lamps.reduce(-apart) { $0 + $1.width + apart }
        // AppKit may draw it on any thread.
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { @Sendable rect in
            var place = rect
            for (lamp, ground, width) in lamps {
                place.size.width = width
                ground.setFill()
                form(of: lamp.colour, in: place).fill()
                let text = number(lamp), size = text.size()
                text.draw(at: NSPoint(x: place.midX - size.width / 2, y: place.midY - size.height / 2))
                place.origin.x = place.maxX + apart
            }
            return true
        }
    }

    private nonisolated static func number(_ lamp: ForYou.Lamp) -> NSAttributedString {
        NSAttributedString(string: String(lamp.count), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold), .foregroundColor: NSColor.black
        ])
    }

    /// Each colour has a form of its own, so that the colour never says it alone: red the octagon it has on the board.
    private nonisolated static func form(of colour: ChecklistColour, in rect: NSRect) -> NSBezierPath {
        switch colour {
        case .red:
            let cut = rect.height * 0.29, octagon = NSBezierPath()
            var corners = [NSPoint(x: rect.minX + cut, y: rect.minY), NSPoint(x: rect.maxX - cut, y: rect.minY),
                           NSPoint(x: rect.maxX, y: rect.minY + cut), NSPoint(x: rect.maxX, y: rect.maxY - cut),
                           NSPoint(x: rect.maxX - cut, y: rect.maxY), NSPoint(x: rect.minX + cut, y: rect.maxY),
                           NSPoint(x: rect.minX, y: rect.maxY - cut), NSPoint(x: rect.minX, y: rect.minY + cut)]
            octagon.appendPoints(&corners, count: corners.count)
            octagon.close()
            return octagon
        case .yellow: return NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        case .green: return NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        }
    }
}
