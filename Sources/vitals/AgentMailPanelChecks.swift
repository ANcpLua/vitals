import AppKit
import VitalsKernel

@MainActor
enum AgentMailPanelChecks {
    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("agent-mail-fixture")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        args = sys.argv[1:]
        root = pathlib.Path(__file__).parent
        if args == ["list", "--json"]:
            out = [dict(name=n, label=n.upper(), harness="claude", session=n, cwd="/work", live=n!="idle")
                   for n in ("first","second","idle","human")]
        elif args == ["--human", "read"]:
            out = [{"from":"first","text":"Verify this result","reply_id":"request"}]
        elif args[:2] in (["--human","all"],["--human","send"],["--human","reply"]):
            assert sys.stdin.read() == "Test body"
            with (root/"sends").open("a") as f: f.write(json.dumps(args)+"\n")
            if args[-1] == "@second" and not (root/"retry").exists():
                print("fixture recipient became unavailable",file=sys.stderr)
                sys.exit(1)
            peers = ["first","second"] if args[1]=="all" else ["first" if args[1]=="reply" else args[-1].lstrip("@")]
            out = {"acceptedByLocalInbox":peers}
            if args[1]=="reply": out["inReplyTo"]=args[-1]
        else:
            sys.exit(2)
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let model = AgentMailModel(client: AgentMailClient(executable: executable))
        let panel = AgentMailPanel(model: model)
        guard panel.canBecomeKey, panel.contentView != nil else { throw CommandError.failure("Mail panel cannot accept input.") }
        model.refreshRoster()
        try wait { !model.listing }
        guard model.working.map(\.name) == ["first", "second"] else { throw CommandError.failure("Unexpected selectable addresses.") }
        model.draft = "Test body"
        model.selection = ["first", "second"]
        model.requestReply = true
        model.send()
        try wait { !model.sending }
        guard model.selection == ["second"], model.draft == "Test body",
              model.delivery?.contains("@first") == true, model.delivery?.contains("unavailable") == true else {
            throw CommandError.failure("Partial delivery lost the draft or retained an already accepted recipient.")
        }
        try Data().write(to: directory.appendingPathComponent("retry"))
        model.send()
        try wait { !model.sending }
        model.toAll = true
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        model.readInbox()
        try wait { !model.reading }
        model.readInbox()
        try wait { !model.reading }
        guard model.inbox.count == 1 else { throw CommandError.failure("Tracked request duplicated on refresh.") }
        model.beginReply(model.inbox[0])
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        let lines = try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8)
            .split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        guard lines == [
            ["--human", "send", "--request-reply", "--", "@first"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "all", "--request-reply"],
            ["--human", "reply", "--", "request"]
        ], model.inbox[0].answered, model.replyingTo == nil, model.draft.isEmpty else {
            throw CommandError.failure("Unexpected send, broadcast or reply behavior.")
        }
        panel.close()
    }

    private static func wait(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(6)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03)) }
        if !done() { throw CommandError.failure("Mail panel fixture timed out.") }
    }
}
