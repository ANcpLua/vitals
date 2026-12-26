import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VitalsCore

// The standalone Command Line Tools omit the macOS 27 SDK's State macro plugin.
// Naming the property wrapper explicitly keeps the panel buildable with those tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct ChecklistBrowser: View {
    @ObservedObject var model: ChecklistPanelModel
    @ViewState private var alert = WaitingAlert.choice()

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { window in
              let width = ChecklistSidebar.width(chosen: model.sidebarWidth, window: window.size.width)
              HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        model.creating = true
                    } label: {
                        Label("New checklist", systemImage: "plus")
                    }
                    .keyboardShortcut("n")
                    .controlSize(.large)
                    .padding(12)

                    List(selection: Binding<ChecklistSelection?>(
                        get: { model.creating ? nil : model.selection },
                        set: { destination in
                            if let destination {
                                model.creating = false
                                model.selection = destination
                            }
                        }
                    )) {
                        if model.showsForYou {
                            Section {
                                let selected = !model.creating && model.selection == .forYou
                                // The list's own icon and badge keep a dark colour on the selected row.
                                HStack(spacing: 6) {
                                    Image(systemName: "person")
                                    Text("Waiting for you").lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text("\(model.waitingCount)").monospacedDigit()
                                }
                                    .font(ChecklistRow.titleFont)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("Waiting for you, \(model.waitingCount)")
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .modifier(ChecklistBlock(shade: .none, selected: selected, isPlain: !selected))
                                    .help("Open items that wait for you, collected from every checklist.")
                                    .tag(ChecklistSelection.forYou)
                            } header: {
                                Text("For you").font(ChecklistRow.lineFont.weight(.semibold))
                            }
                        }
                        blocks
                        // Nothing is left to do in these, and nobody has pressed Finish.
                        section("All ticked", lists: model.lists.filter(\.allTicked), areBlocks: true)
                        section("Finished", lists: model.lists.filter { $0.finishedAt != nil }, areBlocks: false)
                    }
                    .listStyle(.sidebar)
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard press.modifiers.contains(.option), case .list(let id) = model.selection else { return .ignored }
                        step(.list(id), up: press.key == .upArrow)
                        return .handled
                    }

                    Menu {
                        Picker("Notification", selection: Binding(
                            get: { alert },
                            set: { choice in
                                alert = choice
                                UserDefaults.standard.set(choice, forKey: WaitingAlert.key)
                                WaitingAlert.preview(choice)
                            }
                        )) {
                            Text("No notification").tag(WaitingAlert.off)
                            Text("Banner, no sound").tag(WaitingAlert.silent)
                            Divider()
                            ForEach(WaitingAlert.sounds, id: \.self) { Text("Banner and \($0)").tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        Divider()
                        Button("Notification settings for Vitals…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } label: {
                        Label(WaitingAlert.label(alert), systemImage: alert == WaitingAlert.off ? "bell.slash" : "bell")
                            .lineLimit(2)
                    }
                    .menuStyle(.borderlessButton)
                    .help("How Vitals tells you when an agent puts a new item in front of you. Choosing a sound plays it.")
                    .padding(12)
                }
                .frame(width: width)

                ChecklistSidebarEdge(width: width, window: window.size.width, model: model)
                    .zIndex(1)

                VStack(spacing: 0) {
                    switch model.activePane {
                    case .forYou:
                        ForYouDetail(model: model)
                    case .list(let list):
                        ChecklistDetail(model: model, list: list)
                            .id(list.id)
                    case .newChecklist:
                        NewChecklistForm(model: model) { id in
                            if let id { model.selection = .list(id) }
                            model.creating = false
                        }
                    case .unavailable:
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
              }
              .coordinateSpace(.named(ChecklistSidebarEdge.space))
            }
            if let saved = model.lastArchived {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(.secondary)
                    Text("Moved \(saved.lastPathComponent) to Downloads/vitalschecklist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    Button {
                        model.lastArchived = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            if let error = model.loadError {
                Divider()
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { model.startObserving() }
                }
                .padding(10)
            }
        }
        .alert("Checklist change failed", isPresented: Binding(
            get: { model.editError != nil },
            set: { if !$0 { model.editError = nil } }
        )) {
            Button("OK") { model.editError = nil }
        } message: {
            Text(model.editError ?? "")
        }
    }

    /// Each project is a stack of blocks. Dragging a block moves it, dragging a name its whole stack.
    @ViewBuilder
    private var blocks: some View {
        let entries = model.layout.entries
        if !entries.isEmpty {
            let lists = Dictionary(model.lists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            Section {
                ForEach(entries, id: \.self) { entry in
                    switch entry {
                    case .project(let name):
                        stackName(name, entry: entry)
                    case .list(let id):
                        if let list = lists[id] {
                            row(list, isBlock: true)
                                .accessibilityAction(named: "Move up") { step(entry, up: true) }
                                .accessibilityAction(named: "Move down") { step(entry, up: false) }
                        }
                    }
                }
                .onMove { source, target in
                    guard let first = source.first else { return }
                    model.arrange(model.layout.moving(from: first, to: target))
                }
            } header: {
                Text("In progress").font(ChecklistRow.lineFont.weight(.semibold))
            }
        }
    }

    private func step(_ entry: ChecklistLayout.Entry, up: Bool) {
        model.arrange(model.layout.moving(entry, up: up))
    }

    private func stackName(_ name: String, entry: ChecklistLayout.Entry) -> some View {
        Text(name.isEmpty ? "No project" : name)
            .font(ChecklistRow.lineFont.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .contentShape(Rectangle())
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 2, trailing: 4))
            .selectionDisabled()
            .help("Drag to move the whole stack.")
            .accessibilityAddTraits(.isHeader)
            .accessibilityAction(named: "Move stack up") { step(entry, up: true) }
            .accessibilityAction(named: "Move stack down") { step(entry, up: false) }
    }

    @ViewBuilder
    private func section(_ heading: String, lists: [WorkChecklist], areBlocks: Bool) -> some View {
        if !lists.isEmpty {
            Section {
                ForEach(lists, id: \.id) { row($0, isBlock: areBlocks) }
            } header: {
                Text(heading).font(ChecklistRow.lineFont.weight(.semibold))
            }
        }
    }

    private func row(_ list: WorkChecklist, isBlock: Bool) -> some View {
        let shown = list.creator.map { WorkChecklist.displayCreator($0, peers: model.peers) }
        let group = model.groups[list.id]
        let other = list.creator.map { otherNamesLine($0, model: model, under: group?.name) } ?? ""
        let selected = !model.creating && model.selection == .list(list.id)
        return ChecklistRow(list: list, creator: shown?.label, otherNames: other, live: shown?.isLive ?? false, selected: selected,
                            isBlock: isBlock, shade: ChecklistShade.of(group?.shade))
            .help(shown.map { "\(list.title)\nCreated by \($0.label)" + (other.isEmpty ? "" : "\n\(other)") } ?? list.title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(list, creator: shown?.label, otherNames: other, live: shown?.isLive ?? false, project: group?.name))
            // Room between the blocks, because those of one stack have one colour.
            .listRowInsets(isBlock ? EdgeInsets(top: 3, leading: 2, bottom: 3, trailing: 2) : nil)
            .tag(ChecklistSelection.list(list.id))
    }

    private func spoken(_ list: WorkChecklist, creator: String?, otherNames: String, live: Bool, project: String?) -> String {
        var words = list.title
        if let left = list.leftText { words += ", \(left)" }
        if let creator { words += ", created by \(creator)" + (live ? ", running" : "") }
        if !otherNames.isEmpty { words += ", \(otherNames)" }
        if let project { words += ", project \(project)" }
        return words
    }
}

