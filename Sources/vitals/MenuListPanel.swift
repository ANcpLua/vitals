import AppKit

/// A feature's own window: the rows its submenu used to hold, as a list that stays open.
///
/// The top-level menu is a launcher, so what a submenu showed lives here. The panel reads the
/// feature's live `NSMenu` and draws each item as a row: a label, an action, a checked choice,
/// a custom view, or a row whose further choices open on a click instead of on hover. What a
/// row's tooltip said is printed under it, because nothing here may depend on hovering.
/// The feature keeps building one menu; only its container changed.
@MainActor
final class MenuListPanel: NSPanel {
    private let source: @MainActor () -> NSMenu?
    private let visibilityChanged: @MainActor (Bool) -> Void
    private let headerViews: [NSView]
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    private let contentWidth: CGFloat
    private let autosaveName: String
    /// The row that had the keyboard and could not take it back yet.
    private var lostFocus: (index: Int, title: String)?
    private var signature = ""
    private var watch: Task<Void, Never>?
    /// Called after the window closed, so that its owner can let go of it.
    fileprivate var onClosed: (@MainActor () -> Void)?

    /// - Parameters:
    ///   - source: The menu whose items are the rows. Read again while the window is open.
    ///   - header: Views above the rows, for a feature that shows more than a list.
    ///   - visibilityChanged: True when the window opens, false when it closes, so that the
    ///     feature works only while it is looked at.
    init(title: String, autosaveName: String, width: CGFloat = 440, height: CGFloat = 420, header: [NSView] = [],
         source: @escaping @MainActor () -> NSMenu?,
         visibilityChanged: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.source = source
        self.visibilityChanged = visibilityChanged
        self.autosaveName = autosaveName
        headerViews = header
        contentWidth = width
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.title = title
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        minSize = NSSize(width: width, height: 160)
        maxSize = NSSize(width: width, height: 2_000)
        // Tab and Shift-Tab walk the rows that act; Space or Return presses the one in focus.
        autorecalculatesKeyViewLoop = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 12, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let root = NSVisualEffectView()
        root.material = .menu
        root.state = .active
        root.addSubview(scroll)
        contentView = root
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width)
        ])
    }

    override var canBecomeKey: Bool { true }

    /// The rows as they are drawn, top to bottom.
    var rows: [NSView] { stack.arrangedSubviews }

    /// - Parameter activating: False leaves the application in front where it is; the checks use it.
    func open(activating: Bool = true) {
        let wasVisible = isVisible
        if !wasVisible {
            visibilityChanged(true)
            signature = ""
            reload()
            if !setFrameUsingName(autosaveName) { center() }
            fitHeight()
            keepRightSideOnScreen()
            // The place is kept from here on. A window that was only made, as for a preview or a
            // check, sits in the screen's corner and must not leave that as its place.
            setFrameAutosaveName(autosaveName)
            watch = Task { [weak self] in
                // The feature changes its menu when its state changes. A second is soon enough for a
                // list, and the loop ends with the window.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(300))
                    guard !Task.isCancelled, let self, self.isVisible else { return }
                    self.reload()
                }
            }
        }
        if activating {
            NSApp.activate()
            makeKeyAndOrderFront(nil)
            // A choice in the status menu can leave the other application active.
            orderFrontRegardless()
        } else {
            orderFront(nil)
        }
        // No row has the keyboard until Tab is pressed: Space or Return right after opening must
        // not press the first row, which turns the relay or the sleep guard off in two windows.
        if !wasVisible { makeFirstResponder(nil) }
    }

    override func close() {
        let wasVisible = isVisible
        watch?.cancel()
        watch = nil
        super.close()
        guard wasVisible else { return }
        // A closed window holds no rows and does no work.
        clearRows()
        signature = ""
        lostFocus = nil
        visibilityChanged(false)
        onClosed?()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Draws the rows again when the menu's content changed.
    func reload() {
        guard let menu = source() else { return }
        // A submenu that fills itself when it opens is asked to do so, as AppKit would.
        menu.delegate?.menuNeedsUpdate?(menu)
        let current = Self.signature(of: menu)
        guard current != signature else { return }
        signature = current
        let focus = focusedRow ?? lostFocus
        clearRows()
        for view in headerViews { add(view) }
        for item in menu.items where !item.isHidden { add(row(for: item)) }
        if isVisible { fitHeight() }
        restore(focus)
    }

    /// The row that has the keyboard, by its place and its title.
    fileprivate var focusedRow: (index: Int, title: String)? {
        guard let view = firstResponder as? NSView, let index = stack.arrangedSubviews.firstIndex(of: view) else { return nil }
        return (index, (view as? MenuListRow)?.title ?? "")
    }

    /// Gives the keyboard back to the row that had it before the rows were drawn again: the one
    /// with its title, else the one in its place. A row that cannot take it for now, as while a
    /// check runs, gets it back when it can.
    fileprivate func restore(_ focus: (index: Int, title: String)?) {
        guard let focus else {
            // AppKit hands a window whose rows changed to its first row.
            if let view = firstResponder as? NSView, stack.arrangedSubviews.contains(view) { makeFirstResponder(nil) }
            return
        }
        let rows = stack.arrangedSubviews
        let named = focus.title.isEmpty ? nil : rows.first { ($0 as? MenuListRow)?.title == focus.title }
        let row = named ?? (rows.indices.contains(focus.index) ? rows[focus.index] : nil)
        if let row, row.acceptsFirstResponder, makeFirstResponder(row) {
            lostFocus = nil
        } else {
            makeFirstResponder(nil)
            lostFocus = focus
        }
    }

    /// As tall as its rows, up to the screen, with the title bar staying where it is.
    private func fitHeight() {
        contentView?.layoutSubtreeIfNeeded()
        let chrome = frame.height - contentLayoutRect.height
        let available = ((screen ?? NSScreen.main)?.visibleFrame.height ?? 800) - 60
        let height = min(max(stack.fittingSize.height + chrome, minSize.height), available)
        guard abs(height - frame.height) > 0.5 else { return }
        var target = frame
        target.origin.y += target.height - height
        target.size.height = height
        setFrame(target, display: true)
    }

    /// A window saved while it was narrower grows to the right, which can push that side off its
    /// screen or behind a right-hand Dock.
    private func keepRightSideOnScreen() {
        let leftEdge = NSPoint(x: frame.minX, y: frame.midY)
        guard let visible = (NSScreen.screens.first(where: { $0.frame.contains(leftEdge) }) ?? screen ?? NSScreen.main)?.visibleFrame,
              frame.maxX > visible.maxX
        else { return }
        setFrameOrigin(NSPoint(x: max(visible.minX, visible.maxX - frame.width), y: frame.minY))
    }

    /// The window's content drawn without showing it, for previews with synthetic rows.
    func previewImage() -> NSBitmapImageRep? {
        signature = ""
        reload()
        layoutIfNeeded()
        let chrome = frame.height - contentLayoutRect.height
        setContentSize(NSSize(width: contentWidth, height: min(stack.fittingSize.height + chrome, 900)))
        layoutIfNeeded()
        if ProcessInfo.processInfo.environment["VITALS_PREVIEW_FRAMES"] != nil {
            for view in stack.arrangedSubviews { print(type(of: view), view.frame, view.intrinsicContentSize) }
        }
        guard let content = contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return nil }
        content.cacheDisplay(in: content.bounds, to: rep)
        // The window's material does not draw off screen; a plain dark ground stands in for it.
        let size = content.bounds.size
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1).setFill()
            rect.fill()
            rep.draw(in: rect)
            return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
    }

    /// What the rows show. Views count by identity: a feature that swaps a row's view gets new rows.
    static func signature(of menu: NSMenu) -> String {
        menu.items.map { item in
            if item.isSeparatorItem { return "-" }
            if let view = item.view { return "v\(ObjectIdentifier(view).hashValue)\(item.isHidden)" }
            let color = item.attributedTitle.flatMap { title in
                title.length > 0 ? (title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.description : nil
            }
            return [item.title, String(item.state.rawValue), String(item.isEnabled), String(item.isHidden),
                    String(item.hasSubmenu), item.toolTip ?? "", color ?? ""].joined(separator: "\u{1F}")
        }.joined(separator: "\u{1E}")
    }

    private func clearRows() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func add(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        if view.constraints.first(where: { $0.firstAttribute == .height && $0.secondItem == nil }) == nil,
           view.intrinsicContentSize.height == NSView.noIntrinsicMetric {
            view.heightAnchor.constraint(equalToConstant: max(view.frame.height, 1)).isActive = true
        }
    }

    private func row(for item: NSMenuItem) -> NSView {
        if item.isSeparatorItem { return MenuListSeparator() }
        if let view = item.view {
            // AppKit keeps a menu item's view at the origin, so the view sits in a row of its own.
            return MenuListViewRow(hosting: view, submenu: item.submenu, title: item.title)
        }
        return MenuListRow(item: item) { [weak self] in
            // The action may change the menu at once (a checked choice) or a moment later, and it
            // may close the window.
            guard let self, self.isVisible else { return }
            self.reload()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, self.isVisible else { return }
                self.reload()
            }
        }
    }
}

