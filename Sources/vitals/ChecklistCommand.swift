import Foundation
import VitalsCore
import VitalsKernel

enum ChecklistCommand {
    private static let help = """
    Usage: vitals checklist COMMAND [OPTIONS]
      list [--all] [--workspace PATH]
      create TITLE [--workspace PATH] [--actor NAME] [--full]
      show ID [--audit]
      add ID TEXT [--for-human] [--actor NAME] [--full]
      edit ID ITEM TEXT [--actor NAME] [--full]
      remove ID ITEM [--actor NAME] [--full]
      assign ID ITEM human|agents [--actor NAME] [--full]
      waiting
      check ID ITEM [--actor NAME] [--full]
      uncheck ID ITEM [--actor NAME] [--full]
      finish ID [--actor NAME] [--full]
      reopen ID [--actor NAME] [--full]
      move ID before|after OTHER
      move ID to PROJECT|none
      changes ID REVISION [--human]
      watch ID REVISION [--human]

    Commands print JSON. List returns a top-level array of open summaries by default (id, title,
    workspace, revision, finishedAt, counts, group, the project it stands with in the window,
    left out where none is clear, and place, its place there from 1, left out for a list that is all
    ticked or finished; --all includes finished lists; --workspace filters to one path). Show prints the checklist object and its items[] (id, text, done, forHuman) without
    activity history. --audit includes recent activity and says on each item when it was added, by
    whom, and when its text, its tick or whose it is last changed (addedAt, addedBy, changedAt,
    each left out where unknown), and what it said before it was reworded (wordings[] with number,
    text, date and actor, the current text last; empty while the item says what it was added with,
    left out where unknown). Changes and watch return an object with revision, historyPruned,
    and events[]. Write commands print a compact receipt (id, revision, and
    itemID/done/forHuman/finishedAt where applicable; --full prints the complete checklist
    including audit).
    Move arranges the blocks in the window, which is Alexander's own order, so move one only when
    they want it. A list belongs to the project of the stack it is moved to. It prints id, group and place.
    Quote titles and item text containing spaces.
    A new checklist uses the current directory as its workspace by default.
    Supply --actor NAME on writes or set VITALS_CHECKLIST_ACTOR (default: cli).
    CLI writes always record human: false and no platform. Human: true marks an edit in the Vitals
    app, and with "via" the write of a web chat on that platform.
    An item waits for the person when its text starts with "Human:" or it is added with
    --for-human; assign moves an existing item. Waiting lists every open item of that kind.
    Edit replaces an item's text and keeps its ID, its tick and whose it is; only an edit that
    adds or drops the "Human:" prefix moves the item with it. Remove takes an item off the list.
    Both are recorded in the list's activity with the text, and neither works on a finished
    list or on the lists Vitals keeps for agent mail.
    An item the person removes in the Vitals window moves to their folder with every wording it
    kept (its first and its newest 31), and its events in the activity then carry no text.
    Changes start after REVISION. Watch waits for a matching edit or pruned history,
    prints one result, and exits. --human selects edits marked as human, a web chat's included.
    """

