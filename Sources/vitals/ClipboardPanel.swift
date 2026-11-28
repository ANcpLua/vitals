import AppKit
import VitalsCore

/// Floating, non-activating search panel over the clipboard history. Typing
/// lands in the search field without bringing Vitals to the front, so the
/// app you paste into keeps focus. Return or the row’s Copy button copies the entry and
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
    private static let copyColumn = NSUserInterfaceItemIdentifier("copy")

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
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.addTableColumn(column)
        let copyColumn = NSTableColumn(identifier: Self.copyColumn)
        copyColumn.width = 60
        copyColumn.resizingMask = []
        table.addTableColumn(copyColumn)
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.selectionHighlightStyle = .regular
        table.style = .fullWidth
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowClicked)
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
        countLabel.stringValue = monitor.lastError ?? (query.isEmpty
            ? "\(total) \(total == 1 ? "entry" : "entries")"
            : "\(rows.count) of \(total)")
        countLabel.toolTip = monitor.lastError
        hintLabel.isHidden = monitor.lastError != nil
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

    @objc private func copyClicked(_ sender: NSButton) {
        choose(table.row(for: sender))
    }

    @objc private func removeSelection() {
        guard removing == nil, let entry = selectedItem?.entry else { return }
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
        if tableColumn?.identifier == Self.copyColumn {
            if let view = tableView.makeView(withIdentifier: Self.copyColumn, owner: nil) { return view }
            let button = NSButton(title: "Copy", target: self, action: #selector(copyClicked(_:)))
            button.identifier = Self.copyColumn
            button.bezelStyle = .rounded
            button.controlSize = .small
            return button
        }
        let view = tableView.makeView(withIdentifier: Self.column, owner: nil) as? ClipboardRowView
            ?? ClipboardRowView(identifier: Self.column)
        view.update(items[rows[row]], thumbnails: thumbnails)
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = selectedItem != nil && removing == nil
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

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is NSButton { return true }
        return super.validateProposedFirstResponder(responder, for: event)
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