/// A feature's window exists only while it is open: the slot makes it on the first press and lets
/// go of it once it closed, so a closed window holds no views. Its place on screen is kept under
/// its autosave name.
@MainActor
final class WindowSlot {
    private var panel: MenuListPanel?

    var isOpen: Bool { panel?.isVisible == true }

    /// Draws the rows again at once, for a change that no press on a row made.
    func reload() { panel?.reload() }

    /// Closes the window that has the keyboard. One that is closed, or lies behind another, comes to the front.
    /// - Parameter activating: False leaves the application in front where it is; the checks use it.
    func toggle(activating: Bool = true, _ make: () -> MenuListPanel) {
        if let panel, panel.isVisible, panel.isKeyWindow || !activating {
            panel.close()
            return
        }
        let panel = panel ?? make()
        self.panel = panel
        panel.onClosed = { [weak self, weak panel] in
            // AppKit still uses the window in the call that closes it.
            DispatchQueue.main.async {
                guard let self, let panel, self.panel === panel, !panel.isVisible else { return }
                self.panel = nil
            }
        }
        panel.open(activating: activating)
    }

    /// Closes the window and forgets it at once.
    func discard() {
        let closing = panel
        panel = nil
        closing?.close()
    }

    /// Builds the open window again, for a feature whose window changes its width with a choice,
    /// and gives the keyboard back to the row that had it. A closed window stays closed.
    func rebuild(activating: Bool = true, _ make: () -> MenuListPanel) {
        guard let old = panel, old.isVisible else {
            discard()
            return
        }
        let focus = old.focusedRow
        discard()
        toggle(activating: activating, make)
        if let focus { panel?.restore(focus) }
    }

