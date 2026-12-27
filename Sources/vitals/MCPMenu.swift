import AppKit
import VitalsClaude
import VitalsCore
import VitalsMCP

/// Lists servers for the home directory and live session projects. Tool lists
/// come from the cache until the user explicitly probes a server.
@MainActor
final class MCPMenu: NSObject, NSMenuDelegate {
    var onChange: (() -> Void)?

    private let claudeHome: ClaudeHome
    private var snapshot: MCPSnapshot
    private var cache: MCPToolCache
    private let copyText: @MainActor (String) -> Void
    private var probing: Set<String> = []
    private var headerView: MCPHeaderView?
    private var rows: [(name: String, view: MCPRowView)] = []
    /// The folders of the running sessions, whose project servers the window lists.
    var sessionDirectories: @MainActor () -> [String] = { [] }
    private let windowMenu = NSMenu()
    private let window = WindowSlot()

    var status: LauncherStatus {
        .servers(snapshot.servers.count, tools: cache.toolCount, probing: !probing.isEmpty)
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "mcp") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "mcp", name: "MCP servers", caption: "MCP", face: .symbol("server.rack"),
                                 status: self.status) { [weak self] in self?.toggleWindow() }
        }
    }

    private func toggleWindow() {
        window.toggle {
            MenuListPanel(title: "MCP servers", autosaveName: "VitalsMCPPanel", width: 440, height: 420,
                          source: { [weak self] in self?.windowMenu },
                          visibilityChanged: { [weak self] visible in
                              guard let self else { return }
                              if visible {
                                  self.fillWindow()
                              } else {
                                  self.windowMenu.removeAllItems()
                                  self.discardViews()
                              }
                          })
        }
    }

    private func fillWindow() {
        reload(sessionDirectories: sessionDirectories())
        windowMenu.removeAllItems()
        addItems(to: windowMenu, width: 440, visibleLimit: .max)
        if snapshot.servers.isEmpty {
            windowMenu.addItem(.label("No MCP servers are configured for Claude Code or the running sessions."))
        }
    }

    init(snapshot: MCPSnapshot = .empty, cache: MCPToolCache = .load(), home: ClaudeHome = ClaudeHome(),
         copyText: @escaping @MainActor (String) -> Void = Clipboard.copy) {
        self.snapshot = snapshot
        self.cache = cache
        claudeHome = home
        self.copyText = copyText
        super.init()
    }

    func reload(sessionDirectories: [String]) {
        snapshot = MCPConfigStore.load(home: claudeHome, sessionDirectories: sessionDirectories)
    }

    func discardViews() {
        headerView = nil
        rows.removeAll()
    }

    func addItems(to menu: NSMenu, width: CGFloat, visibleLimit: Int = 8) {
        discardViews()
        guard !snapshot.servers.isEmpty else { return }
        let header = MCPHeaderView(width: width) { [weak self] in
            guard let self else { return }
            self.copyText(MCPText.lines(self.snapshot.servers, tools: self.cache.tools))
        }
        headerView = header
        menu.addItem(.wrapping(header, width: width))
        menu.addItems(snapshot.servers, visibleLimit: visibleLimit, noun: "server") { server in
            let row = MCPRowView(width: width)
            rows.append((name: server.name, view: row))
            let item = NSMenuItem.wrapping(row, width: width)
            item.submenu = submenu(for: server)
            return item
        }
        updateRows()
        menu.addItem(.separator())
    }

    private func updateRows() {
        headerView?.update(
            servers: snapshot.servers.count,
            tools: cache.toolCount,
            probing: !probing.isEmpty
        )
        let byName = Dictionary(snapshot.servers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for row in rows {
            guard let server = byName[row.name] else { continue }
            row.view.update(server, record: cache.records[server.name], probing: probing.contains(server.name)) { [weak self] in
                guard let self else { return }
                self.copyText(MCPText.line(server, tools: self.cache.tools[server.name]))
            }
        }
    }

    private func submenu(for server: MCPServer) -> NSMenu {
        let submenu = NSMenu(title: server.id)
        submenu.appearance = NSAppearance(named: .darkAqua)
        submenu.delegate = self
        fill(submenu, for: server)
        return submenu
    }

    /// A server's choices say what is true when they open: the window keeps its rows, and a choice made before or a
    /// finished probe changes what the next click has to do.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let server = snapshot.servers.first(where: { $0.id == menu.title }) else { return }
        fill(menu, for: server)
    }

    private func fill(_ submenu: NSMenu, for server: MCPServer) {
        submenu.removeAllItems()
        let tools = cache.tools[server.name]
        let copy = copyText
        submenu.addItem(action("Copy line with callable tools", color: Palette.primary) { [weak self] in
            guard let self else { return }
            copy(MCPText.line(server, tools: self.cache.tools[server.name]))
        })
        if let tools, !tools.isEmpty {
            submenu.addItem(action("Copy ToolSearch query (\(tools.count) tools)", color: Palette.primary) {
                copy(MCPText.toolSearchQuery(server: server, tools: tools))
            })
        }
        submenu.addItem(action(
            server.transport.isProbeable ? "Probe tools now (launches the server)" : "Cannot probe \(server.transport.summary)",
            color: server.transport.isProbeable ? Palette.blue : Palette.secondary
        ) { [weak self] in
            self?.probe(server)
        })
        submenu.addItem(.separator())
        for project in snapshot.projects {
            guard let status = server.status[project] else { continue }
            let enabled = status == .enabled
            let path = abbreviated(project)
            let title: String
            let color: NSColor
            switch status {
            case .enabled: title = "✓ \(path)"; color = Palette.mint
            case .disabled: title = "○ \(path) · disabled"; color = Palette.secondary
            case .pendingApproval: title = "? \(path) · approve"; color = Palette.blue
            case .pluginOff: title = "○ \(path) · plugin off"; color = Palette.secondary
            }
            let item = action(title, color: color) { [weak self] in
                guard let self, status != .pluginOff else { return }
                do {
                    try MCPToggle.write(enabled ? .disable : .enable, server: server, project: project, home: self.claudeHome)
                } catch {
                    Printer.err("mcp toggle: \(error)")
                }
                self.reload(sessionDirectories: self.snapshot.projects)
                self.updateRows()
                self.onChange?()
            }
            item.toolTip = status == .pluginOff
                ? "Enable the plugin in settings.json first"
                : "Click to \(enabled ? "disable" : "enable") for new sessions in \(project). Running sessions are not touched."
            submenu.addItem(item)
        }
        if let tools, !tools.isEmpty {
            submenu.addItem(.separator())
            submenu.addItems(tools, visibleLimit: 40, noun: "tool") { tool in
                let item = action(tool.name, color: Palette.primary) {
                    copy(MCPText.callableName(server: server.name, tool: tool.name))
                }
                item.toolTip = tool.description.isEmpty
                    ? "Click to copy \(MCPText.callableName(server: server.name, tool: tool.name))"
                    : "\(tool.description)\nClick to copy \(MCPText.callableName(server: server.name, tool: tool.name))"
                return item
            }
        } else if let record = cache.records[server.name], let error = record.error {
            submenu.addItem(.separator())
            submenu.addItem(.label("last probe failed: \(error)", color: Palette.coral))
        }
    }

    private func action(_ title: String, color: NSColor, _ handler: @escaping @MainActor () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runMCPAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = MCPActionBox(handler)
        item.setTitle(title, color: color, size: 12.5)
        return item
    }

    @objc private func runMCPAction(_ sender: NSMenuItem) {
        (sender.representedObject as? MCPActionBox)?.handler()
    }

    private func probe(_ server: MCPServer) {
        guard !probing.contains(server.name) else { return }
        probing.insert(server.name)
        updateRows()
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { MCPProbe.tools(of: server) }.value
            guard let self else { return }
            self.cache.records[server.name] = MCPProbeRecord(result: result)
            try? self.cache.save()
            self.probing.remove(server.name)
            self.updateRows()
            self.onChange?()
        }
    }

    private func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// Wraps a closure for `NSMenuItem.representedObject`.
@MainActor
private final class MCPActionBox: NSObject {
    let handler: @MainActor () -> Void
    init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
}

extension MCPConfigStore {
    nonisolated static func load(home: ClaudeHome = ClaudeHome(), sessionDirectories: [String]) -> MCPSnapshot {
        var projects = [FileManager.default.homeDirectoryForCurrentUser.path]
        for directory in sessionDirectories where !projects.contains(directory) {
            projects.append(directory)
        }
        return load(home: home, projects: projects)
    }
}

extension MCPProbeRecord {
    nonisolated init(result: Result<[MCPTool], MCPProbeError>) {
        switch result {
        case let .success(tools):
            self.init(tools: tools, error: nil, probedAt: Date())
        case let .failure(error):
            let detail: String = switch error {
            case .notProbeable: "transport cannot be probed"
            case let .launchFailed(detail): "launch failed: \(detail)"
            case .timeout: "no tools/list answer within the timeout"
            case let .badResponse(detail): detail
            case let .http(code): "HTTP \(code)"
            }
            self.init(tools: [], error: detail, probedAt: Date())
        }
    }
}
