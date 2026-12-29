import AppKit
import VitalsCore
import VitalsKernel

/// Hosted agents behind the relay pill: the switch, the passphrase copy and what the link shares. The link is a
/// program of its own, Pigeon, and goes on without Vitals. This window reads the state it writes and turns its
/// switch. A click opens the window instead of switching at once, so that the switch sits next to what it shares.
@MainActor
final class HostedAgentsMenu: NSObject {
    var onStatusChange: (@MainActor () -> Void)?

    /// The job that launchd keeps running.
    static let job = "dev.ancplua.pigeon-link"
    private let folder: MailLinkFolder
    private var watch: MailLinkWatch?
    private var state: MailLinkState? { watch?.state }
    private let menu = NSMenu()
    private var passphraseNote: String?
    private let window = WindowSlot()

    init(folder: MailLinkFolder = MailLinkFolder()) {
        self.folder = folder
        super.init()
        watch = MailLinkWatch(folder) { [weak self] in
            guard let self else { return }
            if window.isOpen { fill() }
            onStatusChange?()
        }
    }

    func refresh() { watch?.refresh() }

    var slice: LauncherSlice {
        LauncherSlice(id: "relay") { [weak self] in
            guard let self else { return nil }
            let link = self.state.relayLink
            return LauncherEntry(id: "relay", name: "Hosted agents", caption: "Hosted", face: .pill(link.word),
                                 status: .relay(link, label: self.state.label)) { [weak self] in self?.toggleWindow() }
        }
    }

    private func toggleWindow() {
        window.toggle {
            MenuListPanel(title: "Hosted agents", autosaveName: "VitalsHostedAgentsPanel", width: 560, height: 300,
                          source: { [weak self] in self?.menu },
                          visibilityChanged: { [weak self] visible in
                              guard let self else { return }
                              if visible { self.refresh(); self.fill() } else { self.menu.removeAllItems() }
                          })
        }
    }

    /// The rows of the window, written again whenever the link or the passphrase note changes.
    private func fill() {
        menu.removeAllItems()
        menu.addItem(.label("Hosted agents · \(state.label)",
                            color: LauncherStatus.relay(state.relayLink, label: "").tone.color))
        if state == nil {
            let start = NSMenuItem(title: "", action: #selector(startLink), keyEquivalent: "")
            start.target = self
            start.setTitle("Start the link")
            menu.addItem(start)
        }
        let toggle = NSMenuItem(title: "", action: #selector(toggleHostedAgents), keyEquivalent: "")
        toggle.target = self
        toggle.setTitle(folder.isOn ? "Turn off" : "Turn on")
        menu.addItem(toggle)
        let copy = NSMenuItem(title: "", action: #selector(copyRelayPassphrase), keyEquivalent: "")
        copy.target = self
        copy.setTitle("Copy relay passphrase" + (passphraseNote.map { " · \($0)" } ?? ""))
        copy.toolTip = "For the relay's login page when you connect a claude.ai connector."
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(.label("The copy skips clipboard history and other devices, and clears after two minutes."))
        menu.addItem(.label("Agents running as you can read the passphrase file too. Turn off keeps the relay away."))
        menu.addItem(.separator())
        menu.addItem(.label("While on, hosted chats read ~/.claude/CLAUDE.md and ~/.config/hosted-rules/gemini-web.md from the relay."))
        for problem in state?.problems ?? [] {
            menu.addItem(.label("Not sent to the relay: \(problem). Hosted chats keep the last copy.", color: Palette.coral))
        }
    }

    @objc private func toggleHostedAgents() {
        do { try folder.set(on: !folder.isOn) } catch { NSSound.beep() }
        fill()
    }

    /// launchd starts it, so it is no child of Vitals: it goes on when Vitals ends, and the guard does not hold it.
    @objc private func startLink() {
        let start = Process()
        start.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        start.arguments = ["kickstart", "gui/\(getuid())/\(Self.job)"]
        start.standardError = FileHandle.nullDevice
        start.terminationHandler = { done in
            guard done.terminationStatus != 0 else { return }
            DispatchQueue.main.async { NSSound.beep() }
        }
        do { try start.run() } catch { NSSound.beep() }
    }

    /// Concealed and current-host-only, so neither clipboard histories nor Universal Clipboard keep it.
    @objc private func copyRelayPassphrase() {
        guard let passphrase = HostedAgentsConfiguration.ownerPassphrase() else {
            passphraseNote = "not found in the key registry"
            NSSound.beep()
            fill()
            return
        }
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(passphrase, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.writeObjects([item])
        let written = board.changeCount
        let clears = Date().addingTimeInterval(120)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        passphraseNote = "copied, clears at \(formatter.string(from: clears))"
        fill()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            let board = NSPasteboard.general
            if board.changeCount == written { board.clearContents() }
            self?.passphraseNote = nil
            self?.fill()
        }
    }
}