private extension Color {
    init(_ colour: ChecklistShade.RGB) {
        self.init(.sRGB, red: colour.red, green: colour.green, blue: colour.blue)
    }
}

/// The edge between the blocks and the open list. Dragging it, its arrow keys and VoiceOver change the width, which
/// stays until somebody changes it again.
private struct ChecklistSidebarEdge: View {
    static let space = "checklists"
    let width: Double
    let window: Double
    let model: ChecklistPanelModel

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            // A line to look at, and room to take hold of it that leaves no gap beside the column.
            .contentShape(Rectangle().inset(by: -4))
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                .onChanged { model.sidebarWidth = fitting($0.location.x) }
                .onEnded { keep($0.location.x) })
            .focusable(interactions: .activate)
            .onKeyPress(.leftArrow) { keep(width - 20); return .handled }
            .onKeyPress(.rightArrow) { keep(width + 20); return .handled }
            .help("Drag to make the blocks wider or narrower.")
            .accessibilityElement()
            .accessibilityLabel("Width of the checklists column")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: keep(width + 20)
                case .decrement: keep(width - 20)
                @unknown default: break
                }
            }
    }

    private func fitting(_ width: Double) -> Double { ChecklistSidebar.width(chosen: width, window: window) }

    private func keep(_ width: Double) {
        let fitted = fitting(width)
        model.sidebarWidth = fitted
        model.keepSidebarWidth?(fitted)
    }
}

