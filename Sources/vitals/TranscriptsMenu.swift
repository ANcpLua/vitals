import AppKit
import VitalsCore

/// Native submenu right under Agents listing every live agent's `.jsonl` files (current,
/// earlier transcripts kept for the same terminal entity, and subagent transcripts) with
/// Show in Finder and Copy path actions.
@MainActor
final class TranscriptsMenu: NSObject {
    private weak var rootItem: NSMenuItem?
    /// The agents whose transcripts the window lists, read when it opens and while it is open.
    var model: @MainActor () -> ClaudeSectionModel? = { nil }
    private var windowRoot: NSMenuItem?
    private var windowIsOpen = false
    private let emptyMenu: NSMenu = {
        let menu = NSMenu()
        menu.addItem(.label("No running agent has a transcript file yet."))
        return menu
    }()
    private let window = WindowSlot()

    var slice: LauncherSlice {
        LauncherSlice(id: "transcripts") { [weak self] in
            guard let self else { return nil }
            let files = self.model().map { Self.entries(from: $0).reduce(0) { $0 + $1.group.totalFileCount } } ?? 0
            return LauncherEntry(id: "transcripts", name: "Transcripts", caption: "Transcripts", face: .symbol("doc.text.fill"),
                                 status: .transcripts(files: files)) { [weak self] in self?.toggleWindow() }
        }
    }

    private func toggleWindow() {
        window.toggle {
            MenuListPanel(title: "Transcripts", autosaveName: "VitalsTranscriptsPanel", width: 560, height: 380,
                          source: { [weak self] in self?.windowRoot?.submenu ?? self?.emptyMenu },
                          visibilityChanged: { [weak self] visible in
                              guard let self else { return }
                              self.windowIsOpen = visible
                              self.windowRoot = visible ? self.model().flatMap { self.makeItem(model: $0) } : nil
                          })
        }
    }

    /// The agents changed while the window is open.
    func refreshWindow() {
        guard windowIsOpen, let model = model() else { return }
        if windowRoot == nil { windowRoot = makeItem(model: model) } else if !update(model: model) { windowRoot = nil }
    }

    func makeItem(model: ClaudeSectionModel) -> NSMenuItem? {
        let entries = Self.entries(from: model)
        guard !entries.isEmpty else {
            rootItem = nil
            return nil
        }
        let item = NSMenuItem()
        item.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        item.submenu = buildRootSubmenu(entries: entries)
        let summary = Self.rootTitle(for: entries)
        item.setTitle(summary)
        item.toolTip = "Open or copy .jsonl transcript files for every running agent and subagent, including earlier transcripts kept across /compact, /clear, /rename and /resume."
        rootItem = item
        return item
    }

    @discardableResult
    func update(model: ClaudeSectionModel) -> Bool {
        let entries = Self.entries(from: model)
        guard let rootItem else { return entries.isEmpty }
        guard !entries.isEmpty else { return false }
        rootItem.setTitle(Self.rootTitle(for: entries))
        rootItem.submenu = buildRootSubmenu(entries: entries)
        return true
    }

    func discard() {
        rootItem = nil
    }

    struct Entry {
        let row: AgentSessionRow
        let label: String
        let group: AgentTranscriptGroup
    }

    static func entries(from model: ClaudeSectionModel) -> [Entry] {
        model.rows.compactMap { row in
            guard let group = model.transcriptGroup(for: row), !group.isEmpty else { return nil }
            let label = row.primary(title: model.title(row))
            return Entry(row: row, label: label.isEmpty ? group.entityKey : label, group: group)
        }
    }

    static func rootTitle(for entries: [Entry]) -> String {
        let total = entries.reduce(0) { $0 + $1.group.totalFileCount }
        let unit = total == 1 ? "file" : "files"
        return "Transcripts · \(total) \(unit)"
    }

