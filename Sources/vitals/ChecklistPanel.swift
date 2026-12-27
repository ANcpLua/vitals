import AppKit
import SwiftUI
import VitalsCore
import VitalsKernel

@MainActor
final class ChecklistPanel: NSPanel {
    let model: ChecklistPanelModel
    // The menu app remembers an open panel across its own restarts. Self-tests pass no defaults.
    private let defaults: UserDefaults?
    private static let openKey = "ChecklistPanelOpen"
    private static let selectionKey = "ChecklistPanelSelection"
    private static let sidebarKey = "ChecklistPanelSidebarWidth"
    private static let size = NSSize(width: 1120, height: 720)

    static func wasLeftOpen(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: openKey)
    }

    /// The launcher button: it says how many lists are open, and counts nothing at the person.
    static func slice(openLists: @escaping @MainActor () -> Int, open: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "checklists") {
            LauncherEntry(id: "checklists", name: "Progress checklists", caption: "Checklists", face: .symbol("checklist"),
                          status: .checklists(open: openLists()), open: open)
        }
    }

    /// The launcher button for what Alexander can do when they have time.
    static func boardSlice(stuck: @escaping @MainActor () -> Bool, open: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "board") {
            LauncherEntry(id: "board", name: "I have time", caption: "I have time", face: .symbol("figure.wave"),
                          status: .board(stuck: stuck()), open: open)
        }
    }

    init(store: ChecklistStore = ChecklistStore(),
         archive: ChecklistArchiveWriter = ChecklistArchiveWriter(),
         remembering defaults: UserDefaults? = nil) {
        self.defaults = defaults
        model = ChecklistPanelModel(store: store, archive: archive)
        model.selection = ChecklistSelection(persisted: defaults?.string(forKey: Self.selectionKey))
        model.selectionChanged = { [defaults] selection in
            defaults?.set(selection?.persistedValue, forKey: Self.selectionKey)
        }
        model.sidebarWidth = defaults?.object(forKey: Self.sidebarKey) as? Double
        model.keepSidebarWidth = { [defaults] in defaults?.set($0, forKey: Self.sidebarKey) }
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "Progress checklists"
        // Light also on a dark Mac: warm paper for "I have time", and the lists beside it do not switch with it.
        appearance = NSAppearance(named: .aqua)
        model.isBeingRead = { [weak self] in self?.isKeyWindow == true }
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 600, height: 360)
        center()
        // In the menu app the panel keeps its place and size across restarts.
        if defaults != nil {
            if !setFrameUsingName("ChecklistPanelWide") {
                // The place kept until 2026-12-26 is from a window with a narrow column. It grows once.
                setFrameUsingName("ChecklistPanel")
                growToStandardSize()
            }
            setFrameAutosaveName("ChecklistPanelWide")
        }
    }

    private func growToStandardSize() {
        guard let room = (screen ?? NSScreen.main)?.visibleFrame else { return }
        var grown = frame
        grown.size.width = min(max(frame.width, Self.size.width), room.width)
        grown.size.height = min(max(frame.height, Self.size.height), room.height)
        grown.origin.x = min(max(frame.minX, room.minX), room.maxX - grown.width)
        // The title bar stays where it was, as far as there is room below it.
        grown.origin.y = min(max(frame.maxY - grown.height, room.minY), room.maxY - grown.height)
        setFrame(grown, display: false)
    }

    func attachContentIfNeeded() {
        if !(contentView is NSHostingView<ChecklistBrowser>) {
            contentView = NSHostingView(rootView: ChecklistBrowser(model: model))
        }
    }

    var onVisibilityChange: ((Bool) -> Void)?

    /// Passes on what agent-mail answered when Vitals told the agents about clicks in a list.
    func noteTold(_ outcomes: [ChecklistHumanEventDispatcher.Outcome]) {
        var notices: [String: [ChecklistTickNotice]] = [:]
        for outcome in outcomes {
            for item in outcome.dispatch.items { notices[item] = outcome.notices }
        }
        model.noteTold(notices)
    }

    func updatePeers(_ peers: [AgentMailPeer]) {
        model.updatePeers(peers)
    }

    func updateTitles(_ titles: [String: String]) {
        model.updateTitles(titles)
    }

    override var canBecomeKey: Bool { true }

    func open() {
        model.raw = false
        attachContentIfNeeded()
        if !isVisible {
            model.startObserving()
            onVisibilityChange?(true)
        }
        defaults?.set(true, forKey: Self.openKey)
        makeKeyAndOrderFront(nil)
        // A status-menu selection can leave the other application active, and this panel
        // sits at the normal level. Raise it once above the other application's windows.
        orderFrontRegardless()
    }

    /// The launcher button and a click on the banner for a new item.
    func openBoard() {
        open()
        model.select(.board)
        model.sortBoard()
    }

    /// The buttons and their keys: close the window that has the keyboard, else open it or bring it to the front.
    func toggle() {
        if isKeyWindow { close() } else { open() }
    }

    /// From a checklist it turns to the board first.
    func toggleBoard() {
        if isKeyWindow, model.selection == .board { close() } else { openBoard() }
    }

    /// An update restarts Vitals, which closes every window. Show the panel again
    /// where it was, behind the application the human is working in.
    func restoreIfLeftOpen() {
        guard defaults?.bool(forKey: Self.openKey) == true, !isVisible else { return }
        attachContentIfNeeded()
        model.startObserving()
        onVisibilityChange?(true)
        orderFront(nil)
    }

    override func close() {
        let wasVisible = isVisible
        defaults?.set(false, forKey: Self.openKey)
        model.stopObserving()
        model.releaseData()
        super.close()
        if wasVisible { onVisibilityChange?(false) }
        // Release the SwiftUI hosting graph after AppKit unwinds the closing event.
        Task { @MainActor [weak self] in
            guard let self, !self.isVisible else { return }
            self.contentView = nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    // An accessory app has no Edit menu to forward these shortcuts to the field editor.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let key = event.charactersIgnoringModifiers
            if key == "w" {
                close()
                return true
            }
            if let editor = firstResponder as? NSTextView {
                switch key {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}
