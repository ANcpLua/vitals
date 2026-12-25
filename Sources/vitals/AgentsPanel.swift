import AppKit
import SwiftUI
import VitalsClaude
import VitalsCore
import VitalsKernel

// The standalone Command Line Tools omit the macOS 27 SDK's State macro plugin.
// Naming the property wrapper explicitly keeps the panel buildable with those tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class AgentsPanelModel: ObservableObject {
    @Published var section: ClaudeSectionModel
    @Published var options = AgentViewOptions()
    @Published var copyAllNotice: String?
    @Published var addNotice: String?
    @Published var closeColdArmedUntil: Date?
    @Published var closingCold = false
    @Published var closedColdNote: String?
    @Published var armedExitKey: String?
    @Published var armedExitUntil: Date?
    @Published var exitingKeys: Set<String> = []
    @Published var exitedMessages: [String: String] = [:]

    var onRole: (@MainActor (AgentSessionRow, AgentRole) -> Void)?
    var onShadowChange: (@MainActor () -> Void)?
    var updateShadow: @MainActor (@escaping (inout WebChatShadow) -> Void) -> Void = { change in
        _ = try? WebChatShadowStore().update(change)
    }
    var readClipboard: @MainActor () -> String? = { NSPasteboard.general.string(forType: .string) }
    var copyText: @MainActor (String) -> Void = Clipboard.copy
    var revealInFinder: @MainActor ([URL]) -> Void = { urls in
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
    var endSessions: @MainActor ([ClaudeSession], @escaping @MainActor @Sendable ([ClaudeSession]) -> Void) -> Void = { sessions, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let ended = sessions.filter { ClaudeSessionExit.end($0) != .stillRunning }
            DispatchQueue.main.async { finished(ended) }
        }
    }
    var endAgySession: @MainActor (GeminiSession, @escaping @MainActor @Sendable (AgySessionExit.Outcome) -> Void) -> Void = { session, finished in
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = AgySessionExit.end(session)
            DispatchQueue.main.async { finished(outcome) }
        }
    }

    init(section: ClaudeSectionModel) {
        self.section = section
    }

    var displayedRows: [AgentSessionRow] {
        section.displayedRows(for: options)
    }

    var displayedLanes: [ClaudeSectionModel.AgentLaneGroup] {
        section.displayedLanes(for: options)
    }

    func copyAll() {
        copyText(section.copyAllText())
        let count = section.rows.count
        copyAllNotice = "Copied \(count)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            if self?.copyAllNotice == "Copied \(count)" { self?.copyAllNotice = nil }
        }
    }

    func addWebChat() {
        guard let url = readClipboard().flatMap(WebChatLink.canonical) else {
            addNotice = "No chat URL on clipboard"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.addNotice == "No chat URL on clipboard" { self?.addNotice = nil }
            }
            return
        }
        addNotice = nil
        updateShadow { $0.add(url, now: .now) }
        onShadowChange?()
    }

    func hideRow(_ key: String) {
        updateShadow { $0.hide(key, now: .now) }
        onShadowChange?()
    }

    func closeColdClicked() {
        let cold = section.coldRows.compactMap(\.session)
        guard !cold.isEmpty, !closingCold else { return }
        guard let until = closeColdArmedUntil, until > Date() else {
            closeColdArmedUntil = Date().addingTimeInterval(5)
            closedColdNote = nil
            return
        }
        closeColdArmedUntil = nil
        closingCold = true
        let snapshot = section
        endSessions(cold) { [weak self] ended in
            guard let self else { return }
            if let prompt = snapshot.handoff(for: ended) {
                self.copyText(prompt)
                self.closedColdNote = "Closed \(ended.count) · prompt copied"
            } else {
                self.closedColdNote = "Still running"
            }
            self.closingCold = false
        }
    }

    func exitKey(for row: AgentSessionRow) -> String? {
        switch row.subject {
        case .claude(let session, _) where session.kind == "interactive":
            return "claude:\(session.sessionId)"
        case .antigravity(let gemini, _) where gemini.pid != nil && !gemini.isSharedServer:
            return "agy:\(gemini.sessionId)"
        default:
            return nil
        }
    }

    func isExitArmed(for key: String) -> Bool {
        armedExitKey == key && (armedExitUntil ?? .distantPast) > Date()
    }

    func exitClicked(for row: AgentSessionRow) {
        guard let key = exitKey(for: row), !exitingKeys.contains(key) else { return }
        guard isExitArmed(for: key) else {
            armedExitKey = key
            armedExitUntil = Date().addingTimeInterval(5)
            return
        }
        armedExitKey = nil
        armedExitUntil = nil
        exitingKeys.insert(key)
        switch row.subject {
        case .claude(let session, _):
            let snapshot = section
            let isCold = snapshot.rows.contains(where: { $0.session?.pid == session.pid && snapshot.isCold($0) })
            if !isCold { copyText(ClaudeSessionExit.resumeCommand(session)) }
            endSessions([session]) { [weak self] ended in
                guard let self else { return }
                self.exitingKeys.remove(key)
                if isCold, let prompt = snapshot.handoff(for: ended) { self.copyText(prompt) }
                self.exitedMessages[key] = ended.isEmpty ? "Still running" : "Exited"
            }
        case .antigravity(let gemini, _):
            copyText(AgySessionExit.resumeCommand(gemini))
            endAgySession(gemini) { [weak self] outcome in
                guard let self else { return }
                self.exitingKeys.remove(key)
                self.exitedMessages[key] = outcome == .stillRunning ? "Still running" : "Exited"
            }
        default:
            exitingKeys.remove(key)
        }
    }
}