    private func buildRootSubmenu(entries: [Entry]) -> NSMenu {
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        for entry in entries {
            let group = entry.group
            var counts: [String] = []
            let mainCount = group.files.count
            counts.append("\(mainCount) \(mainCount == 1 ? "jsonl" : "jsonl files")")
            if !group.subagents.isEmpty {
                counts.append("\(group.subagents.count) \(group.subagents.count == 1 ? "subagent" : "subagents")")
            }
            let agentItem = NSMenuItem()
            agentItem.setTitle("\(entry.label) · \(counts.joined(separator: " · "))", size: 12.5)
            agentItem.submenu = buildAgentSubmenu(entry: entry)
            agentItem.toolTip = group.detailPathLines(maxSubagents: 12).joined(separator: "\n")
            menu.addItem(agentItem)
        }
        let allPaths = entries.flatMap { $0.group.allPaths }
        if !allPaths.isEmpty {
            menu.addItem(.separator())
            let copyAll = NSMenuItem(title: "Copy all transcript paths", action: #selector(copyPaths(_:)), keyEquivalent: "")
            copyAll.target = self
            copyAll.representedObject = allPaths
            copyAll.setTitle("Copy all transcript paths", size: 12)
            menu.addItem(copyAll)
        }
        return menu
    }

    private func buildAgentSubmenu(entry: Entry) -> NSMenu {
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        let group = entry.group
        if let current = group.current {
            menu.addItem(.label("Current"))
            addFileItem(
                title: current.fileName + (current.exists ? "" : " (missing)"),
                path: current.path,
                exists: current.exists,
                shownPath: current.abbreviatedPath(),
                to: menu
            )
            if let fullPath = current.fullPath {
                let fullExists = FileManager.default.fileExists(atPath: fullPath)
                addFileItem(
                    title: URL(fileURLWithPath: fullPath).lastPathComponent + " (full output)" + (fullExists ? "" : " (missing)"),
                    path: fullPath,
                    exists: fullExists,
                    shownPath: AgentTranscriptFormat.abbreviate(fullPath),
                    to: menu
                )
            }
        }
        let earlier = group.earlier
        if !earlier.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.label("Earlier in this terminal (\(earlier.count))"))
            for old in earlier {
                let titleSuffix = old.knownTitle.map { " · \($0)" } ?? ""
                let missing = old.exists ? "" : " (missing)"
                addFileItem(
                    title: "\(old.shortFileName)\(titleSuffix)\(missing)",
                    path: old.path,
                    exists: old.exists,
                    shownPath: old.abbreviatedPath(),
                    to: menu
                )
                if let fullPath = old.fullPath {
                    let fullExists = FileManager.default.fileExists(atPath: fullPath)
                    addFileItem(
                        title: "  \(URL(fileURLWithPath: fullPath).lastPathComponent) (full)\(fullExists ? "" : " (missing)")",
                        path: fullPath,
                        exists: fullExists,
                        shownPath: AgentTranscriptFormat.abbreviate(fullPath),
                        to: menu
                    )
                }
            }
        }
        if !group.subagents.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.label("Subagents (\(group.subagents.count))"))
            for sub in group.subagents {
                let indent = sub.depth > 1 ? String(repeating: "  ", count: min(sub.depth - 1, 4)) : ""
                let state = sub.status.map { " · \($0)" } ?? ""
                let missing = sub.exists ? "" : " (missing)"
                addFileItem(
                    title: "\(indent)↳ \(sub.label)\(state)\(missing)",
                    path: sub.path,
                    exists: sub.exists,
                    fullPath: sub.fullPath,
                    shownPath: sub.abbreviatedPath(),
                    to: menu
                )
            }
        }
        let paths = group.allPaths
        if !paths.isEmpty {
            menu.addItem(.separator())
            let copy = NSMenuItem(title: "Copy all paths (\(paths.count))", action: #selector(copyPaths(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = paths
            copy.setTitle("Copy all paths (\(paths.count))", size: 12)
            menu.addItem(copy)
        }
        return menu
    }

    private func addFileItem(
        title: String,
        path: String,
        exists: Bool,
        fullPath: String? = nil,
        shownPath: String,
        to menu: NSMenu
    ) {
        let item = NSMenuItem(title: title, action: #selector(copySinglePath(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = path
        item.setTitle(title, color: exists ? Palette.primary : Palette.detail, size: 12)

        // The path stands in the choices: as a tooltip it covered them.
        let actions = NSMenu()
        actions.appearance = NSAppearance(named: .darkAqua)
        actions.addItem(.label(shownPath))
        let copy = NSMenuItem(title: "Copy path", action: #selector(copySinglePath(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = path
        copy.setTitle("Copy path", size: 12)
        actions.addItem(copy)

        let reveal = NSMenuItem(title: "Show in Finder", action: #selector(revealPath(_:)), keyEquivalent: "")
        reveal.target = self
        reveal.representedObject = path
        reveal.isEnabled = exists
        reveal.setTitle("Show in Finder", color: exists ? Palette.primary : Palette.detail, size: 12)
        actions.addItem(reveal)

        if let fullPath {
            let fullExists = FileManager.default.fileExists(atPath: fullPath)
            actions.addItem(.separator())
            let copyFull = NSMenuItem(title: "Copy transcript_full.jsonl path", action: #selector(copySinglePath(_:)), keyEquivalent: "")
            copyFull.target = self
            copyFull.representedObject = fullPath
            copyFull.setTitle("Copy transcript_full.jsonl path", size: 12)
            actions.addItem(copyFull)

            let revealFull = NSMenuItem(title: "Show transcript_full.jsonl in Finder", action: #selector(revealPath(_:)), keyEquivalent: "")
            revealFull.target = self
            revealFull.representedObject = fullPath
            revealFull.isEnabled = fullExists
            revealFull.setTitle("Show transcript_full.jsonl in Finder", color: fullExists ? Palette.primary : Palette.detail, size: 12)
            actions.addItem(revealFull)
        }
        item.submenu = actions
        menu.addItem(item)
    }

    @objc private func copySinglePath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        Clipboard.copy(path)
    }

    @objc private func copyPaths(_ sender: NSMenuItem) {
        guard let paths = sender.representedObject as? [String], !paths.isEmpty else { return }
        Clipboard.copy(paths.joined(separator: "\n") + "\n")
    }

    @objc private func revealPath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
              FileManager.default.fileExists(atPath: path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