    /// For previews: the window made but not shown.
    func preview(_ make: () -> MenuListPanel) -> NSBitmapImageRep? { make().previewImage() }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class MenuListSeparator: NSView {
    private let line = NSBox()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 11))
        line.boxType = .separator
        addSubview(line)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 11) }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 16, y: 5, width: bounds.width - 32, height: 1)
    }
}

/// One menu item as a row: its title in its colour, a check mark while it is on, a chevron when
/// it opens further choices, its key where that works, and under it what its tooltip said.
@MainActor
final class MenuListRow: NSView {
    private let item: NSMenuItem
    private let afterAction: @MainActor () -> Void
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let mark = NSTextField(labelWithString: "")
    private let chevron = NSTextField(labelWithString: "›")
    private let key = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }

    private static let inset: CGFloat = 16
    private let markWidth: CGFloat

    /// A row acts when its item has an action or further choices. The rest is text.
    var isActionable: Bool { item.isEnabled && (item.action != nil || item.hasSubmenu) }

    var title: String { item.title }

    /// Whether the item's ⌘ key stands at the right, as in a menu.
    var showsKey = false { didSet { key.isHidden = !showsKey } }

    /// - Parameter hasMarks: Whether the title leaves room for a check mark. macOS 27.3 leaves none in a menu without any.
    init(item: NSMenuItem, hasMarks: Bool = true, afterAction: @escaping @MainActor () -> Void) {
        self.item = item
        self.afterAction = afterAction
        // The label begins two points into its frame.
        markWidth = hasMarks ? 18 : -2
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6

        let actionable = isActionable
        let title: NSAttributedString
        if let attributed = item.attributedTitle, attributed.length > 0 {
            title = attributed
        } else {
            title = NSAttributedString(string: item.title, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Palette.primary
            ])
        }
        titleLabel.attributedStringValue = title
        titleLabel.isSelectable = false
        titleLabel.maximumNumberOfLines = 4
        titleLabel.lineBreakMode = .byWordWrapping
        if !item.isEnabled, item.action != nil { titleLabel.alphaValue = 0.55 }

        detailLabel.stringValue = item.toolTip ?? ""
        detailLabel.font = NSFont.systemFont(ofSize: 11)
        detailLabel.textColor = Palette.detail
        detailLabel.isSelectable = false
        // Three lines keep a long list scannable. The whole text is the row's tooltip and its
        // accessibility value.
        detailLabel.maximumNumberOfLines = 3
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.cell?.truncatesLastVisibleLine = true
        toolTip = item.toolTip
        detailLabel.isHidden = detailLabel.stringValue.isEmpty

        mark.stringValue = item.state == .on ? "✓" : (item.state == .mixed ? "–" : "")
        mark.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        mark.textColor = Palette.primary
        chevron.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        chevron.textColor = Palette.secondary
        chevron.isHidden = !item.hasSubmenu
        key.stringValue = item.keyEquivalent.isEmpty ? "" : "⌘" + item.keyEquivalent.uppercased()
        key.font = NSFont.systemFont(ofSize: 13)
        key.textColor = Palette.secondary
        key.isHidden = true

        for view in [mark, titleLabel, detailLabel, chevron, key] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }

        setAccessibilityElement(true)
        setAccessibilityRole(actionable ? .button : .staticText)
        setAccessibilityLabel(item.title)
        var value: [String] = []
        if item.state == .on { value.append("selected") }
        if item.hasSubmenu { value.append("opens choices") }
        if let detail = item.toolTip, !detail.isEmpty { value.append(detail) }
        if !value.isEmpty { setAccessibilityValue(value.joined(separator: ", ")) }
        if actionable {
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(press)))
        }
    }

    required init?(coder: NSCoder) { nil }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        max(40, width - Self.inset * 2 - markWidth - (item.hasSubmenu ? 18 : 0))
    }

    private func heights(for width: CGFloat) -> (title: CGFloat, detail: CGFloat) {
        let size = NSSize(width: textWidth(width), height: .greatestFiniteMagnitude)
        let title = ceil(titleLabel.sizeThatFits(size).height)
        let detail = detailLabel.isHidden ? 0 : ceil(detailLabel.sizeThatFits(size).height)
        return (max(title, 17), detail)
    }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width > 0 ? bounds.width : 440
        let (title, detail) = heights(for: width)
        return NSSize(width: NSView.noIntrinsicMetric, height: title + (detail > 0 ? detail + 2 : 0) + 8)
    }

    override func layout() {
        super.layout()
        let (title, detail) = heights(for: bounds.width)
        let x = Self.inset + markWidth
        let width = textWidth(bounds.width)
        // The view is not flipped: the title sits at the top.
        titleLabel.frame = NSRect(x: x, y: bounds.height - 4 - title, width: width, height: title)
        detailLabel.frame = NSRect(x: x, y: 4, width: width, height: detail)
        mark.frame = NSRect(x: Self.inset, y: bounds.height - 4 - 17, width: max(0, markWidth), height: 17)
        chevron.frame = NSRect(x: bounds.width - Self.inset - 12, y: bounds.height - 4 - 19, width: 12, height: 19)
        let keyWidth = ceil(key.fittingSize.width)
        key.frame = NSRect(x: bounds.width - Self.inset - keyWidth, y: bounds.height - 4 - title, width: keyWidth, height: title)
        invalidateIntrinsicContentSize()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard isActionable else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, window is LockedMenu ? .activeAlways : .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        Palette.track.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0), xRadius: 6, yRadius: 6).fill()
    }

    @objc private func press() { _ = activate() }

    override func accessibilityPerformPress() -> Bool { activate() }

    // MARK: Keyboard

    /// The keyboard reaches the row with Tab. A click presses it and leaves the focus where it is.
    override var acceptsFirstResponder: Bool { isActionable && NSApp.currentEvent?.type != .leftMouseDown }
    override var canBecomeKeyView: Bool { isActionable }
    /// The locked menu leaves the keyboard with the app in front, so its first click has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isActionable && window is LockedMenu }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 6, dy: 0) }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0), xRadius: 6, yRadius: 6).fill()
    }

    override func becomeFirstResponder() -> Bool {
        noteFocusRingMaskChanged()
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        // Return, the keypad's Enter and Space press the row.
        if [36, 76, 49].contains(event.keyCode) { _ = activate() } else { super.keyDown(with: event) }
    }

    /// Runs the item's action, or opens its further choices beside the row.
    @discardableResult
    func activate() -> Bool {
        guard isActionable else { return false }
        if let submenu = item.submenu {
            submenu.popUp(positioning: nil, at: NSPoint(x: bounds.maxX - 28, y: bounds.midY), in: self)
        } else if let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
        afterAction()
        return true
    }
}

