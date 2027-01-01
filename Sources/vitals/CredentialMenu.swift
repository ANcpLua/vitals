import AppKit
import VitalsClaude
import VitalsCore
import VitalsKernel

/// Owns the registry rows and schedules background and explicit credential checks.
@MainActor
final class CredentialMenu: NSObject {
    private enum CheckMode { case background, local }

    private static let announcedFailuresKey = "CredentialAlertAnnounced"

    private let home: URL
    private let registryURL: URL
    private let defaults: UserDefaults?
    private var keyStatuses: [KeyStatus] = []
    private var keyRegister: KeyRegister?
    private var keyRegisterError: String?
    private var activeCheck: CheckMode?
    private var queuedLocalCheck = false
    private var keyCheckedAt: Date?
    private var claudeKeyAuthentication: KeyAuthentication?
    private var announcedFailures: Set<String>
    private weak var keysItem: NSMenuItem?
    /// Tells the menu that the launcher button's state changed.
    var onStatusChange: (@MainActor () -> Void)?
    /// The window keeps the root item, whose submenu is replaced on every change.
    private var windowRoot: NSMenuItem?
    private let window = WindowSlot()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, registryURL: URL? = nil,
         defaults: UserDefaults? = .standard) {
        self.home = home
        self.registryURL = registryURL ?? KeyRegisterStore.url(home: home)
        self.defaults = defaults
        announcedFailures = Set(defaults?.stringArray(forKey: Self.announcedFailuresKey) ?? [])
        super.init()
    }

    func updateAuthentication(_ snapshot: ClaudeTelemetrySnapshot) {
        let state: String
        switch snapshot.usage {
        case .available: state = "valid"
        case .accessDenied, .unavailable: state = "unavailable"
        }
        let check = KeyAuthentication(label: "local Claude", state: state, detail: "Existing Claude usage check",
                                      checkedAt: ISO8601DateFormatter().string(from: snapshot.capturedAt))
        claudeKeyAuthentication = check
        keyStatuses = keyStatuses.map(applyingClaudeAuthentication)
        updateKeysItem()
    }

    private func applyingClaudeAuthentication(to status: KeyStatus) -> KeyStatus {
        guard status.entry.localCheck?.provider == "claude", let claudeKeyAuthentication else { return status }
        let otherChecks = status.authentication.filter { $0.label != claudeKeyAuthentication.label }
        return KeyStatus(entry: status.entry, presence: status.presence, authentication: [claudeKeyAuthentication] + otherChecks)
    }

    func refresh(force: Bool = false, localAuthentication: Bool = false,
                 opened: ButtonCheckPace.Opened = .window(reuse: .seconds(10 * 60)), slowed: Bool = false) {
        if let activeCheck {
            if activeCheck == .background && localAuthentication { queuedLocalCheck = true }
            return
        }
        let loaded = KeyRegisterStore.load(from: registryURL)
        let since = keyCheckedAt.map { Duration.seconds(Date().timeIntervalSince($0)) }
        if !force, !ButtonCheckPace.isDue(opened, sinceLast: since, slowed: slowed) {
            // An agent or the CLI may have registered a key since the menu was last opened.
            switch loaded {
            case let .success(current) where current == keyRegister && (current != nil || keyRegisterError == nil): return
            case let .failure(error) where keyRegisterError == "keys.json unreadable: \(error)": return
            default: break
            }
        }
        switch loaded {
        case let .failure(error):
            keyRegister = nil
            keyStatuses = []
            keyRegisterError = "keys.json unreadable: \(error)"
            keyCheckedAt = Date()
            updateKeysItem()
        case .success(nil):
            keyRegister = nil
            keyStatuses = []
            keyRegisterError = nil
            keyCheckedAt = Date()
            updateKeysItem()
        case let .success(register?):
            keyRegisterError = nil
            keyRegister = register
            keyStatuses = register.keys.map { entry in
                let previous = keyStatuses.first { $0.entry.name == entry.name }
                return applyingClaudeAuthentication(to: previous ?? KeyStatus(entry: entry, presence: .unchecked))
            }
            do { try KeyRegisterStore.backup(from: registryURL) }
            catch { keyRegisterError = "Registry loaded; recovery copy could not be saved" }
            activeCheck = localAuthentication ? .local : .background
            updateKeysItem()
            Task { [weak self, home, registryURL] in
                let (statuses, saved) = await Task.detached(priority: .utility) {
                    let statuses = KeyChecks.check(register, home: home, localAuthentication: localAuthentication, registryURL: registryURL)
                    let saved = Result { try KeyRegisterStore.stampPresence(register, statuses: statuses, now: Date(), at: registryURL) }
                    return (statuses, saved)
                }.value
                self?.finishKeys(register, statuses: statuses, saved: saved)
            }
        }
    }

    private func finishKeys(_ register: KeyRegister, statuses: [KeyStatus], saved: Result<KeyRegister?, Error>) {
        activeCheck = nil
        let runLocalCheck = queuedLocalCheck
        queuedLocalCheck = false
        let current: KeyRegister
        switch saved {
        case let .success(saved?): current = saved
        case .success(nil):
            // Someone changed or removed the registry while the helper ran.
            refresh(force: true, localAuthentication: runLocalCheck)
            return
        case .failure:
            current = register
            keyRegisterError = "Registry timestamps or recovery copy could not be saved"
        }
        keyCheckedAt = Date()
        var currentFailures: Set<String> = []
        for status in statuses {
            let failedChecks = status.authentication.filter(\.failed)
            guard !failedChecks.isEmpty else { continue }
            var hasFreshFailure = false
            for check in failedChecks {
                let token = "\(status.entry.name)|\(check.label)|\(check.state)|\(check.checkedAt)"
                currentFailures.insert(token)
                if !announcedFailures.contains(token) { hasFreshFailure = true }
            }
            if hasFreshFailure {
                Notifier.deliver(ClaudeAlert(title: "Vitals credential check", message: "\(status.entry.name): authentication needs attention. Open API keys for details."))
            }
        }
        if currentFailures != announcedFailures {
            announcedFailures = currentFailures
            defaults?.set(Array(currentFailures).sorted(), forKey: Self.announcedFailuresKey)
        }
        keyRegister = current
        keyStatuses = zip(current.keys, statuses).map { entry, status in
            return applyingClaudeAuthentication(to: KeyStatus(entry: entry, presence: status.presence, authentication: status.authentication))
        }
        updateKeysItem()
        if runLocalCheck { refresh(force: true, localAuthentication: true) }
    }

    /// What the launcher button reports: keys that are missing or want a look are counted.
    var status: LauncherStatus {
        .keys(keyStatuses, registerError: keyRegisterError, hasRegister: keyRegister != nil, checking: activeCheck != nil)
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "keys") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "keys", name: "API keys", caption: "API keys", face: .symbol("key.fill"),
                                 status: self.status) { [weak self] in self?.toggleWindow() }
        }
    }

    private func toggleWindow() {
        window.toggle {
            MenuListPanel(title: "API keys", autosaveName: "VitalsKeysPanel", width: 640, height: 540,
                          source: { [weak self] in self?.windowRoot?.submenu },
                          visibilityChanged: { [weak self] visible in
                              guard let self else { return }
                              self.windowRoot = visible ? self.item() : nil
                              if visible { self.refresh() }
                          })
        }
    }

    func item() -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        keysItem = item
        updateKeysItem()
        return item
    }

    /// Exercises the loading state and a local test queued during the background check.
    static func keysLoadingSelftest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = KeyRegisterStore.url(home: directory)
        var register = KeyRegister(keys: [
            KeyEntry(name: "Claude example", storage: .reference("Example")),
            KeyEntry(name: "Second example", storage: .reference("Example")),
        ])
        register.keys[0].localCheck = try JSONDecoder().decode(LocalKeyCheck.self, from: Data(#"{"provider":"claude"}"#.utf8))
        let localSpec = ["provider": "amo", "envFile": directory.appendingPathComponent("absent.env").path]
        register.keys[1].localCheck = try JSONDecoder().decode(LocalKeyCheck.self, from: JSONEncoder().encode(localSpec))
        try KeyRegisterStore.save(register, to: url)
        let controller = CredentialMenu(home: directory, registryURL: url, defaults: nil)
        let usageCheck = KeyAuthentication(label: "local Claude", state: "valid", detail: "Existing Claude usage check", checkedAt: "1970-01-01T00:00:00Z")
        controller.updateAuthentication(ClaudeTelemetrySnapshot(
            health: ClaudeHealth(level: .operational, label: "", detail: ""),
            usage: .available([]),
            capturedAt: Date(timeIntervalSince1970: 0)
        ))
        controller.refresh(force: true)
        let item = controller.item()
        guard item.title.contains("2 registered"), !item.title.contains("no keys.json"),
              item.submenu?.items.contains(where: { $0.title == "Create example keys.json" }) == false else {
            throw MetricsError.unexpected(name: "existing register shown as missing while checks run: \(item.title)", value: 0)
        }
        controller.refresh(force: true, localAuthentication: true)
        let deadline = Date(timeIntervalSinceNow: 10)
        while controller.activeCheck != nil, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        guard controller.activeCheck == nil, !controller.queuedLocalCheck,
              controller.keyStatuses.last?.authentication.first?.label == "local amo",
              FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("key-health.json").path) else {
            throw MetricsError.unexpected(name: "local test lost during a background check", value: 0)
        }
        guard controller.keyStatuses.first?.authentication == [usageCheck] else {
            throw MetricsError.unexpected(name: "Claude usage proof lost before registry loaded", value: 0)
        }
        try KeyRegisterStore.setFileKey("fixture-token", value: Data("fixture-value".utf8), at: url)
        controller.refresh()
        guard item.title.contains("3 registered") else {
            throw MetricsError.unexpected(name: "newly registered file key hidden by menu cache", value: 0)
        }
        let newKeyDeadline = Date(timeIntervalSinceNow: 10)
        while controller.activeCheck != nil, Date() < newKeyDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        guard controller.activeCheck == nil, controller.keyStatuses.last?.presence == .present else {
            throw MetricsError.unexpected(name: "newly registered file key presence", value: 0)
        }
        let entry = KeyEntry(name: "Sample key", storage: .file(path: "/example"))
        let colors = [(.missing, "unchecked"), (.present, "invalid"), (.present, "unchecked"), (.present, "valid")].map { (presence: KeyPresence, state: String) in
            color(KeyStatus(entry: entry, presence: presence, authentication: [KeyAuthentication(label: "x", state: state, detail: "", checkedAt: "")]))
        }
        guard colors == [Palette.coral, Palette.coral, Palette.amber, Palette.mint] else {
            throw MetricsError.unexpected(name: "a missing or refused key looks like one that nobody tested", value: 0)
        }
    }

    private func updateKeysItem() {
        onStatusChange?()
        guard let keysItem else { return }
        let summary = keyRegisterError ?? (keyRegister == nil ? "no keys.json yet" : Keys.summary(keyStatuses) + (activeCheck != nil ? " · checking" : ""))
        let title = "API keys · \(summary)"
        let color: NSColor = keyRegisterError != nil ? Palette.coral
            : keyStatuses.contains { $0.presence == .missing || $0.authentication.contains { $0.needsAttention } } ? Palette.amber
            : Palette.primary
        keysItem.setTitle(title, color: color)
        keysItem.toolTip = "Credential presence and authentication results. Remote values stay in GitHub; local authentication is tested on request. \(registryURL.path)"
        keysItem.submenu = keysSubmenu()
    }

    /// Missing or refused before "wants a look", which a key that nobody has tested yet does too.
    private static func color(_ status: KeyStatus) -> NSColor {
        if status.presence == .missing || status.authentication.contains(where: \.failed) { return Palette.coral }
        if status.authentication.contains(where: \.needsAttention) { return Palette.amber }
        return status.presence == .present ? Palette.mint : Palette.secondary
    }

    private func keysSubmenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.appearance = NSAppearance(named: .darkAqua)
        if keyRegister == nil, keyRegisterError == nil {
            submenu.addItem(.label("No register yet. An entry is a name, where the secret lives"))
            submenu.addItem(.label("(keychain, environment, file or reference), a URL and a note."))
            if !FileManager.default.fileExists(atPath: KeyRegisterStore.backupURL(for: registryURL).path) {
                let create = NSMenuItem(title: "Create example keys.json", action: #selector(createKeyRegister), keyEquivalent: "")
                create.target = self
                submenu.addItem(create)
            }
        } else {
            for status in keyStatuses {
                let entry = status.entry
                let line = Keys.line(status, now: Date())
                let row = NSMenuItem(title: line, action: #selector(openKeyURL(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = entry.url
                row.isEnabled = entry.url != nil
                row.setTitle(line, color: Self.color(status), size: 12.5)
                row.toolTip = [entry.note, entry.url.map { "Click opens \($0)" }, status.authentication.map(\.line).joined(separator: "\n")].compactMap { $0 }.joined(separator: "\n")
                submenu.addItem(row)
            }
            if keyStatuses.isEmpty, keyRegisterError == nil {
                submenu.addItem(.label("keys.json has no entries yet."))
            }
        }
        submenu.addItem(.separator())
        if keyRegister == nil, FileManager.default.fileExists(atPath: KeyRegisterStore.backupURL(for: registryURL).path) {
            let restore = NSMenuItem(title: "Restore saved registry", action: #selector(restoreKeyRegister), keyEquivalent: "")
            restore.target = self
            submenu.addItem(restore)
        }
        let open = NSMenuItem(title: "Open keys.json", action: #selector(openKeyRegister), keyEquivalent: "")
        open.target = self
        submenu.addItem(open)
        let recheck = NSMenuItem(title: "Check again", action: #selector(recheckKeys), keyEquivalent: "")
        recheck.target = self
        submenu.addItem(recheck)
        submenu.addItem(.separator())
        let test = NSMenuItem(title: "Test local credentials", action: #selector(testLocalKeys), keyEquivalent: "")
        test.target = self
        submenu.addItem(test)
        submenu.addItem(.label("Presence and authentication are separate. Each key lists its results and times."))
        submenu.addItem(.label("Remote values stay in GitHub. Local tests read credentials only on request."))
        submenu.addItem(.label("Agents: `vitals keys` prints this list, `vitals keys init` writes the example."))
        return submenu
    }

    @objc private func createKeyRegister() {
        do {
            try KeyRegisterStore.createExampleIfMissing(at: registryURL)
            refresh(force: true)
        } catch {
            keyRegisterError = "Cannot create registry: \(error)"
            updateKeysItem()
        }
    }

    @objc private func restoreKeyRegister() {
        do {
            try KeyRegisterStore.restore(from: registryURL)
            refresh(force: true)
        } catch {
            keyRegisterError = "Cannot restore registry: \(error)"
            updateKeysItem()
        }
    }

    @objc private func openKeyRegister() {
        NSWorkspace.shared.open(registryURL)
    }

    @objc private func testLocalKeys() {
        refresh(force: true, localAuthentication: true)
    }

    @objc private func recheckKeys() {
        refresh(force: true)
    }

    @objc private func openKeyURL(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }
}
