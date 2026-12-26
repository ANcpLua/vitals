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
            HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        model.creating = true
                    } label: {
                        Label("New checklist", systemImage: "plus")
                    }
                    .keyboardShortcut("n")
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
                            Section("For you") {
                                Label("Waiting for you", systemImage: "person")
                                    .badge(model.waitingCount)
                                    .help("Open items that wait for you, collected from every checklist.")
                                    .tag(ChecklistSelection.forYou)
                            }
                        }
                        section("In progress", lists: model.lists.filter { $0.finishedAt == nil && !$0.allTicked })
                        // Nothing is left to do in these, and nobody has pressed Finish.
                        section("All ticked", lists: model.lists.filter(\.allTicked))
                        section("Finished", lists: model.lists.filter { $0.finishedAt != nil })
                    }
                    .listStyle(.sidebar)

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
                .frame(minWidth: 150, idealWidth: 190, maxWidth: 290)

                // One view of its own for the split view, which otherwise keeps something of every pane that was
                // replaced here: each switch between two lists made the next one 1 ms slower (2026-12-26).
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
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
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

    private func spoken(_ list: WorkChecklist, creator: String?, project: String?, done: Int) -> String {
        var words = list.title
        if let creator { words += ", created by \(creator)" }
        if let project { words += ", project \(project)" }
        if !list.items.isEmpty { words += ", \(done) of \(list.items.count) ticked" }
        return words
    }

    @ViewBuilder
    private func section(_ heading: String, lists: [WorkChecklist]) -> some View {
        if !lists.isEmpty {
            Section(heading) {
                ForEach(lists, id: \.id) { list in
                    let shown = list.creator.map { WorkChecklist.displayCreator($0, peers: model.peers) }
                    let group = model.groups[list.id]
                    let done = list.items.lazy.filter(\.done).count
                    VStack(alignment: .leading, spacing: 2) {
                        Text(list.title)
                            .lineLimit(2)
                        if group != nil || !list.items.isEmpty {
                            HStack(spacing: 5) {
                                if let group { ChecklistGroupTag(group: group) }
                                if !list.items.isEmpty {
                                    if done == list.items.count {
                                        Image(systemName: "checkmark.circle.fill").font(.caption2)
                                    }
                                    Text("\(done)/\(list.items.count)")
                                        .font(.caption2.monospacedDigit())
                                        .fixedSize()
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                        if let shown {
                            HStack(spacing: 4) {
                                if shown.isLive {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 5, height: 5)
                                }
                                Text(shown.label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .help(shown.map { "\(list.title)\nCreated by \($0.label)" + ($0.detail.map { " (\($0))" } ?? "") } ?? list.title)
                    .accessibilityLabel(spoken(list, creator: shown?.label, project: group?.name, done: done))
                    .tag(ChecklistSelection.list(list.id))
                }
            }
        }
    }
}

/// The project of a list, in the project's colour. The word says it, and the colour lets the eye find the others.
private struct ChecklistGroupTag: View {
    let group: ChecklistGroups.Group

    var body: some View {
        Text(group.name)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Self.colours[group.shade % Self.colours.count]))
            // On the blue of a selected row the edge keeps a blue tag apart.
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.5))
    }

    /// Dark enough for white words in either appearance, and colours of their own, because a system colour turns
    /// lighter with Increase Contrast.
    private static let colours: [Color] = [
        (0x1D, 0x5F, 0xBF), (0x1B, 0x74, 0x3A), (0x7A, 0x3D, 0xB8), (0xA3, 0x45, 0x00),
        (0xB0, 0x24, 0x6A), (0x0B, 0x6B, 0x7D), (0x74, 0x4E, 0x2C), (0x5A, 0x62, 0x10),
    ].map { Color(.sRGB, red: Double($0.0) / 255, green: Double($0.1) / 255, blue: Double($0.2) / 255) }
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
