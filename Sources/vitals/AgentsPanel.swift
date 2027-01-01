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
    @Published var closeAgyArmedUntil: Date?
    @Published var closingAgy = false
    @Published var closedAgyNote: String?
    @Published var armedExitKey: String?
    @Published var armedExitUntil: Date?
    @Published var exitingKeys: Set<String> = []
    /// What the armed **Exit** would leave behind.
    @Published private(set) var exitLeaves: String?
    var leftBehind: @MainActor (AgentSessionRow) -> String? = { $0.leftBehind() }
    @Published var exitedMessages: [String: String] = [:]

    var onShadowChange: (@MainActor () -> Void)?
    /// Opens Message agents for the agent of a card, with the text that keeps its cache warm.
    var onMessage: (@MainActor (AgentMailPeer) -> Void)?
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

    /// Ends every `agy` chat and the shared server. Replaced by interaction checks.
    var endAllAgy: @MainActor ([GeminiSession], @escaping @MainActor @Sendable (AgySessionExit.AllOutcome) -> Void) -> Void = { sessions, finished in
        Task { finished(await OneAtATime.largePrograms.run { AgySessionExit.endAll(sessions) }) }
    }

    /// How long a first click waits for the second one. Shorter in the interaction checks.
    var askingTime: TimeInterval = 5

    init(section: ClaudeSectionModel) {
        self.section = section
    }

    /// Takes back every question whose time is over. Without this the window showed it until something else changed.
    private func forgetQuestionsInTime() {
        DispatchQueue.main.asyncAfter(deadline: .now() + askingTime + 0.1) { [weak self] in
            guard let self else { return }
            let now = Date()
            if let until = closeColdArmedUntil, until <= now { closeColdArmedUntil = nil }
            if let until = closeAgyArmedUntil, until <= now { closeAgyArmedUntil = nil }
            if let until = armedExitUntil, until <= now {
                armedExitKey = nil
                armedExitUntil = nil
            }
        }
    }

    var displayedRows: [AgentSessionRow] {
        section.displayedRows(for: options)
    }

    var displayedLanes: [ClaudeSectionModel.AgentLaneGroup] {
        section.displayedLanes(for: options)
    }

    func copyAll() {
        let section = section, count = section.rows.count
        Clipboard.read({ section.copyAllText() }) { text in
            self.copyText(text)
            self.copyAllNotice = "Copied \(count)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                if self?.copyAllNotice == "Copied \(count)" { self?.copyAllNotice = nil }
            }
        }
    }

    /// Copies one agent, and shows it on the button for a moment once it is on the clipboard.
    func copy(_ row: AgentSessionRow, full: Bool = false, flash: Binding<Bool>) {
        let agent = section.agentCopy(for: row)
        Clipboard.read({ agent.text(full: full) }) { text in
            self.copyText(text)
            flash.wrappedValue = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { flash.wrappedValue = false }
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
            closeColdArmedUntil = Date().addingTimeInterval(askingTime)
            closedColdNote = nil
            forgetQuestionsInTime()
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

    func closeAllAgyClicked() {
        let all = section.agySessions
        guard !all.isEmpty, !closingAgy else { return }
        guard let until = closeAgyArmedUntil, until > Date() else {
            closeAgyArmedUntil = Date().addingTimeInterval(askingTime)
            closedAgyNote = nil
            forgetQuestionsInTime()
            return
        }
        closeAgyArmedUntil = nil
        closingAgy = true
        copyText(section.agyResumeCommands)
        endAllAgy(all) { [weak self] outcome in
            self?.closedAgyNote = outcome.title
            self?.closingAgy = false
        }
    }

    func isExitArmed(for key: String) -> Bool {
        armedExitKey == key && (armedExitUntil ?? .distantPast) > Date()
    }

    func exitClicked(for row: AgentSessionRow) {
        guard let key = row.exitKey, !exitingKeys.contains(key) else { return }
        guard isExitArmed(for: key) else {
            exitLeaves = leftBehind(row)
            armedExitKey = key
            armedExitUntil = Date().addingTimeInterval(askingTime)
            forgetQuestionsInTime()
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
                self.exitedMessages[key] = outcome.title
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
        return store.section.rows.isEmpty ? "none running" : ClaudeSessionsSnapshot.turnSummary(turns)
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
            .help("Copy every agent, cold ones too, each with the log of their chat")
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

                Toggle(isOn: $store.options.showAllDetails) {
                    Label("Details", systemImage: store.options.showAllDetails ? "checkmark" : "rectangle.expand.vertical")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .tint(.blue)
                .help("Show or hide the details of every agent")
            }

            let agyCount = store.section.agySessions.count
            if agyCount > 0 || store.closingAgy || store.closedAgyNote != nil {
                HStack(spacing: 8) {
                    if agyCount > 0 || store.closingAgy {
                        let armed = (store.closeAgyArmedUntil ?? .distantPast) > Date()
                        let title = store.closingAgy ? "Closing…" : store.section.closeAllAgyTitle(asking: armed)
                        Button {
                            store.closeAllAgyClicked()
                        } label: {
                            Text(title)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(armed ? .orange : nil)
                        .disabled(store.closingAgy)
                        .help("Click twice: closes every agy chat, stops the agy server and copies the commands that reopen the chats")
                        .accessibilityLabel("Close all agy chats")
                        .accessibilityValue(title)
                    }
                    if let note = store.closedAgyNote {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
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
        } else {
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(store.displayedLanes) { group in
                        // One width for all: between two widths a column took that of its first card.
                        laneColumn(group)
                            .frame(width: 360, alignment: .top)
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
                    AgentBoardRow(row: row, main: attached[row.stableID], store: store)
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
    /// The main agent that a helper stands below.
    let main: String?
    @ObservedObject var store: AgentsPanelModel

    var body: some View {
        switch store.section.place(row) {
        case .main, .unlisted: AgentSwiftUICard(row: row, store: store)
        case .helper: AgentHelperLine(row: row, main: main, store: store)
        }
    }
}

private struct AgentHelperLine: View {
    let row: AgentSessionRow
    let main: String?
    @ObservedObject var store: AgentsPanelModel

    var body: some View {
        let status = store.section.status(row)
        let name = store.section.boardName(row)
        let lead = store.section.lead(row, below: main)
        let beside = [lead.whose, store.section.workingSubagents(row), store.section.chatTitle(row)].compactMap(\.self).joined(separator: " · ")
        let expanded = store.options.isExpanded(row.stableID)
        VStack(alignment: .leading, spacing: 4) {
            Button { store.options.toggleExpanded(row.stableID) } label: {
                HStack(spacing: 6) {
                    Text(lead.mark).foregroundStyle(.secondary)
                    Text(name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if !beside.isEmpty {
                        Text(beside).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 6)
                    Text(status.boardText).foregroundStyle(status.turn.boardColor).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(["Helper", name, lead.whose].compactMap(\.self).joined(separator: " "))
            .accessibilityValue("\(status.turnText), \(expanded ? "expanded" : "collapsed")")
            if expanded { AgentDrawer(row: row, store: store) }
        }
        .font(.system(size: 11))
        .padding(.leading, 26)
        .padding(.trailing, 12)
    }
}

private struct AgentSwiftUICard: View {
    let row: AgentSessionRow
    @ObservedObject var store: AgentsPanelModel
    @ViewState private var hovered = false
    @ViewState private var copiedFlash = false

    private var model: ClaudeSectionModel { store.section }
    private var expanded: Bool { store.options.isExpanded(row.stableID) }

    var body: some View {
        AgentCardFace(row: row, model: model, raised: hovered, open: expanded) {
        } beforeState: {
            Button {
                store.copy(row, flash: $copiedFlash)
            } label: {
                Image(systemName: copiedFlash ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(copiedFlash ? Color(nsColor: Palette.mint) : .secondary)
                    .frame(width: 22, height: 20)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(hovered ? 0.10 : 0.0)))
            }
            .buttonStyle(.plain)
            .help(ClaudeSectionModel.copyHelp)
            .accessibilityLabel("Copy agent details")
        } afterState: {
            // A click anywhere on the card does the same; this is the card for the keyboard, VoiceOver and agents.
            AgentCardChevron(expanded: expanded, action: toggle)
                .accessibilityLabel(["Agent \(model.boardName(row))", model.chatTitle(row)].compactMap(\.self).joined(separator: ", "))
                .accessibilityValue("\(model.status(row).turnText), \(expanded ? "expanded" : "collapsed")")
        } besideTitle: {
            if let peer = row.messagePeer, let write = store.onMessage {
                Button { write(peer) } label: {
                    Label("Message", systemImage: "bubble.left")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Message @\(peer.messagingName)")
            }
        } details: {
            if expanded { AgentDrawer(row: row, store: store) }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture(perform: toggle)
        .onHover { hovered = $0 }
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.14)) {
            store.options.toggleExpanded(row.stableID)
        }
    }
}

/// What a click on a card or a helper's line opens.
private struct AgentDrawer: View {
    let row: AgentSessionRow
    @ObservedObject var store: AgentsPanelModel
    @ViewState private var copiedFlash = false
    @ViewState private var copiedFullFlash = false
    @ViewState private var copiedResumeFlash = false

    private var model: ClaudeSectionModel { store.section }

    var body: some View {
        let lines = model.detailLines(row, width: 520)
        let logPath = model.primaryTranscriptPath(for: row)
        let exitKey = row.exitKey

        return VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.22).padding(.vertical, 2)

            if let ws = row.fullWorkspace {
                let meta: String = {
                    switch row.subject {
                    case .claude(let s, _): return "\(ws) · pid \(s.pid)"
                    case .antigravity(let g, _):
                        return [ws, g.processText].compactMap(\.self).joined(separator: " · ")
                    default: return ws
                    }
                }()
                Text(meta)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                line.text
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityLabel(line.spoken)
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

            // A card has it beside its title, a helper's line has no room for it. In a row of its own, as in the menu: among
            // the others it cut "Copy full" to "Copy f…".
            if model.place(row).isHelper, let peer = row.messagePeer, let write = store.onMessage {
                Button { write(peer) } label: { Label("Message", systemImage: "bubble.left").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Message @\(peer.messagingName)")
            }

            // In a narrow column the symbols go before the words do: two buttons that both say "Copy…" are no choice.
            ViewThatFits(in: .horizontal) {
                actions(logPath: logPath, exitKey: exitKey).labelStyle(.titleAndIcon)
                actions(logPath: logPath, exitKey: exitKey).labelStyle(.titleOnly)
            }
            .padding(.top, 4)

            // Below the buttons, so that the second click on **Exit** finds it where the first one was.
            if let exitKey, let leaves = store.exitLeaves, store.isExitArmed(for: exitKey) {
                Text("Exit leaves \(leaves)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func actions(logPath: String?, exitKey: String?) -> some View {
        HStack(spacing: 8) {
            Button {
                store.copy(row, flash: $copiedFlash)
            } label: {
                Label(copiedFlash ? "Copied" : "Copy", systemImage: copiedFlash ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(ClaudeSectionModel.copyHelp)

            if let logPath {
                Button {
                    store.copy(row, full: true, flash: $copiedFullFlash)
                } label: {
                    Label(copiedFullFlash ? "Copied" : "Copy full", systemImage: copiedFullFlash ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(ClaudeSectionModel.copyFullHelp)

                Button {
                    store.revealInFinder([URL(fileURLWithPath: logPath)])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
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
                    Label("Remove", systemImage: "minus.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Takes this chat off the list. The chat goes on, and + adds it again")
            }
        }
    }
}
