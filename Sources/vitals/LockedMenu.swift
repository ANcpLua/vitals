import AppKit
import VitalsCore

/// The lock at the menu's top right, as the clipboard panel and **Message agents** have it: an open lock, or a closed
/// white one on red. Symbol, colour and filled shape change together, and the value says the state.
@MainActor
final class LockButton: NSButton {
    static let size = NSSize(width: 26, height: 22)
    /// White on the system red is about 2.8 to 1 in the dark appearance with Increase contrast. This is Pigeon's red.
    static let lockedGround = NSColor(srgbRed: 0.78, green: 0.12, blue: 0.12, alpha: 1)

    var lock: MenuLock { didSet { if lock != oldValue { show() } } }
    var onPress: (@MainActor () -> Void)?

    init(lock: MenuLock) {
        self.lock = lock
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setButtonType(.pushOnPushOff)
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        (cell as? NSButtonCell)?.showsStateBy = []
        (cell as? NSButtonCell)?.highlightsBy = .contentsCellMask
        wantsLayer = true
        layer?.cornerRadius = 7
        target = self
        action = #selector(pressed)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.toggle)
        setAccessibilityLabel(MenuLock.label)
        setAccessibilityHelp(MenuLock.help)
        setAccessibilityIdentifier("menu.lock")
        show()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func pressed() {
        // The button turns its state by itself. What it shows is the lock's.
        show()
        onPress?()
    }

    private func show() {
        image = NSImage(systemSymbolName: lock.symbol, accessibilityDescription: nil)
        state = lock.isLocked ? .on : .off
        toolTip = lock.toolTip
        contentTintColor = lock.isLocked ? .white : Palette.detail
        layer?.backgroundColor = lock.isLocked ? Self.lockedGround.cgColor : nil
        setAccessibilityValue(NSNumber(value: lock.isLocked))
        setAccessibilityValueDescription(lock.value)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Tab reaches it also while macOS leaves buttons out.
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }
}

/// The menu while it is locked: the same rows in a window in its place, because macOS ends every open menu at the
/// next click elsewhere. The controller goes on filling its `NSMenu`, and this window draws the items.
///
/// It stays in front of other apps and leaves them the keyboard: locked, it cannot get it, except when it was opened
/// with a key, and then until something else has it. Unlocked it takes the keyboard, so that the next click elsewhere
/// closes it. The readings, Escape and ⌘W close it in either state, and the lock is remembered.
///
/// Locked or not, it has the size of the open menu and no line around it: what the lock changes is the lock.
@MainActor
final class LockedMenu: NSPanel {
    /// The room over the rows and under them, as macOS 27.3 has it: the open menu was 529 points high on Alexander's picture of
    /// 2027-01-01, 15:58.
    private static let above: CGFloat = 5, below: CGFloat = 4
    private let rows: NSMenu
    private let ground = Ground()
    private var drawn: [(item: NSMenuItem, view: NSView)] = []
    private var drawsSoon = false
    /// Where the menu's upper left corner stood.
    private var place = NSPoint.zero
    private var returns: Task<Void, Never>?
    private var openedWithKey = false
    /// Told after the window closed, however that came about.
    var onClose: (@MainActor () -> Void)?

    var lock: MenuLock {
        didSet {
            becomesKeyOnlyIfNeeded = lock.isLocked
            showKeys()
            guard lock.isLocked, !oldValue.isLocked else { return }
            openedWithKey = false
            // Leaving the screen is the supported way for such a panel to give the keyboard back.
            guard isKeyWindow else { return }
            orderOut(nil)
            orderFrontRegardless()
        }
    }

