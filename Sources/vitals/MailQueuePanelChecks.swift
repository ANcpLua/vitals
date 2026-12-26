import AppKit
import SQLite3
import SwiftUI
import VitalsCore
import VitalsKernel

// Runs inside menu-overflow-selftest, on an invented store; no real mail is read.
@MainActor
enum MailQueuePanelChecks {
    /// How far the word of a drawn tag stands out from the tag's ground, as a contrast ratio: 1
    /// when the two cannot be told apart. The caller's word is a row of full blocks, so that its
    /// colour fills whole pixels and the measure does not depend on how thin letters are smoothed.
    ///
    /// The picture is drawn in sRGB and its numbers are read as they stand, so the result is the same
    /// on every Mac. Before 2026-12-26 the window had the colour space of its display, and each pixel
    /// went through `usingColorSpace(.sRGB)`: on the built-in display that made every mid-tone
    /// lighter (a grey of 0.5 came back as 0.574, also from a window that was sRGB already), a tag
    /// that has 3.5 to 1 measured 2.80, and the gate failed whenever the lid was open.
    static func tagContrast<Tag: View>(_ tag: Tag, on ground: NSColor, appearance: NSAppearance) throws -> Double {
        let margin: CGFloat = 6
        let view = NSHostingView(rootView: tag.padding(margin).background(Color(nsColor: ground)))
        view.appearance = appearance
        let size = view.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.alphaValue = 0
        window.colorSpace = .sRGB
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CommandError.failure("A mail queue tag could not be drawn.")
        }
        view.cacheDisplay(in: view.bounds, to: rep)