/// The title of the agent's chat and the names it had before, in one line.
/// - Parameter heading: The project's name above the block. A chat that is called the same would only repeat it.
@MainActor
private func otherNamesLine(_ creator: ChecklistActor, model: ChecklistPanelModel, under heading: String? = nil) -> String {
    let names = WorkChecklist.otherNames(of: creator, peers: model.peers, titles: model.titles)
    let title = names.title.flatMap { $0.lowercased() == heading?.lowercased() ? nil : $0 }
    let former = names.former.isEmpty ? nil : "formerly " + names.former.joined(separator: ", ")
    return [title, former].compactMap(\.self).joined(separator: " · ")
}

/// One list in the sidebar: a block in its project's colour, or a plain row when it is finished. A block says in
/// badges what is left and whose list it is, and below them what else that agent is called.
struct ChecklistRow: View {
    let list: WorkChecklist
    let creator: String?
    let otherNames: String
    let live: Bool
    let selected: Bool
    let isBlock: Bool
    let shade: ChecklistShade

    // Half as large again as the text beside them: the blocks are what one looks for here.
    static let titleFont = Font.system(size: 20)
    static let lineFont = Font.system(size: 15)

    var body: some View {
        // A finished list is a plain row until it is selected.
        let isPlain = !isBlock && !selected
        VStack(alignment: .leading, spacing: 6) {
            Text(list.title).font(Self.titleFont.weight(isPlain ? .regular : .medium)).lineLimit(3)
            HStack(spacing: 7) {
                if let left = list.leftText {
                    badge(left, symbol: list.items.allSatisfy(\.done) ? "checkmark" : nil, isPlain: isPlain,
                          words: Color(shade.ground), ground: Color(shade.counter))
                        .fixedSize()
                }
                if let creator {
                    // A darker ground than the block's, on which the counter colour stands out even more.
                    badge(creator, symbol: live ? "bolt.fill" : nil, isPlain: isPlain,
                          words: Color(shade.counter), ground: Color.black.opacity(0.35))
                }
            }
            if !otherNames.isEmpty {
                Text(otherNames).font(Self.lineFont).lineLimit(2).foregroundStyle(isPlain ? Color.secondary : Color.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(isPlain ? Color.primary : Color.white)
        .modifier(ChecklistBlock(shade: shade, selected: selected, isPlain: isPlain))
    }

    @ViewBuilder
    private func badge(_ text: String, symbol: String?, isPlain: Bool, words: Color, ground: Color) -> some View {
        let label = HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        if isPlain {
            label.font(Self.lineFont).foregroundStyle(.secondary)
        } else {
            label.font(Self.lineFont.weight(.semibold))
                .foregroundStyle(words)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(ground))
        }
    }
}

/// The ground of a row: its project's colour, or grey without one, and a thick white edge when it is selected.
private struct ChecklistBlock: ViewModifier {
    let shade: ChecklistShade
    let selected: Bool
    /// Without a ground, but with the same room around the words.
    let isPlain: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(shape.fill(isPlain ? Color.clear : Color(shade.ground)))
            .overlay {
                if selected {
                    // The dark line keeps the white edge apart from a light sidebar.
                    shape.inset(by: 1).strokeBorder(Color.white, lineWidth: 2.5)
                    shape.strokeBorder(Color.black.opacity(0.8), lineWidth: 1)
                } else if !isPlain {
                    shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                }
            }
            .background { if selected { NoListHighlight() } }
            .contentShape(shape)
    }
}

/// Turns off the list's own highlight, which showed as a dark slab around the selected block. SwiftUI has no
/// setting for it (macOS 27.0), so the row looks up the table it stands in.
private struct NoListHighlight: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            turnOff()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func turnOff() {
            var view = superview
            while let current = view {
                if let table = current as? NSTableView {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    return
                }
                view = current.superview
            }
        }
    }

    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.turnOff() }
}

