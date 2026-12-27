import AppKit
import VitalsCore

/// One button of the launcher: what it is called, how it looks, what it reports and what it opens.
struct LauncherEntry {
    enum Face: Equatable {
        /// A round icon button like Placement, the model for every other.
        case symbol(String)
        /// The state in a word, as the relay and the memory pressure have always shown it.
        case pill(String)
    }

    let id: String
    /// The feature's name: the accessibility label and the title of its window.
    let name: String
    /// Under the button, short enough for a fifth of the launcher's width (about 64 points).
    let caption: String
    let face: Face
    let status: LauncherStatus
    /// Opens and closes the window from any app. Nil when there is none or macOS refused it.
    var key: WindowKey?
    let open: @MainActor () -> Void
}

/// A feature as the menu sees it: one line in the list that `MenuBarController` composes.
/// The entry is read whenever the menu draws; a feature without one has no button.
struct LauncherSlice {
    let id: String
    let entry: @MainActor () -> LauncherEntry?
}

extension LauncherStatus.Tone {
    /// Always drawn together with the status's badge or the pill's word.
    @MainActor var color: NSColor {
        switch self {
        case .neutral: Palette.blue
        case .good: Palette.mint
        case .attention: Palette.amber
        case .bad: Palette.coral
        case .off: Palette.secondary
        }
    }
}

/// The top of the menu: a grid of buttons on two pages, each button with a caption and its feature's state.
/// A click opens the feature's own window and closes the menu. The button to the other page keeps it open.
@MainActor
final class LauncherView: NSView {
    /// Five across, so that the longer page with its page button takes two rows.
    static let columns = 5
    static let cellHeight: CGFloat = 69
    private static let inset: CGFloat = 12
    private static let topPadding: CGFloat = 8
    private static let bottomPadding: CGFloat = 4

    /// What the page shows, the button to the other page last.
    private(set) var buttons: [LauncherButton] = []
    /// The cell of each button, counted along the rows. The page button has the last cell on both pages, so a
    /// second click on the same spot leads back.
    private var slots: [Int] = []
    private var entries: [LauncherEntry]
    private(set) var page: LauncherPage
    private let rows: Int
    private var pageButton: LauncherButton?
    private var focused: Int?
    private let dismiss: @MainActor () -> Void
    private let onPage: @MainActor (LauncherPage) -> Void

    static func height(rows: Int) -> CGFloat { topPadding + CGFloat(rows) * cellHeight + bottomPadding }

    /// The rows of the longer page: a menu item cannot change its height while the menu is open.
    static func rows(for entries: [LauncherEntry]) -> Int {
        let counts = LauncherPage.allCases.map { page in entries.filter { LauncherPage(of: $0.id) == page }.count }
        let needed = (counts.max() ?? 0) + (counts.contains(0) ? 0 : 1)
        return (needed + columns - 1) / columns
    }

