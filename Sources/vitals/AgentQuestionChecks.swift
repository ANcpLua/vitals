import Foundation
import os
import VitalsClaude
import VitalsCore
import VitalsKernel
import VitalsMail

@MainActor
enum AgentQuestionChecks {
    private typealias Object = [String: Any]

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

    /// What a question costs to find. How votes are counted is checked where they are cast, in Pigeon.
    static func run(directory: URL) throws {
        try checkReading(in: directory)
        try checkReplacementWriter(in: directory)
    }
}