private struct NewChecklistForm: View {
    @ObservedObject var model: ChecklistPanelModel
    var complete: (String?) -> Void
    @ViewState private var title = ""
    @ViewState private var folder: URL?
    @ViewState private var choosingFolder = false
    @FocusState private var focusesTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Start a checklist").font(.title2.weight(.semibold))
            TextField("Checklist name", text: Binding(
                get: { title },
                set: { value in
                    model.didEditDraftTitle(value)
                    title = value
                }
            ))
                .textFieldStyle(.roundedBorder)
                .focused($focusesTitle)
                .onSubmit(start)
            HStack {
                Button {
                    model.creating = true
                    choosingFolder = true
                } label: {
                    Label(folder?.lastPathComponent ?? "Choose work folder…", systemImage: "folder")
                        .lineLimit(1)
                }
                .help(folder?.path ?? "Associate this checklist with a folder so agents working there can find it.")
                if folder == nil {
                    Text("Optional").foregroundStyle(.secondary)
                } else {
                    Button("Remove") { folder = nil }.buttonStyle(.link)
                }
            }
            HStack {
                Button("Start checklist", action: start)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !model.lists.isEmpty {
                    Button("Cancel") { complete(nil) }
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { focusesTitle = true }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do { folder = try result.get() }
            catch { model.editError = error.localizedDescription }
        }
    }

    private func start() {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let result = model.save({
            try $0.create(title: title, workspace: folder?.path ?? "", actor: .user)
        }) {
            complete(result.id)
        }
    }
}

