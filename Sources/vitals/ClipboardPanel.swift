import AppKit
import VitalsCore
import VitalsKernel

/// Floating, non-activating search panel over the clipboard history. Typing
/// lands in the search field without bringing Vitals to the front, so the
/// app you paste into keeps focus. Return or a click copies the entry.
///
/// Unlocked, the panel closes after a copy and when it loses focus. Locked, it
/// stays open in both cases and hands the keyboard back after a copy.
/// Unlocking takes the keyboard back, so that the next click elsewhere closes
/// it. The close button, Escape, ⌘W and the hotkey close it in either state,
/// and the lock is remembered across closes and restarts.
///
/// While closed the panel holds no entries and reads nothing: it loads a page
/// of the history when it opens and more as the list is scrolled.
///
/// Members without `private` are driven by `ClipboardPanelChecks`.
@MainActor
final class ClipboardPanel: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    static let lockedKey = "clipboardPanelLocked"
    static let pageSize = 200
    /// Opens the list where macOS lets the user set pasteboard access per app.
    static let accessSettingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard")

    let monitor: ClipboardMonitor
    private let defaults: UserDefaults
    private let thumbnails: ClipboardThumbnails
    let searchField = NSSearchField()
    let lockButton = NSButton()
    private let lockBackground = NSBox()
    let table = ClipboardTableView()
    private let rowMenu = NSMenu()
    private let scroll = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let accessIcon = NSImageView()
    let accessLabel = NSTextField(wrappingLabelWithString: "")
    private let accessButton = NSButton(title: "Open System Settings", target: nil, action: nil)
    private lazy var accessRow = NSStackView(views: [accessIcon, accessLabel, accessButton])
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "↩ copy · ⌘⌫ remove · ⌘L lock")
    let revealButton = NSButton(title: "Show in Finder", target: nil, action: nil)
    let limitPopup = NSPopUpButton()
    let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    let removeButton = NSButton(title: "Remove", target: nil, action: nil)
    let exportButton = NSButton(title: "Export", target: nil, action: nil)
    let clearButton = NSButton(title: "Clear history", target: nil, action: nil)
    let confirmLabel = NSTextField(wrappingLabelWithString: "")
    let confirmCancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    let confirmDeleteButton = NSButton(title: "Delete without export", target: nil, action: nil)
    private lazy var statusRow = NSStackView(views: [statusLabel, hintLabel, revealButton])
    private let controlSpacer = NSView()
    private lazy var controlRow = NSStackView(views: [limitPopup, moreButton, controlSpacer, removeButton, exportButton, clearButton])
    private lazy var confirmRow = NSStackView(views: [confirmLabel, confirmCancelButton, confirmDeleteButton])

    private var items: [ClipboardItem] = []
    private(set) var matched = 0
    private var query = ""
    private var placed = false
    private var opening: Task<Void, Never>?
    private(set) var loading: Task<Void, Never>?
    private var copying: Task<Void, Never>?
    private(set) var working: Task<Void, Never>?
    private(set) var removing: ClipboardEntry?
    /// The last export, shown with its path until the next action or close.
    private(set) var exported: ClipboardExportResult?
    private var note: String?
    private var actionError: String?
    private var readError: String?
    private static let column = NSUserInterfaceItemIdentifier("entry")

    private(set) var isLocked: Bool {
        didSet {
            defaults.set(isLocked, forKey: Self.lockedKey)
            updateLock()
        }
    }

    init(monitor: ClipboardMonitor, remembering defaults: UserDefaults = .standard) {
        self.monitor = monitor
        self.defaults = defaults
        isLocked = defaults.bool(forKey: Self.lockedKey)
        thumbnails = ClipboardThumbnails(folder: monitor.imageFolder)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = monitor.isTestHistory ? "Clipboard · test history" : "Clipboard"
        titlebarAppearsTransparent = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        isMovableByWindowBackground = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        effect.blendingMode = .behindWindow
        contentView = effect
        build(in: effect)
        updateLock()
        monitor.onChange = { [weak self] in
            guard let self, self.isVisible else { return }
            // An error shows at once; the rows follow when the page is read.
            self.updateStatus()
            self.reload(keepingSelection: true)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            if event.keyCode == 51 {
                if !event.isARepeat { removeSelection() }
                return true
            }
            if event.charactersIgnoringModifiers == "w" {
                close()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The hotkey and the menu row: opens, or closes in every state.
    func toggle() {
        if isVisible || opening != nil {
            close()
            return
        }
        opening = Task {
            await monitor.refresh()
            let page = try? await monitor.page(query: "", count: Self.pageSize)
            guard !Task.isCancelled else { return }
            opening = nil
            searchField.stringValue = ""
            if let page {
                show(page, query: "", keepingSelection: false, revealingSelection: true)
            } else {
                // The open panel reads again and says what failed.
                reload(keepingSelection: false)
            }
            // A locked panel is a fixture: it comes back where it was left.
            if !isLocked || !placed {
                place()
                placed = true
            }
            makeKeyAndOrderFront(nil)
            makeFirstResponder(searchField)
        }
    }

    /// Losing focus is the automatic close that the lock suppresses.
    override func resignKey() {
        super.resignKey()
        if !isLocked, isVisible { close() }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    /// Every close ends here: the button, Escape, ⌘W, the hotkey and the
    /// automatic ones. A closed panel keeps nothing loaded.
    override func close() {
        opening?.cancel()
        opening = nil
        loading?.cancel()
        loading = nil
        copying?.cancel()
        copying = nil
        super.close()
        items.removeAll()
        matched = 0
        exported = nil
        note = nil
        actionError = nil
        readError = nil
        setConfirming(false)
        thumbnails.forgetAll()
        table.reloadData()
    }

    // MARK: Layout

    private func build(in container: NSView) {
        searchField.placeholderString = "Search clipboard"
        searchField.font = NSFont.systemFont(ofSize: 14)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel("Search clipboard history")

        lockButton.setButtonType(.pushOnPushOff)
        lockButton.isBordered = false
        lockButton.imagePosition = .imageOnly
        (lockButton.cell as? NSButtonCell)?.showsStateBy = []
        (lockButton.cell as? NSButtonCell)?.highlightsBy = .contentsCellMask
        lockButton.target = self
        lockButton.action = #selector(toggleLock)
        lockButton.keyEquivalent = "l"
        lockButton.keyEquivalentModifierMask = .command
        lockButton.toolTip = "Lock the panel open: it stays after a copy and when you click elsewhere (⌘L)"
        lockButton.setAccessibilityRole(.checkBox)
        lockButton.setAccessibilitySubrole(.toggle)
        lockButton.setAccessibilityLabel("Lock panel open")
        lockButton.setAccessibilityHelp("Locked, the panel stays open after a copy and when you click elsewhere. Command-L.")
        lockBackground.boxType = .custom
        lockBackground.borderWidth = 0
        lockBackground.cornerRadius = 7
        lockBackground.titlePosition = .noTitle
        lockBackground.contentViewMargins = .zero
        lockBackground.contentView = lockButton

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
        // The table opens this for a right-click and a Control-click and
        // names the row in `clickedRow`.
        rowMenu.autoenablesItems = false
        rowMenu.delegate = self
        table.menu = rowMenu
        table.setAccessibilityLabel("Clipboard history")
        table.onReturn = { [weak self] in
            guard let self else { return }
            self.choose(self.table.selectedRow)
        }
        table.onDelete = { [weak self] in self?.removeSelection() }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listScrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        accessIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
        accessIcon.contentTintColor = .systemYellow
        accessLabel.font = NSFont.systemFont(ofSize: 11.5)
        accessLabel.textColor = .labelColor
        accessLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accessButton.target = self
        accessButton.action = #selector(openAccessSettings)
        accessButton.setAccessibilityLabel("Open Paste from Other Apps in System Settings")
        accessRow.orientation = .horizontal
        accessRow.alignment = .centerY
        accessRow.spacing = 8
        accessRow.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 4)

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.isSelectable = true
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hintLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .right
        hintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        hintLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        revealButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        emptyLabel.font = NSFont.systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        revealButton.target = self
        revealButton.action = #selector(revealExport)
        revealButton.setAccessibilityLabel("Show the export in Finder")
        statusRow.orientation = .horizontal
        statusRow.alignment = .firstBaseline
        statusRow.spacing = 8
        statusRow.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 4)

        for limit in ClipboardLimit.allCases {
            limitPopup.addItem(withTitle: "Keep \(limit.title.lowercased())")
            limitPopup.lastItem?.tag = limit.rawValue
        }
        limitPopup.target = self
        limitPopup.action = #selector(limitChanged)
        limitPopup.setAccessibilityLabel("History limit")
        moreButton.addItem(withTitle: "")
        moreButton.lastItem?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "More")
        moreButton.addItem(withTitle: "Clear history without export…")
        moreButton.lastItem?.target = self
        moreButton.lastItem?.action = #selector(askToClearWithoutExport)
        moreButton.setAccessibilityLabel("More clipboard actions")
        (moreButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        removeButton.target = self
        removeButton.action = #selector(removeSelection)
        removeButton.setAccessibilityLabel("Remove the selected entry")
        exportButton.target = self
        exportButton.action = #selector(exportHistory)
        exportButton.keyEquivalent = "e"
        exportButton.keyEquivalentModifierMask = .command
        exportButton.setAccessibilityLabel("Export history as Markdown")
        clearButton.target = self
        clearButton.action = #selector(clearHistory)
        clearButton.setAccessibilityLabel("Export, then clear history")
        confirmCancelButton.target = self
        confirmCancelButton.action = #selector(cancelClearWithoutExport)
        confirmDeleteButton.target = self
        confirmDeleteButton.action = #selector(clearWithoutExport)
        confirmDeleteButton.hasDestructiveAction = true
        confirmLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        confirmLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [accessButton, revealButton, removeButton, exportButton, clearButton, confirmCancelButton, confirmDeleteButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        controlSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        moreButton.imagePosition = .imageOnly
        limitPopup.controlSize = .small
        limitPopup.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
        moreButton.controlSize = .small
        for row in [controlRow, confirmRow] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        }

        // The standard close button sits in the transparent title bar. Search
        // starts beside it.
        let closeEdge = standardWindowButton(.closeButton).map { $0.frame.maxX + 10 } ?? 30
        let footer = NSStackView(views: [accessRow, statusRow, controlRow, confirmRow])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        for view in [searchField, lockBackground, scroll, emptyLabel, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: container.topAnchor, constant: 34),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            searchField.heightAnchor.constraint(equalToConstant: 28),
            lockBackground.centerYAnchor.constraint(equalTo: container.topAnchor, constant: 17),
            lockBackground.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            lockBackground.widthAnchor.constraint(equalToConstant: 30),
            lockBackground.heightAnchor.constraint(equalToConstant: 24),
            lockBackground.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: closeEdge),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8)
        ])
        for row in [accessRow, statusRow, controlRow, confirmRow] {
            row.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
        }
        setConfirming(false)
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

    // MARK: Lock

    /// Colour, symbol and filled shape change together, and the accessibility
    /// value says the state in words.
    private func updateLock() {
        let look = Self.lockAppearance(locked: isLocked)
        lockButton.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)
        lockButton.state = isLocked ? .on : .off
        lockButton.contentTintColor = isLocked ? .white : .secondaryLabelColor
        lockBackground.fillColor = isLocked ? .systemRed : .clear
        lockButton.setAccessibilityValue(NSNumber(value: isLocked))
        lockButton.setAccessibilityValueDescription(look.value)
        // Locked, a click on a row copies without taking the keyboard from
        // the app the copy is for. Unlocked, every click in the panel takes it.
        becomesKeyOnlyIfNeeded = isLocked
    }

    static func lockAppearance(locked: Bool) -> (symbol: String, value: String) {
        locked
            ? ("lock.fill", "locked: stays open until you close it")
            : ("lock.open", "unlocked: closes after a copy or a click elsewhere")
    }

    @objc private func toggleLock() {
        isLocked.toggle()
        if !isLocked { restoreAutomaticClose() }
    }

    /// Losing the keyboard is what closes an unlocked panel. A locked panel
    /// may have given it away already, after a copy or a click elsewhere, so
    /// unlocking takes it back: the next click elsewhere then closes the
    /// panel. Without this it stayed open for good (reported 2026-12-09).
    private func restoreAutomaticClose() {
        guard isVisible, !isKeyWindow else { return }
        makeKey()
        if !isKeyWindow { close() }
    }

    /// A locked panel that stays open hands the keyboard back, so ⌘V lands in
    /// the app the copy is for. Leaving the screen is the supported way for a
    /// non-activating panel to give up key status.
    private func releaseKeyFocus() {
        guard isKeyWindow, isLocked else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    // MARK: Data

    var selectedEntry: ClipboardEntry? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow].entry : nil
    }

    var loadedEntries: [ClipboardEntry] { items.map(\.entry) }

    /// Reads the page for the search field again. With `keepingSelection`
    /// the list keeps as many rows as are loaded and the same entry selected.
    func reload(keepingSelection: Bool, count: Int? = nil) {
        loading?.cancel()
        let query = searchField.stringValue
        let wanted = count ?? (keepingSelection ? max(Self.pageSize, items.count) : Self.pageSize)
        loading = Task {
            do {
                let page = try await monitor.page(query: query, count: wanted)
                loading = nil
                readError = nil
                show(page, query: query, keepingSelection: keepingSelection, revealingSelection: count == nil)
            } catch is CancellationError {
                return
            } catch {
                loading = nil
                readError = "Clipboard history: \(error.localizedDescription)"
                updateStatus()
            }
        }
    }

    private func show(_ page: ClipboardPage, query: String, keepingSelection: Bool, revealingSelection: Bool) {
        let oldRow = table.selectedRow
        let previous = keepingSelection ? items.map(\.entry) : []
        items = page.entries.map(ClipboardItem.init)
        matched = page.matched
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        thumbnails.forget(except: Set(page.entries.compactMap { $0.image?.digest }))
        table.reloadData()
        if let row = ClipboardHistory.selection(afterReload: page.entries, previously: previous, selectedRow: oldRow) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if revealingSelection { table.scrollRowToVisible(row) }
        }
        updateStatus()
    }

    /// Scrolling near the end of the loaded rows reads the next page.
    @objc private func listScrolled() {
        guard isVisible, loading == nil, items.count < matched else { return }
        let lastVisible = table.rows(in: table.visibleRect).upperBound
        if lastVisible >= items.count - 20 {
            reload(keepingSelection: true, count: items.count + Self.pageSize)
        }
    }

    func updateSearch() {
        guard searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != query else { return }
        cancelCopy()
        reload(keepingSelection: false)
    }

    private func updateStatus() {
        let summary = monitor.summary
        let total = summary.entries
        let error = monitor.removalError ?? actionError ?? monitor.lastError ?? readError
        if let error {
            statusLabel.stringValue = error
        } else if working != nil {
            statusLabel.stringValue = "Working…"
        } else if let exported {
            statusLabel.stringValue = (note ?? "Exported \(Self.count(exported.entries)).") + " "
                + (exported.folder.path as NSString).abbreviatingWithTildeInPath
        } else if let note {
            statusLabel.stringValue = note
        } else {
            statusLabel.stringValue = query.isEmpty ? summary.countText : "\(matched) of \(total)"
        }
        statusLabel.textColor = error == nil ? .secondaryLabelColor : .labelColor
        hintLabel.isHidden = error != nil || exported != nil || note != nil || working != nil
        revealButton.isHidden = exported == nil || error != nil || working != nil
        let busy = working != nil
        removeButton.isEnabled = selectedEntry != nil && removing == nil && !busy
        exportButton.isEnabled = total > 0 && !busy
        clearButton.isEnabled = total > 0 && !busy
        limitPopup.isEnabled = !busy
        limitPopup.selectItem(withTag: summary.limit.rawValue)
        limitPopup.setAccessibilityValue(summary.limit.title)
        moreButton.isEnabled = total > 0 && !busy
        emptyLabel.isHidden = !items.isEmpty
        emptyLabel.stringValue = total == 0 ? "Clipboard history is empty" : "No matching entries"
        let access = monitor.access
        accessRow.isHidden = access.isAllowed
        accessLabel.stringValue = access.notice ?? ""
        accessIcon.contentTintColor = access.stopsHistory ? .systemRed : .systemYellow
    }

    private static func count(_ entries: Int) -> String {
        "\(entries) \(entries == 1 ? "entry" : "entries")"
    }

    private func select(_ row: Int) {
        guard row >= 0, row < items.count else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        if row >= items.count - 2 { listScrolled() }
    }

    /// What a click on a row or Return does.
    func choose(_ row: Int) {
        guard row >= 0, row < items.count else { return }
        let entry = items[row].entry
        guard removing?.hasSameContent(as: entry) != true else { return }
        copying?.cancel()
        clearNotes()
        if entry.image != nil { note = "Copying image…" }
        updateStatus()
        copying = Task {
            let copied = await monitor.copy(entry)
            guard !Task.isCancelled else { return }
            copying = nil
            note = nil
            guard copied else {
                updateStatus()
                return
            }
            guard isLocked else {
                close()
                return
            }
            note = "Copied. Paste with ⌘V."
            updateStatus()
            releaseKeyFocus()
        }
    }

    private func cancelCopy() {
        guard let copying else { return }
        copying.cancel()
        self.copying = nil
        note = nil
        updateStatus()
    }

    private func clearNotes() {
        exported = nil
        note = nil
        actionError = nil
    }

    @objc private func rowClicked() {
        choose(table.clickedRow)
    }

    // MARK: Remove

    /// Built when the table opens its menu, for the row under the pointer.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === rowMenu else { return }
        menu.removeAllItems()
        let row = table.clickedRow
        guard items.indices.contains(row) else { return }
        cancelCopy()
        select(row)
        let item = menu.addItem(withTitle: "Remove", action: #selector(removeContextItem(_:)), keyEquivalent: "")
        item.target = self
        item.isEnabled = removing == nil
        // The monitor can reorder results while the menu is tracking.
        item.representedObject = items[row]
    }

    @objc private func removeContextItem(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        remove(item.entry)
    }

    @objc private func removeSelection() {
        if let entry = selectedEntry { remove(entry) }
    }

    private func remove(_ entry: ClipboardEntry) {
        guard removing == nil, working == nil else { return }
        cancelCopy()
        clearNotes()
        removing = entry
        updateStatus()
        let removal = monitor.remove(entry)
        Task {
            await removal.value
            removing = nil
            updateStatus()
        }
    }

    // MARK: Export, clear, limit

    @objc private func exportHistory() {
        run { [self] in
            let outcome = await monitor.export(clearing: false)
            if let export = outcome.export {
                exported = export
            } else {
                actionError = "Could not export. \(outcome.exportError ?? outcome.error ?? "")"
            }
        }
    }

    /// The default path: a Markdown copy is written first, and only what it
    /// holds is deleted.
    @objc private func clearHistory() {
        run { [self] in
            let outcome = await monitor.export(clearing: true)
            if let export = outcome.export {
                exported = export
                note = "Exported \(Self.count(export.entries)), then cleared the history."
            } else {
                actionError = "Could not export, so nothing was cleared. \(outcome.exportError ?? outcome.error ?? "")"
            }
        }
    }

    @objc private func askToClearWithoutExport() {
        let total = monitor.summary.entries
        guard total > 0, working == nil else { return }
        cancelCopy()
        clearNotes()
        updateStatus()
        confirmLabel.stringValue = "Delete \(total == 1 ? "the entry" : "all \(total) entries") without a copy? This cannot be undone."
        setConfirming(true)
    }

    @objc private func cancelClearWithoutExport() {
        setConfirming(false)
    }

    /// The deliberate way to leave no copy, behind the More menu and a second click.
    @objc private func clearWithoutExport() {
        setConfirming(false)
        cancelCopy()
        clearNotes()
        monitor.clear()
        note = "Cleared the history without a copy."
        updateStatus()
    }

    private func setConfirming(_ confirming: Bool) {
        confirmRow.isHidden = !confirming
        controlRow.isHidden = confirming
    }

    @objc private func limitChanged() {
        let limit = ClipboardLimit(stored: limitPopup.selectedTag())
        guard limit != monitor.summary.limit else { return }
        run { [self] in
            let outcome = await monitor.setLimit(limit)
            if let failure = outcome.exportError ?? outcome.error {
                actionError = "Could not export the older entries, so the limit stays at "
                    + "\(monitor.summary.limit.title.lowercased()). \(failure)"
            } else if let export = outcome.export {
                exported = export
                note = "Exported the \(Self.count(export.entries)) past the new limit before dropping them."
            }
        }
    }

    /// One store action at a time; the controls wait for it.
    private func run(_ action: @escaping @MainActor () async -> Void) {
        guard working == nil else { return }
        cancelCopy()
        clearNotes()
        setConfirming(false)
        working = Task {
            await action()
            working = nil
            updateStatus()
        }
        updateStatus()
    }

    @objc private func revealExport() {
        guard let exported else { return }
        NSWorkspace.shared.activateFileViewerSelecting([exported.folder])
    }

    @objc private func openAccessSettings() {
        if let url = Self.accessSettingsURL { NSWorkspace.shared.open(url) }
    }

    // MARK: NSSearchFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        updateSearch()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            cancelCopy()
            select(min(table.selectedRow + 1, items.count - 1))
        case #selector(NSResponder.moveUp(_:)):
            cancelCopy()
            select(max(table.selectedRow - 1, 0))
        case #selector(NSResponder.insertNewline(_:)):
            choose(table.selectedRow >= 0 ? table.selectedRow : 0)
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row), items[row].entry.image != nil else { return ClipboardRowView.textHeight }
        return ClipboardRowView.imageHeight
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: Self.column, owner: nil) as? ClipboardRowView
            ?? ClipboardRowView(identifier: Self.column)
        view.update(items[row], thumbnails: thumbnails)
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = selectedEntry != nil && removing == nil && working == nil
    }
}

/// Computed on first use and shared by recycled cells.
@MainActor
final class ClipboardItem {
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

/// Mouse input stays with NSTableView and its gesture recognizers: a click is
/// the table's action, a right-click or Control-click its `menu`. Only keys
/// the table has no action for are handled here.
final class ClipboardTableView: NSTableView {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    /// A click on a row must not pull the keyboard to a locked panel.
    override var needsPanelToBecomeKey: Bool { false }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76: onReturn?() // Return or keypad Enter
        case 51, 117: // Backspace or forward Delete
            if !event.isARepeat { onDelete?() }
        case 53: window?.close()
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
