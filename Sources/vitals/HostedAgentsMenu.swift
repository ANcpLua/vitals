import AppKit
import VitalsCore

/// Hosted agents behind the relay pill: the switch, the passphrase copy and what the link shares.
/// The pill reports the link; a click opens this window instead of switching at once, so that the
/// switch sits next to what it shares.
@MainActor
final class HostedAgentsMenu: NSObject {
    let control: HostedAgentsControl
    private let look: HostedLook
    var onStatusChange: (@MainActor () -> Void)?

    private let menu = NSMenu()
    private var passphraseNote: String?
    private let window = WindowSlot()

    init(control: HostedAgentsControl = HostedAgentsControl(), look: HostedLook = HostedLook()) {
        self.control = control
        self.look = look
        super.init()
        control.onChange = { [weak self] in
            guard let self else { return }
            if self.window.isOpen { self.fill() }
            self.onStatusChange?()
        }
    }

    static func link(_ state: HostedAgentsControl.State) -> LauncherStatus.RelayLink {
        switch state {
        case .off: .off
        case .connecting: .connecting
        case .connected: .connected
        case .notSetUp: .notSetUp
        }
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "relay") { [weak self] in
            guard let self else { return nil }
            let link = Self.link(self.control.state)
            return LauncherEntry(id: "relay", name: "Hosted agents", caption: "Hosted", face: .pill(link.word),
                                 status: .relay(link, label: self.control.state.label)) { [weak self] in self?.toggleWindow() }
        }
    }

    /// A click on the banner of a picture: the window with the switch, left open when it is.
    func openWindow() {
        if !window.isOpen { toggleWindow() }
    }

    private func toggleWindow() {
        window.toggle {
            MenuListPanel(title: "Hosted agents", autosaveName: "VitalsHostedAgentsPanel", width: 560, height: 420,
                          source: { [weak self] in self?.menu },
                          visibilityChanged: { [weak self] visible in
                              guard let self else { return }
                              if visible { self.fill() } else { self.menu.removeAllItems() }
                          })
        }
    }

    /// The rows of the window, written again whenever the link or the passphrase note changes.
    private func fill() {
        menu.removeAllItems()
        let state = NSMenuItem.label("Hosted agents · \(control.state.label)",
                                     color: LauncherStatus.relay(Self.link(control.state), label: "").tone.color)
        menu.addItem(state)
        let toggle = NSMenuItem(title: "", action: #selector(toggleHostedAgents), keyEquivalent: "")
        toggle.target = self
        toggle.setTitle(control.enabled ? "Turn off" : "Turn on")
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
        for row in cameraRows() { menu.addItem(row) }
        menu.addItem(.separator())
        menu.addItem(.label("While on, hosted chats read ~/.claude/CLAUDE.md and ~/.config/hosted-rules/gemini-web.md from the relay."))
        for problem in HostedRules.read().problems {
            menu.addItem(.label("Not sent to the relay: \(problem). Hosted chats keep the last copy.", color: Palette.coral))
        }
    }

    /// The switch for `mac_look` and what it means, off by default.
    func cameraRows() -> [NSMenuItem] {
        let camera = NSMenuItem(title: "", action: #selector(toggleCamera), keyEquivalent: "")
        camera.target = self
        camera.setTitle(look.enabled ? "Camera for claude.ai chats: on · Turn off" : "Camera for claude.ai chats: off · Turn on")
        camera.toolTip = "A chat you ask to look gets a picture of the window in front, or of all displays."
        return [
            camera,
            .label("While on, a claude.ai chat can take a picture of the screen. A banner names the chat each time."),
        ] + (look.problem.map { [.label($0, color: Palette.coral)] } ?? [])
    }

    @objc private func toggleCamera() {
        look.toggle()
        fill()
    }

    @objc private func toggleHostedAgents() {
        control.toggle()
        fill()
        onStatusChange?()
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