private struct ChecklistDetail: View {
    @ObservedObject var model: ChecklistPanelModel
    var list: WorkChecklist
    @ViewState private var newItem = ""
    @ViewState private var showsActivity = false
    @FocusState private var focusesItem: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(list.title)
                .font(.title2.weight(.semibold))
                .lineLimit(3)
                .textSelection(.enabled)
                .help(list.title)
            if let creator = list.creator {
                let shown = WorkChecklist.displayCreator(creator, peers: model.peers)
                CreatorBadge(creator: creator, shown: shown, prefix: "Created by", selectable: true)
                let other = otherNamesLine(creator, model: model)
                if !other.isEmpty {
                    Text(other).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if !list.workspace.isEmpty {
                Label(list.workspace, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(list.workspace)
            }
            let done = list.items.filter(\.done).count
            HStack {
                Text("\(done) of \(list.items.count) complete")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if list.finishedAt == nil {
                    Button("Finish") { model.save { try $0.finish(list.id, actor: .user) } }
                        .disabled(done < list.items.count)
                        .help("Finish the checklist when every item is complete.")
                } else {
                    Button("Reopen") { model.save { try $0.reopen(list.id, actor: .user) } }
                }
            }
            if let handover = model.handover(with: list) {
                Button("Hand \(handover.lists.count) open lists of \(handover.project) to one agent…") {
                    model.handOver?(handover)
                }
                .help("Opens Message agents with these lists and a warm agent that knows them. Nothing is sent yet.")
            }
            let mine = list.items.filter(\.forHuman)
            let others = list.items.filter { !$0.forHuman }
            List {
                if list.items.isEmpty {
                    Section("Items") { Text("No items yet").foregroundStyle(.secondary) }
                }
                if !mine.isEmpty { Section("For you") { rows(mine) } }
                if !others.isEmpty { Section(mine.isEmpty ? "Items" : "For agents") { rows(others) } }
                DisclosureGroup("Activity", isExpanded: $showsActivity) {
                    if list.audit.isEmpty {
                        Text("No recent activity").foregroundStyle(.secondary)
                    } else {
                        activity
                    }
                }
            }
            .listStyle(.inset)

            if list.finishedAt == nil {
                HStack {
                    TextField("Add an item", text: $newItem)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusesItem)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rows(_ items: [ChecklistItem]) -> some View {
        ForEach(items, id: \.id) { item in
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Toggle(item.text, isOn: Binding(
                        get: { item.done },
                        set: { done in model.save { try $0.set(done, item: item.id, in: list.id, actor: .user) } }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(list.finishedAt != nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if list.finishedAt == nil {
                        ChecklistRemoveButton(item: item) { model.remove(item: item, from: list) }
                    }
                }
                ItemHistoryCaption(item: item, peers: model.peers)
                if let notices = model.told[item.id], !notices.isEmpty { TickNoticeCaption(notices: notices) }
            }
            // Keep rows on Toggle checkboxes rather than `.textSelection(.enabled)` so clicking
            // the label still toggles the item; full item text copies via right-click Copy below.
            .contextMenu {
                Button("Copy") { Clipboard.copy(item.text) }
                Button(item.forHuman ? "Hand to agents" : "Assign to me") {
                    model.assign(item: item.id, toHuman: !item.forHuman, in: list.id)
                }
                .disabled(list.finishedAt != nil)
                Divider()
                Button("Remove (move to Downloads)", role: .destructive) {
                    model.remove(item: item, from: list)
                }
                .disabled(list.finishedAt != nil)
            }
        }
    }

    private var activity: some View {
        ForEach(list.audit.reversed(), id: \.revision) { event in
            VStack(alignment: .leading, spacing: 3) {
                Label("\(WorkChecklist.displayCreator(event.actor, peers: model.peers).label) · \(event.action.capitalized)",
                      systemImage: event.actor.origin.symbol)
                    .fontWeight(.medium)
                if let text = event.text { Text(text).textSelection(.enabled) }
                Text("\(event.actor.origin.caption) · \(event.date, format: .dateTime.year().month().day().hour().minute().second())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func add() {
        guard !newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if model.save({ try $0.add(newItem, to: list.id, actor: .user) }) != nil {
            newItem = ""
            focusesItem = true
        }
    }
}

/// The person's open items from every list in one place. A tick is saved in the item's own list.
private struct ForYouDetail: View {
    @ObservedObject var model: ChecklistPanelModel
    @ViewState private var reason = ""
    @FocusState private var focusesReason: Bool

    private func handBack(_ item: ChecklistItem, in list: String) {
        model.handBack(item: item, in: list, reason: reason)
        model.handingBack = nil
        reason = ""
    }

    var body: some View {
        let groups = model.forYouGroups
        let open = model.waitingCount
        VStack(alignment: .leading, spacing: 12) {
            Text("Waiting for you").font(.title2.weight(.semibold))
            Text(open == 0 ? "Nothing is waiting for you"
                 : "\(open) open \(open == 1 ? "item" : "items") in \(groups.count) \(groups.count == 1 ? "checklist" : "checklists")")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items, id: \.id) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Toggle(item.text, isOn: Binding(
                                        get: { item.done },
                                        set: { done in model.setFromForYou(done, item: item.id, in: group.list.id) }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .disabled(group.list.finishedAt != nil)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    if group.list.finishedAt == nil, !item.done, model.handingBack != item.id {
                                        // The way to say "this did not work" sits on the row, not in a
                                        // menu behind a right-click.
                                        Button("Hand back") {
                                            reason = ""
                                            model.handingBack = item.id
                                            focusesReason = true
                                        }
                                        .buttonStyle(.link)
                                        .accessibilityLabel("Hand back \(item.text)")
                                    }
                                    if group.list.finishedAt == nil {
                                        ChecklistRemoveButton(item: item) { model.remove(item: item, from: group.list) }
                                    }
                                }
                                ItemHistoryCaption(item: item, peers: model.peers)
                                if let notices = model.told[item.id], !notices.isEmpty { TickNoticeCaption(notices: notices) }
                                if model.handingBack == item.id {
                                    HStack(spacing: 8) {
                                        TextField("What did not work?", text: $reason)
                                            .textFieldStyle(.roundedBorder)
                                            .focused($focusesReason)
                                            .onSubmit { handBack(item, in: group.list.id) }
                                            .accessibilityLabel("Reason for handing back, read by the agents")
                                        Button("Hand back") { handBack(item, in: group.list.id) }
                                        Button("Cancel") {
                                            model.handingBack = nil
                                            reason = ""
                                        }
                                        .keyboardShortcut(.cancelAction)
                                    }
                                    .padding(.leading, 22)
                                }
                            }
                            .contextMenu {
                                Button("Copy") { Clipboard.copy(item.text) }
                                Button("Hand to agents") {
                                    model.assign(item: item.id, toHuman: false, in: group.list.id)
                                }
                                .disabled(group.list.finishedAt != nil)
                                Divider()
                                Button("Remove (move to Downloads)", role: .destructive) {
                                    model.remove(item: item, from: group.list)
                                }
                                .disabled(group.list.finishedAt != nil)
                            }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 3) {
                            Button(group.list.title) { model.selection = .list(group.list.id) }
                                .buttonStyle(.link)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .help("Show this checklist")
                            if let creator = group.list.creator {
                                let shown = WorkChecklist.displayCreator(creator, peers: model.peers)
                                CreatorBadge(creator: creator, shown: shown, prefix: "Created by")
                            }
                        }
                        .padding(.bottom, 2)
                    }
                }
            }
            .listStyle(.inset)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ChecklistRemoveButton: View {
    let item: ChecklistItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Remove item and move it with every wording to ~/Downloads/vitalschecklist")
        .accessibilityLabel("Remove \(item.text)")
    }
}

/// Under an item Alexander clicked: whom Vitals told and whether somebody acts on it now. When nobody does, the
/// line stands out by its symbol and by words in the text's own colour, not by a colour alone.
private struct TickNoticeCaption: View {
    let notices: [ChecklistTickNotice]

    var body: some View {
        let text = ChecklistTickNotice.line(notices)
        Label(text, systemImage: ChecklistTickNotice.symbol(notices))
            .font(.caption)
            .foregroundStyle(notices.contains(where: \.reach.actsNow) ? .secondary : .primary)
            .padding(.leading, 22)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(text)
    }
}

/// When and by whom an item was added and when it last changed, so that no agent has to write it
/// into the text. It stands on every row, in a colour of its own.
private struct ItemHistoryCaption: View {
    let item: ChecklistItem
    let peers: [AgentMailPeer]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let parts = item.history(adder: item.addedBy.map { WorkChecklist.displayCreator($0, peers: peers).label })
        if !parts.isEmpty {
            // The name is the author's own choice, so the icon and the help say what they are.
            let origin = item.addedBy?.origin
            let symbol = origin?.symbol ?? "clock"
            ViewThatFits(in: .horizontal) {
                Label(parts.joined(separator: " · "), systemImage: symbol)
                Label(parts.joined(separator: "\n"), systemImage: symbol)
            }
            .font(.caption2)
            .foregroundStyle(Color(nsColor: scheme == .dark ? Palette.historyOnDark : Palette.historyOnLight))
            .padding(.leading, 22)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel((parts + [origin?.caption].compactMap(\.self)).joined(separator: ", "))
            .help(origin?.caption ?? "The list's activity no longer tells when and by whom this was added")
        }
    }
}

private struct CreatorBadge: View {
    let creator: ChecklistActor
    let shown: (label: String, detail: String?, isLive: Bool)
    var prefix = "Created by"
    var selectable = false

    var body: some View {
        HStack(spacing: 5) {
            if shown.isLive {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                    .help("Agent is currently live")
            }
            if selectable {
                badgeLabel.textSelection(.enabled)
            } else {
                badgeLabel
            }
            if let detail = shown.detail {
                Text("· \(detail)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .help("\(prefix) \(shown.label)" + (shown.detail.map { " (\($0))" } ?? ""))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(prefix) \(shown.label)" + (shown.detail.map { ", \($0)" } ?? ""))
    }

    private var badgeLabel: some View {
        Label("\(prefix) \(shown.label)", systemImage: creator.origin.symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