    /// - Parameters:
    ///   - page: The page to draw first. With all features on one page there is no page button.
    ///   - onPage: Told when the page was turned.
    ///   - dismiss: Closes the menu before a window opens.
    init(entries: [LauncherEntry], width: CGFloat, page: LauncherPage = .first,
         onPage: @escaping @MainActor (LauncherPage) -> Void = { _ in }, dismiss: @escaping @MainActor () -> Void) {
        self.entries = entries
        self.onPage = onPage
        self.dismiss = dismiss
        rows = Self.rows(for: entries)
        let pages = Set(entries.map { LauncherPage(of: $0.id) })
        self.page = pages.contains(page) ? page : page.other
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height(rows: rows)))
        if pages.count > 1 { pageButton = LauncherButton(entry: pageEntry()) {} }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Vitals")
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func shown(on page: LauncherPage) -> [LauncherEntry] { entries.filter { LauncherPage(of: $0.id) == page } }

    /// The button to the other page, with what the features there report.
    private func pageEntry() -> LauncherEntry {
        let target = page.other
        return LauncherEntry(id: "page", name: target.name, caption: target.name,
                             face: .symbol(target == .second ? "arrow.right" : "arrow.left"),
                             status: .page(shown(on: target).map { ($0.name, $0.status) })) { [weak self] in self?.turnPage() }
    }

    private func turnPage() {
        let stays = focused.map { buttons[$0] === pageButton } ?? false
        setFocus(nil)
        page = page.other
        pageButton?.entry = pageEntry()
        rebuild()
        if stays { setFocus(buttons.count - 1) }
        // An open menu tracks the mouse and lays nothing out by itself.
        layoutSubtreeIfNeeded()
        NSAccessibility.post(element: self, notification: .layoutChanged)
        onPage(page)
    }

    /// Updates the buttons in place while the same features are shown. False asks for a new view,
    /// because a menu item cannot change its height while the menu is open.
    @discardableResult
    func update(_ entries: [LauncherEntry]) -> Bool {
        guard entries.map(\.id) == self.entries.map(\.id) else { return false }
        self.entries = entries
        for (button, entry) in zip(buttons, shown(on: page)) { button.entry = entry }
        pageButton?.entry = pageEntry()
        return true
    }

    private func rebuild() {
        for button in buttons where button !== pageButton { button.removeFromSuperview() }
        buttons = shown(on: page).map { entry in
            let button = LauncherButton(entry: entry) { [weak self] in
                self?.dismiss()
            }
            addSubview(button)
            return button
        }
        slots = Array(buttons.indices)
        if let pageButton {
            if pageButton.superview == nil { addSubview(pageButton) }
            buttons.append(pageButton)
            slots.append(rows * Self.columns - 1)
        }
        setAccessibilityChildren(buttons)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let cellWidth = (bounds.width - Self.inset * 2) / CGFloat(Self.columns)
        for (button, slot) in zip(buttons, slots) {
            let row = slot / Self.columns, column = slot % Self.columns
            button.frame = NSRect(x: Self.inset + CGFloat(column) * cellWidth,
                                  y: bounds.height - Self.topPadding - CGFloat(row + 1) * Self.cellHeight,
                                  width: cellWidth, height: Self.cellHeight)
        }
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The open menu hands its keys to this view, so the arrows reach every button.
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard !buttons.isEmpty else { return super.keyDown(with: event) }
        let step: Int? = switch event.keyCode {
        case 123: -1
        case 124: 1
        case 126: -Self.columns
        case 125: Self.columns
        default: nil
        }
        if let step {
            let cell = (focused.map { slots[$0] } ?? (step > 0 ? -1 : (slots.last ?? 0) + 1)) + step
            // An empty cell is passed over in the direction of the key. Past the last row the menu takes the
            // key again, for the rows below the launcher.
            let target = cell < 0 ? nil : step > 0 ? slots.firstIndex { $0 >= cell } : slots.lastIndex { $0 <= cell }
            guard let target else {
                setFocus(nil)
                return super.keyDown(with: event)
            }
            setFocus(target)
        } else if let focused, event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76 {
            buttons[focused].press()
        } else {
            super.keyDown(with: event)
        }
    }

    private func setFocus(_ index: Int?) {
        if let focused, buttons.indices.contains(focused) { buttons[focused].isFocused = false }
        focused = index
        if let index { buttons[index].isFocused = true }
    }
}

/// A launcher button: its face in the colour of its state, a badge that says the same without
/// colour, a caption and its key. One accessibility element with the feature's name and its state in words.
@MainActor
final class LauncherButton: NSView {
    var entry: LauncherEntry {
        didSet {
            // The open menu hands the same entries in with every reading, and drawing a symbol is the dear part.
            if (entry.id, entry.name, entry.caption) != (oldValue.id, oldValue.name, oldValue.caption)
                || entry.face != oldValue.face || entry.status != oldValue.status || entry.key != oldValue.key { apply() }
        }
    }

