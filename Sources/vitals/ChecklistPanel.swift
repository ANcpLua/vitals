import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VitalsCore
import VitalsKernel

// The standalone Command Line Tools omit the macOS 27 SDK's State macro plugin.
// Naming the property wrapper explicitly keeps the panel buildable with those tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class ChecklistPanel: NSPanel {
    private let model: ChecklistPanelModel
    // The menu app remembers an open panel across its own restarts. Self-tests pass no defaults.
    private let defaults: UserDefaults?
    private static let openKey = "ChecklistPanelOpen"
    private static let selectionKey = "ChecklistPanelSelection"

    static func menuItem(target: AnyObject, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: "Progress checklists…", action: action, keyEquivalent: "")
        item.target = target
        item.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
        return item
    }

    static func selectionSelftest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChecklistStore(directory: directory)
        let model = ChecklistPanelModel(store: store)
        model.startObserving()
        defer { model.stopObserving() }

        func createAndObserve(_ title: String) throws -> String {
            let list = try store.create(title: title, workspace: "",
                                        actor: ChecklistActor(name: "Test agent", human: false))
            let deadline = Date(timeIntervalSinceNow: 10)
            while !model.lists.contains(where: { $0.id == list.id }), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: deadline)
            }
            guard model.lists.contains(where: { $0.id == list.id }) else {
                throw CommandError.failure(model.loadError ?? "The panel did not receive the new checklist.")
            }
            return list.id
        }

        model.didEditDraftTitle("")
        let first = try createAndObserve("First agent list")
        guard !model.creating, model.selection == first else {
            throw CommandError.failure("The empty panel did not select the first agent checklist.")
        }
        model.didEditDraftTitle("Human draft")
        let second = try createAndObserve("Another agent list")
        guard model.creating, model.selection == first else {
            throw CommandError.failure("An agent update interrupted the new checklist draft.")
        }
        try restartSelftest(store: store, selecting: second)
    }

    /// A restart of the menu app must bring back an open panel with its selection, and leave a closed one closed.
    private static func restartSelftest(store: ChecklistStore, selecting id: String) throws {
        let suite = "dev.ancplua.vitals.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw CommandError.failure("The self-test could not create its settings.")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }

        let before = ChecklistPanel(store: store, remembering: defaults)
        before.restoreIfLeftOpen()
        guard !before.isVisible else { throw CommandError.failure("A panel that was never opened appeared on start.") }
        before.open()
        settle()
        before.model.selection = id
        // The process ends here in a real restart: no close() runs.
        before.model.stopObserving()
        before.orderOut(nil)

        let after = ChecklistPanel(store: store, remembering: defaults)
        after.restoreIfLeftOpen()
        settle()
        guard after.isVisible, after.model.selection == id else {
            throw CommandError.failure("The panel that was open before the restart did not return with its checklist.")
        }
        after.close()

        let closed = ChecklistPanel(store: store, remembering: defaults)
        closed.restoreIfLeftOpen()
        guard !closed.isVisible else { throw CommandError.failure("A panel the human closed returned after a restart.") }
    }

    init(store: ChecklistStore = ChecklistStore(), remembering defaults: UserDefaults? = nil) {
        self.defaults = defaults
        model = ChecklistPanelModel(store: store)
        model.selection = defaults?.string(forKey: Self.selectionKey)
        model.selectionChanged = { [defaults] id in defaults?.set(id, forKey: Self.selectionKey) }
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 470),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "Progress checklists"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 560, height: 360)
        contentView = NSHostingView(rootView: ChecklistBrowser(model: model))
        center()
        // In the menu app the panel keeps its place and size across restarts.
        if defaults != nil { setFrameAutosaveName("ChecklistPanel") }
    }

    override var canBecomeKey: Bool { true }

    func open() {
        if !isVisible { model.startObserving() }
        defaults?.set(true, forKey: Self.openKey)
        makeKeyAndOrderFront(nil)
        // A status-menu selection can leave the other application active, and this panel
        // sits at the normal level. Raise it once above the other application's windows.
        orderFrontRegardless()
    }

    /// An update restarts Vitals, which closes every window. Show the panel again
    /// where it was, behind the application the human is working in.
    func restoreIfLeftOpen() {
        guard defaults?.bool(forKey: Self.openKey) == true, !isVisible else { return }
        model.startObserving()
        orderFront(nil)
    }

    override func close() {
        defaults?.set(false, forKey: Self.openKey)
        model.stopObserving()
        super.close()
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    // An accessory app has no Edit menu to forward these shortcuts to the field editor.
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

@MainActor
private final class ChecklistPanelModel: ObservableObject {
    @Published private(set) var lists: [WorkChecklist] = []
    @Published private(set) var loadError: String?
    @Published var editError: String?
    @Published var selection: String? {
        didSet { if selection != oldValue { selectionChanged?(selection) } }
    }
    var selectionChanged: ((String?) -> Void)?
    @Published var creating = false
    let store: ChecklistStore
    private var watcher: DispatchSourceFileSystemObject?

    init(store: ChecklistStore) {
        self.store = store
    }

    func didEditDraftTitle(_ title: String) {
        // AppKit also writes an empty string when it first focuses the field.
        if !title.isEmpty, !creating { creating = true }
    }

    func startObserving() {
        stopObserving()
        do {
            watcher = try store.observe(on: .main) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.watcher != nil else { return }
                    self.reload()
                }
            }
            reload()
        } catch {
            loadError = error.localizedDescription
        }
    }

    func stopObserving() {
        watcher?.cancel()
        watcher = nil
    }

    private func reload() {
        do {
            lists = try store.lists()
            if !lists.contains(where: { $0.id == selection }) {
                selection = lists.first?.id
            }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func save(_ operation: (ChecklistStore) throws -> WorkChecklist) -> WorkChecklist? {
        do {
            let result = try operation(store)
            if let index = lists.firstIndex(where: { $0.id == result.id }) {
                lists[index] = result
            } else {
                lists.insert(result, at: 0)
            }
            editError = nil
            return result
        } catch {
            editError = error.localizedDescription
            reload()
            return nil
        }
    }
}

private struct ChecklistBrowser: View {
    @ObservedObject var model: ChecklistPanelModel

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

                    List(selection: Binding(
                        get: { model.creating ? nil : model.selection },
                        set: { id in
                            if let id {
                                model.creating = false
                                model.selection = id
                            }
                        }
                    )) {
                        section("In progress", lists: model.lists.filter { $0.finishedAt == nil })
                        section("Finished", lists: model.lists.filter { $0.finishedAt != nil })
                    }
                    .listStyle(.sidebar)
                }
                .frame(minWidth: 150, idealWidth: 190, maxWidth: 290)
                Group {
                    if let list = model.lists.first(where: { $0.id == model.selection }),
                       !model.creating {
                        ChecklistDetail(model: model, list: list)
                            .id(list.id)
                    } else if model.loadError == nil || model.creating {
                        NewChecklistForm(model: model) { id in
                            if let id { model.selection = id }
                            model.creating = false
                        }
                    } else {
                        Spacer()
                    }
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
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

    @ViewBuilder
    private func section(_ heading: String, lists: [WorkChecklist]) -> some View {
        if !lists.isEmpty {
            Section(heading) {
                ForEach(lists, id: \.id) { list in
                    Text(list.title)
                        .lineLimit(2)
                        .help(list.title)
                        .tag(list.id)
                }
            }
        }
    }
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
                .help(list.title)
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
            List {
                Section("Items") {
                    if list.items.isEmpty {
                        Text("No items yet").foregroundStyle(.secondary)
                    }
                    ForEach(list.items, id: \.id) { item in
                        Toggle(item.text, isOn: Binding(
                            get: { item.done },
                            set: { done in model.save { try $0.set(done, item: item.id, in: list.id, actor: .user) } }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(list.finishedAt != nil)
                    }
                }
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

    private var activity: some View {
        ForEach(list.audit.reversed(), id: \.revision) { event in
            VStack(alignment: .leading, spacing: 3) {
                Label("\(event.actor.name) · \(event.action.capitalized)",
                      systemImage: event.actor.human ? "person" : "terminal")
                    .fontWeight(.medium)
                if let text = event.text { Text(text) }
                Text(event.date, format: .dateTime.year().month().day().hour().minute().second())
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
