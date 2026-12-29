import SwiftUI
import VitalsCore

// See ChecklistPanelViews.swift: the Command Line Tools omit the State macro.
private typealias ViewState<Value> = SwiftUI.State<Value>

/// "I have time": what Alexander can do, from every list, in three areas below each other. A tick is saved in the
/// item's own list. An item has the whole width, because its text is what one reads here.
struct ChecklistBoardPane: View {
    /// The whole window's ground, and the cards a little lighter on it.
    static let paper = Color(.sRGB, white: 0x1E / 255, opacity: 1)
    static let card = Color(.sRGB, white: 0x26 / 255, opacity: 1)
    @ObservedObject var model: ChecklistPanelModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.board.entries.isEmpty {
                    title
                    BoardLilies().frame(maxWidth: 560).frame(maxWidth: .infinity)
                    Text("Nothing needs you right now.").font(.title3).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                } else {
                    // The lilies stand beside the title and the labels down to the first card, so they cost it no room.
                    let first = ChecklistColour.allCases.firstIndex { !model.board.entries($0).isEmpty } ?? 0
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 14) {
                            title
                            Spacer(minLength: 0)
                            ForEach(ChecklistColour.allCases.prefix(first + 1), id: \.self) { label($0) }
                        }
                        Spacer(minLength: 0)
                        BoardLilies().frame(height: 90 + 20 * CGFloat(first))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(ChecklistColour.allCases.enumerated()), id: \.element) { index, colour in
                        if index > first { label(colour) }
                        ForEach(model.board.entries(colour)) { ChecklistBoardCard(model: model, entry: $0) }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var title: some View {
        Text("I have time").font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    /// An empty area keeps its place and next to no room.
    private func label(_ colour: ChecklistColour) -> some View {
        ChecklistColourLabel(colour: colour, isEmpty: model.board.entries(colour).isEmpty).accessibilityAddTraits(.isHeader)
    }
}

/// A colour with its form and its words.
struct ChecklistColourLabel: View {
    let colour: ChecklistColour
    var isEmpty = false

    var body: some View {
        if isEmpty {
            Label("\(colour.title): nothing", systemImage: colour.symbol).font(.caption).foregroundStyle(.secondary)
        } else {
            Label(colour.title, systemImage: colour.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(colour.ground))
        }
    }
}

@MainActor
private extension ChecklistColour {
    var ground: Color {
        switch self {
        case .red: Color(nsColor: Palette.coral)
        case .yellow: Color(nsColor: Palette.amber)
        case .green: Color(nsColor: Palette.mint)
        }
    }
}

private struct ChecklistBoardCard: View {
    @ObservedObject var model: ChecklistPanelModel
    let entry: ChecklistBoard.Entry
    @ViewState private var step = 0
    @ViewState private var showsMore = false
    @ViewState private var reason = ""
    @FocusState private var focusesReason: Bool

    private var item: ChecklistItem { entry.item }
    private var list: WorkChecklist { entry.list }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Toggle(isOn: Binding(
                    get: { item.done },
                    set: { model.setFromBoard($0, item: item.id, in: list.id) }
                )) {
                    Text(model.raw ? item.text : entry.words.headline)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(entry.draft == nil ? .primary : .secondary)
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
                ChecklistRemoveButton(item: item) { model.remove(item: item, from: list) }
            }
            Group {
                if let draft = entry.draft {
                    Label("\(name(draft.by)) is on it until \(draft.until.formatted(date: .omitted, time: .shortened)): \(draft.doing)",
                          systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                }
                let good = [item.minutes.map { "About \($0) min" }, item.why].compactMap(\.self).joined(separator: " · ")
                if !good.isEmpty { Text(good) }
                if let waiting { Label(waiting, systemImage: "link") }
                if !model.raw {
                    if entry.words.steps.isEmpty { more } else { steps }
                }
                if !item.done { actions }
                if let notices = model.told[item.id], !notices.isEmpty { TickNoticeCaption(notices: notices, inset: 0) }
                source
            }
            .padding(.leading, 22)
        }
        .padding(12)
        .padding(.leading, 6)
        .background(ChecklistBoardPane.card)
        .overlay(alignment: .leading) {
            Rectangle().fill(entry.draft == nil ? entry.colour.ground : Color.gray).frame(width: 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
        .contextMenu {
            Button("Copy") { Clipboard.copy(item.text) }
            Button("Hand to agents") { model.assign(item: item.id, toHuman: false, in: list.id) }
            Divider()
            Button("Remove (move to Downloads)", role: .destructive) { model.remove(item: item, from: list) }
        }
    }

    private func name(_ actor: ChecklistActor) -> String {
        WorkChecklist.displayCreator(actor, peers: model.peers).label
    }

    /// What goes on once this is done.
    private var waiting: String? {
        guard entry.holdsUp > 0 else { return nil }
        let others = entry.holdsUp - entry.waiting.count
        return "Then we can go on with: " + entry.waiting.joined(separator: "; ") + (others > 0 ? "; and \(others) more after that" : "")
    }

    @ViewBuilder
    private var more: some View {
        if let rest = entry.words.rest {
            DisclosureGroup("More", isExpanded: $showsMore) {
                Text(rest).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("More about \(entry.words.headline)")
        }
    }

    /// One step at a time.
    @ViewBuilder
    private var steps: some View {
        let all = entry.words.steps
        // The text can get shorter while a later step is shown.
        let now = min(step, all.count - 1)
        if let rest = entry.words.rest { Text(rest).textSelection(.enabled) }
        VStack(alignment: .leading, spacing: 6) {
            Text("Step \(now + 1) of \(all.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(marked(all[now])).font(.system(size: 15)).textSelection(.enabled)
            HStack {
                Button("Back") { step = now - 1 }
                    .disabled(now == 0)
                    .accessibilityLabel("Previous step of \(entry.words.headline)")
                Button("Next") { step = now + 1 }
                    .disabled(now == all.count - 1)
                    .accessibilityLabel("Next step of \(entry.words.headline)")
            }
        }
    }

    /// The names of buttons that agents write as `**Name**` are bold.
    private func marked(_ text: String) -> AttributedString {
        ChecklistWords.pieces(text).reduce(into: AttributedString()) { whole, piece in
            var part = AttributedString(piece.text)
            if piece.isBold { part.inlinePresentationIntent = .stronglyEmphasized }
            whole += part
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 12) {
            // Not while the text is about to change.
            if entry.draft == nil, let help = ChecklistHelp(with: item, in: list), let getHelp = model.getHelp {
                Button("Do it with me") { getHelp(help) }
                    .help("Opens Message agents with an agent that goes through this with you. Nothing is sent yet.")
                    .accessibilityLabel("Do it with me: \(entry.words.headline)")
            }
            if model.handingBack != item.id {
                Button("Hand back") {
                    reason = ""
                    model.handingBack = item.id
                    focusesReason = true
                }
                .accessibilityLabel("Hand back \(entry.words.headline)")
            }
            Menu {
                ForEach(ChecklistColour.allCases, id: \.self) { colour in
                    Button { model.light(colour, item: item.id, in: list.id) } label: {
                        Label(colour.title, systemImage: colour.symbol)
                    }
                    .disabled(colour == entry.colour)
                }
            } label: {
                Label("How urgent: \(entry.colour.title)", systemImage: entry.colour.symbol)
            }
            .fixedSize()
            .accessibilityLabel("How urgent: \(entry.colour.title)")
        }
        if let light = item.light {
            Text("Urgency set by \(name(light.by))").font(.caption).foregroundStyle(.secondary)
        }
        if model.handingBack == item.id {
            HStack(spacing: 8) {
                TextField("What did not work?", text: $reason)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusesReason)
                    .onSubmit(handBack)
                    .accessibilityLabel("Reason for handing back, read by the agents")
                Button("Hand back", action: handBack)
                Button("Cancel") {
                    model.handingBack = nil
                    reason = ""
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func handBack() {
        model.handBack(item: item, in: list.id, reason: reason)
        model.handingBack = nil
        reason = ""
    }

    /// Small: which list it is from, and who wrote it when.
    private var source: some View {
        VStack(alignment: .leading, spacing: 2) {
            // A link button centres its second line.
            Button { model.selection = .list(list.id) } label: {
                Text(model.title(list)).font(.caption).underline().foregroundStyle(.secondary)
                    .lineLimit(model.raw ? nil : 1).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .help("Show this checklist")
            ItemHistoryCaption(item: item, peers: model.peers, inset: 0)
            if model.raw {
                Text("Item \(item.id)" + (item.blocks.map { " · blocks \($0.joined(separator: ", "))" } ?? ""))
                    .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}
