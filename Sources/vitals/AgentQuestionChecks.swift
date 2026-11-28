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
        import json, pathlib, sys, uuid
        root = pathlib.Path(__file__).parent
        args = sys.argv[1:]
        if args in (["list", "--json"], ["list", "--json", "--snapshot"]):
            result = [dict(name=n, label=n, cwd="/work", harness=h, session=n, live=n!="idle")
                      for n,h in [("source","claude"),("reader","codex"),("worker","claude"),("human","human"),("idle","claude")]]
            if (root/"idle-asker").exists(): result[0]["live"] = False
            if (root/"expired-asker").exists(): result = [row for row in result if row["name"] != "source"]
        elif args[:2] == ["--human","send"]:
            assert "--request-reply" in args and args[-2] == "--"
            name = args[-1][1:]
            key = uuid.UUID(args[args.index("--delivery-key") + 1])
            assert name in ("reader","worker") and "Storage?" in sys.stdin.read()
            # Check the durable client ballot before accepting the delivery.
            ballot, = json.loads((root/"polls.json").read_text())
            assert key == uuid.UUID(ballot["deliveryKeys"][name])
            with (root/"question-sends").open("a") as f: print(name,file=f)
            ledger = root/"server.json"
            deliveries = json.loads(ledger.read_text()) if ledger.exists() else {}
            if str(key) not in deliveries:
                deliveries[str(key)] = name
                ledger.write_text(json.dumps(deliveries))
            assert deliveries[str(key)] == name
            if name == "worker" and not (root/"available").exists(): sys.exit(1)
            result = {"acceptedByLocalInbox":[name],"requestID":"ticket-"+name}
        elif args in (["--human","read","--retain-replies"], ["--human","read","--replies-only"]):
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
        guard let ambiguous = mail.questions.ballots[q.id]?.poll, ambiguous.count(for: 0) == 0,
              ambiguous.accepted["reader"]?.uncountedReply == "Small or Large" else {
            throw CommandError.failure("Ambiguous reply was counted or hidden.")
        }

        try Data().write(to: directory.appendingPathComponent("available"))
        try Data().write(to: directory.appendingPathComponent("idle-asker"))
        let retry = model(client: client, directory: directory)
        retry.refreshRoster()
        try wait("restore delivery keys") { retry.questions.pending == [q] }
        retry.questions.onReply(AgentMailMessage(from: "worker", text: "I prefer option 1", inReplyTo: "ticket-worker"))
        retry.questions.poll(q)
        try wait("retry") { retry.questions.sending == nil }
        let ledger = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: directory.appendingPathComponent("server.json")))
        guard ledger.values.sorted() == ["reader", "worker"], retry.questions.ballots[q.id]?.poll.count(for: 0) == 1 else {
            throw CommandError.failure("Lost receipt duplicated delivery or lost its early correlated reply.")
        }

        let sends = try String(contentsOf: directory.appendingPathComponent("question-sends"), encoding: .utf8)
        guard sends == "reader\nworker\nworker\n" else { throw CommandError.failure("Unexpected ballot recipients.") }
        try JSONSerialization.data(withJSONObject: [
            ["from": "reader", "text": "Option 2", "in_reply_to": "ticket-reader"],
            ["from": "reader", "text": "Small", "in_reply_to": "ticket-reader"]
        ]).write(to: inbox)
        // Force the atomic save to fail after the inbox read. Restore only
        // the pre-vote bytes, then simulate relaunch and retained reply replay.
        let storage = directory.appendingPathComponent("polls.json")
        let beforeRead = try Data(contentsOf: storage)
        try FileManager.default.removeItem(at: storage)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: false)
        try Data().write(to: storage.appendingPathComponent("block-replacement"))
        retry.readInbox()
        try wait("vote read") { !retry.reading }
        guard retry.questions.storageError != nil else { throw CommandError.failure("Vote save failure was hidden.") }
        try FileManager.default.removeItem(at: storage)
        // Older ballots and delivery rows must decode without the added fields.
        guard var legacy = try JSONSerialization.jsonObject(with: beforeRead) as? [Object], legacy.count == 1 else {
            throw CommandError.failure("Missing stored poll fixture.")
        }
        legacy[0].removeValue(forKey: "deliveryKeys")
        legacy[0].removeValue(forKey: "askerCwd")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        guard var migrated = try JSONDecoder().decode([AgentQuestionsModel.Ballot].self, from: legacyData).first else {
            throw CommandError.failure("Legacy ballot could not be read.")
        }
        let keys = migrated.prepareDeliveries()
        guard Set(keys.values).count == 2, keys == migrated.prepareDeliveries() else {
            throw CommandError.failure("Legacy ballot has unstable delivery keys.")
        }
        try legacyData.write(to: storage)
        let reopened = model(client: client, directory: directory)
        reopened.readInbox()
        try wait("retained replies before snapshot") { !reopened.reading }
        reopened.refreshRoster()
        try wait("restore and count retained Blue-equivalent vote with idle asker") {
            reopened.questions.pending == [q] && reopened.questions.ballots[q.id]?.poll.count(for: 1) == 1
        }
        guard reopened.questions.availability(of: q) == .idle, reopened.questions.remaining(for: q).isEmpty,
              let idleBallot = reopened.questions.ballots[q.id] else { throw CommandError.failure("Idle asker state") }
        let status = try PollStatusCommand.status(for: "ticket-reader", ballots: [idleBallot], roster: reopened.peers,
            projects: directory.appendingPathComponent("projects"), sessions: directory.appendingPathComponent("sessions"))
        guard status.asker == .idle, status.accepted == 2, status.options.map(\.votes) == [1, 1],
              status.transcriptPath == claude.path, status.question.id.call == "use" else {
            throw CommandError.failure("Idle poll status or handoff context")
        }
        reopened.readInbox()
        try wait("replayed duplicate") { !reopened.reading }
        guard let restored = reopened.questions.ballots[q.id]?.poll, restored.accepted.count == 2,
              restored.count(for: 0) == 1, restored.count(for: 1) == 1,
              restored.accepted["reader"]?.uncountedReply == nil else { throw CommandError.failure("Vote persistence") }
        try voteForms(q)
        try Data().write(to: directory.appendingPathComponent("expired-asker"))
        let expired = model(client: client, directory: directory)
        expired.refreshRoster()
        try wait("saved asker after registration expiry") { expired.questions.pending == [q] }
        guard expired.questions.availability(of: q) == .unknown else { throw CommandError.failure("Expired roster state") }
        func recoveredReaderVote() throws -> Int? {
            try legacyData.write(to: storage, options: .atomic)
            let recovery = model(client: client, directory: directory)
            var done = false
            Task { await recovery.questions.recoverSavedVotes(); done = true }
            try wait("startup recovery without a menu") { done }
            let saved = try JSONDecoder().decode([AgentQuestionsModel.Ballot].self, from: Data(contentsOf: storage))
            return saved.first?.poll.accepted["reader"]?.vote
        }
        guard try recoveredReaderVote() == 1 else { throw CommandError.failure("Legacy startup recovery after roster expiry") }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("idle-asker"))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("expired-asker"))
        reopened.refreshRoster()
        try wait("asker working again") { reopened.working.contains { $0.name == "source" } }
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
        guard reopened.questions.ballots[q.id]?.poll.count(for: 0) == 1 else { throw CommandError.failure("Late vote") }
        guard try recoveredReaderVote() == nil else { throw CommandError.failure("Counted a retained reply after explicit resolution") }
        try codex(directory: directory, model: reopened)
    }

    private static func voteForms(_ question: AgentQuestion) throws {
        let receipt = try JSONDecoder().decode(AgentMailReceipt.self, from: Data(#"{"acceptedByLocalInbox":["reader"],"requestID":"id"}"#.utf8))
        for (text, expected) in [("Option 1", 0), ("I prefer option 1", 0), ("lArGe", 1),
                                 ("Option 1 or option 2", nil), ("Small or Large", nil), ("Unsure", nil)] as [(String, Int?)] {
            var poll = QuestionPoll(question: question)
            poll.record(target: "reader", receipt: receipt)
            let reply = AgentMailMessage(from: "reader", text: text, inReplyTo: "id")
            guard poll.ingest(reply), !poll.ingest(reply), let result = poll.accepted["reader"],
                  result.vote == expected, result.uncountedReply == (expected == nil ? text : nil) else {
                throw CommandError.failure("Unexpected vote classification: " + text)
            }
        }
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
        guard let peer = model.peers.first(where: { $0.name == "reader" }) else {
            throw CommandError.failure("Missing Codex fixture peer.")
        }
        // Replay through a separate cursor to distinguish a parsing failure
        // from a missing filesystem notification. Keep the writer open.
        var cursor = QuestionFileReader(peer: peer)
        try cursor.update(file)
        let stream = try FileHandle(forWritingTo: file)
        defer { try? stream.close() }
        try stream.seekToEnd()
        let key = try json(["request_user_input_async", "call_A", 0] as [Any])
        let array = try json([["questionItemId": key, "question": "First?", "answer": "B"]])
        let reply = try message("<send_user_message_question_reply>" + array + "</send_user_message_question_reply>")
        try stream.write(contentsOf: message("Unrelated chat") + reply.prefix(12))
        try cursor.update(file)
        guard cursor.pending.map(\.id.index) == [0, 2] else {
            throw CommandError.failure("Unrelated chat or incomplete reply changed pending questions.")
        }
        try stream.write(contentsOf: reply.dropFirst(12))
        try cursor.update(file)
        guard cursor.pending.map(\.id.index) == [2] else {
            throw CommandError.failure("Cursor failed to apply the correlated async reply.")
        }
        try wait("one sibling remains") { model.questions.pending.map(\.id.index) == [2] }

        let sync = try item(["type": "function_call", "name": "request_user_input", "call_id": "sync",
                             "arguments": json(["questions": [["question": "Sync?", "options": [["label": "OK"]]]]])])
        try stream.write(contentsOf: sync)
        try wait("sync call") { model.questions.pending.count == 2 }
        try stream.write(contentsOf: item(["type": "function_call_output", "call_id": "sync", "output": "{}"]))
        try wait("sync result scoped to call") { model.questions.pending.map(\.id.call) == ["call_A"] }
        try stream.write(contentsOf: row(["type": "event_msg", "payload": ["type": "turn_aborted"]]))
        try wait("turn cleanup") { model.questions.pending.isEmpty }
        try sync.write(to: file, options: .atomic)
        try wait("replacement snapshot") { model.questions.pending.map(\.id.call) == ["sync"] }
        let replacement = try FileHandle(forWritingTo: file)
        defer { try? replacement.close() }
        try replacement.seekToEnd()
        try stream.write(contentsOf: call) // Old, unlinked inode.
        try replacement.write(contentsOf: call + reply)
        try wait("open replacement writer") {
            model.questions.pending.map(\.id.index) == [2, 0]
                && model.questions.pending.map(\.id.call) == ["call_A", "sync"]
        }
        model.questions.update(peers: model.peers.filter { $0.name != "reader" })
        guard model.questions.pending.isEmpty else { throw CommandError.failure("Questions outlived their roster session.") }
    }
}
