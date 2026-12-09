import AppKit
import VitalsCore
import VitalsKernel

/// Drives the clipboard panel with an isolated store, a private pasteboard
/// and throwaway preferences. It proves the panel's logic below the events:
/// a real click or key on the installed app is proven separately, by hand or
/// by computer use (CLAUDE.md, "Verify and ship").
@MainActor
enum ClipboardPanelChecks {
    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-clipboard-panel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "dev.ancplua.vitals.selftest.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw CommandError.failure("Could not create throwaway preferences.")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        try removal(in: directory.appendingPathComponent("removal"), defaults: defaults)
        try lockAndClose(in: directory.appendingPathComponent("lock"), defaults: defaults)
        try limitExportAndClear(in: directory.appendingPathComponent("export"), defaults: defaults)
    }

    private static func pump(_ what: String, until done: () -> Bool) throws {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !done(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        guard done() else { throw CommandError.failure("Timed out: \(what).") }
    }

    private static func flush(_ monitor: ClipboardMonitor) throws {
        var flushed = false
        Task {
            await monitor.flush()
            flushed = true
        }
        try pump("the clipboard writer finishes") { flushed }
    }

    /// Writer and panel are both at rest, with the rows the store holds now.
    private static func settle(_ panel: ClipboardPanel) throws {
        try flush(panel.monitor)
        try pump("the panel finishes loading") { panel.loading == nil && panel.working == nil }
    }

    private static func search(_ panel: ClipboardPanel, _ text: String) throws {
        panel.searchField.stringValue = text
        panel.updateSearch()
        try settle(panel)
    }

    private static func fixtures(_ directory: URL, access: (@MainActor () -> ClipboardAccess)? = nil)
        throws -> (url: URL, board: NSPasteboard, monitor: ClipboardMonitor) {
        let url = directory.appendingPathComponent("clipboard.sqlite")
        let board = NSPasteboard.withUniqueName()
        guard board.setString("private fixture", forType: .string) else {
            throw CommandError.failure("Could not seed the private pasteboard.")
        }
        return (url, board, ClipboardMonitor(url: url, pasteboard: board, access: access ?? { .allowed }))
    }

    private static func show(_ panel: ClipboardPanel) throws {
        panel.alphaValue = 0
        panel.reload(keepingSelection: false)
        panel.orderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        try settle(panel)
    }

    // MARK: Preview

    /// Draws the panel's states as PNG files, light and dark, from a synthetic
    /// history in a temporary store. The window's material is not drawn
    /// offscreen, so the background is the plain window colour.
    static func writePreviews(to directory: URL) throws -> [String] {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-clipboard-preview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store) }
        let suite = "dev.ancplua.vitals.preview.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw CommandError.failure("Could not create throwaway preferences.")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AccessFixture()
        let (url, board, monitor) = try fixtures(store, access: { access.value })
        defer { board.releaseGlobally() }
        let now = Date()
        let picture = NSImage(size: NSSize(width: 320, height: 180), flipped: false) { bounds in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: bounds, angle: 30)
            return true
        }
        guard let tiff = picture.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
              let rep = NSBitmapImageRep(data: png) else {
            throw CommandError.failure("Could not create the preview picture.")
        }
        let digest = try ClipboardStore.writeImage(png, in: ClipboardStore.imagesURL(for: url))
        let samples = [
            #"{"name": "fixture", "values": [1, 2, 3]}"#,
            "[package]\nname = \"fixture\"\nversion = \"1.0\"",
            "public sealed record Fixture(string Name);\nnamespace Demo;",
            "# Heading\n\nSome **bold** text and a [link](https://example.com).",
            "https://example.com/a/synthetic/link",
            "A plain synthetic sentence that was copied a while ago."
        ]
        var history = ClipboardHistory.empty
        for index in 0..<40 {
            let age = Double(40 - index) * 1_800
            history = history.adding("\(samples[index % samples.count]) \(index)", at: now.addingTimeInterval(-age), limit: .unlimited)
        }
        history = history.adding(ClipboardImage(digest: digest, width: rep.pixelsWide, height: rep.pixelsHigh, bytes: png.count),
                                 at: now.addingTimeInterval(-600), limit: .unlimited)
        history = history.adding("The newest synthetic entry", at: now.addingTimeInterval(-20), limit: .unlimited)
        try ClipboardStore.save(history, to: url)
        let panel = ClipboardPanel(monitor: monitor, remembering: defaults)
        defer { panel.close() }
        try show(panel)

        var names: [String] = []
        func write(_ name: String) throws {
            try settle(panel)
            // Thumbnails load after the rows.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            for (prefix, appearance) in [("", NSAppearance.Name.aqua), ("dark-", .darkAqua)] {
                panel.appearance = NSAppearance(named: appearance)
                guard let view = panel.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                guard let capture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
                view.cacheDisplay(in: view.bounds, to: capture)
                let image = NSImage(size: view.bounds.size, flipped: false) { bounds in
                    NSColor.windowBackgroundColor.setFill()
                    bounds.fill()
                    capture.draw(in: bounds)
                    return true
                }
                var data: Data?
                panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                    data = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
                }
                guard let data else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: directory.appendingPathComponent("\(prefix)\(name).png"))
            }
            panel.appearance = nil
            names.append(name)
        }
        try write("unlocked")
        panel.lockButton.performClick(nil)
        try write("locked")
        panel.lockButton.performClick(nil)
        try search(panel, "fixture")
        try write("search")
        try search(panel, "")
        access.value = .denied
        panel.reload(keepingSelection: true)
        try write("access-denied")
        access.value = .allowed
        panel.exportButton.performClick(nil)
        try write("exported")
        panel.moreButton.menu?.performActionForItem(at: 1)
        try write("confirm-clear")
        return names
    }

    // MARK: Removal, retry, selection and image pruning

    private static func removal(in directory: URL, defaults: UserDefaults) throws {
        let (url, board, _) = try fixtures(directory)
        defer { board.releaseGlobally() }
        let folder = ClipboardStore.imagesURL(for: url)
        var changeCount = board.changeCount
        let date = Date(timeIntervalSince1970: 1)
        func picture(_ red: CGFloat) throws -> ClipboardEntry {
            let image = NSImage(size: NSSize(width: 2, height: 2), flipped: false) { bounds in
                NSColor(srgbRed: red, green: 0, blue: 0, alpha: 1).setFill()
                bounds.fill()
                return true
            }
            guard let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw CommandError.failure("Could not create the clipboard fixture PNG.")
            }
            let digest = try ClipboardStore.writeImage(png, in: folder)
            return ClipboardEntry(text: "", capturedAt: date,
                                  image: ClipboardImage(digest: digest, width: 2, height: 2, bytes: png.count))
        }
        let kept = try picture(0)
        let removed = try picture(1)
        let texts = ["match first", "match second", "match last"].map { ClipboardEntry(text: $0, capturedAt: date) }
        let history = ClipboardHistory(entries: [texts[0], kept, texts[1], removed, texts[2]])
        try ClipboardStore.save(history, to: url)
        let monitor = ClipboardMonitor(url: url, pasteboard: board, access: { .allowed })
        let panel = ClipboardPanel(monitor: monitor, remembering: defaults)
        try show(panel)
        defer { panel.close() }

        func rightClick(row: Int) throws -> NSMenu {
            let rect = panel.table.rect(ofRow: row)
            let point = panel.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1, pressure: 1),
                  let menu = panel.table.menu(for: event) else {
                throw CommandError.failure("The table has no menu for a right-click on row \(row).")
            }
            // The table names the row; its menu is filled as it opens.
            guard panel.table.clickedRow == row else {
                throw CommandError.failure("The table did not name the right-clicked row.")
            }
            panel.menuNeedsUpdate(menu)
            return menu
        }

        func finishRemoval() throws {
            guard panel.removing != nil else { throw CommandError.failure("The table did not submit a removal.") }
            try pump("the removal finishes") { panel.removing == nil }
            guard board.changeCount == changeCount else {
                throw CommandError.failure("Removing a row wrote to the pasteboard.")
            }
            try settle(panel)
        }

        try search(panel, "match")
        _ = panel.control(panel.searchField, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        guard let delete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                            windowNumber: panel.windowNumber, context: nil, characters: "\u{7f}",
                                            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51) else {
            throw CommandError.failure("Could not create the Delete event.")
        }
        guard panel.performKeyEquivalent(with: delete) else {
            throw CommandError.failure("Command-Delete did not handle the selected result.")
        }
        try finishRemoval()
        let remaining = history.removing(texts[1])
        guard try ClipboardStore.read(from: url) == remaining, panel.selectedEntry == texts[2] else {
            throw CommandError.failure("Filtered Delete lost the surviving text selection or changed another row.")
        }

        try search(panel, "Image")
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let menu = try rightClick(row: 1)
        guard menu.item(at: 0)?.title == "Remove", menu.item(at: 0)?.isEnabled == true,
              panel.selectedEntry == removed else {
            throw CommandError.failure("Right-click did not select the filtered image and offer Remove.")
        }
        // A selection change while the menu is open must not retarget it.
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let index = try Data(contentsOf: url)
        let corrupt = Data("unreadable index".utf8)
        try corrupt.write(to: url)
        // Repair the synthetic database on the removal notification, before
        // the already queued capture starts its own transaction.
        let observer = monitor.onChange
        var sawFailedRemoval = false
        monitor.onChange = { [weak monitor] in
            observer?()
            guard !sawFailedRemoval, let message = monitor?.removalError,
                  panel.statusLabel.stringValue == message, (try? Data(contentsOf: url)) == corrupt else { return }
            do {
                try index.write(to: url)
                sawFailedRemoval = true
            } catch { return }
        }
        defer { monitor.onChange = observer }
        menu.performActionForItem(at: 0)
        guard panel.removing == removed else {
            throw CommandError.failure("The menu removed another row than the one it was opened for.")
        }
        let busy = try rightClick(row: 0)
        guard busy.item(at: 0)?.isEnabled == false, !panel.removeButton.isEnabled else {
            throw CommandError.failure("Remove was enabled while another removal was pending.")
        }
        let capture = "queued fixture"
        board.clearContents()
        guard board.setString(capture, forType: .string), monitor.poll() else {
            throw CommandError.failure("Could not queue the capture behind Remove.")
        }
        changeCount = board.changeCount
        try finishRemoval()
        monitor.onChange = observer
        guard sawFailedRemoval, monitor.lastError == nil, let message = monitor.removalError,
              panel.statusLabel.stringValue == message,
              let withCapture = try ClipboardStore.read(from: url),
              withCapture.entries.first?.text == capture, Array(withCapture.entries.dropFirst()) == remaining.entries,
              let digest = removed.image?.digest, ClipboardStore.imageData(digest: digest, in: folder) != nil else {
            throw CommandError.failure("A queued capture hid the failed removal or changed its target.")
        }
        // The retry goes through the Remove button for the selected row.
        guard let row = panel.loadedEntries.firstIndex(of: removed) else {
            throw CommandError.failure("The image that failed to go is no longer listed.")
        }
        panel.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        panel.removeButton.performClick(nil)
        try finishRemoval()
        guard monitor.lastError == nil, monitor.removalError == nil,
              try ClipboardStore.read(from: url) == withCapture.removing(removed),
              panel.selectedEntry == kept, ClipboardStore.imageData(digest: digest, in: folder) == nil,
              let survivor = kept.image?.digest, ClipboardStore.imageData(digest: survivor, in: folder) != nil else {
            throw CommandError.failure("Remove did not persist and prune the selected image.")
        }
    }

    // MARK: Lock and close

    private static func lockAndClose(in directory: URL, defaults: UserDefaults) throws {
        let access = AccessFixture()
        let (url, board, monitor) = try fixtures(directory, access: { access.value })
        defer { board.releaseGlobally() }
        let date = Date(timeIntervalSince1970: 2)
        var history = ClipboardHistory.empty
        for i in 0..<450 { history = history.adding("entry \(i)", at: date, limit: .unlimited) }
        try ClipboardStore.setLimit(.unlimited, at: url)
        try ClipboardStore.save(history, to: url)
        let panel = ClipboardPanel(monitor: monitor, remembering: defaults)
        defer { panel.close() }
        let unlocked = ClipboardPanel.lockAppearance(locked: false)
        let locked = ClipboardPanel.lockAppearance(locked: true)
        guard panel.styleMask.contains(.closable), panel.standardWindowButton(.closeButton)?.isHidden == false,
              panel.title == "Clipboard", !panel.isLocked, panel.lockButton.state == .off,
              panel.lockButton.accessibilityLabel() == "Lock panel open",
              panel.lockButton.accessibilityValueDescription() == unlocked.value,
              unlocked.symbol != locked.symbol, unlocked.value != locked.value,
              panel.lockButton.keyEquivalent == "l", panel.lockButton.keyEquivalentModifierMask == .command,
              panel.lockButton.toolTip?.contains("⌘L") == true else {
            throw CommandError.failure("The panel must start unlocked, with a close button and a labelled lock button on ⌘L.")
        }

        // A closed panel holds nothing; an open one holds one page, and more on demand.
        guard panel.loadedEntries.isEmpty else { throw CommandError.failure("A closed panel must hold no entries.") }
        try show(panel)
        guard panel.loadedEntries == Array(history.entries.prefix(ClipboardPanel.pageSize)), panel.matched == 450,
              panel.statusLabel.stringValue == "450 entries", panel.accessLabel.isHiddenOrHasHiddenAncestor else {
            throw CommandError.failure("An open panel must show the newest page, the total and no access notice.")
        }
        panel.reload(keepingSelection: true, count: panel.loadedEntries.count + ClipboardPanel.pageSize)
        try settle(panel)
        try search(panel, "entry 44")
        guard panel.loadedEntries.map(\.text) == ["entry 449", "entry 448", "entry 447", "entry 446", "entry 445",
                                                  "entry 444", "entry 443", "entry 442", "entry 441", "entry 440", "entry 44"],
              panel.statusLabel.stringValue == "11 of 450" else {
            throw CommandError.failure("Search must scan the whole history, not the loaded page.")
        }
        try search(panel, "")
        guard panel.loadedEntries.count == ClipboardPanel.pageSize else {
            throw CommandError.failure("A cleared search must return to one page.")
        }

        // Unlocked: a copy and losing focus close the panel.
        panel.choose(3)
        try pump("an unlocked panel closes after a copy") { !panel.isVisible }
        try flush(monitor)
        guard board.string(forType: .string) == "entry 446", panel.loadedEntries.isEmpty else {
            throw CommandError.failure("Choosing a row must copy it, close the unlocked panel and drop its rows.")
        }
        try show(panel)
        panel.resignKey()
        guard !panel.isVisible else { throw CommandError.failure("An unlocked panel must close when it loses focus.") }

        // Locked: both automatic closes are suppressed, every explicit one works.
        try show(panel)
        panel.lockButton.performClick(nil)
        guard panel.isLocked, defaults.bool(forKey: ClipboardPanel.lockedKey), panel.lockButton.state == .on,
              panel.lockButton.accessibilityValueDescription() == locked.value else {
            throw CommandError.failure("The lock button must lock, say so and remember it.")
        }
        panel.resignKey()
        guard panel.isVisible else { throw CommandError.failure("A locked panel must stay open when it loses focus.") }
        panel.table.selectRowIndexes(IndexSet(integer: 5), byExtendingSelection: false)
        panel.choose(5)
        try pump("a locked panel finishes the copy") { panel.statusLabel.stringValue.hasPrefix("Copied") }
        try settle(panel)
        guard panel.isVisible, board.string(forType: .string) == "entry 444",
              panel.loadedEntries.first?.text == "entry 444", panel.selectedEntry?.text == "entry 444" else {
            throw CommandError.failure("A locked panel must copy, stay open and follow the entry to the top.")
        }
        panel.cancelOperation(nil)
        guard !panel.isVisible, panel.isLocked else { throw CommandError.failure("Escape must close a locked panel and keep the lock.") }
        try show(panel)
        panel.toggle()
        guard !panel.isVisible, panel.isLocked else { throw CommandError.failure("The hotkey must close a locked panel and keep the lock.") }
        try show(panel)
        panel.performClose(nil)
        try pump("the close button closes a locked panel") { !panel.isVisible }
        guard panel.isLocked, panel.loadedEntries.isEmpty else {
            throw CommandError.failure("The close button must close a locked panel, keep the lock and drop its rows.")
        }
        try show(panel)
        guard let commandW = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                              windowNumber: panel.windowNumber, context: nil, characters: "w",
                                              charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13),
              panel.performKeyEquivalent(with: commandW), !panel.isVisible else {
            throw CommandError.failure("⌘W must close the panel.")
        }

        // Alexander's path of 2026-12-09: lock, click elsewhere (it stays),
        // unlock, click elsewhere. Unlocked without the keyboard, nothing
        // would ever close the panel, so it must take the keyboard or go.
        try show(panel)
        panel.resignKey()
        guard panel.isVisible, panel.isLocked else {
            throw CommandError.failure("A locked panel must stay open when the click goes elsewhere.")
        }
        panel.lockButton.performClick(nil)
        guard !panel.isLocked, !panel.isVisible || panel.isKeyWindow else {
            throw CommandError.failure("Unlocked after a click elsewhere, the panel stays open without the keyboard: no click can close it.")
        }
        if panel.isVisible { panel.resignKey() }
        guard !panel.isVisible else {
            throw CommandError.failure("An unlocked panel must close when the next click goes elsewhere.")
        }
        panel.lockButton.performClick(nil)
        guard panel.isLocked else { throw CommandError.failure("The lock button must lock a closed panel too.") }

        // The next panel, as after a restart, starts locked.
        let restarted = ClipboardPanel(monitor: monitor, remembering: defaults)
        defer { restarted.close() }
        guard restarted.isLocked, restarted.lockButton.state == .on else {
            throw CommandError.failure("The lock must survive a restart.")
        }
        restarted.lockButton.performClick(nil)
        guard !restarted.isLocked, !defaults.bool(forKey: ClipboardPanel.lockedKey) else {
            throw CommandError.failure("Unlocking must be remembered too.")
        }

        // Anything but Always Allow is said in the panel, with the place to change it.
        access.value = .denied
        try show(restarted)
        guard !restarted.accessLabel.isHiddenOrHasHiddenAncestor,
              restarted.accessLabel.stringValue == ClipboardAccess.denied.notice else {
            throw CommandError.failure("A denied pasteboard must be named in the panel.")
        }
    }

    // MARK: Limit, export and clear

    private static func limitExportAndClear(in directory: URL, defaults: UserDefaults) throws {
        let (url, board, monitor) = try fixtures(directory)
        defer { board.releaseGlobally() }
        let exports = ClipboardStore.exportsURL(for: url)
        let date = Date(timeIntervalSince1970: 3)
        var history = ClipboardHistory.empty
        for i in 0..<260 { history = history.adding("entry \(i)", at: date, limit: .unlimited) }
        try ClipboardStore.setLimit(.fiveHundred, at: url)
        try ClipboardStore.save(history, to: url)
        defaults.removeObject(forKey: ClipboardPanel.lockedKey)
        let panel = ClipboardPanel(monitor: monitor, remembering: defaults)
        defer { panel.close() }
        try show(panel)
        func folders() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: exports.path)) ?? []).sorted()
        }
        func choose(_ limit: ClipboardLimit) throws {
            panel.limitPopup.selectItem(withTag: limit.rawValue)
            guard let action = panel.limitPopup.action else { throw CommandError.failure("The limit popup has no action.") }
            NSApp.sendAction(action, to: panel.limitPopup.target, from: panel.limitPopup)
            try settle(panel)
        }
        guard panel.limitPopup.itemTitles == ["Keep 200 entries", "Keep 500 entries", "Keep no limit"],
              panel.limitPopup.selectedTag() == 500, panel.limitPopup.accessibilityLabel() == "History limit" else {
            throw CommandError.failure("The limit popup must offer 200, 500 and no limit and show the stored choice, got \(panel.limitPopup.itemTitles).")
        }

        // Export at any time: the path is shown and the history stays.
        panel.exportButton.performClick(nil)
        try settle(panel)
        guard let export = panel.exported, export.entries == 260, folders() == [export.folder.lastPathComponent],
              panel.statusLabel.stringValue.hasPrefix("Exported 260 entries."),
              panel.statusLabel.stringValue.hasSuffix((export.folder.path as NSString).abbreviatingWithTildeInPath),
              !panel.revealButton.isHiddenOrHasHiddenAncestor,
              FileManager.default.fileExists(atPath: export.folder.appendingPathComponent("clipboard.md").path),
              try ClipboardStore.read(from: url) == history else {
            throw CommandError.failure("Export must write a folder, show its path with Show in Finder and keep the history.")
        }

        // A lower limit exports what it drops; a higher one drops nothing.
        try choose(.twoHundred)
        guard monitor.summary == ClipboardSummary(entries: 200, images: 0, limit: .twoHundred),
              let dropped = panel.exported, dropped.entries == 60, folders().count == 2,
              panel.statusLabel.stringValue.contains("60 entries past the new limit"),
              try ClipboardStore.read(from: url) == history.trimmed(to: .twoHundred) else {
            throw CommandError.failure("Lowering the limit must export the 60 entries it drops.")
        }
        try choose(.unlimited)
        guard monitor.summary == ClipboardSummary(entries: 200, images: 0, limit: .unlimited),
              panel.exported == nil, folders().count == 2 else {
            throw CommandError.failure("Raising the limit must not export.")
        }

        // An export that fails deletes nothing and is said in the panel.
        let saved = directory.appendingPathComponent("exports-aside")
        try FileManager.default.moveItem(at: exports, to: saved)
        try Data("in the way".utf8).write(to: exports)
        panel.clearButton.performClick(nil)
        try settle(panel)
        guard panel.statusLabel.stringValue.hasPrefix("Could not export, so nothing was cleared."),
              monitor.summary.entries == 200, panel.loadedEntries.count == 200 else {
            throw CommandError.failure("A failed export must clear nothing.")
        }
        try choose(.twoHundred)
        try choose(.fiveHundred)
        guard panel.limitPopup.selectedTag() == 500, monitor.summary.limit == .fiveHundred else {
            throw CommandError.failure("A limit change that drops nothing needs no export.")
        }
        try ClipboardStore.apply((0..<10).map { .addText("late \($0)", at: date) }, at: url)
        try choose(.twoHundred)
        guard panel.statusLabel.stringValue.hasPrefix("Could not export the older entries, so the limit stays at 500 entries."),
              panel.limitPopup.selectedTag() == 500, try ClipboardStore.summary(at: url).entries == 210 else {
            throw CommandError.failure("A lower limit whose export fails must change nothing.")
        }
        try FileManager.default.removeItem(at: exports)
        try FileManager.default.moveItem(at: saved, to: exports)

        // Clear history: exported first, then deleted; a later copy stays.
        let before = try ClipboardStore.read(from: url) ?? .empty
        panel.clearButton.performClick(nil)
        try settle(panel)
        guard let cleared = panel.exported, cleared.entries == 210, folders().count == 3,
              panel.statusLabel.stringValue.hasPrefix("Exported 210 entries, then cleared the history."),
              monitor.summary.entries == 0, panel.loadedEntries.isEmpty,
              !panel.clearButton.isEnabled, !panel.exportButton.isEnabled,
              let markdown = try? String(contentsOf: cleared.folder.appendingPathComponent("clipboard.md"), encoding: .utf8),
              before.entries.allSatisfy({ markdown.contains("\n\($0.text)\n") }) else {
            throw CommandError.failure("Clear history must export every entry, then delete them.")
        }
        board.clearContents()
        guard board.setString("copied after the clear", forType: .string), monitor.poll() else {
            throw CommandError.failure("Could not copy after the clear.")
        }
        try settle(panel)
        guard panel.loadedEntries.map(\.text) == ["copied after the clear"] else {
            throw CommandError.failure("A copy after Clear history must stay.")
        }

        // The way without a copy: behind the More menu and a second click.
        guard panel.moreButton.numberOfItems == 2, panel.moreButton.item(at: 1)?.title == "Clear History Without Export…",
              panel.confirmDeleteButton.isHiddenOrHasHiddenAncestor else {
            throw CommandError.failure("Clearing without a copy must sit in the More menu, off the default path.")
        }
        panel.moreButton.menu?.performActionForItem(at: 1)
        guard !panel.confirmDeleteButton.isHiddenOrHasHiddenAncestor, panel.clearButton.isHiddenOrHasHiddenAncestor,
              panel.confirmLabel.stringValue == "Delete the entry without a copy? This cannot be undone.",
              monitor.summary.entries == 1 else {
            throw CommandError.failure("Clearing without a copy must ask before it deletes.")
        }
        panel.confirmCancelButton.performClick(nil)
        guard panel.confirmDeleteButton.isHiddenOrHasHiddenAncestor, !panel.clearButton.isHiddenOrHasHiddenAncestor else {
            throw CommandError.failure("Cancel must return to the normal controls.")
        }
        panel.moreButton.menu?.performActionForItem(at: 1)
        panel.confirmDeleteButton.performClick(nil)
        try settle(panel)
        guard monitor.summary.entries == 0, try ClipboardStore.read(from: url) == .empty, folders().count == 3,
              panel.statusLabel.stringValue == "Cleared the history without a copy.", panel.exported == nil else {
            throw CommandError.failure("Clearing without a copy must delete and write no export.")
        }
    }
}

@MainActor
private final class AccessFixture {
    var value = ClipboardAccess.allowed
}
