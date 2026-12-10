import Foundation
import VitalsCore
import VitalsKernel

enum ChecklistCommand {
    private static let help = """
    Usage: vitals checklist COMMAND [OPTIONS]
      list
      create TITLE [--workspace PATH]
      show ID
      add ID TEXT [--for-human]
      edit ID ITEM TEXT
      remove ID ITEM
      assign ID ITEM human|agents
      waiting
      check ID ITEM
      uncheck ID ITEM
      finish ID
      reopen ID
      changes ID REVISION [--human]
      watch ID REVISION [--human]

    Commands print JSON. List returns summaries. Show includes the items and recent activity.
    Quote titles and item text containing spaces.
    A new checklist uses the current directory as its workspace by default.
    Supply --actor NAME on writes or set VITALS_CHECKLIST_ACTOR (default: cli).
    CLI writes always record human: false; only interactive edits in the Vitals app mark human: true.
    An item waits for the person when its text starts with "Human:" or it is added with
    --for-human; assign moves an existing item. Waiting lists every open item of that kind.
    Edit replaces an item's text and keeps its ID, its tick and whose it is; only an edit that
    adds or drops the "Human:" prefix moves the item with it. Remove takes an item off the list.
    Both are recorded in the list's activity with the text, and neither works on a finished
    list or on the lists Vitals keeps for agent mail.
    Changes start after REVISION. Watch waits for a matching edit or pruned history,
    prints one result, and exits. --human selects edits marked as human.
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
                try printJSON(store.summaries())
            case "create":
                let path = options.workspace ?? FileManager.default.currentDirectoryPath
                let workspace = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
                try printJSON(store.create(title: values[0], workspace: workspace, actor: options.actor))
            case "show":
                try printJSON(store.load(values[0]))
            case "add":
                try printJSON(store.add(values[1], to: values[0], forHuman: options.forHuman ? true : nil,
                                        actor: options.actor))
            case "edit":
                try printJSON(store.edit(item: values[1], text: values[2], in: values[0], actor: options.actor))
            case "remove":
                try printJSON(store.remove(item: values[1], in: values[0], actor: options.actor))
            case "assign":
                guard ["human", "agents"].contains(values[2]) else {
                    throw UsageError("Assign an item to human or agents.")
                }
                try printJSON(store.assign(item: values[1], toHuman: values[2] == "human", in: values[0],
                                           actor: options.actor))
            case "waiting":
                try printJSON(store.waiting())
            case "check", "uncheck":
                try printJSON(store.set(command == "check", item: values[1], in: values[0], actor: options.actor))
            case "finish":
                try printJSON(store.finish(values[0], actor: options.actor))
            case "reopen":
                try printJSON(store.reopen(values[0], actor: options.actor))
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

    private struct Options {
        var values: [String] = []
        var workspace: String?
        var humanOnly = false
        var forHuman = false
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
            case "edit", "assign": expected = 3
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
                case "--workspace" where command == "create":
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
