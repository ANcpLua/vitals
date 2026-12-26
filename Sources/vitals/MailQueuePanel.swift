import AppKit
import Combine
import SwiftUI
import VitalsCore
import VitalsKernel

/// The mail between agents that is on its way, while its window is open. It reads agent-mail's
/// store and writes nothing there itself; a mail is taken back by agent-mail, through `MailRemover`.
/// A closed window keeps no mail, no connection and no timer.
@MainActor
final class MailQueueModel: ObservableObject {
    /// One chat whose mail the window shows alone, as the card of a web chat asks for it.
    struct Focus: Equatable {
        /// The inbox as agent-mail's store names it: `cloud:<chat>`, `claude:<session>`.
        let inboxID: String
        let name: String

        init(inboxID: String, name: String) {
            self.inboxID = inboxID
            self.name = name
        }

        init(_ peer: AgentMailPeer) {
            self.init(inboxID: "\(peer.harness):\(peer.session)", name: "@\(peer.messagingName)")
        }
    }

    let isTestQueue: Bool
    private let store: MailQueueStore
    private let currentName: @MainActor (String) -> String?
    private let writePasteboard: @MainActor (String) -> Void
    private let pause: Duration
    /// Takes a mail back, or nil for a window that only reads.
    private let remover: MailRemover?
    private var removerWatch: AnyCancellable?
    /// Looks up whether a mail's recipient can be written to, or nil for a window without that button.
    private let contacts: MailContactReader?
    /// Opens Message agents for the recipient, with a line about the mail.
    var write: @MainActor (QueuedMail, AgentMailPeer) -> Void = { _, _ in }
    /// The recipient of the opened mail as agent-mail lists it now, or nil until it is known.
    @Published private(set) var contact: MailContact?
    @Published private(set) var contactProblem: String?
    private var contactInbox: String?
    private var contactAsked = Date.distantPast
    private var contactTask: Task<Void, Never>?
    /// The relay link or an answer changed while the window was covered.
    private var staleWhileCovered = false
    /// Whether the window can be seen. A covered window reads nothing.
    var isInView: @MainActor () -> Bool = { true }

    @Published private(set) var queue = MailQueue.empty
    /// Alexander's archive: mail that ended chats left unread. Its mail is read only while the
    /// window shows the archive; the queue needs how much it holds.
    @Published private(set) var archive = MailArchive.empty
    /// How much the archive holds, or nil for an agent-mail that keeps none.
    @Published private(set) var archiveCount: MailArchive.Count?
    /// The window lists the archive in place of the mail that is on its way.
    @Published private(set) var showsArchive = false
    @Published private(set) var problem: String?
    /// The problem is that agent-mail has made no store yet: nothing is wrong, there is no mail.
    @Published private(set) var storeMissing = false
    @Published private(set) var loaded = false
    @Published private(set) var focus: Focus?
    @Published var selection: QueuedMail.ID? {
        didSet { if selection != oldValue { openSelection() } }
    }
    /// The selected mail as Vitals last saw it. It stays while Alexander reads it, also after its
    /// chat took it from the queue; `openedLeft` says so then.
    @Published private(set) var opened: QueuedMail?
    @Published private(set) var openedLeft = false
    /// Long messages' full texts by their SHA-256, read when asked for.
    @Published private(set) var fullTexts: [String: String] = [:]
    @Published private(set) var missingFullTexts: Set<String> = []
    @Published private(set) var notice: String?
    @Published private(set) var now = Date()
    /// The mail agent-mail is asked about right now, to remove it or to put it back.
    @Published private(set) var removalBusy: QueuedMail.ID?
    /// agent-mail's store keeps a removed mail for a while, so a removal can be undone.
    @Published private(set) var keepsRemoved = false
    /// Where the keyboard is in the window. The window says so, and the list and the mail's text
    /// draw a frame from it: macOS draws none for a list with no row selected or for a text that
    /// cannot be edited.
    @Published var keyboard = KeyboardPlace.elsewhere

    enum KeyboardPlace: Equatable {
        case elsewhere, list, text
    }

    /// Whether the window stays in front of other windows. Remembered across closes and restarts.
    @Published private(set) var lock: WindowLock
    /// The window follows the lock.
    var lockChanged: @MainActor (WindowLock) -> Void = { _ in }
    private let defaults: UserDefaults
    static let lockedKey = "mailQueuePanelLocked"

    private var isOpen = false
    private var watch: Task<Void, Never>?
    /// True while a read of the store is under way.
    private(set) var reading = false
    private var readAgain = false

    /// - Parameter currentName: The roster's present name for a stored one, or nil to keep it.
    /// - Parameter defaults: Where the lock is remembered.
    init(store: MailQueueStore, isTestQueue: Bool = false, remover: MailRemover? = nil,
         contacts: MailContactReader? = nil, currentName: @escaping @MainActor (String) -> String? = { _ in nil },
         pause: Duration = .seconds(2), remembering defaults: UserDefaults = .standard,
         writePasteboard: @escaping @MainActor (String) -> Void = { text in
             NSPasteboard.general.clearContents()
             NSPasteboard.general.setString(text, forType: .string)
         }) {
        self.store = store
        self.isTestQueue = isTestQueue
        self.remover = remover
        self.contacts = contacts
        self.currentName = currentName
        self.pause = pause
        self.writePasteboard = writePasteboard
        self.defaults = defaults
        _lock = Published(initialValue: WindowLock(isLocked: defaults.bool(forKey: MailQueueModel.lockedKey)))
    }

    /// The lock button and Command-L. Nothing but the window's level changes.
    func toggleLock() {
        lock = lock.toggled
        defaults.set(lock.isLocked, forKey: Self.lockedKey)
        lockChanged(lock)
    }

    /// What the window lists: everything, or one chat's mail, without the removed mail whose time
    /// for Undo is over.
    var shown: MailQueue {
        let current = queue.current(at: now)
        return focus.map { current.only($0.inboxID) } ?? current
    }

    /// The archive as the window lists it, without the removed mail whose time for Undo is over.
    var shownArchive: MailArchive { archive.current(at: now) }

    /// The mail of the view the window is in, as the store holds it.
    private var stored: [QueuedMail] { showsArchive ? archive.mails : queue.mails }

    /// The mail of the view the window is in, without the removed mail whose time for Undo is over.
    private var listed: [QueuedMail] { showsArchive ? shownArchive.mails : queue.current(at: now).mails }

    /// Switches between the mail that is on its way and the archive. The archive's mail is read
    /// when the window turns to it and let go when it turns back.
    func showArchive(_ on: Bool) {
        guard on != showsArchive else { return }
        showsArchive = on
        selection = nil
        if on { focus = nil } else { archive = .empty }
        Task { await reload() }
    }

