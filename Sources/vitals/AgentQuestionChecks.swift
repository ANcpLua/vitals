import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
enum AgentQuestionChecks {
    private typealias Object = [String: Any]

    static func model(client: AgentMailClient, directory: URL, database: MailDatabase? = nil,
                      codex: URL? = nil, claudeHome: ClaudeHome? = nil) -> AgentMailModel {
        let questions = AgentQuestionsModel(client: client, storage: directory.appendingPathComponent("polls.json"),
                                           projects: directory.appendingPathComponent("projects"),
                                           sessions: directory.appendingPathComponent("sessions"))
        return AgentMailModel(client: client, database: database ?? MailDatabase(url: directory.appendingPathComponent("mail.sqlite")),
                              codex: codex ?? directory.appendingPathComponent("codex-fixture"),
                              claudeHome: claudeHome ?? ClaudeHome(root: directory.appendingPathComponent("claude")),
                              questions: questions)
    }

    private static func row(_ value: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: value) + Data([10])
    }

    private static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    private static func wait(_ detail: String, _ done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(8)
        while !done(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
        }
        if !done() { throw CommandError.failure("Questions: " + detail) }
    }

    static func run(directory: URL) throws {
        let helper = directory.appendingPathComponent("question-mail")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        root = pathlib.Path(__file__).parent
        args = sys.argv[1:]
        if args in (["list", "--json"], ["list", "--json", "--snapshot"]):
            result = [dict(name=n, label=n, cwd="/work", harness=h, session=n, live=n!="idle")
                      for n,h in [("source","claude"),("reader","codex"),("worker","claude"),("human","human"),("idle","claude")]]
        elif args[:4] == ["--human","send","--request-reply","--"]:
            name = args[4][1:]
            assert name in ("reader","worker") and "Storage?" in sys.stdin.read()
            with (root/"question-sends").open("a") as f: print(name,file=f)
            if name == "worker" and not (root/"available").exists(): sys.exit(1)
            result = {"acceptedByLocalInbox":[name],"requestID":"ticket-"+name}
        elif args == ["--human","read","--retain-replies"]:
            result = json.loads((root/"incoming.json").read_text())
        elif args == ["--human","all"]:
            body = sys.stdin.read()
            assert "Storage?" in body and "Discuss the tradeoff." in body and "private draft" not in body
            result = {"acceptedByLocalInbox":["source","reader","worker"]}
        else: sys.exit(2)
        print(json.dumps(result))
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let client = AgentMailClient(executable: helper)
        let mail = model(client: client, directory: directory)
        let folder = directory.appendingPathComponent("projects/-work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let claude = folder.appendingPathComponent("source.jsonl")
        let choice: Object = ["question": "Storage?", "header": "Format",
                              "options": [["label": "Small", "description": "Compact"], ["label": "Large"]]]
        let tool: Object = ["type": "tool_use", "id": "use", "name": "AskUserQuestion", "input": ["questions": [choice]]]
        let question = try row(["type": "assistant", "message": ["content": [tool]]])
        let answer = try row(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "use"]]]])
        try (question + answer + question).write(to: claude)
        try question.write(to: folder.appendingPathComponent("idle.jsonl"))
        mail.refreshRoster()
        try wait("startup snapshot") { mail.questions.pending.count == 1 }
        let q = mail.questions.pending[0]
        guard q.id.address == "source", q.options.first?.description == "Compact" else {
            throw CommandError.failure("Wrong roster address or option description.")
        }
        mail.questions.poll(q)
        try wait("partial delivery") { mail.questions.sending == nil }
        guard let partial = mail.questions.ballots[q.id], partial.poll.accepted.keys.sorted() == ["reader"],
              partial.failures["worker"] != nil else { throw CommandError.failure("Partial poll snapshot") }

        let inbox = directory.appendingPathComponent("incoming.json")
        try JSONSerialization.data(withJSONObject: [
            ["from": "worker", "text": "1", "in_reply_to": "ticket-reader"],
            ["from": "reader", "text": "ticket-reader 1"],
            ["from": "reader", "text": "Small or Large", "in_reply_to": "ticket-reader"]
        ]).write(to: inbox)
        mail.readInbox()
        try wait("ambiguous replies") { !mail.reading }
        guard mail.questions.ballots[q.id]?.poll.count(for: 0) == 0 else { throw CommandError.failure("Uncorrelated vote counted") }

        try Data().write(to: directory.appendingPathComponent("available"))
        mail.questions.poll(q)
        try wait("retry") { mail.questions.sending == nil }
        let sends = try String(contentsOf: directory.appendingPathComponent("question-sends"), encoding: .utf8)
        guard sends == "reader\nworker\nworker\n" else { throw CommandError.failure("Unexpected ballot recipients.") }
        try JSONSerialization.data(withJSONObject: [
            ["from": "reader", "text": "2", "in_reply_to": "ticket-reader"],
            ["from": "reader", "text": "Small", "in_reply_to": "ticket-reader"]
        ]).write(to: inbox)
        mail.readInbox()
        try wait("vote read") { !mail.reading }
        let reopened = model(client: client, directory: directory)
        reopened.refreshRoster()
        try wait("restore") { reopened.questions.pending == [q] }
        guard let restored = reopened.questions.ballots[q.id]?.poll, restored.accepted.count == 2,
              restored.count(for: 0) == 0, restored.count(for: 1) == 1 else { throw CommandError.failure("Vote persistence") }
        reopened.mode = .instruction
        reopened.draft = "private draft"
        reopened.chat(about: q)
        reopened.discussionDraft = "Discuss the tradeoff."
        reopened.sendDiscussion()
        try wait("chat broadcast") { !reopened.sending }
        guard reopened.discussionDelivery?.contains("@source") == true, reopened.draft == "private draft", reopened.mode == .instruction else { throw CommandError.failure("Chat omitted asker.") }
        try answer.write(to: claude, options: .atomic)
        try wait("rotated and resolved") { reopened.questions.pending.isEmpty }
        reopened.questions.onReply(AgentMailMessage(from: "worker", text: "Small", inReplyTo: "ticket-worker"))
        guard reopened.questions.ballots[q.id]?.poll.count(for: 0) == 0 else { throw CommandError.failure("Late vote") }
        try codex(directory: directory, model: reopened)
    }

    private static func codex(directory: URL, model: AgentMailModel) throws {
        let day = directory.appendingPathComponent("sessions/2026/01/02")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("rollout-2026-01-02T12-00-00-reader.jsonl")
        let args: [Object] = [["title": "First?", "options": ["A", "B"]], ["title": "Notes?"],
                              ["title": "Last?", "options": ["C", "D"]]]
        func item(_ payload: Object) throws -> Data { try row(["type": "response_item", "payload": payload]) }
        func message(_ text: String) throws -> Data {
            try item(["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]])
        }
        let call = try item(["type": "function_call", "name": "functions.request_user_input_async", "call_id": "call_A",
                             "arguments": json(["questions": args])])
        let ack = try item(["type": "function_call_output", "call_id": "call_A", "output": "{\"accepted\":true}"])
        try (call + ack).write(to: file)
        try wait("new Codex directory and async ACK") { model.questions.pending.map(\.id.index) == [0, 2] }
        let stream = try FileHandle(forWritingTo: file)
        defer { try? stream.close() }
        try stream.seekToEnd()
        let key = try json(["request_user_input_async", "call_A", 0] as [Any])
        let array = try json([["questionItemId": key, "question": "First?", "answer": "B"]])
        let reply = try message("<send_user_message_question_reply>" + array + "</send_user_message_question_reply>")
        try stream.write(contentsOf: message("Unrelated chat") + reply.prefix(12))
        try stream.write(contentsOf: reply.dropFirst(12))
        try wait("one sibling remains") { model.questions.pending.map(\.id.index) == [2] }

        let sync = try item(["type": "function_call", "name": "request_user_input", "call_id": "sync",
                             "arguments": json(["questions": [["question": "Sync?", "options": [["label": "OK"]]]]])])
        try stream.write(contentsOf: sync)
        try wait("sync call") { model.questions.pending.count == 2 }
        try stream.write(contentsOf: item(["type": "function_call_output", "call_id": "sync", "output": "{}"]))
        try wait("sync result scoped to call") { model.questions.pending.map(\.id.call) == ["call_A"] }
        try stream.write(contentsOf: row(["type": "event_msg", "payload": ["type": "turn_aborted"]]))
        try wait("turn cleanup") { model.questions.pending.isEmpty }
        try stream.write(contentsOf: call)
        try wait("roster update fixture") { model.questions.pending.count == 2 }
        model.questions.update(peers: model.peers.filter { $0.name != "reader" })
        guard model.questions.pending.isEmpty else { throw CommandError.failure("Questions outlived their roster session.") }
    }
}
