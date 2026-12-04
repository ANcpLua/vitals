import AppKit
import VitalsCore
import VitalsKernel

/// Floating, non-activating search panel over the clipboard history. Typing
/// lands in the search field without bringing Vitals to the front, so the
/// app you paste into keeps focus. Return or a click copies the entry and
/// closes the panel; Escape or clicking elsewhere closes it.
@MainActor
final class ClipboardPanel: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let monitor: ClipboardMonitor
    private let thumbnails: ClipboardThumbnails
    private let searchField = NSSearchField()
    private let table = ClipboardTableView()
    private let scroll = NSScrollView()
    private let countLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "↩ copy · ⌘⌫ remove")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    private let clearButton = NSButton(title: "Clear history", target: nil, action: nil)
    private var items: [ClipboardItem] = []
    private var rows: [Int] = []
    private var query = ""
    private var recentSearches: [String: [Int]] = [:]
    private var opening: Task<Void, Never>?
    private var copying: Task<Void, Never>?
    private var removing: ClipboardEntry?
    private static let column = NSUserInterfaceItemIdentifier("entry")

    init(monitor: ClipboardMonitor) {
        self.monitor = monitor
        thumbnails = ClipboardThumbnails(folder: monitor.imageFolder)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        minSize = NSSize(width: 360, height: 220)

        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        effect.blendingMode = .behindWindow
        contentView = effect
        build(in: effect)
        monitor.onChange = { [weak self] in
            guard let self else { return }
            self.thumbnails.forget(except: self.monitor.history.imageDigests)
            if self.isVisible { self.refreshHistory(keepingSelection: true) }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 51, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            if !event.isARepeat { removeSelection() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func toggle() {
        if isVisible || opening != nil {
            orderOut(nil)
            return
        }
        opening = Task {
            await monitor.refresh()
            guard !Task.isCancelled else { return }
            opening = nil
            searchField.stringValue = ""
            refreshHistory(keepingSelection: false)
            place()
            makeKeyAndOrderFront(nil)
            makeFirstResponder(searchField)
        }
    }

    override func resignKey() {
        super.resignKey()
        orderOut(nil)
    }

    override func orderOut(_ sender: Any?) {
        opening?.cancel()
        opening = nil
        cancelCopy()
        super.orderOut(sender)
        items.removeAll()
        recentSearches.removeAll()
        rows.removeAll()
        thumbnails.forgetAll()
        table.reloadData()
    }

    // MARK: Layout

    private func build(in container: NSView) {
        searchField.placeholderString = "Search clipboard"
        searchField.font = NSFont.systemFont(ofSize: 14)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true

        let column = NSTableColumn(identifier: Self.column)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .regular
        table.style = .fullWidth
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.contextMenuForRow = { [weak self] row in self?.removalMenu(for: row) }
        table.toolTip = "Click to copy. Right-click to select and remove."
        table.onReturn = { [weak self] in
            guard let self else { return }
            self.choose(self.table.selectedRow)
        }
        table.onDelete = { [weak self] in self?.removeSelection() }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byTruncatingTail
        hintLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .right
        emptyLabel.font = NSFont.systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearHistory)
        removeButton.target = self
        removeButton.action = #selector(removeSelection)
        removeButton.toolTip = "Remove the selected entry (⌘⌫)"
        for button in [removeButton, clearButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }

        for view in [searchField, scroll, emptyLabel, countLabel, hintLabel, removeButton, clearButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            searchField.heightAnchor.constraint(equalToConstant: 28),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: clearButton.topAnchor, constant: -6),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            clearButton.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            clearButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            countLabel.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            hintLabel.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            removeButton.centerYAnchor.constraint(equalTo: clearButton.centerYAnchor),
            removeButton.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -6),
            hintLabel.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -10),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: hintLabel.leadingAnchor, constant: -8)
        ])
    }

    /// Centered, slightly above the middle, on the screen under the mouse.
    private func place() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = frame.size
        setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2 + visible.height * 0.08
        ))
    }

    // MARK: Data

    private var selectedItem: ClipboardItem? {
        rows.indices.contains(table.selectedRow) ? items[rows[table.selectedRow]] : nil
    }

    private func refreshHistory(keepingSelection: Bool) {
        let oldRow = table.selectedRow
        let previous = keepingSelection ? rows.map { items[$0].entry } : []
        items = monitor.history.entries.map(ClipboardItem.init)
        recentSearches.removeAll()
        query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        rows = matches(for: query)
        table.reloadData()
        let visible = rows.map { items[$0].entry }
        if let row = ClipboardHistory.selection(afterReload: visible, previously: previous, selectedRow: oldRow) {
            select(row)
        }
        updateStatus()
    }

    private func matches(for query: String) -> [Int] {
        guard !query.isEmpty else { return Array(items.indices) }
        if let cached = recentSearches[query] { return cached }
        let result = items.indices.filter { index in
            let item = items[index]
            return item.entry.matches(query, title: item.title)
        }
        // Backspace and undo usually revisit a query from the past few keystrokes.
        if recentSearches.count == 16 { recentSearches.removeAll() }
        recentSearches[query] = result
        return result
    }

    private func updateSearch() {
        let nextQuery = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard nextQuery != query else { return }
        cancelCopy()
        query = nextQuery
        let next = matches(for: query)
        let selected = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        if next != rows {
            // Both lists follow history order. Existing rows can stay in place.
            let oldIDs = Set(rows)
            let newIDs = Set(next)
            let removed = IndexSet(rows.indices.filter { !newIDs.contains(rows[$0]) })
            let inserted = IndexSet(next.indices.filter { !oldIDs.contains(next[$0]) })
            table.beginUpdates()
            rows = next
            table.removeRows(at: removed, withAnimation: [])
            table.insertRows(at: inserted, withAnimation: [])
            table.endUpdates()
            if let selected {
                select(rows.firstIndex(where: { $0 >= selected }) ?? rows.count - 1)
            } else {
                select(0)
            }
        }
        updateStatus()
    }

    private func updateStatus() {
        let total = items.count
        let error = monitor.removalError ?? monitor.lastError
        countLabel.stringValue = error ?? (query.isEmpty
            ? "\(total) \(total == 1 ? "entry" : "entries")"
            : "\(rows.count) of \(total)")
        countLabel.toolTip = error
        hintLabel.isHidden = error != nil
        removeButton.isEnabled = selectedItem != nil && removing == nil
        clearButton.isEnabled = total > 0
        emptyLabel.isHidden = !rows.isEmpty
        emptyLabel.stringValue = total == 0 ? "Clipboard history is empty" : "No matching entries"
    }

    private func select(_ row: Int) {
        guard row >= 0, row < rows.count else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func choose(_ row: Int) {
        guard row >= 0, row < rows.count else { return }
        let entry = items[rows[row]].entry
        guard removing?.hasSameContent(as: entry) != true else { return }
        copying?.cancel()
        if entry.image != nil { countLabel.stringValue = "Copying image…" }
        copying = Task {
            let copied = await monitor.copy(entry)
            guard !Task.isCancelled else { return }
            copying = nil
            if copied { orderOut(nil) } else { updateStatus() }
        }
    }

    private func cancelCopy() {
        guard let copying else { return }
        copying.cancel()
        self.copying = nil
        updateStatus()
    }

    @objc private func rowClicked() {
        choose(table.clickedRow)
    }

    private func removalMenu(for row: Int) -> NSMenu? {
        guard rows.indices.contains(row) else { return nil }
        cancelCopy()
        select(row)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = menu.addItem(withTitle: "Remove", action: #selector(removeContextItem(_:)), keyEquivalent: "")
        item.target = self
        item.isEnabled = removing == nil
        // The monitor can reorder results while the menu is tracking.
        item.representedObject = items[rows[row]]
        return menu
    }

    @objc private func removeContextItem(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        remove(item.entry)
    }

    @objc private func removeSelection() {
        if let entry = selectedItem?.entry { remove(entry) }
    }

    private func remove(_ entry: ClipboardEntry) {
        guard removing == nil else { return }
        cancelCopy()
        removing = entry
        updateStatus()
        let removal = monitor.remove(entry)
        Task {
            await removal.value
            removing = nil
            updateStatus()
        }
    }

    @objc private func clearHistory() {
        cancelCopy()
        monitor.clear()
    }

    // MARK: NSSearchFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        updateSearch()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            cancelCopy()
            select(min(table.selectedRow + 1, rows.count - 1))
        case #selector(NSResponder.moveUp(_:)):
            cancelCopy()
            select(max(table.selectedRow - 1, 0))
        case #selector(NSResponder.insertNewline(_:)):
            choose(table.selectedRow >= 0 ? table.selectedRow : 0)
        case #selector(NSResponder.cancelOperation(_:)):
            orderOut(nil)
        default:
            return false
        }
        return true
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row), items[rows[row]].entry.image != nil else { return ClipboardRowView.textHeight }
        return ClipboardRowView.imageHeight
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: Self.column, owner: nil) as? ClipboardRowView
            ?? ClipboardRowView(identifier: Self.column)
        view.update(items[rows[row]], thumbnails: thumbnails)
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = selectedItem != nil && removing == nil
    }
}