    func onOpen() {
        guard !isOpen else { return }
        isOpen = true
        // The relay's answer and the link's state change what a mail's row and its button say.
        removerWatch = remover?.center.objectWillChange.sink { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A covered window reads nothing. It reads once when it is in view again.
                guard self.isInView() else {
                    self.staleWhileCovered = true
                    return
                }
                self.objectWillChange.send()
                await self.reload()
            }
        }
        watch = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                // The store is asked every two seconds whether anything was committed, and read
                // again only then, or when the relay's answer came while the window was covered.
                if first || self?.isInView() == true {
                    let stale = self?.staleWhileCovered ?? false
                    self?.staleWhileCovered = false
                    await self?.reload(onlyIfChanged: !(first || stale))
                    first = false
                }
                guard let pause = self?.pause else { return }
                try? await Task.sleep(for: pause, tolerance: .milliseconds(500))
            }
        }
    }

    func onClose() {
        guard isOpen else { return }
        isOpen = false
        watch?.cancel()
        watch = nil
        removerWatch = nil
        contactTask?.cancel()
        contactTask = nil
        readAgain = false
        selection = nil
        keepsRemoved = false
        showsArchive = false
        archive = .empty
        archiveCount = nil
        queue = .empty
        opened = nil
        openedLeft = false
        fullTexts = [:]
        missingFullTexts = []
        notice = nil
        problem = nil
        storeMissing = false
        loaded = false
        let store = store
        Task.detached(priority: .utility) { store.close() }
    }

    func show(only focus: Focus?) {
        // One chat's mail is asked for from another window: that is mail on its way.
        if focus != nil { showArchive(false) }
        guard focus != self.focus else { return }
        self.focus = focus
        if let selection, !shown.mails.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    func reload(onlyIfChanged: Bool = false) async {
        guard isOpen else { return }
        guard !reading else {
            // What was asked for meanwhile is read when the running reading is done.
            if !onlyIfChanged { readAgain = true }
            return
        }
        reading = true
        defer { reading = false }
        await readOnce(onlyIfChanged: onlyIfChanged)
        while readAgain, isOpen {
            readAgain = false
            await readOnce(onlyIfChanged: false)
        }
    }

    /// Reads, and returns once the store as it is now is on screen, also when a reading that began
    /// earlier was still running.
    private func reloadToTheEnd() async {
        await reload()
        while reading, isOpen { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func readOnce(onlyIfChanged: Bool) async {
        let store = store
        let wantsArchive = showsArchive
        let result = await Task.detached(priority: .utility) {
            store.read(onlyIfChanged: onlyIfChanged, archive: wantsArchive)
        }.value
        guard isOpen else { return }
        now = Date()
        // The time for Undo ends without a change in the store: the open mail is out for good then.
        if let opened, !openedLeft, opened.place == .removed, !MailRemoval.canUndo(opened, now: now) {
            openedLeft = true
        }
        guard let result else { return }
        switch result {
        case .success(let snapshot):
            let names = currentName
            let fresh = MailQueue(rows: snapshot.rows, peers: snapshot.peers,
                                  removing: remover?.center.underwayKeys ?? [], truncated: snapshot.truncated) { names($0) }
            if fresh != queue { queue = fresh }
            if keepsRemoved != snapshot.keepsRemoved { keepsRemoved = snapshot.keepsRemoved }
            let count = snapshot.archive.map { MailArchive.Count(total: $0.total, neverRead: $0.neverRead) }
            if archiveCount != count { archiveCount = count }
            // The read may have begun in the other view: then the next one brings what is shown now.
            if showsArchive, wantsArchive {
                // No roster here: a living chat can have the name of one that ended.
                let kept = MailArchive(rows: snapshot.archive?.rows ?? [],
                                       peers: snapshot.peers + (snapshot.archive?.ended ?? []),
                                       count: count ?? MailArchive.Count(total: 0, neverRead: 0),
                                       truncated: snapshot.archive?.truncated ?? false)
                if kept != archive { archive = kept }
            }
            if problem != nil { problem = nil }
            if storeMissing { storeMissing = false }
        case .failure(let error):
            if !queue.isEmpty { queue = .empty }
            if !archive.isEmpty { archive = .empty }
            if problem != error.message { problem = error.message }
            if storeMissing != (error == .missing) { storeMissing = error == .missing }
            if !loaded { loaded = true }
            // Nothing is known about the mail now: an open one stays as it was read and is not
            // said to have left the queue.
            return
        }
        if !loaded { loaded = true }
        // The open mail's recipient may have begun or ended a turn: that is a change in the store too.
        if let inbox = contactInbox, now.timeIntervalSince(contactAsked) > 30 {
            contactTask = Task { [weak self] in _ = await self?.lookUp(inbox) }
        }
        guard let selection else { return }
        if let current = listed.first(where: { $0.id == selection }) {
            if opened != current { opened = current }
            if openedLeft { openedLeft = false }
        } else if opened != nil, !openedLeft {
            openedLeft = true
        }
    }

    private func openSelection() {
        notice = nil
        openedLeft = false
        opened = selection.flatMap { id in listed.first { $0.id == id } }
        findContact()
    }

    /// The recipient of the opened mail, a moment after it was opened, so that the arrow keys can pass by.
    private func findContact() {
        let mail = opened.flatMap { $0.kind.isPeerMail ? $0 : nil }
        guard contacts != nil, mail?.recipientID != contactInbox else { return }
        contactTask?.cancel()
        contactTask = nil
        contact = nil
        contactProblem = nil
        contactInbox = mail?.recipientID
        guard let inbox = contactInbox else { return }
        contactTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            _ = await self?.lookUp(inbox)
        }
    }

    private func lookUp(_ inbox: String) async -> AgentMailPeer? {
        guard let contacts else { return nil }
        contactAsked = Date()
        do {
            let found = try await contacts.find(inbox)
            guard isOpen, contactInbox == inbox else { return nil }
            contact = found.contact
            contactProblem = nil
            return found.peer
        } catch {
            guard isOpen, contactInbox == inbox else { return nil }
            contact = nil
            contactProblem = "agent-mail did not say how it is: \(error.localizedDescription)"
            return nil
        }
    }

    var offersContact: Bool { contacts != nil }

    /// Asks once more how the recipient is and opens Message agents for it. An agent that ended meanwhile is
    /// said to have ended, and nothing opens.
    func message(about mail: QueuedMail) {
        Task { [weak self] in
            guard let self, let peer = await self.lookUp(mail.recipientID), self.contact?.takesMail == true else { return }
            self.write(mail, peer)
        }
    }

    func copyReopen(_ command: String) {
        writePasteboard(command)
        notice = "Copied the command"
    }

    /// A long message's mail carries its first line; this is all of it once it was read.
    func text(of mail: QueuedMail) -> String {
        mail.longText.flatMap { fullTexts[$0] } ?? mail.text
    }

    func loadFullText(of mail: QueuedMail) {
        guard let sha = mail.longText, fullTexts[sha] == nil, !missingFullTexts.contains(sha) else { return }
        let store = store
        Task { [weak self] in
            let text = await Task.detached(priority: .utility) { store.longText(sha256: sha) }.value
            guard let self, self.isOpen else { return }
            if let text { self.fullTexts[sha] = text } else { self.missingFullTexts.insert(sha) }
        }
    }

    func copyText(of mail: QueuedMail) {
        writePasteboard(text(of: mail))
        notice = "Copied"
    }

    /// Whether the mail can be taken back now, or nil for a window that only reads.
    func removalOffer(for mail: QueuedMail) -> MailRemoval.Offer? {
        let offer = remover?.offer(for: mail)
        return offer == .offered && !keepsRemoved ? .refused(MailRemoval.noCopy) : offer
    }

    /// What became of the last attempt to take this mail back.
    func removalOutcome(for mail: QueuedMail) -> MailRemoval.Outcome? {
        remover?.center.record(for: mail.id)?.outcome
    }

    /// Tells VoiceOver what became of a press, which the window shows and does not write out.
    var announce: @MainActor (String) -> Void = { words in
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [
            .announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }

    /// One press removes, and agent-mail says whether the mail was still unread. Undo follows.
    func remove(_ mail: QueuedMail) {
        guard let remover, removalBusy == nil, removalOffer(for: mail) == .offered else { return }
        removalBusy = mail.id
        Task { [weak self] in
            let outcome = await remover.remove(mail)
            guard let self else { return }
            self.announce(MailRemoval.sentence(of: outcome, for: mail))
            // Busy until the list knows it, so that the button never offers the same thing twice.
            await self.reloadToTheEnd()
            self.removalBusy = nil
        }
    }

    /// Whether Undo can put this removed mail back now. The store's present row decides, and not
    /// the copy the window opened earlier.
    func undoOffered(for mail: QueuedMail) -> Bool {
        guard remover != nil, let kept = stored.first(where: { $0.id == mail.id }) else { return false }
        return MailRemoval.canUndo(kept, now: now)
    }

    /// Undo. agent-mail puts the mail back where it was, and the window stays on it.
    func undoRemoval(of mail: QueuedMail) {
        guard let remover, removalBusy == nil, undoOffered(for: mail) else { return }
        removalBusy = mail.id
        Task { [weak self] in
            let restored = await remover.restore(mail)
            guard let self else { return }
            self.announce(MailRemoval.sentence(of: restored.outcome, for: mail))
            await self.reloadToTheEnd()
            self.removalBusy = nil
            // Mail to a web chat is back under a new ID: the selection follows it there.
            if let back = restored.back, back != mail.id, self.selection == mail.id,
               self.stored.contains(where: { $0.id == back }) {
                self.selection = back
            }
        }
    }
}

extension QueuedMail.Place {
    /// Drawn beside the place's word, never alone.
    var symbol: String {
        switch self {
        case .waiting: "tray.and.arrow.down"
        case .parked: "moon.zzz"
        case .shown: "eye"
        case .leaving: "paperplane"
        case .atRelay: "cloud"
        case .held: "hand.raised"
        case .stopped: "stop.circle"
        case .unanswered: "questionmark.bubble"
        case .removing: "arrow.uturn.backward.circle"
        case .removed: "trash"
        case .neverRead: "envelope.badge"
        case .maybeRead: "eye"
        }
    }

    /// System colours, so that light, dark and Increase Contrast each get their own shade.
    var tint: Color {
        switch group {
        case .unread?: Color(nsColor: .systemBlue)
        case .unanswered?, .removed?: Color(nsColor: .secondaryLabelColor)
        case .yours?: Color(nsColor: .systemOrange)
        // In the archive: what nobody read is unread mail, and what may have been read steps back.
        case nil: self == .neverRead ? Color(nsColor: .systemBlue) : Color(nsColor: .secondaryLabelColor)
        }
    }
}

/// The feature as the menu sees it: the launcher button with its count, and the window, which
/// exists only while it is open.
@MainActor
final class MailQueueFeature {
    private let url: URL
    private let isTestQueue: Bool
    private var panel: MailQueuePanel?
    private var summary = MailQueueSummary.empty
    private var unavailable: String?
    private var broken: String?
    private var counting = false
    private let unseen: Bool
    private let remover: MailRemover
    private let contacts: MailContactReader?
    /// Opens Message agents with a line about a mail, for its recipient, or for nobody on a test queue.
    var write: (@MainActor (AgentMailPeer?, String) -> Void)?

    var onStatusChange: (@MainActor () -> Void)?
    /// The roster's present name for a name a mail was sent under.
    var currentName: @MainActor (String) -> String? = { _ in nil }

    /// - Parameter unseen: True makes the window transparent and leaves the application in front
    ///   where it is, without a saved frame; the checks use it.
    /// - Parameter remover: What takes a mail back, or nil for the Mac's agent-mail. A test queue
    ///   gets agent-mail on its own folder and a center the relay link does not know, so nothing
    ///   invented reaches the Mac's mailbox or the relay.
    init(configuration: (url: URL, isTest: Bool) = MailQueueStore.configured(), unseen: Bool = false,
         remover: MailRemover? = nil) {
        url = configuration.url
        isTestQueue = configuration.isTest
        self.unseen = unseen
        if let remover {
            self.remover = remover
            contacts = nil
        } else if configuration.isTest {
            let folder = configuration.url.deletingLastPathComponent()
            let waiting = MailRetractionStore(url: folder.appendingPathComponent("mail-retractions.json"))
            self.remover = MailRemover(mail: AgentMailClient(state: folder), center: MailRetractCenter(store: waiting))
            contacts = MailContactReader(client: AgentMailClient(state: folder))
        } else {
            self.remover = MailRemover()
            contacts = MailContactReader()
        }
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "mail-queue") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(
                id: "mail-queue", name: "Mail queue", caption: "Mail queue", face: .symbol("tray.full.fill"),
                status: .mailQueue(summary, unavailable: unavailable, broken: broken, testQueue: isTestQueue)
            ) { [weak self] in self?.open() }
        }
    }

    var isOpen: Bool { panel?.isVisible == true }
    /// The open window's model, for the checks.
    var openModel: MailQueueModel? { isOpen ? panel?.model : nil }
    /// Whether the feature still holds a window.
    var holdsWindow: Bool { panel != nil }

    /// Counts the queue for the button when the menu opens. It reads no mail text, keeps no
    /// connection, and nothing runs between two menus.
    func refresh() {
        guard !counting else { return }
        counting = true
        let url = url
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                MailQueueStore(url: url).read(includeText: false)
            }.value
            guard let self else { return }
            counting = false
            let before = (summary, unavailable, broken)
            switch result {
            case .success(let snapshot)?:
                summary = MailQueue(rows: snapshot.rows, peers: snapshot.peers, truncated: snapshot.truncated).summary
                (unavailable, broken) = (nil, nil)
            case .failure(.missing)?:
                (summary, unavailable, broken) = (.empty, MailQueueReadError.missing.message, nil)
            case .failure(let error)?:
                (summary, unavailable, broken) = (.empty, nil, error.message)
            case nil:
                return
            }
            if before != (summary, unavailable, broken) { onStatusChange?() }
        }
    }

    /// Opens the window on all mail, or brings it to the front.
    func open() {
        show(nil)
    }

    /// Opens the window on one chat's mail: what waits for it and what it asked.
    func open(for peer: AgentMailPeer) {
        show(MailQueueModel.Focus(peer))
    }

    func close() {
        panel?.close()
    }

    private func show(_ focus: MailQueueModel.Focus?) {
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.model.show(only: focus)
        panel.open(activating: !unseen)
    }

    private func makePanel() -> MailQueuePanel {
        let names = currentName
        let model = MailQueueModel(store: MailQueueStore(url: url), isTestQueue: isTestQueue, remover: remover,
                                   contacts: contacts, currentName: names)
        let isTestQueue = isTestQueue
        model.write = { [weak self] mail, peer in
            self?.write?(isTestQueue ? nil : peer, MailContact.reference(to: mail))
        }
        let panel = MailQueuePanel(model: model, autosave: !unseen)
        if unseen { panel.alphaValue = 0 }
        panel.onClosed = { [weak self, weak panel] in
            // AppKit still uses the window in the call that closes it.
            Task { @MainActor [weak self, weak panel] in
                guard let self, let panel, self.panel === panel, !panel.isVisible else { return }
                self.panel = nil
            }
        }
        return panel
    }
}