    private struct UsageError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func run(_ args: [String]) -> Int32 {
        guard let command = args.first else {
            Printer.err(help)
            return 2
        }
        if args.count == 1 && ["help", "-h", "--help"].contains(command) {
            Printer.out(help)
            return 0
        }
        do {
            let options = try Options(command: command, arguments: args.dropFirst())
            let values = options.values
            let store = ChecklistStore()
            switch command {
            case "list":
                let workspace = options.workspace.map(Self.standardizedWorkspace)
                let summaries = try placed(store.summaries(), blocks: store.blocks())
                try printJSON(ChecklistSummary.filter(summaries, includeFinished: options.includeAll, workspace: workspace))
            case "create":
                let workspace = Self.standardizedWorkspace(options.workspace ?? FileManager.default.currentDirectoryPath)
                let created = try store.create(title: values[0], workspace: workspace, actor: options.actor)
                try printWrite(created, full: options.fullOutput) { .created(created) }
            case "show":
                let list = try store.load(values[0])
                if options.includeAudit {
                    try printJSON(list)
                } else {
                    try printJSON(ChecklistView(list))
                }
            case "add":
                let updated = try store.add(values[1], to: values[0], forHuman: options.forHuman ? true : nil,
                                            actor: options.actor)
                try printWrite(updated, full: options.fullOutput) {
                    guard let item = updated.items.last else { return .list(updated) }
                    return .item(item, in: updated)
                }
            case "edit":
                let updated = try store.edit(item: values[1], text: values[2], in: values[0], actor: options.actor)
                try printItemWrite(updated, itemID: values[1], full: options.fullOutput)
            case "remove":
                let updated = try store.remove(item: values[1], in: values[0], actor: options.actor)
                try printWrite(updated, full: options.fullOutput) { .removed(itemID: values[1], in: updated) }
            case "assign":
                guard ["human", "agents"].contains(values[2]) else {
                    throw UsageError("Assign an item to human or agents.")
                }
                let updated = try store.assign(item: values[1], toHuman: values[2] == "human", in: values[0],
                                               actor: options.actor)
                try printItemWrite(updated, itemID: values[1], full: options.fullOutput)
            case "waiting":
                try printJSON(store.waiting())
            case "check", "uncheck":
                let updated = try store.set(command == "check", item: values[1], in: values[0], actor: options.actor)
                try printItemWrite(updated, itemID: values[1], full: options.fullOutput)
            case "finish":
                let updated = try store.finish(values[0], actor: options.actor)
                try printWrite(updated, full: options.fullOutput) { .list(updated) }
            case "reopen":
                let updated = try store.reopen(values[0], actor: options.actor)
                try printWrite(updated, full: options.fullOutput) { .list(updated) }
            case "move":
                try move(values, in: store)
            case "changes", "watch":
                guard let revision = Int(values[1]), revision >= 0 else {
                    throw UsageError("REVISION must be a nonnegative integer.")
                }
                if command == "watch" {
                    try watch(store: store, id: values[0], revision: revision, humanOnly: options.humanOnly)
                } else {
                    try printJSON(store.load(values[0]).changes(since: revision, humanOnly: options.humanOnly))
                }
            default:
                throw UsageError("Unknown command \(command).")
            }
            return 0
        } catch let error as UsageError {
            Printer.err("vitals checklist: \(error.message)\n\(help)")
            return 2
        } catch {
            Printer.err("vitals checklist: \(error.localizedDescription)")
            return 1
        }
    }

    /// The lists with the project and the place that the window shows.
    private static func placed(_ lists: [ChecklistSummary], blocks: ChecklistBlocks) -> [ChecklistSummary] {
        let layout = ChecklistLayout(lists, blocks: blocks)
        let places = Dictionary(uniqueKeysWithValues: layout.lists.enumerated().map { ($1, $0 + 1) })
        return lists.map { list in
            var list = list
            list.group = layout.groups[list.id]?.name
            list.place = places[list.id]
            return list
        }
    }

    private struct MoveReceipt: Encodable {
        let id: String
        let group: String?
        let place: Int?
    }

    private static func move(_ values: [String], in store: ChecklistStore) throws {
        let lists = try store.summaries()
        let layout = try ChecklistLayout(lists, blocks: store.blocks())
        func shown(_ id: String) throws -> String {
            let id = id.lowercased()
            guard layout.lists.contains(id) else {
                throw UsageError("\(id) is no open list with something left to do.")
            }
            return id
        }
        let id = try shown(values[0])
        let blocks: ChecklistBlocks?
        switch values[1] {
        case "before", "after": blocks = try layout.moving(id, before: values[1] == "before", shown(values[2]))
        case "to":
            let project = values[2] == "none" ? "" : values[2]
            guard project.isEmpty || layout.projects.contains(project) else {
                throw UsageError("No stack is named \(project). There are: \(layout.projects.joined(separator: ", ")).")
            }
            blocks = layout.moving(id, toProject: project)
        default: throw UsageError("Move a list before or after another one, or to a project.")
        }
        if let blocks { try store.save(blocks) }
        guard let list = try placed(lists, blocks: store.blocks()).first(where: { $0.id == id }) else { return }
        try printJSON(MoveReceipt(id: id, group: list.group, place: list.place))
    }