    /// Runs before the feature opens: the menu closes.
    private let action: @MainActor () -> Void
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }
    var isFocused = false { didSet { needsDisplay = true } }

    private static let faceSize: CGFloat = 30
    private static let captionFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    private static let pillFont = NSFont.systemFont(ofSize: 9.5, weight: .bold)
    private static let keyFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    private static let badgeFont = NSFont.systemFont(ofSize: 9, weight: .bold)

    init(entry: LauncherEntry, action: @escaping @MainActor () -> Void) {
        self.entry = entry
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        apply()
    }

    required init?(coder: NSCoder) { nil }

    private func apply() {
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("launcher.\(entry.id)")
        setAccessibilityLabel(entry.name)
        setAccessibilityValue(entry.status.text)
        setAccessibilityHelp(entry.key?.help)
        needsDisplay = true
    }

    /// The same as a click: closes the menu and opens the feature.
    func press() {
        action()
        entry.open()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { press() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let tint = entry.status.tone.color
        if hovered || pressed || isFocused {
            Palette.track.withAlphaComponent(pressed ? 0.22 : 0.10).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        if isFocused {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 2.5, dy: 1.5), xRadius: 8, yRadius: 8)
            ring.lineWidth = 2
            ring.stroke()
        }

        // The face sits in the upper part, the caption below it, and the key at the bottom.
        let faceZone = NSRect(x: bounds.midX - Self.faceSize / 2, y: bounds.height - 6 - Self.faceSize,
                              width: Self.faceSize, height: Self.faceSize)
        var badgeAnchor = NSPoint(x: faceZone.maxX - 9, y: faceZone.maxY - 11)
        switch entry.face {
        case let .symbol(name):
            tint.withAlphaComponent(0.16).setFill()
            NSBezierPath(ovalIn: faceZone).fill()
            let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
            if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) {
                let size = symbol.size
                symbol.draw(in: NSRect(x: faceZone.midX - size.width / 2, y: faceZone.midY - size.height / 2,
                                       width: size.width, height: size.height))
            }
        case let .pill(word):
            let text = word as NSString
            // A word too long for its cell is set smaller, so that it never sticks out of its pill.
            let limit = bounds.width - 2
            var font = Self.pillFont
            var textSize = text.size(withAttributes: [.font: font])
            if textSize.width + 8 > limit, textSize.width > 0 {
                let fitted = (font.pointSize * (limit - 8) / textSize.width * 2).rounded(.down) / 2
                font = NSFont.systemFont(ofSize: max(7.5, fitted), weight: .bold)
                textSize = text.size(withAttributes: [.font: font])
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tint]
            let width = min(limit, ceil(textSize.width) + 16)
            let pill = NSRect(x: bounds.midX - width / 2, y: faceZone.midY - 8.5, width: width, height: 17)
            tint.withAlphaComponent(0.13).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 8.5, yRadius: 8.5).fill()
            text.draw(at: NSPoint(x: pill.midX - textSize.width / 2, y: pill.midY - textSize.height / 2),
                      withAttributes: attributes)
            badgeAnchor = NSPoint(x: pill.maxX - 7, y: pill.maxY - 5)
        }

        // A pill says its state in its word; a count still gets a badge.
        let badge: String? = if case .pill = entry.face { entry.status.count.map { _ in entry.status.badge ?? "" } }
            else { entry.status.badge }
        if let badge, !badge.isEmpty {
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.badgeFont, .foregroundColor: NSColor.black]
            let textSize = (badge as NSString).size(withAttributes: attributes)
            let width = max(14, ceil(textSize.width) + 8)
            // The badge stays inside its button's cell, also beside a wide pill.
            let rect = NSRect(x: min(badgeAnchor.x, bounds.maxX - width - 2), y: badgeAnchor.y, width: width, height: 14)
            // A dark rim separates the badge from the face behind it.
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), xRadius: 8.5, yRadius: 8.5).fill()
            tint.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            (badge as NSString).draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                                     withAttributes: attributes)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        (entry.caption as NSString).draw(
            in: NSRect(x: 1, y: 15, width: bounds.width - 2, height: 14),
            withAttributes: [.font: Self.captionFont, .foregroundColor: Palette.increaseContrast ? Palette.primary : Palette.primary.withAlphaComponent(0.86),
                             .paragraphStyle: paragraph])
        if let key = entry.key {
            (key.sign as NSString).draw(
                in: NSRect(x: 1, y: 3, width: bounds.width - 2, height: 12),
                withAttributes: [.font: Self.keyFont, .foregroundColor: Palette.increaseContrast ? Palette.primary : Palette.secondary,
                                 .paragraphStyle: paragraph])
        }
    }
}