/// What a custom row view shows, in words. Its content changes while the row stays, so the row
/// asks each time it is read.
@MainActor
protocol MenuListRowContent: NSView {
    var rowLabel: String { get }
    var rowValue: String { get }
}

/// A menu item's custom view as a row, such as a table header, a process or a server. Where the
/// item has further choices, they open on a click on the row.
@MainActor
final class MenuListViewRow: NSView {
    private let hosted: NSView
    private let submenu: NSMenu?
    private let title: String

    init(hosting view: NSView, submenu: NSMenu?, title: String) {
        hosted = view
        self.submenu = submenu
        // An item that was given no title is called "NSMenuItem".
        self.title = title == "NSMenuItem" ? "" : title
        super.init(frame: NSRect(origin: .zero, size: view.frame.size))
        view.removeFromSuperview()
        addSubview(view)
        if submenu != nil {
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(press)))
        }
        guard submenu != nil || view is MenuListRowContent else { return }
        setAccessibilityElement(true)
        setAccessibilityRole(submenu != nil ? .button : .staticText)
    }

    override func accessibilityLabel() -> String? {
        let label = (hosted as? MenuListRowContent)?.rowLabel ?? hosted.accessibilityLabel() ?? title
        return label.isEmpty ? title : label
    }

    override func accessibilityValue() -> Any? {
        let parts = [(hosted as? MenuListRowContent)?.rowValue ?? "", submenu != nil ? "opens choices" : ""]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(hosted.frame.height, 1))
    }

    override func layout() {
        super.layout()
        hosted.frame = bounds
    }

    @objc private func press() { _ = accessibilityPerformPress() }

    override var acceptsFirstResponder: Bool { submenu != nil && NSApp.currentEvent?.type != .leftMouseDown }
    override var canBecomeKeyView: Bool { submenu != nil }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    override func keyDown(with event: NSEvent) {
        if [36, 76, 49].contains(event.keyCode) { _ = accessibilityPerformPress() } else { super.keyDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let submenu else { return false }
        submenu.popUp(positioning: nil, at: NSPoint(x: bounds.maxX - 28, y: bounds.midY), in: self)
        return true
    }
}

extension NSWindow {
    /// Open and not covered, on a sleeping display or behind the lock screen: only then does what
    /// it shows have to be current.
    var isInView: Bool { isVisible && occlusionState.contains(.visible) }
}