extension ClipboardPanel {
    /// Drive the installed panel with an isolated index and a private pasteboard.
    static func removalSelftest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("clipboard.json")
        let folder = ClipboardStore.imagesURL(for: url)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard board.setString("private fixture", forType: .string) else {
            throw CommandError.failure("Could not seed the private pasteboard.")
        }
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
        let monitor = ClipboardMonitor(url: url, pasteboard: board)
        let panel = ClipboardPanel(monitor: monitor)
        panel.alphaValue = 0
        panel.refreshHistory(keepingSelection: false)
        panel.orderFront(nil)
        defer { panel.orderOut(nil) }
        panel.contentView?.layoutSubtreeIfNeeded()

        func mouse(_ type: NSEvent.EventType, row: Int) throws -> NSEvent {
            let rect = panel.table.rect(ofRow: row)
            let point = panel.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw CommandError.failure("Could not create the table mouse event.")
            }
            return event
        }

        func flushMonitor() throws {
            let deadline = Date(timeIntervalSinceNow: 5)
            var flushed = false
            Task {
                await monitor.flush()
                flushed = true
            }
            while !flushed, Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            guard flushed else { throw CommandError.failure("Clipboard writer did not finish.") }
        }

        func finishRemoval() throws {
            guard panel.removing != nil else { throw CommandError.failure("The table did not submit a removal.") }
            let deadline = Date(timeIntervalSinceNow: 5)
            while panel.removing != nil, Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            guard panel.removing == nil, board.changeCount == changeCount else {
                throw CommandError.failure("Removing a row stalled or wrote to the pasteboard.")
            }
        }

        panel.searchField.stringValue = "match"
        panel.updateSearch()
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
        guard try ClipboardStore.read(from: url) == remaining, panel.selectedItem?.entry == texts[2] else {
            throw CommandError.failure("Filtered Delete lost the surviving text selection or changed another row.")
        }

        panel.searchField.stringValue = "Image"
        panel.updateSearch()
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let click = try mouse(.rightMouseDown, row: 1)
        guard let menu = panel.table.menu(for: click), menu.item(at: 0)?.title == "Remove",
              panel.selectedItem?.entry == removed else {
            throw CommandError.failure("Right-click did not select the filtered image and offer Remove.")
        }
        let index = try Data(contentsOf: url)
        let corrupt = Data("unreadable index".utf8)
        try corrupt.write(to: url)
        // Repair the synthetic index on the removal notification, before the
        // already queued capture starts its own transaction.
        let observer = monitor.onChange
        var sawFailedRemoval = false
        monitor.onChange = { [weak monitor] in
            observer?()
            guard !sawFailedRemoval, let message = monitor?.removalError,
                  panel.countLabel.stringValue == message, (try? Data(contentsOf: url)) == corrupt else { return }
            do {
                try index.write(to: url)
                sawFailedRemoval = true
            } catch { return }
        }
        defer { monitor.onChange = observer }
        panel.removeButton.performClick(nil)
        let secondClick = try mouse(.rightMouseDown, row: 0)
        guard let busyMenu = panel.table.menu(for: secondClick) else {
            throw CommandError.failure("The second row did not have a context menu.")
        }
        busyMenu.update()
        guard busyMenu.item(at: 0)?.isEnabled == false else {
            throw CommandError.failure("Remove was enabled while another removal was pending.")
        }
        let capture = "queued fixture"
        board.clearContents()
        guard board.setString(capture, forType: .string), monitor.poll() else {
            throw CommandError.failure("Could not queue the capture behind Remove.")
        }
        changeCount = board.changeCount
        try finishRemoval()
        try flushMonitor()
        monitor.onChange = observer
        guard sawFailedRemoval, monitor.lastError == nil, let message = monitor.removalError,
              panel.countLabel.stringValue == message,
              let withCapture = try ClipboardStore.read(from: url),
              withCapture.entries.first?.text == capture, Array(withCapture.entries.dropFirst()) == remaining.entries,
              let digest = removed.image?.digest, ClipboardStore.imageData(digest: digest, in: folder) != nil else {
            throw CommandError.failure("A queued capture hid the failed removal or changed its target.")
        }
        // A selection change during tracking must not retarget the menu.
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        menu.performActionForItem(at: 0)
        try finishRemoval()
        guard monitor.lastError == nil, monitor.removalError == nil,
              try ClipboardStore.read(from: url) == withCapture.removing(removed),
              panel.selectedItem?.entry == kept, ClipboardStore.imageData(digest: digest, in: folder) == nil,
              let survivor = kept.image?.digest, ClipboardStore.imageData(digest: survivor, in: folder) != nil else {
            throw CommandError.failure("Contextual Remove did not persist and prune the right-clicked image.")
        }

        panel.searchField.stringValue = "match"
        panel.updateSearch()
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let down = try mouse(.leftMouseDown, row: 1)
        NSApp.postEvent(try mouse(.leftMouseUp, row: 1), atStart: true)
        panel.table.mouseDown(with: down)
        let deadline = Date(timeIntervalSinceNow: 5)
        while panel.isVisible, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        try flushMonitor()
        guard !panel.isVisible, board.string(forType: .string) == texts[2].text else {
            throw CommandError.failure("One left click did not copy the clicked row and close the panel.")
        }
    }
}