        // Inside the capsule only: past the margin, its round ends and its edge.
        let scale = CGFloat(rep.pixelsWide) / max(1, view.bounds.width)
        let insetX = Int(((margin + 4) * scale).rounded(.up)), insetY = Int(((margin + 2) * scale).rounded(.up))
        func luminance(_ color: NSColor) -> Double {
            func linear(_ component: CGFloat) -> Double {
                let value = Double(max(0, min(1, component)))
                return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        // The capsule's ground is the luminance most pixels have; the word is what differs most from it.
        var counts: [Int: Int] = [:]
        var all: [Double] = []
        for y in insetY..<max(insetY, rep.pixelsHigh - insetY) {
            for x in insetX..<max(insetX, rep.pixelsWide - insetX) {
                // The numbers as they were drawn. A picture that is not RGB is converted, as before.
                guard let pixel = rep.colorAt(x: x, y: y),
                      let color = pixel.colorSpace.colorSpaceModel == .rgb ? pixel : pixel.usingColorSpace(.sRGB) else { continue }
                let value = luminance(color)
                all.append(value)
                counts[Int((value * 1000).rounded()), default: 0] += 1
            }
        }
        guard let most = counts.max(by: { $0.value < $1.value }) else { return 1 }
        let base = Double(most.key) / 1000
        return all.map { (max($0, base) + 0.05) / (min($0, base) + 0.05) }.max() ?? 1
    }

    /// A tag's word stands out from its ground wherever a tag is drawn: on a plain row, and on the
    /// selected row of a key window, where the background's prominence is raised and the system
    /// styles turn white. Dark and light, each also with Increase Contrast. On 2026-12-25 the tag
    /// of the selected mail was white on white on Alexander's Mac.
    static func checkTags() throws {
        // Gaps between the blocks, so that the ground shows inside the capsule too.
        let blocks = "\u{2588} \u{2588} \u{2588}"
        // The measure itself reads back what was drawn: white on a grey of 0.5 is 3.95 to 1 in eight bits.
        if let appearance = NSAppearance(named: .darkAqua) {
            let grey = Color(.sRGB, red: 0.5, green: 0.5, blue: 0.5, opacity: 1)
            let known = Text(blocks).font(.caption2.weight(.medium)).foregroundStyle(Color.white)
                .padding(.horizontal, 6).padding(.vertical, 1.5).background(Capsule().fill(grey))
            let read = try tagContrast(known, on: .white, appearance: appearance)
            guard abs(read - 3.95) < 0.1 else {
                throw CommandError.failure("The contrast measure does not read back what was drawn: white on a grey of 0.5 is 3.95 to 1, and it measured \(String(format: "%.2f", read)).")
            }
        }
        let appearances: [(NSAppearance.Name, ColorScheme)] = [
            (.darkAqua, .dark), (.aqua, .light),
            (.accessibilityHighContrastDarkAqua, .dark), (.accessibilityHighContrastAqua, .light),
        ]
        for (name, scheme) in appearances {
            guard let appearance = NSAppearance(named: name) else { continue }
            var plain = NSColor.textBackgroundColor, selection = NSColor.selectedContentBackgroundColor
            appearance.performAsCurrentDrawingAppearance {
                plain = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? plain
                selection = NSColor.selectedContentBackgroundColor.usingColorSpace(.sRGB) ?? selection
            }
            for increased in [false, true] {
                let tag = MailQueueChip(blocks)
                    .environment(\.backgroundProminence, increased ? .increased : .standard)
                    .environment(\.colorScheme, scheme)
                let contrast = try tagContrast(tag, on: increased ? selection : plain, appearance: appearance)
                // 3 to 1 is the least for a control to be told from its ground. A white word on the
                // selection's blue reaches about 5 to 1 with no ground at all.
                guard contrast >= (increased ? 3.0 : 4.0) else {
                    throw CommandError.failure("A mail queue tag cannot be read on \(increased ? "the selected" : "a plain") row, \(name.rawValue): its word and its ground differ by \(String(format: "%.2f", contrast)) to 1.")
                }
            }
            // The measure itself: a word in the colour of its ground counts as unreadable.
            let blind = Text(blocks).font(.caption2.weight(.medium)).foregroundStyle(Color.white)
                .padding(.horizontal, 6).padding(.vertical, 1.5).background(Capsule().fill(Color.white))
            guard try tagContrast(blind, on: selection, appearance: appearance) < 1.1 else {
                throw CommandError.failure("The tag check does not notice a word in the colour of its ground.")
            }
        }
    }

    /// The heading of a list is a bar that can be told from the list it stays above, and its words
    /// can be read on it: dark and light, each also with Increase Contrast. With the list's own
    /// ground, a tag that the heading cut looked as if it ran into the heading (2026-12-26).
    static func checkHeading() throws {
        let blocks = "\u{2588} \u{2588} \u{2588}"
        let names: [NSAppearance.Name] = [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua]
        for name in names {
            guard let appearance = NSAppearance(named: name) else { continue }
            var list = NSColor.textBackgroundColor
            appearance.performAsCurrentDrawingAppearance {
                list = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? list
            }
            // Half list, half bar: the measure takes one for the ground and the other for the word.
            let ground = list
            let halves = HStack(spacing: 0) {
                Color(nsColor: ground).frame(width: 60, height: 30)
                MailQueueHeadingGround().frame(width: 60, height: 30)
            }
            let step = try tagContrast(halves, on: ground, appearance: appearance)
            guard step >= 1.15 else {
                throw CommandError.failure("A mail queue heading cannot be told from its list, \(name.rawValue): their grounds differ by \(String(format: "%.2f", step)) to 1.")
            }
            let words = try tagContrast(MailQueueHeading(blocks), on: ground, appearance: appearance)
            guard words >= 4.5 else {
                throw CommandError.failure("A mail queue heading cannot be read on its bar, \(name.rawValue): its words and its ground differ by \(String(format: "%.2f", words)) to 1.")
            }
        }
        // The measure itself: a bar in the list's colour counts as no bar.
        if let appearance = NSAppearance(named: .darkAqua) {
            let same = HStack(spacing: 0) {
                Color(nsColor: .textBackgroundColor).frame(width: 60, height: 30)
                Color(nsColor: .textBackgroundColor).frame(width: 60, height: 30)
            }
            guard try tagContrast(same, on: .textBackgroundColor, appearance: appearance) < 1.05 else {
                throw CommandError.failure("The heading check does not notice a bar in the colour of its list.")
            }
        }
    }

    /// Tab's stops in the window: from the list through the mail's text and every button, and
    /// back the other way. It walks the window's key views, which is what Tab does in a key
    /// window; it presses no key, because a key reaches only a key window and a check's is none.
    /// With SwiftUI buttons this walk went from the list to the text and back (runner, 2026-12-25).
    static func checkKeyboard(_ panel: MailQueuePanel, buttons titles: [String], inOrder: Bool) throws {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        let all = panel.contentView.map(views(in:)) ?? []
        guard let table = all.first(where: { $0 is NSTableView }),
              let text = all.first(where: { $0.identifier == MailQueuePanel.textIdentifier }) else {
            throw CommandError.failure("The mail queue window has no list or no mail text for the keyboard.")
        }
        // The way to the archive, or back from it, stands in the window's head like the lock: it is
        // one stop, wherever the walk comes by it.
        let head = panel.model.showsArchive ? [MailQueueView.showQueueTitle]
            : panel.model.archiveCount != nil ? [MailQueueView.showArchiveTitle] : []
        let buttons = all.compactMap { $0 as? MailQueueKeyButton }
        guard buttons.map(\.title).sorted() == (titles + head).sorted(), buttons.allSatisfy(\.canBecomeKeyView) else {
            throw CommandError.failure("The mail queue window's buttons are not the stops for Tab that it should have: \(buttons.map(\.title)).")
        }
        func walk(_ step: () -> Void) throws -> [String] {
            guard panel.makeFirstResponder(table) else {
                throw CommandError.failure("The mail list does not take the keyboard.")
            }
            var stops: [String] = []
            for _ in 0..<(titles.count + head.count + 8) {
                step()
                let responder = panel.firstResponder
                if responder === table { return stops }
                if responder === text {
                    stops.append("text")
                } else if let button = responder as? MailQueueKeyButton {
                    stops.append(button.title)
                } else if responder is MailQueueLockControl {
                    stops.append("lock")
                }
            }
            throw CommandError.failure("Tab does not come back to the mail list: \(stops).")
        }
        let forward = try walk { panel.selectNextKeyView(nil) }
        let backward = try walk { panel.selectPreviousKeyView(nil) }
        // The lock in the window's head is one stop, wherever the walk comes by it.
        let expected = ["text"] + titles
        let below = forward.filter { $0 != "lock" && !head.contains($0) }
        guard forward.count == below.count + 1 + head.count, inOrder ? below == expected : below.sorted() == expected.sorted(),
              backward == Array(forward.reversed()) else {
            let setting = NSApp.isFullKeyboardAccessEnabled ? "on" : "off"
            throw CommandError.failure("Tab does not go from the mail list through the mail's text, every button and the lock: forward \(forward), backward \(backward), with the macOS setting Keyboard navigation \(setting).")
        }
        guard MailQueuePanel.keyboardPlace(isKey: true, responder: table) == .list,
              MailQueuePanel.keyboardPlace(isKey: true, responder: text) == .text,
              MailQueuePanel.keyboardPlace(isKey: true, responder: buttons.first) == .elsewhere,
              MailQueuePanel.keyboardPlace(isKey: false, responder: table) == .elsewhere else {
            throw CommandError.failure("The mail queue window does not know where the keyboard is.")
        }
    }

    /// The lock keeps the window in front: the window's level follows it, the button says its state
    /// in symbol and words, and the choice is remembered across windows. The press here is
    /// `performClick`, which holds the wiring and not the click; the click and Command-L are proven
    /// on the Mac.
    static func checkLock() throws {
        guard let scratch = ScratchDefaults() else {
            throw CommandError.failure("Could not create throwaway preferences.")
        }
        defer { scratch.remove() }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-mail-queue-lock-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try MailQueueFixture.write(to: root)
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        func open() -> MailQueuePanel {
            let model = MailQueueModel(store: MailQueueStore(url: url), isTestQueue: true,
                                       pause: .milliseconds(40), remembering: scratch.defaults)
            let panel = MailQueuePanel(model: model, autosave: false)
            panel.alphaValue = 0
            model.isInView = { true }
            panel.open(activating: false)
            settle(0.3)
            return panel
        }
        func lockButton(of panel: MailQueuePanel) throws -> MailQueueLockControl {
            guard let button = (panel.contentView.map(views(in:)) ?? []).compactMap({ $0 as? MailQueueLockControl }).first else {
                throw CommandError.failure("The mail queue window has no lock button.")
            }
            return button
        }
        let unlocked = WindowLock(isLocked: false), locked = WindowLock(isLocked: true)

        let panel = open()
        defer { panel.close() }
        let button = try lockButton(of: panel)
        guard !panel.model.lock.isLocked, panel.level == .normal, button.state == .off, button.canBecomeKeyView,
              button.accessibilityRole() == .checkBox, button.accessibilityLabel() == WindowLock.label,
              button.accessibilityValueDescription() == unlocked.value, button.toolTip == WindowLock.toolTip else {
            throw CommandError.failure("The mail queue window must start unlocked among the other windows, with a labelled lock button that Tab reaches.")
        }
        button.performClick(nil)
        settle(0.2)
        guard panel.model.lock.isLocked, panel.level == .floating, panel.isVisible, button.state == .on,
              scratch.defaults.bool(forKey: MailQueueModel.lockedKey),
              button.accessibilityValueDescription() == locked.value, button.contentTintColor == .white else {
            throw CommandError.failure("The lock button must keep the mail queue window in front, say so and remember it.")
        }
        // The closed lock is white on a red of its own: at least 4.5 to 1, whatever the appearance.
        func luminance(_ color: NSColor) -> Double {
            func linear(_ component: CGFloat) -> Double {
                let value = Double(max(0, min(1, component)))
                return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        let whiteOnRed = 1.05 / (luminance(MailQueueLockButton.lockedGround) + 0.05)
        guard whiteOnRed >= 4.5 else {
            throw CommandError.failure("The white lock on its red ground is \(String(format: "%.2f", whiteOnRed)) to 1; it needs 4.5 to 1.")
        }

        // Closing keeps the lock, and the next window opens in front again.
        panel.close()
        let again = open()
        defer { again.close() }
        let second = try lockButton(of: again)
        guard again.model.lock.isLocked, again.level == .floating, second.state == .on,
              second.accessibilityValueDescription() == locked.value else {
            throw CommandError.failure("A locked mail queue window must open locked again.")
        }
        // What Command-L calls: the window goes back among the others and stays open.
        again.model.toggleLock()
        settle(0.2)
        guard !again.model.lock.isLocked, again.level == .normal, again.isVisible, second.state == .off,
              !scratch.defaults.bool(forKey: MailQueueModel.lockedKey),
              second.accessibilityValueDescription() == unlocked.value else {
            throw CommandError.failure("Unlocking must put the mail queue window back among the other windows and leave it open.")
        }
    }

    /// A button that is pressed while it has the keyboard and then leaves the window hands the
    /// keyboard on: **Remove…** to **Remove**. Esc takes the question back, leaves the window open and
    /// the keyboard on **Remove…**. The press here is `performClick` and Esc is `cancelOperation`,
    /// which hold the hand-over and not the key; the keys are proven on the Mac.
    static func checkKeyboardFollows(_ panel: MailQueuePanel) throws {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        func keyboardButton() -> String? { (panel.firstResponder as? MailQueueKeyButton)?.title }
        func arrives(at heir: String, after what: String) throws {
            let deadline = Date().addingTimeInterval(3)
            while keyboardButton() != heir, Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            }
            guard keyboardButton() == heir else {
                throw CommandError.failure("After \(what) the keyboard did not go to \(heir): it is on \(keyboardButton() ?? "no button").")
            }
        }
        func press(_ title: String, expecting heir: String) throws {
            let buttons = (panel.contentView.map(views(in:)) ?? []).compactMap { $0 as? MailQueueKeyButton }
            guard let pressed = buttons.first(where: { $0.title == title }), panel.makeFirstResponder(pressed) else {
                throw CommandError.failure("The mail queue window has no button \(title) that takes the keyboard: \(buttons.map(\.title)).")
            }
            pressed.performClick(nil)
            try arrives(at: heir, after: title)
        }
        try press(MailQueueView.askTitle, expecting: MailQueueView.removeTitle)
        panel.cancelOperation(nil)
        guard panel.isVisible, panel.model.removalArmed == nil else {
            throw CommandError.failure("Esc at the question before a removal closed the window or left the question.")
        }
        try arrives(at: MailQueueView.askTitle, after: "Esc")
    }

    static func run() throws {
        try checkTags()
        try checkHeading()
        try checkLock()
        func wait(_ what: String, until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(6)
            while !done(), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            }
            if !done() { throw CommandError.failure("The mail queue check timed out: \(what).") }
        }
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-mail-queue-panel-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try MailQueueFixture.write(to: root)
        func change(_ sql: String) throws {
            var writer: OpaquePointer?
            defer { sqlite3_close_v2(writer) }
            guard sqlite3_open_v2(url.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("The invented mail store could not be changed: \(sql)")
            }
        }

        // Closures that run on the main actor may not change a local variable, so a box holds what they record.
        @MainActor final class Record {
            var redraws = 0
            var copied: [String] = []
        }
        let record = Record()

        // The button says nothing before the menu asks, then counts what no chat has read.
        let feature = MailQueueFeature(configuration: (url, true), unseen: true)
        feature.onStatusChange = { record.redraws += 1 }
        guard let idle = feature.slice.entry(), idle.id == "mail-queue", idle.name == "Mail queue",
              idle.caption == "Mail queue", idle.face == .symbol("tray.full.fill"),
              idle.status.badge == nil, idle.status.text == "no mail on its way · test queue" else {
            throw CommandError.failure("The mail queue button counted before the menu asked, or lost its name or icon.")
        }
        feature.refresh()
        try wait("the button's count") { record.redraws == 1 }
        guard let counted = feature.slice.entry(), counted.status.tone == .neutral, counted.status.badge == "8",
              counted.status.text == "8 not read · 1 not answered · 2 held for you · test queue" else {
            throw CommandError.failure("The mail queue button does not count the invented queue: \(String(describing: feature.slice.entry()?.status)).")
        }
        feature.refresh()
        settle(0.4)
        guard record.redraws == 1 else {
            throw CommandError.failure("An unchanged mail count redrew the launcher.")
        }
        let absent = MailQueueFeature(configuration: (root.appendingPathComponent("absent/mail.sqlite"), false), unseen: true)
        absent.refresh()
        try wait("the count of a missing store") { absent.slice.entry()?.status.tone == .off }
        guard absent.slice.entry()?.status.text == "agent-mail has no mail store yet" else {
            throw CommandError.failure("A Mac without agent-mail's store does not show the mail queue button as off.")
        }

        // The window names a chat as the store names its inbox, also where the roster is older, and
        // asks the roster only about a name whose inbox the store does not have.
        let rosterNames = ["builder": "builder-stale", "cloud-unverified-sample": "cloud-unverified-renamed"]
        let model = MailQueueModel(store: MailQueueStore(url: url), isTestQueue: true,
                                   currentName: { rosterNames[$0] },
                                   pause: .milliseconds(40), writePasteboard: { record.copied.append($0) })
        let panel = MailQueuePanel(model: model, autosave: false)
        panel.alphaValue = 0
        model.isInView = { true }
        guard panel.title == "Mail queue · test queue", model.queue.isEmpty, !model.loaded else {
            throw CommandError.failure("The mail queue window read its store before it was opened, or does not say that it shows a test queue.")
        }
        panel.open(activating: false)
        try wait("the first read") { model.loaded }
        guard panel.isVisible, panel.contentView is NSHostingView<MailQueueView>, model.problem == nil,
              model.shown.summary == MailQueueSummary(unread: 8, unanswered: 1, yours: 2),
              model.shown.mails.first?.sender == "@builder", model.opened == nil else {
            throw CommandError.failure("The open mail queue window does not list the invented queue: \(model.shown.summary.text), \(model.problem ?? "no problem").")
        }
        guard model.shown.mails.contains(where: { $0.place == .held && $0.sender == "@cloud-unverified-renamed" }) else {
            throw CommandError.failure("The mail queue window does not ask the roster about a sender whose inbox the store does not have.")
        }

        // The list keeps its share of the window, so that opening a mail does not move the rows.
        guard MailQueueView.listWidth(in: 640) == 300, MailQueueView.listWidth(in: 860) == 361,
              MailQueueView.listWidth(in: 1_600) == 420 else {
            throw CommandError.failure("The mail list is not about two fifths of its window, between 300 and 420 points.")
        }

        // A mail that its chat reads while Alexander has it open stays readable and says that it left.
        let first = model.shown.mails[0]
        model.selection = first.id
        guard model.opened == first, !model.openedLeft else {
            throw CommandError.failure("Selecting a mail did not open it.")
        }
        try change("UPDATE mail SET seen=1, reply_to=NULL WHERE n=1")
        try wait("the selected mail leaving the queue") { model.openedLeft }
        guard model.opened?.id == first.id, model.opened?.text == first.text, model.selection == first.id,
              !model.queue.mails.contains(where: { $0.id == first.id }), model.shown.summary.unread == 7 else {
            throw CommandError.failure("A mail that left the queue while it was open vanished, or is still listed.")
        }

        // A long message shows its first line until all of it is asked for; Copy takes what is shown.
        guard let long = model.shown.mails.first(where: { $0.longText != nil }), let sha = long.longText else {
            throw CommandError.failure("The invented queue has no long message.")
        }
        model.selection = long.id
        guard model.opened == long, !model.openedLeft, model.text(of: long) == long.text,
              long.text.contains("agent-mail blob \(sha)") else {
            throw CommandError.failure("A long message did not open with its short body.")
        }
        // Tab reaches the list, the mail's text and both buttons, whatever macOS's setting says.
        settle(0.3)
        try checkKeyboard(panel, buttons: ["Show the whole long message", "Copy text"], inOrder: true)
        settle(0.1)
        guard model.keyboard == .elsewhere else {
            throw CommandError.failure("A mail queue window that is not the key window drew a frame for the keyboard.")
        }
        model.loadFullText(of: long)
        try wait("the long message's text") { model.fullTexts[sha] != nil }
        model.copyText(of: long)
        guard model.text(of: long) == MailQueueFixture.longText, record.copied == [MailQueueFixture.longText],
              model.notice == "Copied" else {
            throw CommandError.failure("The whole long message was not shown or copied.")
        }

        // One chat's mail: what waits for it and what it sent. A selection outside it is given up.
        let webChat = AgentMailPeer(name: "cloud-sample-web-7k2p", label: "sample-web-7k2p", harness: "cloud",
                                    session: "sample-web-7k2p", live: false, cwd: "", address: "cloud-07")
        let focus = MailQueueModel.Focus(webChat)
        guard focus.inboxID == MailQueueFixture.webChat, focus.name == "@cloud-07" else {
            throw CommandError.failure("A roster entry does not name its inbox as agent-mail's store does: \(focus).")
        }
        model.show(only: focus)
        guard model.shown.mails.count == 5, model.shown.elsewhere.map(\.count) == [1], model.selection == long.id,
              model.shown.mails.contains(where: { $0.place == .unanswered && $0.sender == "@cloud-07" }) else {
            throw CommandError.failure("The window does not show one web chat's mail: \(model.shown.mails.map(\.spoken)).")
        }
        settle(0.3)
        try checkKeyboard(panel, buttons: ["Show all mail", "Copy text"], inOrder: false)
        model.show(only: MailQueueModel.Focus(inboxID: MailQueueFixture.docs, name: "@neon-docs"))
        guard model.shown.mails.count == 2, model.selection == nil, model.opened == nil else {
            throw CommandError.failure("A selection outside the chosen chat's mail was kept: \(model.shown.mails.map(\.spoken)).")
        }
        model.show(only: nil)
        guard model.focus == nil, model.shown.summary.unread == 7 else {
            throw CommandError.failure("Show all mail did not bring the whole queue back.")
        }

        // A read that fails says so and knows nothing about the mail: an open mail stays as it
        // was read and is not said to have left the queue.
        let kept = model.shown.mails[0]
        model.selection = kept.id
        guard model.opened == kept else {
            throw CommandError.failure("Selecting a mail before the failing read did not open it.")
        }
        try change("ALTER TABLE mail RENAME COLUMN state TO was_state")
        try wait("the read of a store that lost a column") { model.problem != nil }
        guard model.opened == kept, !model.openedLeft, model.queue.isEmpty, !model.storeMissing else {
            throw CommandError.failure("A failed read closed the open mail or said that it left the queue.")
        }
        try change("ALTER TABLE mail RENAME COLUMN was_state TO state")
        try wait("the read after the store was whole again") { model.problem == nil }
        guard model.opened == kept, !model.openedLeft, model.shown.summary.unread == 7 else {
            throw CommandError.failure("The queue did not come back after a failed read.")
        }

        // A covered window reads nothing, and a closed one keeps nothing.
        model.isInView = { false }
        settle(0.2)
        try change("UPDATE mail SET seen=1 WHERE n=2")
        settle(0.3)
        guard model.shown.summary.unread == 7 else {
            throw CommandError.failure("A covered mail queue window read its store.")
        }
        model.isInView = { true }
        try wait("the read after the window came back into view") { model.shown.summary.unread == 6 }
        model.selection = model.shown.mails.first?.id
        panel.close()
        guard !panel.isVisible, model.queue.isEmpty, model.opened == nil, model.selection == nil,
              model.fullTexts.isEmpty, !model.loaded else {
            throw CommandError.failure("The closed mail queue window kept mail in memory.")
        }
        try change("UPDATE mail SET seen=1 WHERE n=4")
        settle(0.3)
        guard model.queue.isEmpty, !model.loaded else {
            throw CommandError.failure("The closed mail queue window read its store.")
        }

        // The feature opens the window for one chat, brings the whole queue back on its button,
        // and lets go of the window once it closed.
        feature.open(for: webChat)
        guard feature.isOpen, let opened = feature.openModel, opened.focus == focus, opened.isTestQueue else {
            throw CommandError.failure("The mail queue did not open for one web chat.")
        }
        try wait("the read of the window the feature opened") { opened.loaded }
        guard opened.shown.mails.allSatisfy({ $0.involves(MailQueueFixture.webChat) }), !opened.shown.mails.isEmpty else {
            throw CommandError.failure("The window opened for one web chat lists other chats' mail.")
        }
        feature.slice.entry()?.open()
        guard feature.isOpen, feature.openModel === opened, opened.focus == nil else {
            throw CommandError.failure("The mail queue button did not show all mail in the open window.")
        }
        feature.close()
        try wait("the feature letting go of its closed window") { !feature.holdsWindow }
        guard !feature.isOpen, opened.queue.isEmpty else {
            throw CommandError.failure("The mail queue feature kept its closed window's mail.")
        }
        try runRemoval()
    }

    /// Taking a mail back in the window. A stand-in answers as agent-mail does and changes the
    /// invented store as agent-mail would; no relay and no real mailbox is involved.
    static func mouseProbe() throws {
        func wait(_ what: String, until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(8)
            while !done(), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            }
            if !done() { throw CommandError.failure("The mail removal check timed out: \(what).") }
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-mail-removal-panel-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try MailQueueFixture.write(to: root)
        let helper = root.appendingPathComponent("agent-mail")
        let calls = root.appendingPathComponent("calls")
        let delivered = root.appendingPathComponent("delivered")
        // With these files the stand-in answers as an agent-mail from before 2026-12-26, which
        // kept no copy of a removed mail, and as one whose time for Undo is over.
        let keepsNoCopy = root.appendingPathComponent("keeps-no-copy")
        let undoIsOver = root.appendingPathComponent("undo-is-over")
        // And with this one as an agent-mail that knows a mail by its ID alone, not by its row.
        let knowsNoRows = root.appendingPathComponent("knows-no-rows")
        let script = """
        #!/bin/sh
        here="$(dirname "$0")"
        echo "$*" >> "$here/calls"
        store="$AGENT_MAIL_STATE/mail.sqlite"
        mail="msg_id='$2' AND recipient='$3'"
        case "$2" in n[0-9]*)
            if [ -e "$here/knows-no-rows" ]; then
                echo "ValueError: badly formed hexadecimal UUID string" >&2
                exit 1
            fi
            mail="n=${2#n} AND msg_id='' AND recipient='$3'"
        esac
        if [ "$1" = "_queue-restore" ]; then
            if [ -e "$here/undo-is-over" ]; then
                printf '{"id":"%s","state":"gone"}' "$2"
            else
                /usr/bin/sqlite3 "$store" "UPDATE mail SET state=removed_from,removed_at=0,removed_from='' WHERE $mail AND state='removed'"
                printf '{"id":"%s","state":"restored","recipient":"%s"}' "$2" "$3"
            fi
            exit 0
        fi
        [ "$1" = "_queue-drop" ] || exit 2
        if [ "$3" = "--relay-removed" ]; then
            printf '{"key":"%s","status":"%s","found":true}' "$2" "$4"
        elif [ -e "$here/delivered" ]; then
            printf '{"id":"%s","state":"delivered"}' "$2"
        elif [ "${3#cloud:}" != "$3" ]; then
            /usr/bin/sqlite3 "$store" "UPDATE mail SET state='retracting' WHERE $mail AND state<>'forwarded'"
            printf '{"id":"%s","state":"atRelay","chat":"%s","key":"%s"}' "$2" "${3#cloud:}" "$2"
        elif [ -e "$here/keeps-no-copy" ]; then
            /usr/bin/sqlite3 "$store" "DELETE FROM mail WHERE $mail"
            printf '{"id":"%s","state":"removed"}' "$2"
        else
            /usr/bin/sqlite3 "$store" "UPDATE mail SET removed_from=state,state='removed',removed_at=CAST(strftime('%s','now') AS REAL) WHERE $mail"
            printf '{"id":"%s","state":"removed","undoUntil":"2099-01-01T00:00:00Z"}' "$2"
        fi
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        func called() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func change(_ sql: String) throws {
            var writer: OpaquePointer?
            defer { sqlite3_close_v2(writer) }
            guard sqlite3_open_v2(url.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("The invented mail store could not be changed: \(sql)")
            }
        }

        @MainActor final class Record {
            var woke = 0
            var failed: MailRemoval.Outcome?
            var told: [String] = []
        }
        let record = Record()
        let waiting = MailRetractionStore(url: root.appendingPathComponent("mail-retractions.json"))
        let center = MailRetractCenter(store: waiting)
        center.wakeLink = { record.woke += 1 }
        let remover = MailRemover(mail: AgentMailClient(executable: helper, state: root), center: center)
        // The roster knows a living chat under the name the chat that ended had. The archive must
        // not ask it: the mail was for the one that is gone.
        let model = MailQueueModel(store: MailQueueStore(url: url), isTestQueue: true, remover: remover,
                                   currentName: { $0 == "tester" ? "living-chat" : nil }, pause: .milliseconds(40))
        let panel = MailQueuePanel(model: model, autosave: false)
        model.isInView = { true }
        panel.open(activating: true)
        defer { panel.close() }
        try wait("the first read") { model.loaded }

        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        func all() -> [NSView] { panel.contentView.map(views(in:)) ?? [] }
        func pump(_ seconds: TimeInterval) {
            let end = Date(timeIntervalSinceNow: seconds)
            while Date() < end {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        func say(_ line: String) { print("PROBE " + line) }
        var number = 0
        func click(_ point: NSPoint, hardware: Bool) {
            number += 1
            if hardware {
                let screen = panel.convertPoint(toScreen: point)
                let top = NSScreen.screens[0].frame.maxY
                let at = CGPoint(x: screen.x, y: top - screen.y)
                for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
                    pump(0.08)
                }
            } else {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: panel.windowNumber, context: nil, eventNumber: number, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            }
            pump(0.5)
        }
        func rows(_ label: String) {
            guard let table = all().first(where: { $0 is NSTableView }) as? NSTableView else { say("\(label): no table"); return }
            for hardware in [false, true] {
                var results: [String] = []
                let visible = table.rows(in: table.visibleRect)
                for row in visible.location..<(visible.location + visible.length) where results.count < 6 {
                    let rect = table.rect(ofRow: row)
                    guard rect.height > 40, table.visibleRect.contains(rect) else { continue }
                    let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                    let hit = panel.contentView?.superview?.hitTest(point)
                    let before = model.selection
                    click(point, hardware: hardware)
                    results.append("row \(row) \(model.selection != before ? "SELECTED" : "same") tableRow=\(table.selectedRow) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil") inTable=\(hit?.isDescendant(of: table) == true)")
                }
                say("\(label) \(hardware ? "hardware" : "posted") key=\(panel.isKeyWindow) active=\(NSApp.isActive) level=\(panel.level.rawValue) responder=\(panel.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")\n   " + results.joined(separator: "\n   "))
            }
        }
        func press(_ title: String, hardware: Bool) {
            guard let button = all().compactMap({ $0 as? MailQueueKeyButton }).first(where: { $0.title == title }) else { say("no button \(title)"); return }
            click(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), hardware: hardware)
            say("pressed \(title) hardware=\(hardware) calls=\(called())")
        }
        center.linkSaid(retract: true)
        pump(1)
        rows("fresh")
        model.toggleLock(); pump(0.3); rows("locked")
        model.toggleLock(); pump(0.3); rows("unlocked")
        for hardware in [false, true] {
            guard let local = model.shown.mails(in: .unread).first(where: { !$0.isHosted && model.removalOffer(for: $0) == .offered }) else { say("no local mail"); break }
            model.selection = local.id; pump(0.5)
            press("Remove…", hardware: hardware); rows("asked")
            model.selection = local.id; pump(0.5)
            press("Remove…", hardware: hardware)
            press("Remove", hardware: hardware); pump(2)
            say("place after remove: \(String(describing: model.opened?.place))")
            rows("after remove")
            model.selection = local.id; pump(0.5)
            press("Undo", hardware: hardware); pump(2)
            say("place after undo: \(String(describing: model.opened?.place))")
            rows("after undo")
            model.toggleLock(); pump(0.3); rows("after undo, locked")
            model.toggleLock(); pump(0.3)
        }
        model.showArchive(true); pump(1); rows("archive")
        model.showArchive(false); pump(1); rows("back in queue")
        NSApp.deactivate(); pump(1); rows("deactivated")
    }

    private static func runRemoval() throws {
        func wait(_ what: String, until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(8)
            while !done(), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            }
            if !done() { throw CommandError.failure("The mail removal check timed out: \(what).") }
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-mail-removal-panel-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try MailQueueFixture.write(to: root)
        let helper = root.appendingPathComponent("agent-mail")
        let calls = root.appendingPathComponent("calls")
        let delivered = root.appendingPathComponent("delivered")
        // With these files the stand-in answers as an agent-mail from before 2026-12-26, which
        // kept no copy of a removed mail, and as one whose time for Undo is over.
        let keepsNoCopy = root.appendingPathComponent("keeps-no-copy")
        let undoIsOver = root.appendingPathComponent("undo-is-over")
        // And with this one as an agent-mail that knows a mail by its ID alone, not by its row.
        let knowsNoRows = root.appendingPathComponent("knows-no-rows")
        let script = """
        #!/bin/sh
        here="$(dirname "$0")"
        echo "$*" >> "$here/calls"
        store="$AGENT_MAIL_STATE/mail.sqlite"
        mail="msg_id='$2' AND recipient='$3'"
        case "$2" in n[0-9]*)
            if [ -e "$here/knows-no-rows" ]; then
                echo "ValueError: badly formed hexadecimal UUID string" >&2
                exit 1
            fi
            mail="n=${2#n} AND msg_id='' AND recipient='$3'"
        esac
        if [ "$1" = "_queue-restore" ]; then
            if [ -e "$here/undo-is-over" ]; then
                printf '{"id":"%s","state":"gone"}' "$2"
            else
                /usr/bin/sqlite3 "$store" "UPDATE mail SET state=removed_from,removed_at=0,removed_from='' WHERE $mail AND state='removed'"
                printf '{"id":"%s","state":"restored","recipient":"%s"}' "$2" "$3"
            fi
            exit 0
        fi
        [ "$1" = "_queue-drop" ] || exit 2
        if [ "$3" = "--relay-removed" ]; then
            printf '{"key":"%s","status":"%s","found":true}' "$2" "$4"
        elif [ -e "$here/delivered" ]; then
            printf '{"id":"%s","state":"delivered"}' "$2"
        elif [ "${3#cloud:}" != "$3" ]; then
            /usr/bin/sqlite3 "$store" "UPDATE mail SET state='retracting' WHERE $mail AND state<>'forwarded'"
            printf '{"id":"%s","state":"atRelay","chat":"%s","key":"%s"}' "$2" "${3#cloud:}" "$2"
        elif [ -e "$here/keeps-no-copy" ]; then
            /usr/bin/sqlite3 "$store" "DELETE FROM mail WHERE $mail"
            printf '{"id":"%s","state":"removed"}' "$2"
        else
            /usr/bin/sqlite3 "$store" "UPDATE mail SET removed_from=state,state='removed',removed_at=CAST(strftime('%s','now') AS REAL) WHERE $mail"
            printf '{"id":"%s","state":"removed","undoUntil":"2099-01-01T00:00:00Z"}' "$2"
        fi
        """
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        func called() -> [String] {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func change(_ sql: String) throws {
            var writer: OpaquePointer?
            defer { sqlite3_close_v2(writer) }
            guard sqlite3_open_v2(url.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("The invented mail store could not be changed: \(sql)")
            }
        }

        @MainActor final class Record {
            var woke = 0
            var failed: MailRemoval.Outcome?
            var told: [String] = []
        }
        let record = Record()
        let waiting = MailRetractionStore(url: root.appendingPathComponent("mail-retractions.json"))
        let center = MailRetractCenter(store: waiting)
        center.wakeLink = { record.woke += 1 }
        let remover = MailRemover(mail: AgentMailClient(executable: helper, state: root), center: center)
        // The roster knows a living chat under the name the chat that ended had. The archive must
        // not ask it: the mail was for the one that is gone.
        let model = MailQueueModel(store: MailQueueStore(url: url), isTestQueue: true, remover: remover,
                                   currentName: { $0 == "tester" ? "living-chat" : nil }, pause: .milliseconds(40))
        let panel = MailQueuePanel(model: model, autosave: false)
        panel.alphaValue = 0
        model.isInView = { true }
        panel.open(activating: false)
        defer { panel.close() }
        try wait("the first read") { model.loaded }
        func mail(_ place: QueuedMail.Place, hosted: Bool = false) throws -> QueuedMail {
            guard let found = model.queue.mails.first(where: { $0.place == place && $0.isHosted == hosted && $0.kind.isPeerMail }) else {
                throw CommandError.failure("The invented queue has no mail that is \(place.word).")
            }
            return found
        }

        // Unread local mail: the first press asks, Keep leaves it, the second press removes it.
        let local = try mail(.waiting)
        model.selection = local.id
        guard model.removalOffer(for: local) == .offered, model.removalOutcome(for: local) == nil else {
            throw CommandError.failure("Unread local mail does not offer Remove.")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try checkKeyboard(panel, buttons: ["Copy text", "Remove…"], inOrder: false)
        try checkKeyboardFollows(panel)
        guard model.removalArmed == nil, called().isEmpty else {
            throw CommandError.failure("Pressing Remove… and then Esc armed or removed a mail.")
        }
        model.remove(local)
        guard model.removalBusy == nil, called().isEmpty else {
            throw CommandError.failure("A mail was removed without the question before it.")
        }
        model.armRemoval(of: local)
        guard model.removalArmed == local.id else { throw CommandError.failure("Remove did not ask first.") }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try checkKeyboard(panel, buttons: ["Copy text", "Remove"], inOrder: false)
        model.keepMail()
        model.remove(local)
        guard model.removalArmed == nil, model.removalBusy == nil, called().isEmpty else {
            throw CommandError.failure("Taking the question back did not leave the mail where it was.")
        }
        guard model.keepsRemoved,
              MailRemoval.question(for: local, keepsRemoved: model.keepsRemoved).contains("You can undo it for 10 minutes.") else {
            throw CommandError.failure("The question before a removal does not say that it can be undone, on a store that keeps removed mail.")
        }
        model.armRemoval(of: local)
        model.remove(local)
        try wait("agent-mail's answer for local mail") { model.removalOutcome(for: local) == .removed && model.removalBusy == nil }
        // agent-mail keeps the removed mail for ten minutes. So long it stays open and listed, in
        // the list of removed mail, and the strip over its text carries Undo.
        try wait("the removed mail in the list of removed mail") { model.opened?.place == .removed }
        guard called() == ["_queue-drop \(local.messageID) \(local.recipientID)"], !model.openedLeft,
              model.shown.mails(in: .removed).map(\.id) == [local.id],
              !model.shown.mails(in: .unread).contains(where: { $0.id == local.id }),
              let kept = model.opened, kept.text == local.text, model.undoOffered(for: kept),
              MailRemoval.wasRemoved(kept, after: model.removalOutcome(for: kept)) else {
            throw CommandError.failure("A removed mail that agent-mail keeps is not listed as removed, with Undo: \(called()).")
        }
        model.armRemoval(of: kept)
        guard model.removalArmed == nil else {
            throw CommandError.failure("A removed mail can be armed for removal again.")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try checkKeyboard(panel, buttons: ["Copy text", MailQueueRemovedStrip.undoTitle], inOrder: false)

        // When the ten minutes are over the mail leaves the list and stays open to be read, with
        // no Undo. agent-mail's sweep deletes the row later; the store here still has it.
        try change("UPDATE mail SET removed_at=removed_at-660 WHERE msg_id='\(local.messageID)'")
        try wait("the end of the time for Undo") { model.openedLeft }
        guard model.shown.mails(in: .removed).isEmpty, model.opened?.id == local.id, !model.undoOffered(for: kept),
              MailRemoval.departure(removed: MailRemoval.wasRemoved(kept, after: model.removalOutcome(for: kept))).word == "removed" else {
            throw CommandError.failure("A removed mail whose time for Undo is over is still listed, or is not kept open as a removed one.")
        }
        model.undoRemoval(of: kept)
        guard model.removalBusy == nil, called().count == 1 else {
            throw CommandError.failure("Undo asked agent-mail after its time was over.")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try checkKeyboard(panel, buttons: ["Copy text"], inOrder: false)
        try change("UPDATE mail SET removed_at=removed_at+660 WHERE msg_id='\(local.messageID)'")
        try wait("the removed mail back in its time for Undo") { !model.openedLeft && model.opened?.place == .removed }

        // agent-mail says the time is over although the window still offered Undo: nothing comes
        // back, and the window says so.
        try Data().write(to: undoIsOver)
        model.undoRemoval(of: kept)
        try wait("agent-mail's answer to an Undo that came too late") { model.removalOutcome(for: local) == .undoOver && model.removalBusy == nil }
        try FileManager.default.removeItem(at: undoIsOver)
        guard model.opened?.place == .removed, called().last == "_queue-restore \(local.messageID) \(local.recipientID)" else {
            throw CommandError.failure("An Undo that came too late changed the mail, or agent-mail was not asked: \(called()).")
        }

        // Undo puts the mail back where it was, and the window stays on it.
        model.undoRemoval(of: kept)
        try wait("agent-mail's answer to Undo") { model.removalOutcome(for: local) == .restored && model.removalBusy == nil }
        try wait("the mail back in the list it was in") { model.opened?.place == .waiting }
        guard called().count == 3, model.selection == local.id, !model.openedLeft, model.shown.mails(in: .removed).isEmpty,
              model.shown.mails(in: .unread).contains(where: { $0.id == local.id }), model.removalOffer(for: local) == .offered else {
            throw CommandError.failure("Undo did not put the removed mail back where it was: \(called()).")
        }

        // An agent-mail from before 2026-12-26 keeps no copy: the mail leaves the queue at once,
        // stays open to be read, and the window says that it was removed. Nothing offers Undo.
        try Data().write(to: keepsNoCopy)
        model.armRemoval(of: local)
        model.remove(local)
        try wait("the answer of an agent-mail that keeps no copy") { model.removalOutcome(for: local) == .removed && model.removalBusy == nil }
        try wait("the removed mail leaving the list") { model.openedLeft }
        try FileManager.default.removeItem(at: keepsNoCopy)
        guard model.opened?.id == local.id, !model.queue.mails.contains(where: { $0.id == local.id }),
              let gone = model.opened, !model.undoOffered(for: gone) else {
            throw CommandError.failure("Removing mail that agent-mail does not keep left it listed, or offers Undo: \(called()).")
        }
        // The removed mail is still open to be read, and the window says that it was removed.
        guard model.opened?.text == local.text, model.removalOutcome(for: local)?.stillShown != nil,
              MailRemoval.departure(after: model.removalOutcome(for: local)).word == "removed" else {
            throw CommandError.failure("A mail that was just removed is not kept open as a removed one.")
        }

        // Mail its chat was shown offers nothing, and a press does nothing.
        let shown = try mail(.shown)
        model.selection = shown.id
        model.armRemoval(of: shown)
        guard case .refused = model.removalOffer(for: shown), model.removalArmed == nil else {
            throw CommandError.failure("Mail its chat was shown can be armed for removal.")
        }

        // agent-mail says the chat was faster: nothing is removed, and the window says so.
        let late = try mail(.parked)
        try Data().write(to: delivered)
        model.selection = late.id
        model.armRemoval(of: late)
        model.remove(late)
        try wait("agent-mail's answer for delivered mail") { model.removalOutcome(for: late) == .delivered && model.removalBusy == nil }
        try FileManager.default.removeItem(at: delivered)
        guard model.queue.mails.contains(where: { $0.id == late.id }), !model.openedLeft,
              MailRemoval.Outcome.delivered.sentence(recipient: late.recipient).contains("Nothing was removed") else {
            throw CommandError.failure("A mail that was already delivered vanished from the list.")
        }

        // Mail to a web chat needs a relay that takes it back. Then agent-mail holds it, the
        // question is kept in a file and the link is woken; the relay's answer ends it.
        let hosted = try mail(.atRelay, hosted: true)
        model.selection = hosted.id
        model.armRemoval(of: hosted)
        guard case .refused = model.removalOffer(for: hosted), model.removalArmed == nil else {
            throw CommandError.failure("Mail to a web chat offers Remove without a relay that takes it back.")
        }
        center.linkSaid(retract: true)
        guard model.removalOffer(for: hosted) == .offered else {
            throw CommandError.failure("Mail to a web chat does not offer Remove while the relay takes it back.")
        }
        model.armRemoval(of: hosted)
        model.remove(hosted)
        try wait("agent-mail's answer for mail to a web chat") { model.removalOutcome(for: hosted) == .underway && model.removalBusy == nil }
        try wait("the mail showing as being removed") { model.queue.mails.first(where: { $0.id == hosted.id })?.place == .removing }
        let chat = String(hosted.recipientID.dropFirst("cloud:".count))
        guard center.underway.map(\.key) == [hosted.messageID], center.underway.first?.chat == chat, record.woke == 1,
              model.removalOffer(for: hosted) == .underway, MailRetractCenter(store: waiting).underwayKeys == [hosted.messageID] else {
            throw CommandError.failure("A mail to a web chat that was taken back is not kept for the relay: \(center.underway).")
        }
        center.linkSaid(retract: false)
        guard model.removalOffer(for: hosted) == .underway else {
            throw CommandError.failure("A lost link forgot that a mail is being removed.")
        }
        // The relay's answer does not make a covered window read. It reads once, in full, when it
        // is in view again: the store did not change, so a read that asks for changes would find none.
        // A read that began while the window was in view may still end; the answer comes after it.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        model.isInView = { false }
        try wait("the reads that began before the window was covered") { !model.reading }
        guard model.queue.mails.first(where: { $0.id == hosted.id })?.place == .removing else {
            throw CommandError.failure("The mail to a web chat stopped being shown as being removed before the relay answered.")
        }
        center.answered(key: hosted.messageID, status: .read)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        guard model.queue.mails.first(where: { $0.id == hosted.id })?.place == .removing else {
            throw CommandError.failure("A covered mail queue window read its store on the relay's answer.")
        }
        model.isInView = { true }
        try wait("the relay's answer in the window") { model.queue.mails.first(where: { $0.id == hosted.id })?.place == .atRelay }
        guard model.removalOutcome(for: hosted) == .readAtRelay, center.underway.isEmpty, waiting.load().isEmpty,
              center.records.first?.outcome == .readAtRelay else {
            throw CommandError.failure("The relay's answer did not end the removal: \(String(describing: model.removalOutcome(for: hosted))).")
        }

        // An agent-mail that cannot be run removes nothing and says so.
        let broken = MailRemover(mail: AgentMailClient(executable: root.appendingPathComponent("absent"), state: root),
                                 center: MailRetractCenter(store: waiting))
        let other = try mail(.atRelay, hosted: true)
        Task { record.failed = await broken.remove(other) }
        try wait("the answer of an agent-mail that is not there") { record.failed != nil }
        guard case .failed? = record.failed, record.failed?.took == false else {
            throw CommandError.failure("An agent-mail that cannot be run counts as a removal: \(String(describing: record.failed)).")
        }

        // The archive: what a chat that ended left unread. The button in the window's head turns to
        // it and back, its mail is read only while it is shown, and a removal there can be undone.
        let asked = called().count
        guard model.archiveCount == MailArchive.Count(total: MailQueueFixture.archived, neverRead: MailQueueFixture.archivedNeverRead),
              !model.showsArchive, model.archive.isEmpty, !model.queue.mails.contains(where: \.isArchived) else {
            throw CommandError.failure("The queue does not know how much the archive holds, or lists its mail: \(String(describing: model.archiveCount)).")
        }
        model.showArchive(true)
        try wait("the archive's mail") { model.showsArchive && model.shownArchive.mails.count == MailQueueFixture.archived }
        guard model.selection == nil, model.opened == nil,
              model.shownArchive.mails(in: .neverRead).count == MailQueueFixture.archivedNeverRead,
              model.shownArchive.mails(in: .maybeRead).count == 1, model.shownArchive.mails(in: .automatic).count == 2 else {
            throw CommandError.failure("The archive does not list what was never read apart from the rest: \(MailArchive.List.allCases.map { model.shownArchive.mails(in: $0).count }).")
        }
        guard model.shownArchive.mails.filter({ $0.kind.isPeerMail }).allSatisfy({ $0.recipient == "@tester" }) else {
            throw CommandError.failure("The archive names a chat that ended as the roster's living chat of that name: \(Set(model.shownArchive.mails.map(\.recipient))).")
        }
        let never = model.shownArchive.mails(in: .neverRead)[0]
        // What the window does not write out, VoiceOver is told.
        record.told = []
        model.announce = { record.told.append($0) }
        model.selection = never.id
        guard model.opened == never, model.removalOffer(for: never) == .offered,
              let ownRecord = model.shownArchive.mails(in: .automatic).first(where: { !$0.kind.isPeerMail }),
              model.removalOffer(for: ownRecord) == .offered else {
            throw CommandError.failure("A mail in the archive did not open, or cannot be removed there.")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try checkKeyboard(panel, buttons: ["Copy text", "Remove…"], inOrder: false)
        model.armRemoval(of: never)
        model.remove(never)
        try wait("agent-mail's answer for archived mail") { model.removalOutcome(for: never) == .removed && model.removalBusy == nil }
        try wait("the removed mail among the archive's removed mail") { model.opened?.place == .removed }
        guard called().count == asked + 1, called().last == "_queue-drop \(never.messageID) \(never.recipientID)",
              model.shownArchive.mails(in: .removed).map(\.id) == [never.id], let out = model.opened, out.isArchived,
              model.archiveCount?.total == MailQueueFixture.archived - 1, model.undoOffered(for: out),
              !model.queue.mails.contains(where: { $0.id == never.id }) else {
            throw CommandError.failure("A mail removed from the archive is not listed there as removed, with Undo: \(called()).")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try checkKeyboard(panel, buttons: ["Copy text", MailQueueRemovedStrip.undoTitle], inOrder: false)
        model.undoRemoval(of: out)
        try wait("the mail back in the archive") { model.opened?.place == .neverRead && model.removalBusy == nil }
        guard model.removalOutcome(for: never) == .restored, model.archiveCount?.total == MailQueueFixture.archived,
              model.shownArchive.mails(in: .removed).isEmpty, model.selection == never.id,
              record.told == ["Removed from your archive.", "Put back into your archive."] else {
            throw CommandError.failure("Undo did not put the mail back into the archive, or VoiceOver was not told: \(called()), \(record.told).")
        }
        // Another mail takes the question back.
        model.armRemoval(of: never)
        guard model.asksRemoval else { throw CommandError.failure("A mail that was put back cannot be removed again.") }
        model.selection = ownRecord.id
        model.selection = never.id
        guard !model.asksRemoval, model.removalArmed == nil else {
            throw CommandError.failure("Selecting another mail left the question before a removal.")
        }

        // An old mail without an ID: agent-mail is told its row. One that knows no rows refuses,
        // which the window says in a sentence of its own, and the mail stays where it is.
        let aged = model.shownArchive.mails(in: .neverRead)[1]
        try change("UPDATE mail SET msg_id='' WHERE msg_id='\(aged.messageID)'")
        try wait("the archived mail without an ID") { model.shownArchive.mails.contains(where: \.messageID.isEmpty) }
        guard let nameless = model.shownArchive.mails(in: .neverRead).first(where: \.messageID.isEmpty),
              nameless.text == aged.text, nameless.key.hasPrefix("n"), model.removalOffer(for: nameless) == .offered else {
            throw CommandError.failure("An archived mail without an ID cannot be removed.")
        }
        model.selection = nameless.id
        try Data().write(to: knowsNoRows)
        model.armRemoval(of: nameless)
        model.remove(nameless)
        try wait("the refusal of an agent-mail that knows no rows") { model.removalOutcome(for: nameless) != nil && model.removalBusy == nil }
        guard model.removalOutcome(for: nameless) == .failed("agent-mail on this Mac cannot remove a mail without an ID yet."),
              model.opened?.place == .neverRead, model.archiveCount?.total == MailQueueFixture.archived else {
            throw CommandError.failure("An agent-mail that knows no rows is not named: \(String(describing: model.removalOutcome(for: nameless))).")
        }
        try FileManager.default.removeItem(at: knowsNoRows)
        model.armRemoval(of: nameless)
        model.remove(nameless)
        try wait("the mail without an ID among the archive's removed mail") { model.opened?.place == .removed && model.removalBusy == nil }
        guard called().last == "_queue-drop \(nameless.key) \(nameless.recipientID)", let gone = model.opened,
              gone.id == nameless.id, model.removalOutcome(for: gone) == .removed, model.undoOffered(for: gone) else {
            throw CommandError.failure("A mail without an ID was not removed by its row: \(called()).")
        }
        model.undoRemoval(of: gone)
        try wait("the mail without an ID back in the archive") { model.opened?.place == .neverRead && model.removalBusy == nil }
        guard called().last == "_queue-restore \(nameless.key) \(nameless.recipientID)", model.selection == nameless.id,
              model.removalOutcome(for: nameless) == .restored, model.archiveCount?.total == MailQueueFixture.archived else {
            throw CommandError.failure("Undo did not put back a mail without an ID: \(called()).")
        }

        // Back in the queue the archive's mail is let go, and one chat's mail is asked for there.
        model.showArchive(false)
        try wait("the queue again") { !model.showsArchive && !model.reading }
        guard model.archive.isEmpty, model.selection == nil, model.opened == nil else {
            throw CommandError.failure("The window kept the archive's mail after it turned back to the queue.")
        }
        model.showArchive(true)
        model.show(only: MailQueueModel.Focus(inboxID: MailQueueFixture.docs, name: "@neon-docs"))
        guard !model.showsArchive, model.focus?.inboxID == MailQueueFixture.docs else {
            throw CommandError.failure("One chat's mail was asked for, and the window stayed in the archive.")
        }
        model.show(only: nil)
        try wait("the reads after the archive") { !model.reading }

        model.armRemoval(of: local)
        panel.close()
        guard model.removalArmed == nil, model.queue.isEmpty else {
            throw CommandError.failure("The closed mail queue window kept a question about removing a mail.")
        }
    }

    /// The window on the invented queue, dark and light, with a request open.
    static func previewImages() throws -> [(name: String, image: NSBitmapImageRep)] {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-mail-queue-preview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Numbered chats, as a store of today has them, so the pictures show both names.
        let url = try MailQueueFixture.write(to: root, numbered: true)
        // A remover of its own: nothing runs agent-mail here, and no relay link knows this center.
        let center = MailRetractCenter(store: MailRetractionStore(url: root.appendingPathComponent("mail-retractions.json")))
        center.linkSaid(retract: true)
        let remover = MailRemover(mail: AgentMailClient(executable: root.appendingPathComponent("absent"), state: root),
                                  center: center)
        // Preferences of its own: the picture of a locked window must not lock Alexander's.
        guard let scratch = ScratchDefaults() else { throw CocoaError(.fileWriteUnknown) }
        defer { scratch.remove() }
        let model = MailQueueModel(store: MailQueueStore(url: url), isTestQueue: true, remover: remover,
                                   pause: .milliseconds(200), remembering: scratch.defaults, writePasteboard: { _ in })
        let panel = MailQueuePanel(model: model, autosave: false)
        panel.alphaValue = 0
        defer { panel.close() }
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        panel.open(activating: false)
        let deadline = Date(timeIntervalSinceNow: 10)
        while !model.loaded, Date() < deadline { settle(0.05) }
        model.selection = model.shown.mails.first?.id
        var images: [(name: String, image: NSBitmapImageRep)] = []
        func draw(_ name: String, _ appearance: NSAppearance.Name) throws {
            panel.appearance = NSAppearance(named: appearance)
            panel.setContentSize(NSSize(width: 860, height: 540))
            settle(0.8)
            guard let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { throw CocoaError(.fileWriteUnknown) }
            // The window's ground does not draw off screen; its colour is laid down first.
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(origin: .zero, size: rep.size).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            content.cacheDisplay(in: content.bounds, to: rep)
            images.append((name, rep))
        }
        try draw("mail-queue", .darkAqua)
        try draw("mail-queue-light", .aqua)
        // Scrolled so far that the heading cuts a row: the heading is a bar, and the cut is its edge.
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        if let table = panel.contentView.map(views(in:))?.first(where: { $0 is NSTableView }) {
            table.scroll(NSPoint(x: 0, y: 46))
            try draw("mail-queue-scrolled", .darkAqua)
            try draw("mail-queue-scrolled-light", .aqua)
            table.scroll(.zero)
        }
        // The question after the first press of Remove, and the words when the chat was faster.
        if let first = model.opened {
            model.armRemoval(of: first)
            try draw("mail-queue-remove-asks", .darkAqua)
            model.keepMail()
            center.note(id: first.id, recipient: first.recipient, outcome: .delivered)
            try draw("mail-queue-too-late", .aqua)
            // A mail that was just removed, in a window that is locked in front. agent-mail keeps
            // it for ten minutes: it stands in the list of removed mail, and the strip over its
            // text names the time and carries Undo. A window that cannot be seen reads nothing,
            // and this one is transparent: let it read what the store says.
            model.isInView = { true }
            center.note(id: first.id, recipient: first.recipient, outcome: .removed)
            func change(_ sql: String) {
                var writer: OpaquePointer?
                if sqlite3_open_v2(url.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK {
                    sqlite3_exec(writer, sql, nil, nil, nil)
                }
                sqlite3_close_v2(writer)
            }
            change("UPDATE mail SET removed_from=state,state='removed',removed_at=\(Date().timeIntervalSince1970) "
                + "WHERE msg_id='\(first.messageID)'")
            let kept = Date(timeIntervalSinceNow: 5)
            while model.opened?.place != .removed, Date() < kept { settle(0.05) }
            guard model.opened?.place == .removed else {
                throw CommandError.failure("The preview's removed mail is not listed as removed.")
            }
            model.toggleLock()
            try draw("mail-queue-removed", .darkAqua)
            try draw("mail-queue-removed-light", .aqua)
            // The same mail once agent-mail no longer keeps it: out of the list, and still open.
            change("DELETE FROM mail WHERE msg_id='\(first.messageID)'")
            let left = Date(timeIntervalSinceNow: 5)
            while !model.openedLeft, Date() < left { settle(0.05) }
            guard model.openedLeft else {
                throw CommandError.failure("The preview's removed mail did not leave the invented queue.")
            }
            try draw("mail-queue-removed-over", .darkAqua)
        }
        // The archive: what the chat that ended left unread, with a mail open that was never read.
        model.isInView = { true }
        model.showArchive(true)
        let read = Date(timeIntervalSinceNow: 5)
        while model.shownArchive.isEmpty, Date() < read { settle(0.05) }
        guard let unread = model.shownArchive.mails(in: .neverRead).first else {
            throw CommandError.failure("The preview's archive has no mail that was never read.")
        }
        model.selection = unread.id
        try draw("mail-queue-archive", .darkAqua)
        try draw("mail-queue-archive-light", .aqua)
        return images
    }
}
