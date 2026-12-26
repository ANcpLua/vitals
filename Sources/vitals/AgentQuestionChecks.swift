import Foundation
import os
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
enum AgentQuestionChecks {
    private typealias Object = [String: Any]

    static func model(client: AgentMailClient, directory: URL, database: MailDatabase? = nil,
                      drafts: ComposeDraftStore? = nil,
                      sign: @escaping AgentMailModel.Sign = { _, _ in throw HumanKeyError.cancelled }) -> AgentMailModel {
        let questions = AgentQuestionsModel(client: client, storage: directory.appendingPathComponent("polls.json"),
                                           projects: directory.appendingPathComponent("projects"))
        return AgentMailModel(client: client, database: database ?? MailDatabase(url: directory.appendingPathComponent("mail.sqlite")),
                              questions: questions, rosterPause: ScanPace.burst, drafts: drafts, sign: sign)
    }

    private static func row(_ value: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: value) + Data([10])
    }

    private static func wait(_ detail: String, _ done: () -> Bool) throws {
        // Only for a hang, with room for a Mac on which many other tasks wait.
        let deadline = Date().addingTimeInterval(40)
        while !done(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
        }
        if !done() { throw CommandError.failure("Questions: " + detail) }
    }

    /// What a transcript costs to read: its end once, then only what was added, whatever the peer does.
    static func checkReading(in directory: URL) throws {
        let projects = directory.appendingPathComponent("reading-projects", isDirectory: true)
        func peer(live: Bool) -> AgentMailPeer {
            AgentMailPeer(name: "claude-reading", label: "Reading", harness: "claude", session: "reading", live: live, cwd: "/example/reading")
        }
        let folder = projects.appendingPathComponent(ClaudeTranscripts.slug("/example/reading"), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("reading.jsonl")
        let filler = try row(["type": "assistant", "message": ["content": [["type": "text", "text": String(repeating: "x", count: 100_000)]]]])
        var long = Data()
        while long.count < Int(QuestionFileReader.firstReading) * 2 { long += filler }
        let question = try row(["type": "assistant", "sessionId": "reading", "message": ["content": [
            ["type": "tool_use", "name": "AskUserQuestion", "id": "ask",
             "input": ["questions": [["question": "Which one?", "options": [["label": "A"], ["label": "B"]]]]]]]]])
        try (long + question).write(to: file)

        func read() -> Int { QuestionFileReader.bytesRead.withLock { $0 } }
        // Through the model, which leaves out agents between two turns.
        let questions = AgentQuestionsModel(client: AgentMailClient(executable: directory.appendingPathComponent("no-mail")),
                                            storage: directory.appendingPathComponent("reading-polls.json"), projects: projects)
        defer { questions.setPaused(true) }
        let before = read()
        questions.update(peers: [peer(live: true)])
        try wait("a question at the end of a long transcript was missed.") { questions.pending.map(\.prompt) == ["Which one?"] }
        let first = read() - before
        guard first <= Int(QuestionFileReader.firstReading) + 1_024 else {
            throw CommandError.failure("Questions: a first reading took \(first) bytes of a transcript of \(long.count).")
        }
        // The agent's turn ends, so nobody reads it for a while, and starts again.
        questions.update(peers: [peer(live: false)])
        try wait("an agent between two turns still counts as asking.") { questions.pending.isEmpty }
        questions.update(peers: [peer(live: true)])
        try wait("the open question was not there again after a new turn.") { questions.pending.count == 1 }
        let answer = try row(["type": "user", "sessionId": "reading",
                              "message": ["content": [["type": "tool_result", "tool_use_id": "ask", "content": "A"]]]])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: answer)
        try handle.close()
        try wait("an answer did not close its question.") { questions.pending.isEmpty }
        let later = read() - before - first
        guard later <= answer.count + 4_096 else {
            throw CommandError.failure("Questions: after a new turn \(later) bytes were read for an answer of \(answer.count).")
        }
    }

    /// Atomic replacement followed by writes to both the old unlinked inode and the new file.
    private static func checkReplacementWriter(in directory: URL) throws {
        let projects = directory.appendingPathComponent("replacement-projects", isDirectory: true)
        let peer = AgentMailPeer(name: "claude-replace", label: "Replace", harness: "claude",
                                 session: "replace", live: true, cwd: "/example/replace")
        let folder = projects.appendingPathComponent(ClaudeTranscripts.slug("/example/replace"), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("replace.jsonl")
        func ask(_ id: String, _ text: String) throws -> Data {
            try row(["type": "assistant", "sessionId": "replace", "message": ["content": [
                ["type": "tool_use", "name": "AskUserQuestion", "id": id,
                 "input": ["questions": [["question": text, "options": [["label": "A"], ["label": "B"]]]]]]]]])
        }
        let q1 = try ask("ask-1", "First?")
        let q2 = try ask("ask-2", "Second?")
        let qOld = try ask("ask-old", "Ghost?")
        let q3 = try ask("ask-3", "Third?")

        try q1.write(to: file)
        let questions = AgentQuestionsModel(client: AgentMailClient(executable: directory.appendingPathComponent("no-mail")),
                                            storage: directory.appendingPathComponent("replacement-polls.json"), projects: projects)
        defer { questions.setPaused(true) }
        questions.update(peers: [peer])
        try wait("initial question before atomic replacement.") { questions.pending.map(\.id.call) == ["ask-1"] }

        // Keep a writer open on the original inode, then atomically replace the path.
        let oldStream = try FileHandle(forWritingTo: file)
        defer { try? oldStream.close() }
        try oldStream.seekToEnd()

        try q2.write(to: file, options: .atomic)
        try wait("replacement snapshot.") { questions.pending.map(\.id.call) == ["ask-2"] }

        var cursor = QuestionFileReader(peer: peer)
        try cursor.update(file)
        let replacement = try FileHandle(forWritingTo: file)
        defer { try? replacement.close() }
        try replacement.seekToEnd()

        try oldStream.write(contentsOf: qOld) // Old, unlinked inode.
        try replacement.write(contentsOf: q3.prefix(12))
        try cursor.update(file)
        guard cursor.pending.map(\.id.call) == ["ask-2"] else {
            throw CommandError.failure("Questions: incomplete line or unlinked-inode write changed pending questions.")
        }
        try replacement.write(contentsOf: q3.dropFirst(12))
        try cursor.update(file)
        guard cursor.pending.map(\.id.call) == ["ask-2", "ask-3"] else {
            throw CommandError.failure("Questions: cursor missed completed write on replacement inode.")
        }
        try wait("open replacement writer.") { questions.pending.map(\.id.call) == ["ask-2", "ask-3"] }

        questions.update(peers: [])
        guard questions.pending.isEmpty else {
            throw CommandError.failure("Questions: pending items outlived their roster session.")
        }
    }

    static func run(directory: URL) throws {
        try checkReading(in: directory)
        try checkReplacementWriter(in: directory)
        let helper = directory.appendingPathComponent("question-mail")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys, uuid
        root = pathlib.Path(__file__).parent
        args = sys.argv[1:]
        if args in (["list", "--json"], ["list", "--json", "--snapshot"]):
            result = [dict(name=n, label=n, cwd="/work", harness=h, session=n, live=n!="idle")
                      for n,h in [("source","claude"),("reader","claude"),("worker","claude"),("human","human"),("idle","claude")]]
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
            projects: directory.appendingPathComponent("projects"))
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
        reopened.mode = .signed
        reopened.draft = "private draft"
        reopened.chat(about: q)
        reopened.discussionDraft = "Discuss the tradeoff."
        reopened.sendDiscussion()
        try wait("chat broadcast") { !reopened.sending }
        guard reopened.discussionDelivery?.contains("@source") == true, reopened.draft == "private draft", reopened.mode == .signed else { throw CommandError.failure("Chat omitted asker.") }
        try answer.write(to: claude, options: .atomic)
        try wait("rotated and resolved") { reopened.questions.pending.isEmpty }
        reopened.questions.onReply(AgentMailMessage(from: "worker", text: "Small", inReplyTo: "ticket-worker"))
        guard reopened.questions.ballots[q.id]?.poll.count(for: 0) == 1 else { throw CommandError.failure("Late vote") }
        guard try recoveredReaderVote() == nil else { throw CommandError.failure("Counted a retained reply after explicit resolution") }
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
}