@MainActor
final class MailQueuePanel: NSPanel {
    let model: MailQueueModel
    var onClosed: (@MainActor () -> Void)?

    init(model: MailQueueModel, autosave: Bool = true) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 540),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = model.isTestQueue ? "Mail queue · test queue" : "Mail queue"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 640, height: 360)
        center()
        if autosave { setFrameAutosaveName("MailQueuePanel") }
        model.isInView = { [weak self] in self?.isInView == true }
        level = MailQueuePanel.level(for: model.lock)
        model.lockChanged = { [weak self] lock in self?.level = MailQueuePanel.level(for: lock) }
    }

    /// Unlocked, the window lies among the other applications' windows, and a click in one of them
    /// covers it. Locked, it floats above them as the clipboard panel does, until it is closed.
    static func level(for lock: WindowLock) -> NSWindow.Level {
        lock.isLocked ? .floating : .normal
    }

    override var canBecomeKey: Bool { true }

    // MARK: Keyboard

    /// Marks the view that holds the mail's text, so that the window knows it among other texts.
    static let textIdentifier = NSUserInterfaceItemIdentifier("mailQueue.text")

    /// Where the keyboard is, from what has it in a window that is or is not the key window.
    static func keyboardPlace(isKey: Bool, responder: NSResponder?) -> MailQueueModel.KeyboardPlace {
        guard isKey else { return .elsewhere }
        if responder is NSTableView { return .list }
        if (responder as? NSView)?.identifier == textIdentifier { return .text }
        return .elsewhere
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        // The keyboard went to a view by a key or a click: nothing is owed to a pressed button any more.
        if responder is NSView { keyboardWish = nil }
        let made = super.makeFirstResponder(responder)
        noteKeyboardPlace()
        return made
    }

    /// Where the keyboard goes when a button is pressed while it has the keyboard and then leaves
    /// the window. macOS leaves the keyboard with no view then: after Space on **Remove** no
    /// frame was to be seen on the Mac, and Tab began at the list again (2026-12-26).
    enum KeyboardHeir: Equatable {
        /// The button with this title, once it is in the window.
        case button(String)
        case text
        case list
    }

    private var keyboardWish: (heir: KeyboardHeir, since: Date)?

    /// A button was pressed while it had the keyboard.
    func keyboardFollows(_ heir: KeyboardHeir) {
        keyboardWish = (heir, Date())
        grantKeyboardWish()
    }

    /// Gives the keyboard to the view a pressed button named, if it is in the window by now. A
    /// button calls this when it arrives. A wish nothing answered within two seconds is dropped,
    /// so that no later button takes the keyboard for a press long ago.
    func grantKeyboardWish() {
        guard keyboardWish != nil else { return }
        // Buttons come and go inside a SwiftUI update: look once it is over.
        Task { @MainActor [weak self] in
            guard let self, let wish = self.keyboardWish else { return }
            guard Date().timeIntervalSince(wish.since) < 2 else {
                self.keyboardWish = nil
                return
            }
            guard let view = self.view(for: wish.heir) else { return }
            self.keyboardWish = nil
            _ = self.makeFirstResponder(view)
        }
    }

    private func view(for heir: KeyboardHeir) -> NSView? {
        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }
        let all = contentView.map(views(in:)) ?? []
        switch heir {
        case .button(let title):
            return all.first { view in
                guard let button = view as? MailQueueKeyButton else { return false }
                return button.title == title && button.canBecomeKeyView
            }
        case .text:
            return all.first { $0.identifier == Self.textIdentifier }
        case .list:
            return all.first { $0 is NSTableView }
        }
    }

    override func becomeKey() {
        super.becomeKey()
        noteKeyboardPlace()
    }

    override func resignKey() {
        super.resignKey()
        noteKeyboardPlace()
    }

    private func noteKeyboardPlace() {
        // The keyboard can move inside a SwiftUI update, which must not publish: tell the model after it.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let place = Self.keyboardPlace(isKey: self.isKeyWindow, responder: self.firstResponder)
            if self.model.keyboard != place { self.model.keyboard = place }
        }
    }

    func attachContentIfNeeded() {
        if !(contentView is NSHostingView<MailQueueView>) {
            contentView = NSHostingView(rootView: MailQueueView(model: model))
        }
    }

    /// - Parameter activating: False leaves the application in front where it is; the checks use it.
    func open(activating: Bool = true) {
        attachContentIfNeeded()
        model.onOpen()
        guard activating else {
            orderFront(nil)
            return
        }
        makeKeyAndOrderFront(nil)
        // A choice in the status menu can leave the other application active, and an unlocked
        // panel sits at the normal level. Raise it once above that application's windows.
        orderFrontRegardless()
    }

    override func close() {
        let wasVisible = isVisible
        model.onClose()
        super.close()
        if wasVisible { onClosed?() }
        // Release the SwiftUI hosting graph after AppKit unwinds the closing event.
        Task { @MainActor [weak self] in
            guard let self, !self.isVisible else { return }
            self.contentView = nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    // An accessory app has no Edit menu to forward these shortcuts to the text.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let key = event.charactersIgnoringModifiers
            if key == "w" {
                close()
                return true
            }
            if key == "l" {
                model.toggleLock()
                return true
            }
            if let text = firstResponder as? NSTextView {
                switch key {
                case "a": text.selectAll(nil)
                case "c": text.copy(nil)
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct MailQueueView: View {
    static let removeTitle = "Remove"
    static let undoTitle = "Undo"

    @ObservedObject var model: MailQueueModel

    var body: some View {
        let shown = model.shown
        let archive = model.shownArchive
        let nothing = model.showsArchive ? archive.isEmpty : shown.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            header(shown, archive)
            Divider()
            if nothing, model.opened == nil {
                // Nothing to list and nothing open: the one line stands in the middle of the window.
                list(shown, archive)
            } else {
                // The list keeps its share of the window whatever is selected. A split view moved
                // its divider with the content: 300 points wide with no mail open, 430 with one.
                GeometryReader { space in
                    HStack(spacing: 0) {
                        list(shown, archive)
                            .frame(width: Self.listWidth(in: space.size.width))
                            .frame(maxHeight: .infinity)
                        Divider()
                        detail
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            Divider()
            Text(model.showsArchive ? Self.archiveFoot : Self.queueFoot)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
        }
        .frame(minWidth: 640, minHeight: 360)
    }

    /// The list's width: about two fifths of the window, between a width where a row still
    /// reads and one that leaves the text of the mail the larger half.
    static func listWidth(in total: CGFloat) -> CGFloat {
        min(max((total * 0.42).rounded(), 300), 420)
    }

    static let queueFoot = "Mail between two web chats, and mail the relay still holds for this Mac, is not in agent-mail's store on this Mac and is not listed."
    static let archiveFoot = "The archive is in agent-mail's store on this Mac. agent-mail lists it for no chat, and nothing of it reaches the relay; `agent-mail _archive` in your own terminal prints the same."
    static let queueTitle = "Mail between agents that is on its way"
    static let archiveTitle = "Archive: mail that ended chats left unread"
    static let showArchiveTitle = "Show the archive"
    static let showQueueTitle = "Show the queue"

    private func header(_ shown: MailQueue, _ archive: MailArchive) -> some View {
        let counts = model.showsArchive ? archive.count.text : shown.summary.text
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.showsArchive ? Self.archiveTitle : Self.queueTitle)
                            .font(.headline)
                        Text(model.showsArchive
                            ? "agent-mail moves a chat's unread mail here a day after the chat ended. No chat reads it, and only you remove it."
                            : "Your own mailbox is in Messages, and held mail is decided in Waiting for you.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Text(counts)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("In this list: \(counts)")
                }
                MailQueueLockButton(lock: model.lock) { model.toggleLock() }
            }
            // The way to the archive and back. It stands in both views at the same place, and is
            // there only where agent-mail keeps an archive.
            if model.showsArchive {
                HStack(spacing: 8) {
                    Label("Mail that is on its way is in the queue.", systemImage: "tray.and.arrow.down")
                        .font(.callout)
                    Spacer()
                    MailQueueButton(Self.showQueueTitle, keyboardGoesTo: .list) { model.showArchive(false) }
                }
                if archive.truncated {
                    Label("Only the \(MailQueueStore.archiveLimit.formatted()) mails archived last are listed. Older ones come into the list as you remove these.",
                          systemImage: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let count = model.archiveCount {
                HStack(spacing: 8) {
                    Label("Archive of what ended chats left unread: \(count.text).", systemImage: "archivebox")
                        .font(.callout)
                    Spacer()
                    MailQueueButton(Self.showArchiveTitle, keyboardGoesTo: .list) { model.showArchive(true) }
                }
            }
            if model.isTestQueue {
                Label("Test queue: invented mail from the folder that \(MailQueueStore.directoryKey) names.",
                      systemImage: "testtube.2")
                    .font(.caption)
            }
            if let focus = model.focus {
                HStack(spacing: 8) {
                    Label("Only the mail of \(focus.name): what waits for it and what it sent.",
                          systemImage: "line.3.horizontal.decrease.circle")
                        .font(.callout)
                    Spacer()
                    MailQueueButton("Show all mail", keyboardGoesTo: .list) { model.show(only: nil) }
                }
            }
            if shown.truncated, !model.showsArchive {
                Label("Only the newest \(MailQueueStore.rowLimit.formatted()) mails are listed. Older ones are in agent-mail's store and not shown, so mail at the relay that did not pass through this Mac is not counted.",
                      systemImage: "ellipsis.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = model.problem {
                if model.storeMissing {
                    // No store is no fault: the button says "off" for it, and the window says why.
                    Label("\(problem).", systemImage: "tray")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// The archive's mail is read when the window turns to it: until then the store's count says
    /// that there is some.
    private func awaitsArchive(_ archive: MailArchive) -> Bool {
        model.showsArchive && archive.isEmpty && model.problem == nil && (model.archiveCount?.total ?? 0) > 0
    }

    @ViewBuilder
    private func list(_ shown: MailQueue, _ archive: MailArchive) -> some View {
        if model.showsArchive ? archive.isEmpty : shown.isEmpty {
            VStack(spacing: 6) {
                if model.loaded, !awaitsArchive(archive) {
                    Image(systemName: model.showsArchive ? "archivebox" : "tray")
                        .font(.title)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(model.problem == nil ? emptyText : "Nothing to show.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(model.showsArchive ? "Reading the archive" : "Reading the mail queue")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.showsArchive {
            List(selection: $model.selection) {
                ForEach(MailArchive.List.allCases, id: \.self) { list in
                    let mails = archive.mails(in: list)
                    if !mails.isEmpty {
                        Section {
                            ForEach(mails) { mail in
                                MailQueueRowView(mail: mail, now: model.now)
                                    .tag(mail.id)
                            }
                        } header: {
                            MailQueueHeading("\(list.title) · \(mails.count)")
                        }
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityLabel("Archived mail")
            .modifier(MailQueueKeyboardFrame(shown: model.keyboard == .list && model.selection == nil, inset: 2))
        } else {
            List(selection: $model.selection) {
                ForEach(QueuedMail.Group.allCases, id: \.self) { group in
                    let mails = shown.mails(in: group)
                    if !mails.isEmpty {
                        Section {
                            ForEach(mails) { mail in
                                MailQueueRowView(mail: mail, now: model.now)
                                    .tag(mail.id)
                            }
                        } header: {
                            MailQueueHeading("\(group.title) · \(mails.count)")
                        }
                    }
                }
                if !shown.elsewhere.isEmpty {
                    // With its count, the sections add up to the number in the header.
                    Section {
                        ForEach(shown.elsewhere) { rest in
                            Label(rest.sentence, systemImage: "cloud")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .selectionDisabled()
                        }
                    } header: {
                        MailQueueHeading("At the relay only · \(shown.elsewhere.reduce(0) { $0 + $1.count })")
                    }
                }
            }
            .listStyle(.inset)
            .accessibilityLabel("Mail on its way")
            // With a row selected, the row's colour says that the keyboard is in the list.
            .modifier(MailQueueKeyboardFrame(shown: model.keyboard == .list && model.selection == nil, inset: 2))
        }
    }

    private var emptyText: String {
        if model.showsArchive {
            return "The archive is empty. Unread mail of a chat that ended comes here a day after its end."
        }
        if let focus = model.focus {
            return "No mail waits for \(focus.name), and none it sent is unread or unanswered."
        }
        return "No mail is on its way."
    }

    @ViewBuilder
    private var detail: some View {
        if let mail = model.opened {
            MailQueueDetailView(model: model, mail: mail, left: model.openedLeft)
        } else {
            Text((model.showsArchive ? model.shownArchive.isEmpty : model.shown.mails.isEmpty) ? "" : "Select a mail to read it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The heading of one list. It stays at the top while its rows scroll under it, so it is a bar
/// with a ground of its own. With the list's ground and only a hairline below it, a tag that was
/// cut at the heading looked as if it ran into the heading: Alexander's picture of 2026-12-26,
/// seen again that day on the installed app with Increase contrast and Reduce transparency on.
struct MailQueueHeading: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color(nsColor: .labelColor))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Self.inset)
            // The list keeps its own space around a heading. The bar reaches past it to both
            // edges, and what is too much of it the list cuts off.
            .background { MailQueueHeadingGround().padding(.horizontal, -Self.reach).padding(.vertical, -Self.overhang) }
            .accessibilityAddTraits(.isHeader)
    }

    static let inset: CGFloat = 5
    static let reach: CGFloat = 40
    static let overhang: CGFloat = 2
}

/// The bar under a heading: the list's ground with the label's colour laid over it, and a line
/// below. A colour of its own with a fixed share of opacity and no system style, so that it is a
/// step away from the list in dark and light and with Increase contrast (`MailQueueChip`).
struct MailQueueHeadingGround: View {
    var body: some View {
        ZStack(alignment: .bottom) {
            Color(nsColor: .textBackgroundColor)
            Color(nsColor: .labelColor).opacity(Self.step)
            Color(nsColor: .separatorColor).frame(height: 1)
        }
    }

    /// The label colour's share: enough to tell the bar from the list, and less than a tag's
    /// ground, so that a tag still shows as a tag where the bar cuts it.
    static let step = 0.12
}

/// A word in a capsule: where a mail is, what kind it is.
struct MailQueueChip: View {
    let text: String
    @Environment(\.backgroundProminence) private var prominence

    init(_ text: String) { self.text = text }

    var body: some View {
        // The ground is a colour of its own with a fixed share of opacity, never a system style.
        // On the selected row of a key window the system styles turn white, and on 2026-12-25 a
        // ground drawn as `.quaternary` was as white there as the word on it.
        let onSelection = prominence == .increased
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(onSelection ? AnyShapeStyle(Color.white) : AnyShapeStyle(HierarchicalShapeStyle.primary))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(onSelection ? Color.white.opacity(Self.selectedGround)
                                                   : Color(nsColor: .labelColor).opacity(Self.ground)))
    }

    /// The ground's share of the label colour on a plain row, and of white on the selection's
    /// blue, where the white word needs the darker ground to stand out: 3.5 to 1 with 0.16. For
    /// some hours of 2026-12-26 it was 0.08, because the check read 2.80 on the built-in display.
    /// The check was wrong there, not the tag.
    static let ground = 0.3
    static let selectedGround = 0.16
}

/// The symbol of the place a mail is in, in the place's colour. On the selection's blue that
/// colour is hard to see, so the symbol is white there; its shape and the word beside it say the
/// place, and the colour only repeats it.
struct MailQueuePlaceSymbol: View {
    let place: QueuedMail.Place
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: place.symbol)
            .foregroundStyle(prominence == .increased ? Color.white : place.tint)
    }
}

struct MailQueueRowView: View {
    let mail: QueuedMail
    let now: Date

    private var age: String {
        let age = Format.age(since: mail.sentAt, now: now)
        return age == "just now" ? age : "\(age) ago"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            MailQueuePlaceSymbol(place: mail.place)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    // Each name is cut on its own, so a long one never takes the arrow or the other name.
                    Text(mail.sender)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("→")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text(mail.recipient)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(age)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .font(.callout.weight(.semibold))
                Text(mail.firstLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 5) {
                    // The same words `vitals mail-queue` prints for this mail.
                    ForEach(Array(mail.tags.enumerated()), id: \.offset) { tag in
                        MailQueueChip(tag.element)
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mail.spoken)
        .accessibilityValue(spokenDetails)
    }

    private var spokenDetails: String {
        var parts: [String] = []
        if mail.urgent { parts.append("urgent") }
        if mail.longText != nil { parts.append("long message") }
        parts.append("sent \(age)")
        return parts.joined(separator: ", ")
    }
}

private struct MailQueueDetailView: View {
    @ObservedObject var model: MailQueueModel
    let mail: QueuedMail
    let left: Bool

    private var sent: String {
        let age = Format.age(since: mail.sentAt, now: model.now)
        return "sent \(mail.sentAt.formatted(date: .abbreviated, time: .shortened))"
            + (age == "just now" ? " · just now" : " · \(age) ago")
            + (mail.archivedAt.map { " · archived \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }

    private var names: some View {
        Text("\(mail.sender) → \(mail.recipient)")
            .font(.headline)
            .textSelection(.enabled)
            .accessibilityLabel("From \(mail.sender) to \(mail.recipient)")
    }

    private var sentLine: some View {
        Text(sent)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Agents' names are long: the time stands beside them only where both fit one line.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    names
                    Spacer(minLength: 8)
                    sentLine
                }
                VStack(alignment: .leading, spacing: 2) {
                    names.fixedSize(horizontal: false, vertical: true)
                    sentLine
                }
            }
            if let otherNames = mail.otherNames {
                // The row and the line above call a chat by the name agents write to. This is the
                // name Alexander knows it by: its session's, or a web chat's own.
                Text(otherNames)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Why it left is known only where Alexander's removal took it out.
            let removed = MailRemoval.wasRemoved(mail, after: model.removalOutcome(for: mail))
            let departure = MailRemoval.departure(removed: removed, archived: mail.isArchived,
                                                  archives: model.archiveCount != nil)
            // While agent-mail keeps a removed mail, Undo puts it back, until this time of day.
            let undoUntil: String? = !left && MailRemoval.canUndo(mail, now: model.now)
                ? mail.undoUntil?.formatted(date: .omitted, time: .shortened) : nil
            // The text of a removed mail is still here, which few expect: a frame with a strip on
            // top says so where the text is, also while the pointer covers Undo.
            let stillShown: String? = removed && (left || mail.place == .removed)
                ? MailRemoval.strip(undoUntil: undoUntil) : nil
            HStack(spacing: 6) {
                Label(left ? departure.word : mail.place.word, systemImage: left ? departure.symbol : mail.place.symbol)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(left ? Color(nsColor: .secondaryLabelColor) : mail.place.tint)
                MailQueueChip(mail.kind.word)
                if mail.isArchived, mail.automatic, mail.kind.isPeerMail { MailQueueChip("quiet note") }
                if mail.urgent { MailQueueChip("urgent") }
                if mail.longText != nil { MailQueueChip("long") }
            }
            .accessibilityElement(children: .combine)
            // The strip says that it was removed and until when Undo works; this says the rest.
            Text(left ? departure.sentence : mail.place == .removed ? MailRemoval.told(of: mail) : mail.sentence)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let note = mail.note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if let stillShown {
                    MailQueueRemovedStrip(words: stillShown)
                }
                MailQueueTextView(text: model.text(of: mail))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(MailQueueKeyboardFrame(shown: model.keyboard == .text, inset: -5))
                    // Room for the keyboard's frame inside the frame of a removed mail.
                    .padding(stillShown == nil ? 0 : MailQueueRemovedStrip.room)
            }
            .overlay {
                if stillShown != nil {
                    RoundedRectangle(cornerRadius: MailQueueRemovedStrip.corner, style: .continuous)
                        .strokeBorder(Color(nsColor: .labelColor).opacity(MailQueueRemovedStrip.edge), lineWidth: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            if let sha = mail.longText, model.fullTexts[sha] == nil {
                if model.missingFullTexts.contains(sha) {
                    Label("agent-mail no longer keeps the full text of this long message.", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                } else {
                    MailQueueButton("Show the whole long message", keyboardGoesTo: .text) { model.loadFullText(of: mail) }
                }
            }
            removal(keepsRow: removed)
            if model.offersContact, mail.kind.isPeerMail { contact }
            HStack(spacing: 8) {
                MailQueueButton("Copy text") { model.copyText(of: mail) }
                if let notice = model.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !mail.messageID.isEmpty {
                    Text("ID \(mail.messageID)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(12)
    }

    /// Writing to the recipient about this mail: the button, and beside it what a message meets there. An agent
    /// that ended has the command that opens it again in the button's place.
    private var contact: some View {
        HStack(spacing: 8) {
            if let command = model.contact?.reopen {
                MailQueueButton("Copy reopen command", help: "Opens the conversation of \(mail.recipient) again in a terminal.",
                                keyboardGoesTo: .text) { model.copyReopen(command) }
            } else if model.contact?.takesMail != false {
                MailQueueButton("Message \(mail.recipient)", help: "Opens Message agents with a line about this mail. Nothing is sent yet.",
                                keyboardGoesTo: .text) { model.message(about: mail) }
            }
            if let state = model.contact {
                Label(state.sentence, systemImage: state.symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
            } else if let problem = model.contactProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: MailQueueButton.height)
    }

    /// Taking the mail back: what went wrong with the last attempt, why there is no button, and
    /// the row with the button. **Remove** and **Undo** are one button that changes its title, so
    /// the keyboard stays on it, and nothing around it moves.
    /// - Parameter keepsRow: The mail was removed: its row stays when Undo is over.
    @ViewBuilder
    private func removal(keepsRow: Bool) -> some View {
        if let outcome = model.removalOutcome(for: mail), outcome.needsWords {
            Label(MailRemoval.sentence(of: outcome, for: mail),
                  systemImage: outcome.isFinal ? "exclamationmark.circle" : "hourglass")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        let offer = left || mail.place == .removed ? nil : model.removalOffer(for: mail)
        let undoes = !left && model.undoOffered(for: mail)
        if case .refused(let reason)? = offer {
            Text("Cannot be taken back: \(reason)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if offer == .offered, mail.place == .removing, model.removalOutcome(for: mail) == nil {
            Text("agent-mail holds this mail back, and Vitals has no question to the relay on record for it. Remove asks the relay again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if undoes || offer == .offered || offer == .underway || keepsRow {
            HStack(spacing: 8) {
                if undoes || offer == .offered {
                    MailQueueButton(undoes ? MailQueueView.undoTitle : MailQueueView.removeTitle,
                                    sizedFor: [MailQueueView.removeTitle, MailQueueView.undoTitle],
                                    destructive: !undoes,
                                    help: undoes ? "Puts the mail back where it was before you removed it."
                                        : "You can undo it for \(MailRemoval.undoMinutes) minutes. " + MailRemoval.told(of: mail),
                                    // Mail to a web chat waits for the relay without a button here,
                                    // and comes back as another mail.
                                    keyboardGoesTo: mail.isHosted ? .list : nil) {
                        if undoes { model.undoRemoval(of: mail) } else { model.remove(mail) }
                    }
                }
                if model.removalBusy == mail.id {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Asking agent-mail")
                } else if offer == .underway {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                    Text("Waiting for the relay")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: MailQueueButton.height)
        }
    }
}

/// The strip on top of the text of a removed mail that is still open. With the frame around the
/// text it shows where the removed mail still stands, so that nobody has to gather it from a
/// sentence at the window's foot. It names the time until which Undo, in the row under the text,
/// puts the mail back.
struct MailQueueRemovedStrip: View {
    let words: String

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Label(words, systemImage: "trash")
                .font(.callout.weight(.medium))
                .foregroundStyle(Color(nsColor: .labelColor))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: Self.corner, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0, topTrailingRadius: Self.corner, style: .continuous)
                .fill(Color(nsColor: .labelColor).opacity(Self.ground))
        }
    }

    static let corner: CGFloat = 7
    /// Between the frame and the text, wider than the keyboard's frame around the text reaches.
    static let room: CGFloat = 8
    /// The strip's ground and the frame's line, as shares of the label colour over the window:
    /// system fills are too faint to see as a frame with Increase Contrast off.
    static let ground = 0.14
    static let edge = 0.5
}

/// The lock at the window's top right, as the clipboard panel has it: an open lock, or a closed
/// white one on red. Symbol, colour and filled shape change together, and the value says the state.
struct MailQueueLockButton: View {
    let lock: WindowLock
    let action: @MainActor () -> Void

    var body: some View {
        Representable(lock: lock, action: action)
            .frame(width: Self.size.width, height: Self.size.height)
            .background {
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .fill(lock.isLocked ? Color(nsColor: Self.lockedGround) : Color.clear)
            }
    }

    static let size = CGSize(width: 30, height: 24)
    static let corner: CGFloat = 7
    /// A red of its own under the white lock: white on the system red was about 2.8 to 1 in the
    /// dark appearance with Increase Contrast, by that colour's published values (2026-12-26).
    static let lockedGround = NSColor(srgbRed: 0.78, green: 0.12, blue: 0.12, alpha: 1)

    private struct Representable: NSViewRepresentable {
        let lock: WindowLock
        let action: @MainActor () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(action: action) }

        func makeNSView(context: Context) -> MailQueueLockControl {
            let button = MailQueueLockControl()
            button.setButtonType(.pushOnPushOff)
            button.title = ""
            button.isBordered = false
            button.imagePosition = .imageOnly
            (button.cell as? NSButtonCell)?.showsStateBy = []
            (button.cell as? NSButtonCell)?.highlightsBy = .contentsCellMask
            button.target = context.coordinator
            button.action = #selector(Coordinator.press(_:))
            button.toolTip = WindowLock.toolTip
            button.setAccessibilityRole(.checkBox)
            button.setAccessibilitySubrole(.toggle)
            button.setAccessibilityLabel(WindowLock.label)
            button.setAccessibilityHelp(WindowLock.help)
            button.setAccessibilityIdentifier("mailQueue.lock")
            show(lock, on: button)
            return button
        }

        func updateNSView(_ button: MailQueueLockControl, context: Context) {
            context.coordinator.action = action
            if button.lock != lock { show(lock, on: button) }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: MailQueueLockControl, context: Context) -> CGSize? {
            MailQueueLockButton.size
        }

        private func show(_ lock: WindowLock, on button: MailQueueLockControl) {
            button.lock = lock
            button.image = NSImage(systemSymbolName: lock.symbol, accessibilityDescription: nil)
            button.state = lock.isLocked ? .on : .off
            button.contentTintColor = lock.isLocked ? .white : .secondaryLabelColor
            button.setAccessibilityValue(NSNumber(value: lock.isLocked))
            button.setAccessibilityValueDescription(lock.value)
        }

        @MainActor
        final class Coordinator: NSObject {
            var action: @MainActor () -> Void

            init(action: @escaping @MainActor () -> Void) {
                self.action = action
            }

            @objc func press(_ sender: NSButton) {
                action()
            }
        }
    }
}

/// The lock itself: a stop for Tab also while macOS leaves buttons out of the Tab order, with the
/// keyboard's ring around the whole button and not only around the lock's outline.
final class MailQueueLockControl: NSButton {
    /// What the button shows now.
    var lock = WindowLock(isLocked: false)

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: MailQueueLockButton.corner, yRadius: MailQueueLockButton.corner).fill()
    }
}

/// A push button that Tab reaches whatever the macOS setting "Keyboard navigation" says. A SwiftUI
/// button takes the keyboard only while that setting is on. With it off, as on Alexander's Mac on
/// 2026-12-25, Tab went from the list to the mail's text and back and never reached a button.
struct MailQueueButton: View {
    let title: String
    /// Every title the button can have: it is as wide as the widest of them, whichever it shows.
    let titles: [String]
    /// The button removes something: macOS draws its title in the colour for that.
    let destructive: Bool
    /// What VoiceOver says after the title, where the title alone does not say what a press does.
    let help: String?
    /// Where the keyboard goes when a press with a key makes this button leave the window.
    let heir: MailQueuePanel.KeyboardHeir?
    let action: @MainActor () -> Void

    init(_ title: String, sizedFor titles: [String] = [], destructive: Bool = false, help: String? = nil,
         keyboardGoesTo heir: MailQueuePanel.KeyboardHeir? = nil, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.titles = titles
        self.destructive = destructive
        self.help = help
        self.heir = heir
        self.action = action
    }

    var body: some View {
        KeyButton(title: title, destructive: destructive, help: help, heir: heir, action: action)
            .fixedSize(horizontal: titles.isEmpty, vertical: true)
            .frame(width: titles.map { Self.size($0).width }.max())
    }

    static let height = size(MailQueueView.removeTitle).height

    private static func size(_ title: String) -> NSSize { Self.button(title).fittingSize }

    private static func button(_ title: String) -> MailQueueKeyButton {
        let button = MailQueueKeyButton(title: title, target: nil, action: nil)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        return button
    }

    /// A press that belongs to the one before it: the second click of a double-click, or a key
    /// that is held. The first press may have put another button under it, as **Undo** for
    /// **Remove**, and that one must not take it. A press through accessibility brings no event of
    /// its own: the last one is then an old one, which says nothing about this press.
    static func isRepeat(_ event: NSEvent?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let event, now - event.timestamp < 1 else { return false }
        return switch event.type {
        case .leftMouseDown, .leftMouseUp: event.clickCount > 1
        case .keyDown: event.isARepeat
        default: false
        }
    }

    private struct KeyButton: NSViewRepresentable {
        let title: String
        let destructive: Bool
        let help: String?
        let heir: MailQueuePanel.KeyboardHeir?
        let action: @MainActor () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(action: action) }

        func makeNSView(context: Context) -> MailQueueKeyButton {
            let button = MailQueueButton.button(title)
            button.target = context.coordinator
            button.action = #selector(Coordinator.press(_:))
            button.hasDestructiveAction = destructive
            button.setAccessibilityHelp(help)
            button.heir = heir
            return button
        }

        func updateNSView(_ button: MailQueueKeyButton, context: Context) {
            context.coordinator.action = action
            if button.title != title { button.title = title }
            if button.hasDestructiveAction != destructive { button.hasDestructiveAction = destructive }
            if button.accessibilityHelp() != help { button.setAccessibilityHelp(help) }
            if button.heir != heir { button.heir = heir }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: MailQueueKeyButton, context: Context) -> CGSize? {
            CGSize(width: proposal.width ?? nsView.fittingSize.width, height: nsView.fittingSize.height)
        }

        @MainActor
        final class Coordinator: NSObject {
            var action: @MainActor () -> Void

            init(action: @escaping @MainActor () -> Void) {
                self.action = action
            }

            @objc func press(_ sender: NSButton) {
                guard !MailQueueButton.isRepeat(NSApp.currentEvent) else { return }
                // A press with Space finds the keyboard on the button. Say where it goes before the
                // action takes the button out of the window.
                if let button = sender as? MailQueueKeyButton, let heir = button.heir,
                   let panel = button.window as? MailQueuePanel, panel.firstResponder === button {
                    panel.keyboardFollows(heir)
                }
                action()
            }
        }
    }
}

/// The button itself: a stop for Tab also while macOS leaves buttons out of the Tab order. macOS
/// draws its frame, and Space presses it.
final class MailQueueKeyButton: NSButton {
    /// Where the keyboard goes when this button is pressed while it has it and then leaves.
    var heir: MailQueuePanel.KeyboardHeir?

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The button that was pressed before this one came may have left the keyboard to it.
        (window as? MailQueuePanel)?.grantKeyboardWish()
    }
}

/// The frame around the place that has the keyboard, where macOS draws none.
private struct MailQueueKeyboardFrame: ViewModifier {
    let shown: Bool
    /// Points inside the view's edge, or outside it when negative.
    let inset: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if shown {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    // The accent colour itself: the focus ring's colour is half transparent and was
                    // 2.6 to 1 on the dark window, measured on the runner on 2026-12-25.
                    .strokeBorder(Color(nsColor: .controlAccentColor), lineWidth: 3)
                    .padding(inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The mail's text: selectable, scrolling, and quick with a long message, which a SwiftUI text is not.
private struct MailQueueTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .labelColor
        // The text starts where the lines above it start.
        view.textContainerInset = NSSize(width: 0, height: 6)
        view.textContainer?.lineFragmentPadding = 0
        view.setAccessibilityLabel("Mail text")
        view.identifier = MailQueuePanel.textIdentifier
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        view.scroll(.zero)
    }
}