/// Standalone resizable SwiftUI Agents dashboard window, opened from the `↗` button in the menu.
/// Follows Vitals' panel lifecycle: releases its SwiftUI graph on close and does zero work while closed.
@MainActor
final class AgentsPanel: NSPanel {
    let store: AgentsPanelModel
    var onVisibilityChange: (@MainActor (Bool) -> Void)?

    init(initialModel: ClaudeSectionModel, rememberingAutosave: Bool = true) {
        self.store = AgentsPanelModel(section: initialModel)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "Agents"
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 480, height: 360)
        center()
        if rememberingAutosave { setFrameAutosaveName("AgentsPanel") }
    }

    override var canBecomeKey: Bool { true }

    func attachContentIfNeeded() {
        if !(contentView is NSHostingView<AgentsBrowser>) {
            contentView = NSHostingView(rootView: AgentsBrowser(store: store))
        }
    }

    func update(_ model: ClaudeSectionModel) {
        store.section = model
    }

    func open(options: AgentViewOptions? = nil) {
        if let options { store.options = options }
        attachContentIfNeeded()
        let wasVisible = isVisible
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
        if !wasVisible { onVisibilityChange?(true) }
    }

    override func close() {
        let wasVisible = isVisible
        super.close()
        if wasVisible { onVisibilityChange?(false) }
        Task { @MainActor [weak self] in
            guard let self, !self.isVisible else { return }
            self.contentView = nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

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

private struct AgentsBrowser: View {
    @ObservedObject var store: AgentsPanelModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.25)
            filterBar
            Divider().opacity(0.20)
            contentList
        }
        .background(Color(nsColor: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.125, alpha: 1)))
        .preferredColorScheme(.dark)
    }

    private var summaryLine: String {
        let turns = store.section.rows.map { store.section.status($0) }
            .filter { !$0.turnText.isEmpty && !$0.isHosted }.map(\.turn)
        let counts = Dictionary(grouping: turns, by: { $0 })
        if store.section.rows.isEmpty { return "none running" }
        return ClaudeSessionsSnapshot.Turn.summaryOrder.compactMap { turn in
            counts[turn].map { "\($0.count) \(turn.rawValue)" }
        }.joined(separator: " · ")
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Agents")
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(store.section.rows.count)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white.opacity(0.10)))
                        .foregroundStyle(.secondary)
                }
                Text(summaryLine)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let notice = store.addNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button {
                store.addWebChat()
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Copy a claude.ai or gemini.google.com chat address, then click + to list it")
            .accessibilityLabel("Add web chat from clipboard")

            Button {
                store.copyAll()
            } label: {
                Label(store.copyAllNotice ?? "Copy all (\(store.section.rows.count))",
                      systemImage: store.copyAllNotice == nil ? "doc.on.doc" : "checkmark")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.section.rows.isEmpty)
            .help("Copy every agent, cold ones too, with full transcript paths")
            .accessibilityLabel("Copy all agents")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var filterBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 11))
                    TextField("Search name, workspace, model…", text: $store.options.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !store.options.searchQuery.isEmpty {
                        Button {
                            store.options.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.09), lineWidth: 1))

                Picker("Scope", selection: $store.options.scope) {
                    Text("Clean").tag(AgentViewOptions.Scope.clean)
                    Text("All (\(store.section.rows.count))").tag(AgentViewOptions.Scope.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 148)

                Picker("Layout", selection: $store.options.layout) {
                    Image(systemName: "rectangle.split.3x1").tag(AgentViewOptions.LayoutMode.columns)
                    Image(systemName: "list.bullet").tag(AgentViewOptions.LayoutMode.list)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 68)
                .help("Switch between platform lanes and single-column list")

                Button {
                    store.options.showAllDetails.toggle()
                } label: {
                    Label(store.options.showAllDetails ? "Compact" : "Details",
                          systemImage: store.options.showAllDetails ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(store.options.showAllDetails ? .blue : nil)
            }

            let coldCount = store.section.coldRows.count
            if store.options.scope == .clean && (coldCount > 0 || store.closedColdNote != nil) {
                HStack(spacing: 8) {
                    let tuckedCount = store.section.tuckedRows.count
                    if tuckedCount > 0 {
                        Toggle(isOn: $store.options.includeCold) {
                            Text("+\(tuckedCount) cold")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .tint(.orange)
                    }
                    if coldCount > 0 {
                        let armed = (store.closeColdArmedUntil ?? .distantPast) > Date()
                        Button {
                            store.closeColdClicked()
                        } label: {
                            Text(store.closingCold ? "Closing…" : armed ? "Close \(coldCount) cold?" : "Close \(coldCount) cold")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(armed ? .orange : nil)
                        .disabled(store.closingCold)
                    }
                    if let note = store.closedColdNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var contentList: some View {
        let rows = store.displayedRows
        if rows.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: store.section.rows.isEmpty ? "sparkles" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text(store.section.rows.isEmpty
                     ? "No active agents detected."
                     : "No agents match the current filter.")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                if !store.section.rows.isEmpty {
                    HStack(spacing: 8) {
                        if store.options.scope != .all {
                            Button("Show all (\(store.section.rows.count))") {
                                store.options.scope = .all
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        if !store.options.searchQuery.isEmpty {
                            Button("Clear search") {
                                store.options.searchQuery = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else if store.options.layout == .columns, store.displayedLanes.count >= 2 {
            let lanes = store.displayedLanes
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(lanes) { group in
                        laneColumn(group)
                            .frame(minWidth: 316, maxWidth: 360, alignment: .top)
                    }
                }
                .padding(14)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    let attached = store.section.attachedHelpers(in: rows)
                    ForEach(rows) { row in
                        AgentBoardRow(row: row, attached: attached.contains(row.stableID), store: store)
                    }
                }
                .padding(14)
            }
        }
    }

    private func laneColumn(_ group: ClaudeSectionModel.AgentLaneGroup) -> some View {
        let hasAttention = group.rows.contains { store.section.status($0).turn.needsUser }
        let hasWorking = group.rows.contains { store.section.status($0).turn == .working }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: group.lane.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(group.lane.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.92))
                Spacer()
                if hasAttention || hasWorking {
                    Circle()
                        .fill(hasAttention ? Color(nsColor: Palette.amber) : Color(nsColor: Palette.blue))
                        .frame(width: 6, height: 6)
                }
                Text("\(group.rows.count)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(.white.opacity(0.08)))
            }
            .padding(.horizontal, 4)

            LazyVStack(spacing: 7) {
                let attached = store.section.attachedHelpers(in: group.rows)
                ForEach(group.rows) { row in
                    AgentBoardRow(row: row, attached: attached.contains(row.stableID), store: store)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.028)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.065), lineWidth: 1))
    }
}

/// A main agent is a card, a helper one indented line, and an agent without a mail address a card in a
/// dashed frame.
private struct AgentBoardRow: View {
    let row: AgentSessionRow
    let attached: Bool
    @ObservedObject var store: AgentsPanelModel

    var body: some View {
        switch store.section.place(row) {
        case .main, .unlisted: AgentSwiftUICard(row: row, store: store)
        case .helper: AgentHelperLine(row: row, attached: attached, store: store)
        }
    }
}

private struct AgentHelperLine: View {
    let row: AgentSessionRow
    /// Below its own main agent.
    let attached: Bool
    @ObservedObject var store: AgentsPanelModel

    var body: some View {
        let status = store.section.status(row)
        let name = store.section.boardName(row)
        let expanded = store.options.isExpanded(row.stableID)
        VStack(alignment: .leading, spacing: 4) {
            Button { store.options.toggleExpanded(row.stableID) } label: {
                HStack(spacing: 6) {
                    Text(attached ? "↳" : "◦").foregroundStyle(.secondary)
                    Text(name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let title = store.section.chatTitle(row) {
                        Text(title).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 6)
                    Text(status.boardText).foregroundStyle(status.turn.boardColor).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Helper \(name)")
            .accessibilityValue("\(status.turnText), \(expanded ? "expanded" : "collapsed")")
            if expanded { AgentDrawer(row: row, store: store) }
        }
        .font(.system(size: 11))
        .padding(.leading, 26)
        .padding(.trailing, 12)
    }
}

private extension ClaudeSessionsSnapshot.Turn {
    @MainActor var boardColor: Color {
        switch self {
        case .working: Color(nsColor: Palette.blue)
        case .needsYou, .asksYou: Color(nsColor: Palette.amber)
        case .done: Color(nsColor: Palette.mint)
        case .terminalClosed: Color(nsColor: Palette.coral)
        case .open, .unknown: Color(nsColor: Palette.secondary)
        }
    }
}

private struct AgentSwiftUICard: View {
    let row: AgentSessionRow
    @ObservedObject var store: AgentsPanelModel
    @ViewState private var hovered = false
    @ViewState private var copiedFlash = false

    private var model: ClaudeSectionModel { store.section }
    private var expanded: Bool { store.options.isExpanded(row.stableID) }
    private var rowStatus: AgentRowStatus { model.status(row) }
    private var accentColor: Color { rowStatus.turn.boardColor }
    private var isListed: Bool { model.place(row) != .unlisted }

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(rowStatus.turn == .open || rowStatus.turn == .unknown ? accentColor.opacity(0.45) : accentColor)
                .frame(width: 3)
                .padding(.vertical, 8)
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 5) {
                headerRow
                if let subtitle = model.cardSubtitle(row) {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                telemetryRow
                if let text = model.wakeText(row) { wakeRow(text) }
                if let alert = model.cardAlert(row) {
                    Text(alert.text)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: alert.tone.color))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: alert.tone.color).opacity(0.14)))
                }
                if expanded {
                    AgentDrawer(row: row, store: store)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.white.opacity(hovered ? 0.09 : expanded ? 0.07 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(isListed ? (hovered || expanded ? 0.17 : 0.09) : 0.3),
                              style: StrokeStyle(lineWidth: 1, dash: isListed ? [] : [5, 4]))
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.14)) {
                store.options.toggleExpanded(row.stableID)
            }
        }
        .onHover { hovered = $0 }
    }

    /// How an agent without a mail address is woken: which chat, what happens, and one button for each role.
    private func wakeRow(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let lines = model.offers[row.stableID]?.lines, !lines.isEmpty {
                HStack(spacing: 8) {
                    ForEach(AgentRole.allCases, id: \.self) { role in
                        Button { store.onRole?(row, role) } label: { Text(role.rawValue.capitalized).frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Types into its terminal: \(lines[role] ?? "")")
                            .accessibilityLabel(model.wakeLabel(row, role))
                    }
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text(model.boardName(row))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                // Before the empty space beside it, which would otherwise take half.
                .layoutPriority(1)
            Spacer(minLength: 6)
            Button {
                store.copyText(model.copyText(for: row))
                copiedFlash = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { copiedFlash = false }
            } label: {
                Image(systemName: copiedFlash ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(copiedFlash ? Color(nsColor: Palette.mint) : .secondary)
                    .frame(width: 22, height: 20)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(hovered ? 0.10 : 0.0)))
            }
            .buttonStyle(.plain)
            .help("Copy agent summary and transcript paths")
            .accessibilityLabel("Copy agent details")

            Text(rowStatus.boardText)
                .font(.system(size: 10, weight: .bold))
                .fixedSize()
                .foregroundStyle(accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(accentColor.opacity(0.16)))

            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
        }
    }

    private var telemetryRow: some View {
        let ctx = model.compactContext(row)
        let chip = model.compactCacheChip(row)
        return HStack(spacing: 6) {
            Text(row.harnessBadge)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(0.09)))

            if row.isDetachedSurface {
                let isCold = model.isDetachedCold(row)
                Text("detached")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isCold ? Color(nsColor: Palette.amber) : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isCold ? Color(nsColor: Palette.amber).opacity(0.18) : .white.opacity(0.08))
                    )
            }

            if let ws = row.shortWorkspace {
                Text(ws)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if !ctx.text.isEmpty {
                Text(ctx.text)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(ctx.tone == .neutral ? .secondary : Color(nsColor: ctx.tone.color))
            }

            if let chip {
                cacheChipView(chip)
            }
        }
    }

    @ViewBuilder
    private func cacheChipView(_ chip: CompactCacheChip) -> some View {
        let color = Color(nsColor: chip.tone.color)
        switch chip.kind {
        case .gauge(let fraction):
            HStack(spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(color.opacity(0.24))
                        Capsule().fill(color).frame(width: max(4, geo.size.width * min(max(fraction, 0), 1)))
                    }
                }
                .frame(width: 28, height: 5)
                Text(chip.text)
                    .lineLimit(1)
                    .fixedSize()
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(color)
            }
        case .dot(let symbol):
            Text("\(symbol) \(chip.text)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(color)
        case .pill:
            Text(chip.text)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(color)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(color.opacity(0.16)))
        }
    }
}