    private static func standardizedWorkspace(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    private static func printWrite(
        _ list: WorkChecklist,
        full: Bool,
        receipt: () -> ChecklistReceipt
    ) throws {
        if full {
            try printJSON(list)
        } else {
            try printJSON(receipt())
        }
    }

    private static func printItemWrite(_ list: WorkChecklist, itemID: String, full: Bool) throws {
        try printWrite(list, full: full) {
            guard let item = list.items.first(where: { $0.id == itemID }) else { return .list(list) }
            return .item(item, in: list)
        }
    }

    private struct Options {
        var values: [String] = []
        var workspace: String?
        var humanOnly = false
        var forHuman = false
        var includeAll = false
        var includeAudit = false
        var fullOutput = false
        var actorName: String?

        var actor: ChecklistActor {
            let environment = ProcessInfo.processInfo.environment
            return ChecklistActor(name: actorName ?? environment["VITALS_CHECKLIST_ACTOR"] ?? "cli",
                                  human: false)
        }

        init(command: String, arguments: ArraySlice<String>) throws {
            let writes = ["create", "add", "edit", "remove", "assign", "check", "uncheck", "finish", "reopen"]
            let expected: Int
            switch command {
            case "list", "waiting": expected = 0
            case "create", "show", "finish", "reopen": expected = 1
            case "add", "remove", "check", "uncheck", "changes", "watch": expected = 2
            case "edit", "assign", "move": expected = 3
            default: throw UsageError("Unknown command \(command).")
            }
            var iterator = arguments.makeIterator()
            while let value = iterator.next() {
                switch value {
                case "--":
                    while let literal = iterator.next() { values.append(literal) }
                case "--human" where ["changes", "watch"].contains(command):
                    humanOnly = true
                case "--for-human" where command == "add":
                    forHuman = true
                case "--all" where command == "list":
                    includeAll = true
                case "--audit" where command == "show":
                    includeAudit = true
                case "--full" where writes.contains(command):
                    fullOutput = true
                case "--workspace" where ["create", "list"].contains(command):
                    workspace = try Self.optionValue(value, iterator: &iterator)
                case "--actor" where writes.contains(command):
                    actorName = try Self.optionValue(value, iterator: &iterator)
                case let flag where flag.hasPrefix("--"):
                    throw UsageError("Unknown option \(flag) for \(command).")
                default:
                    values.append(value)
                }
            }
            guard values.count == expected else {
                throw UsageError("Expected \(expected) positional argument(s) for \(command).")
            }
        }

        private static func optionValue(_ flag: String, iterator: inout ArraySlice<String>.Iterator) throws -> String {
            guard let value = iterator.next(), !value.hasPrefix("--"),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw UsageError("Supply a value for \(flag).")
            }
            return value
        }
    }

    private static func watch(store: ChecklistStore, id: String, revision: Int, humanOnly: Bool) throws {
        let wake = DispatchSemaphore(value: 0)
        let source = try store.observe(on: DispatchQueue(label: "dev.ancplua.vitals.checklist.watch")) {
            wake.signal()
        }
        defer { source.cancel() }
        // Subscribe before reading so a write between the snapshot and wait wakes us.
        // The process retains normal SIGINT and SIGTERM handling while blocked.
        while true {
            let changes = try store.load(id).changes(since: revision, humanOnly: humanOnly)
            if changes.historyPruned || !changes.events.isEmpty {
                try printJSON(changes)
                return
            }
            wake.wait()
        }
    }

    private static func printJSON<Value: Encodable>(_ value: Value) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(value)
        data.append(0x0A)
        try FileHandle.standardOutput.write(contentsOf: data)
    }
}
