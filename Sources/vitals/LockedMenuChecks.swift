import AppKit
import VitalsClaude
import VitalsCore

/// The locked menu with invented agents. Its window is real and transparent, and takes no keyboard
/// (`AccessoryApplication.sharedForChecks`). That a click by hand works is not shown here.
@MainActor
enum LockedMenuChecks {
    final class Presses: NSObject {
        var names: [String] = []
        @objc func lock() { names.append("lock") }
        @objc func close() { names.append("close") }
        @objc func quit() { names.append("quit") }
    }

    /// The rows as `MenuBarController.render` puts them together.
    struct Sample {
        let menu: NSMenu
        let usage: ClaudeUsagePanelView
        let section: ClaudeSectionView
        let presses: Presses
        let window: LockedMenu
    }

    /// - Parameter screen: The height that a screen has for it. The columns scroll when they need more.
    static func sample(lock: MenuLock, width: CGFloat = 674, screen: CGFloat = 10_000, now: Date = .now,
                       opened: @escaping @MainActor () -> Void = {}) -> Sample {
        let quotas = [("Weekly · all models", 0.32), ("Weekly · Fable", 0.13), ("Gemini · 5-hour", 0.05), ("Gemini · Weekly", 0.03)]
        let telemetry = ClaudeTelemetrySnapshot(
            health: ClaudeHealth(level: .operational, label: "OPERATIONAL", detail: ""),
            usage: .available(quotas.map {
                ClaudeUsageRow(id: $0.0, label: $0.0, fraction: $0.1, detail: "\(Int($0.1 * 100))% · resets Fri 09:00", utilization: $0.1 * 100)
            }), capturedAt: now)
        let model = SessionsPreview.samples(now: now, telemetry: telemetry)
        let faces = [("system", "System", "waveform.path.ecg"), ("checklists", "Checklists", "checklist"), ("board", "I have time", "figure.wave"),
                     ("clipboard", "Clipboard", "doc.on.clipboard.fill"), ("transcripts", "Transcripts", "doc.text.fill"),
                     ("x-clips", "X Clips", "scissors"), ("sketch", "Sketch", "pencil"),
                     ("messages", "Messages", "bubble.left.and.bubble.right.fill"), ("canaries", "Canaries", "bird.fill"), ("mcp", "MCP", "server.rack")]
        let launcher = LauncherView(entries: faces.map { face in
            LauncherEntry(id: face.0, name: face.1, caption: face.1, face: .symbol(face.2), status: LauncherStatus(.neutral, "invented"),
                          key: .of(face.0)) {}
        }, width: MenuBarController.launcherWidth, dismiss: opened)
        let usage = ClaudeUsagePanelView(model: model, width: width - MenuBarController.launcherWidth - 8, lock: lock)
        usage.setRefreshHint("20s ago")
        let menu = NSMenu(), presses = Presses()
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.addItem(.wrapping(MenuTopRowView(launcher: launcher, usagePanel: usage, width: width), width: width))
        menu.addItem(.separator())
        let section = ClaudeSectionView(model: model, width: width)
        section.boardLimit = MenuFit.boardLimit(screenHeight: screen, above: (menu.items[0].view?.frame.height ?? 0) + section.frame.height)
        section.add(to: menu)
        menu.addItem(.separator())
        for (title, key, action) in [(MenuLock.label, "l", #selector(Presses.lock)), ("Close menu", "w", #selector(Presses.close)),
                                     ("Quit Vitals", "q", #selector(Presses.quit))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = presses
            item.isHidden = key != "q"
            item.allowsKeyEquivalentWhenHidden = key != "q"
            menu.addItem(item)
        }
        return Sample(menu: menu, usage: usage, section: section, presses: presses, window: LockedMenu(rows: menu, lock: lock))
    }

    static func run() throws {
        try checkButton()
        try checkWindow()
        try checkSize()
        try checkWaysOut()
    }

    private static func fail(_ reason: String) -> CommandError { .failure(reason) }

    /// The view with the rows, in the glass that the open menu stands on too.
    private static func ground(of window: LockedMenu) -> NSView? { (window.contentView as? NSGlassEffectView)?.contentView }

    /// Lets the app work until something is so, for 5 seconds at most: GitHub's runner can be slow.
    private static func wait(until holds: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !holds(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private static func checkButton() throws {
        let unlocked = MenuLock(isLocked: false), locked = unlocked.toggled
        let button = LockButton(lock: unlocked)
        guard button.accessibilityRole() == .checkBox, button.accessibilityLabel() == MenuLock.label, button.state == .off,
              button.accessibilityValueDescription() == unlocked.value, button.canBecomeKeyView, button.acceptsFirstMouse(for: nil) else {
            throw fail("The menu's lock does not say its name and that it is open.")
        }
        var presses = 0
        button.onPress = { presses += 1 }
        button.performClick(nil)
        guard presses == 1, button.state == .off else { throw fail("The lock shows a state of its own after a press, or did not report it.") }
        button.lock = locked
        guard button.state == .on, button.accessibilityValueDescription() == locked.value, button.layer?.backgroundColor != nil else {
            throw fail("The menu's lock does not show and say that it is closed.")
        }
        // White on the red, by the formula of WCAG 2.
        func light(_ color: NSColor) -> Double {
            let parts = [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
                .map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        let ratio = 1.05 / (light(LockButton.lockedGround) + 0.05)
        guard ratio >= 4.5 else { throw fail("The white lock has a contrast of \(ratio) to 1 on its red.") }

        // At the menu's top right, in the narrowest menu too, and over nothing else.
        for width in [674, MenuBarController.menuWidth] {
            let usage = sample(lock: locked, width: width).usage
            usage.layoutSubtreeIfNeeded()
            let head = usage.subviews.filter { !$0.isHidden && $0.frame.width > 0 && $0.frame.minY >= usage.lockButton.frame.minY - 3 }
            guard usage.bounds.contains(usage.lockButton.frame), usage.lockButton.frame.maxX == head.map(\.frame.maxX).max(),
                  usage.lockButton.frame.maxY > usage.bounds.maxY - 6 else {
                throw fail("The lock does not stand at the top right of a menu of \(width) points: \(usage.lockButton.frame).")
            }
            for (index, view) in head.enumerated() {
                for other in head[(index + 1)...] where view.frame.intersects(other.frame) {
                    throw fail("In a menu of \(width) points \(type(of: view)) at \(view.frame) covers \(type(of: other)) at \(other.frame).")
                }
            }
        }
    }

    private static func checkWindow() throws {
        guard let visible = NSScreen.main?.visibleFrame else { return Printer.out("left out  the locked menu's window: there is no screen") }
        var left = 0
        // One more row comes further down, so it leaves room for that.
        let sample = sample(lock: MenuLock(isLocked: true), screen: visible.height - 40) { left += 1 }
        let window = sample.window
        // As far to the right as the readings can stand.
        window.open(at: NSPoint(x: visible.maxX - 40, y: visible.maxY), keyboard: false)
        defer { window.close() }
        guard window.isVisible, !window.isKeyWindow, window.level == .floating, !window.canBecomeKey, !window.hidesOnDeactivate else {
            throw fail("The locked menu is not in front, or took the keyboard.")
        }
        guard visible.contains(window.frame), window.frame.width == 674 else {
            throw fail("The locked menu does not lie on its screen as a whole: \(window.frame) on \(visible).")
        }
        let shown = sample.menu.items.filter { !$0.isHidden }
        guard let ground = ground(of: window), ground.subviews.count == shown.count,
              shown.compactMap(\.view).allSatisfy({ $0.window === window }) else {
            throw fail("The locked menu does not show each row of the menu.")
        }
        let frames = ground.subviews.map(\.frame)
        for (index, frame) in frames.enumerated() {
            guard ground.bounds.contains(frame), !frames[(index + 1)...].contains(where: { $0.intersects(frame.insetBy(dx: 0, dy: 0.5)) }) else {
                throw fail("The rows of the locked menu lie over each other or outside of it: \(frames).")
            }
        }

        // On a low screen the columns scroll and Quit stays in sight.
        for height in [560.0, 640] {
            let low = Self.sample(lock: MenuLock(isLocked: true), screen: height)
            _ = low.window.previewImage()
            guard low.menu.items.contains(where: { $0.view is AgentsBoardScrollView }), low.window.frame.height <= height else {
                throw fail("The locked menu is \(low.window.frame.height) points high on a screen of \(height).")
            }
        }

        // Without the keyboard the first click has to count, on a card's surface as on a button.
        ground.layoutSubtreeIfNeeded()
        let board = (sample.menu.items.compactMap { $0.view as? AgentsBoardView } + sample.menu.items.compactMap { ($0.view as? AgentsBoardScrollView)?.board }).first
        guard let card = board?.allCards.first, let content = window.contentView, let superview = content.superview else { throw fail("The locked menu shows no agent.") }
        let targets: [NSView] = [card, sample.usage.lockButton] + ground.subviews.compactMap { $0 as? MenuListRow }
        for target in targets {
            let spot = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.maxY - 3), to: superview)
            guard let hit = content.hitTest(spot), hit === target || hit.isDescendant(of: target), hit.acceptsFirstMouse(for: nil) else {
                throw fail("A first click on \(type(of: target)) is lost while another app has the keyboard.")
            }
        }

        // What changes in the menu shows in the window, and its top stays where it is.
        let (top, height) = (window.frame.maxY, window.frame.height)
        sample.menu.insertItem(NSMenuItem(title: "One more", action: nil, keyEquivalent: ""), at: sample.menu.items.count - 1)
        wait { ground.subviews.count == shown.count + 1 }
        guard ground.subviews.count == shown.count + 1, window.frame.height > height, window.frame.maxY == top else {
            throw fail("A new row of the menu does not show in the locked one.")
        }
        sample.menu.removeItem(at: sample.menu.items.count - 2)
        wait { ground.subviews.count == shown.count }
        guard ground.subviews.count == shown.count, window.frame.height == height else { throw fail("A row that is gone still stands in the locked menu.") }

        // A window that a button opens is not covered. Nothing opened here, so the menu comes forward by itself.
        guard let launcher = sample.menu.items[0].view.flatMap({ $0 as? MenuTopRowView })?.launcher else { throw fail("The locked menu has no launcher.") }
        launcher.buttons[0].press()
        guard left == 1, window.isVisible else { throw fail("A button of the locked menu does not say that it opens something, or closed the menu.") }
        window.makeWay()
        guard window.level == .normal else { throw fail("The locked menu lies in front of the window that its button opens.") }
        wait { window.level == .floating }
        guard window.level == .floating, window.isVisible else { throw fail("The locked menu did not come forward again.") }
    }

    /// Locked, and unlocked again, it is as big as the menu that macOS draws from the same rows, and has no line around it.
    private static func checkSize() throws {
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let sample = sample(lock: MenuLock(isLocked: true), screen: visible.height - 40), window = sample.window
        let menu = sample.menu.size
        window.open(at: NSPoint(x: visible.minX + 40, y: visible.maxY), keyboard: false)
        defer { window.close() }
        let frame = window.frame
        guard frame.width == menu.width, abs(frame.height - menu.height) < 1 else {
            throw fail("The locked menu is \(frame.size), and the open one \(menu).")
        }
        guard !window.hasShadow, let ground = ground(of: window), (ground.layer?.borderWidth ?? 0) == 0 else {
            throw fail("The locked menu does not stand on the glass of the open one, or has a line around it: its own, or the one that comes with a shadow.")
        }
        guard let quit = ground.subviews.last as? MenuListRow, quit.title == "Quit Vitals", !quit.showsKey else {
            throw fail("The locked menu names a key that goes to the app in front.")
        }
        window.lock = MenuLock(isLocked: false)
        guard window.frame == frame, quit.window === window, quit.showsKey else {
            throw fail("Unlocked again, the menu went from \(frame) to \(window.frame), or does not name the key of Quit.")
        }
    }

    private static func checkWaysOut() throws {
        func key(_ letter: String) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                             characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 0)
        }
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let place = NSPoint(x: visible.minX + 40, y: visible.maxY)
        let sample = sample(lock: MenuLock(isLocked: true)), window = sample.window
        var closed = 0
        window.onClose = { closed += 1 }
        window.open(at: place, keyboard: false)
        for letter in ["l", "w", "q"] {
            guard let event = key(letter), window.performKeyEquivalent(with: event) else { throw fail("⌘\(letter.uppercased()) does nothing in the locked menu.") }
        }
        guard sample.presses.names == ["lock", "close", "quit"] else { throw fail("The keys of the locked menu did \(sample.presses.names).") }
        // Losing the keyboard leaves the locked menu open and closes the unlocked one.
        window.resignKey()
        guard window.isVisible, closed == 0 else { throw fail("The locked menu closed when another app got the keyboard.") }
        window.lock = MenuLock(isLocked: false)
        guard window.canBecomeKey, !window.becomesKeyOnlyIfNeeded else { throw fail("The unlocked menu does not take the keyboard with a click.") }
        window.lock = MenuLock(isLocked: true)
        guard !window.canBecomeKey, window.isVisible, closed == 0 else { throw fail("Locked again, the menu can keep the keyboard from other apps.") }
        window.lock = MenuLock(isLocked: false)
        window.resignKey()
        guard !window.isVisible, closed == 1, ground(of: window)?.subviews.isEmpty == true else {
            throw fail("The unlocked menu stays open at a click elsewhere, or keeps its rows.")
        }
        window.lock = MenuLock(isLocked: true)
        // Opened with a key it has the keyboard, until something else gets it.
        window.open(at: place, keyboard: true)
        guard window.canBecomeKey else { throw fail("The locked menu, opened with a key, cannot be used with keys.") }
        window.resignKey()
        guard window.isVisible, !window.canBecomeKey else { throw fail("The locked menu can take the keyboard back by itself.") }
        window.cancelOperation(nil)
        guard !window.isVisible, closed == 2, window.lock.isLocked else { throw fail("Escape does not close the locked menu, or opens its lock.") }
        window.close()
        guard closed == 2 else { throw fail("A closed menu reports that it closed again.") }
    }
}