    init(rows: NSMenu, lock: MenuLock) {
        self.rows = rows
        self.lock = lock
        super.init(contentRect: NSRect(x: 0, y: 0, width: MenuBarController.menuWidth, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Vitals menu"
        appearance = NSAppearance(named: .darkAqua)
        isOpaque = false
        backgroundColor = .clear
        // With a shadow macOS draws a light line of one point around a dark window without a title bar (27.3, 2027-01-01).
        hasShadow = false
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = lock.isLocked
        allowsToolTipsWhenApplicationIsInactive = true
        animationBehavior = .none
        // The menu bar it hangs from is on every Space too.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        autorecalculatesKeyViewLoop = true
        setAccessibilitySubrole(.floatingWindow)
        contentView = ground

        let center = NotificationCenter.default
        for name in [NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification] {
            center.addObserver(self, selector: #selector(rowsChanged), name: name, object: rows)
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(settleLevel), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(settleLevel),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    /// A window of Vitals that has the keyboard by accident leaves nobody able to type anywhere (2026-12-29).
    override var canBecomeKey: Bool { !lock.isLocked || openedWithKey }

    // MARK: Opening and closing

    /// - Parameters:
    ///   - place: The upper left corner the menu has or would have.
    ///   - keyboard: False leaves the keyboard with the app in front, so that nobody types into the menu by accident.
    func open(at place: NSPoint, keyboard: Bool) {
        self.place = place
        openedWithKey = keyboard
        level = .floating
        drawRows()
        if keyboard || !lock.isLocked { makeKeyAndOrderFront(nil) }
        // Vitals is not the active app.
        orderFrontRegardless()
    }

    override func close() {
        let wasVisible = isVisible
        returns?.cancel()
        super.close()
        guard wasVisible else { return }
        // A closed window holds no rows.
        for row in drawn { row.view.removeFromSuperview() }
        drawn = []
        onClose?()
    }

    /// Losing the keyboard is what closes the unlocked menu, so unlocking takes it.
    func closesAtNextClick() {
        guard isVisible, !lock.isLocked, !isKeyWindow else { return }
        makeKey()
        if !isKeyWindow { close() }
    }

    override func resignKey() {
        super.resignKey()
        openedWithKey = false
        if !lock.isLocked, isVisible { close() }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    /// The keys of the menu's items: ⌘L, ⌘W and ⌘Q.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || rows.performKeyEquivalent(with: event)
    }

    // MARK: The windows that its buttons open

    /// Before a button opens something: that window comes to lie in front of the menu and is not covered by it.
    func makeWay() {
        guard isVisible else { return }
        level = .normal
        // A second press on a button closes its window, and then nothing changes who has the keyboard.
        returns?.cancel()
        returns = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.settleLevel()
        }
    }

    /// In front of the other apps, and behind a window of Vitals or **Message agents** while that is in use.
    @objc private func settleLevel() {
        guard isVisible else { return }
        // The window that gets the keyboard next has it once this is over.
        DispatchQueue.main.async { [weak self] in
            guard let self, isVisible else { return }
            let own = NSApp.keyWindow.flatMap { $0 === self ? nil : $0 }
            let front = NSWorkspace.shared.frontmostApplication
            let pigeon = front?.bundleURL?.lastPathComponent == PigeonDoor.app.lastPathComponent ? front?.processIdentifier : nil
            guard own != nil || pigeon != nil else {
                if level != .floating { level = .floating }
                return
            }
            guard level != .normal else { return }
            level = .normal
            if let own { own.orderFrontRegardless() }
            else if let window = pigeon.flatMap(Self.frontWindow) { order(.below, relativeTo: window) }
        }
    }

    /// The number of a program's front window. macOS gives it without the right to record the screen.
    private static func frontWindow(of pid: pid_t) -> Int? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.first { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowNumber as String] as? Int
    }

    // MARK: Rows

    @objc private func rowsChanged() {
        guard isVisible, !drawsSoon else { return }
        drawsSoon = true
        // The controller takes all rows out and puts new ones in, so look once it is done.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            drawsSoon = false
            if isVisible { drawRows() }
        }
    }

    @objc private func screensChanged() {
        if isVisible { drawRows() }
    }

    /// Draws the menu's items from the top down and fits the window to them.
    func drawRows() {
        let before = drawn
        let width = rows.items.compactMap { $0.view?.frame.width }.max() ?? MenuBarController.menuWidth
        drawn = rows.items.filter { !$0.isHidden }.map { item in
            before.first { $0.item === item } ?? (item, Self.row(for: item))
        }
        for row in before where !drawn.contains(where: { $0.item === row.item }) { row.view.removeFromSuperview() }
        let heights = drawn.map { row -> CGFloat in
            row.view.frame.size.width = width
            return row.view.intrinsicContentSize.height
        }
        let height = heights.reduce(Self.above + Self.below, +)
        let screen = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(place) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_280, height: 800)
        let corner = MenuFit.corner(left: place.x, top: place.y, width: width, height: height,
                                    screen: (visible.minX, visible.maxX, visible.minY, visible.maxY))
        setFrame(NSRect(x: corner.x, y: corner.y, width: width, height: height), display: false)
        var top = height - Self.above
        for (row, height) in zip(drawn, heights) {
            top -= height
            row.view.frame = NSRect(x: 0, y: top, width: width, height: height)
            if row.view.superview !== ground { ground.addSubview(row.view) }
        }
        showKeys()
    }

    /// Locked, the app in front has the keyboard, and ⌘Q would quit that one.
    private func showKeys() {
        for row in drawn { (row.view as? MenuListRow)?.showsKey = !lock.isLocked }
    }

    /// The window's content without showing it, for previews with invented agents.
    func previewImage() -> NSBitmapImageRep? {
        drawRows()
        layoutIfNeeded()
        ground.layoutSubtreeIfNeeded()
        guard let rep = ground.bitmapImageRepForCachingDisplay(in: ground.bounds) else { return nil }
        ground.cacheDisplay(in: ground.bounds, to: rep)
        // The window's material does not draw off screen; a plain dark ground stands in for it.
        let image = NSImage(size: ground.bounds.size, flipped: false) { rect in
            NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1).setFill()
            rect.fill()
            rep.draw(in: rect)
            return true
        }
        return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
    }

    private static func row(for item: NSMenuItem) -> NSView {
        if item.isSeparatorItem { return MenuListSeparator() }
        if let view = item.view { return MenuListViewRow(hosting: view, submenu: nil, title: item.title) }
        return MenuListRow(item: item, hasMarks: false) {}
    }

    /// The window's ground. A click on a card's surface goes to the card, which takes it without the keyboard. It draws no edge of
    /// its own, because a line around it made the menu look bigger than the open one.
    private final class Ground: NSVisualEffectView {
        init() {
            super.init(frame: .zero)
            material = .menu
            state = .active
            blendingMode = .behindWindow
            wantsLayer = true
            layer?.cornerRadius = 12
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            var view = hit
            while let candidate = view, candidate !== self {
                if candidate.acceptsFirstMouse(for: nil) { return candidate }
                view = candidate.superview
            }
            return hit
        }
    }
}