/// Computed on first use and shared by the search predicate and recycled cells.
@MainActor
private final class ClipboardItem {
    let entry: ClipboardEntry
    lazy var title = entry.title
    lazy var lines = entry.lineCount
    lazy var tooltip: String = {
        let prefix = entry.text.prefix(400)
        return prefix.endIndex == entry.text.endIndex ? entry.text : String(prefix) + "…"
    }()

    init(_ entry: ClipboardEntry) {
        self.entry = entry
    }
}

private final class ClipboardTableView: NSTableView {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    var contextMenuForRow: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return contextMenuForRow?(row(at: point))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76: onReturn?() // Return or keypad Enter
        case 51, 117: // Backspace or forward Delete
            if !event.isARepeat { onDelete?() }
        case 53: window?.orderOut(nil)
        default: super.keyDown(with: event)
        }
    }
}

private final class ClipboardRowView: NSTableCellView {
    static let textHeight: CGFloat = 30
    static let imageHeight: CGFloat = 56
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let thumbnail = NSImageView()
    private var showsImage = false
    private var thumbnailUpdate: Task<Void, Never>?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.imageAlignment = .alignLeft
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.masksToBounds = true
        addSubview(thumbnail)
        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        metaLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.alignment = .right
        addSubview(titleLabel)
        addSubview(metaLabel)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func update(_ item: ClipboardItem, thumbnails: ClipboardThumbnails) {
        thumbnailUpdate?.cancel()
        thumbnail.image = nil
        let entry = item.entry
        titleLabel.stringValue = item.title
        let age = Format.age(since: entry.capturedAt)
        if let image = entry.image {
            showsImage = true
            thumbnail.isHidden = false
            thumbnailUpdate = Task { [weak self] in
                let result = await thumbnails.thumbnail(for: image)
                guard !Task.isCancelled, let self else { return }
                self.thumbnail.image = result
                self.needsLayout = true
            }
            metaLabel.stringValue = "\(image.sizeText) · \(age)"
            toolTip = "Image \(image.dimensionText) · \(image.sizeText)"
        } else {
            showsImage = false
            thumbnail.isHidden = true
            let lines = item.lines
            metaLabel.stringValue = (lines > 1 ? "\(lines) lines · " : "") + age
            toolTip = item.tooltip
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let metaWidth: CGFloat = 96
        let inset: CGFloat = 12
        let labelHeight: CGFloat = 17
        if showsImage {
            let picture = thumbnail.image?.size ?? NSSize(width: ClipboardThumbnails.maxWidth, height: ClipboardThumbnails.maxHeight)
            let middle = bounds.height / 2
            thumbnail.frame = NSRect(
                x: inset,
                y: middle - picture.height / 2,
                width: picture.width,
                height: picture.height
            )
            let textLeft = inset + ClipboardThumbnails.maxWidth + inset
            metaLabel.frame = NSRect(x: bounds.width - inset - metaWidth, y: middle - labelHeight / 2, width: metaWidth, height: 14)
            titleLabel.frame = NSRect(
                x: textLeft,
                y: middle - labelHeight / 2,
                width: max(0, bounds.width - textLeft - metaWidth - inset - 8),
                height: labelHeight
            )
            return
        }
        metaLabel.frame = NSRect(x: bounds.width - inset - metaWidth, y: 7, width: metaWidth, height: 14)
        titleLabel.frame = NSRect(x: inset, y: 6, width: max(0, bounds.width - inset - metaWidth - 20), height: labelHeight)
    }
}