/// What a click on a card or a helper's line opens.
private struct AgentDrawer: View {
    let row: AgentSessionRow
    @ObservedObject var store: AgentsPanelModel
    @ViewState private var copiedFlash = false
    @ViewState private var copiedLogFlash = false
    @ViewState private var copiedResumeFlash = false

    private var model: ClaudeSectionModel { store.section }

    var body: some View {
        let lines = model.detailLines(row, width: 520)
        let logPath = model.primaryTranscriptPath(for: row)
        let exitKey = store.exitKey(for: row)

        return VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.22).padding(.vertical, 2)

            if let ws = row.fullWorkspace {
                let meta: String = {
                    switch row.subject {
                    case .claude(let s, _): return "\(ws) · pid \(s.pid)"
                    case .antigravity(let g, _):
                        if g.isDetached { return "\(ws) · detached on shared server" }
                        if let pid = g.pid { return "\(ws) · pid \(pid)" }
                        return ws
                    default: return ws
                    }
                }()
                Text(meta)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.plain)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let resume = model.resumeCommand(row) {
                Button {
                    store.copyText(resume)
                    copiedResumeFlash = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { copiedResumeFlash = false }
                } label: {
                    Label(copiedResumeFlash ? "Copied: paste it in a terminal" : resume, systemImage: copiedResumeFlash ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5).monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Copies the command that opens this conversation again")
                .accessibilityLabel("Copy the command that resumes this session")
            }

            HStack(spacing: 8) {
                Button {
                    store.copyText(model.copyText(for: row))
                    copiedFlash = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { copiedFlash = false }
                } label: {
                    Label(copiedFlash ? "Copied" : "Copy details", systemImage: copiedFlash ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let logPath {
                    Button {
                        store.copyText(logPath)
                        copiedLogFlash = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { copiedLogFlash = false }
                    } label: {
                        Label(copiedLogFlash ? "Copied" : "Copy log", systemImage: copiedLogFlash ? "checkmark" : "doc.text")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        store.revealInFinder([URL(fileURLWithPath: logPath)])
                    } label: {
                        Label("Reveal", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                if let exitKey {
                    let exiting = store.exitingKeys.contains(exitKey)
                    let armed = store.isExitArmed(for: exitKey)
                    let result = store.exitedMessages[exitKey]
                    Button {
                        store.exitClicked(for: row)
                    } label: {
                        Label(exiting ? "Exiting…" : armed ? "Exit?" : (result ?? "Exit"), systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(armed ? .orange : .red)
                    .disabled(exiting)
                } else if let shadowKey = row.shadowKey {
                    Button {
                        store.hideRow(shadowKey)
                    } label: {
                        Label("Hide today", systemImage: "eye.slash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.top, 4)
        }
    }
}
