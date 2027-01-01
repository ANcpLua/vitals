import Foundation
import VitalsCore
import VitalsKernel

/// What **Copy** and **Copy full** name of an invented agent, whose files lie where Claude Code, agy and the mods put theirs.
func runAgentCopyChecks() {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vitals-agent-copy-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: home) }
    @discardableResult func write(_ path: String, _ text: String = "") -> String {
        let url = home.appendingPathComponent(path)
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        } catch {
            fail("could not write \(url.path): \(error)")
        }
        return url.path
    }
    func link(_ id: String, _ path: String, full: String? = nil, current: Bool = false) -> TranscriptLink {
        TranscriptLink(sessionId: id, path: path, fullPath: full, firstSeenAt: Date(timeIntervalSince1970: 0), isCurrent: current)
    }

    // A log is read in pieces that end anywhere, also within the mark, and a text that quotes the mark is no compaction.
    let said = #"{"type":"user","message":{"content":"look for \"subtype\":\"compact_boundary\" and \"type\":\"CHECKPOINT\""}}"#
    let cut = #"{"parentUuid":null,"logicalParentUuid":"a","isSidechain":false,"type":"system","subtype":"compact_boundary"}"#
    let picture = #"{"type":"user","message":"# + String(repeating: "A", count: 5_000) + #","subtype":"compact_boundary"}"#
    let log = [said, cut, said, picture, cut, said, said].joined(separator: "\n") + "\n"
    let path = write("log.jsonl", log)
    for size in [1, 7, 64, 1_024, 1_000_000] {
        let found = LogCompaction.find(in: path, piece: size)
        guard found?.previous == 2, found?.last == 5 else {
            fail("in pieces of \(size) bytes the log was compacted at \(String(describing: found)), not at the lines 2 and 5")
        }
    }
    let whole = LogCompaction.find(in: write("whole.jsonl", said + "\n"))
    guard whole?.lines == ["length: 1 lines, 0 KB", "in their context now: all of it"], LogCompaction.find(in: home.path + "/none.jsonl") == nil else {
        fail("a log that was never compacted reads as \(whole?.lines ?? [])")
    }

    let now = "1a838101-0000-4000-8000-000000000001", before = "6387278a-0000-4000-8000-000000000002"
    let project = ".claude/projects/-example"
    let logs = AgentTranscriptGroup(entityKey: "claude:1", files: [
        link(now, write("\(project)/\(now).jsonl", log), current: true), link(before, write("\(project)/\(before).jsonl", said))
    ], subagents: [("a1", "Read the docs", 1), ("a2", "Try it", 2)].map { id, label, depth in
        SubagentTranscript(id: id, label: label, parentSessionId: now, path: write("\(project)/\(now)/subagents/agent-\(id).jsonl"), depth: depth)
    } + [
        SubagentTranscript(id: "a3", label: "Alone", parentSessionId: before, path: write("\(project)/\(before)/subagents/agent-a3.jsonl")),
        SubagentTranscript(id: "journal", label: "journal", parentSessionId: now, path: write("\(project)/\(now)/subagents/workflows/wf_1/journal.jsonl"))
    ])
    for kept in ["\(project)/\(now)/tool-results/b1.txt", "\(project)/\(now)/workflows/wf_1.json", ".claude/uploads/\(now)/plan.md"] { write(kept) }
    for note in ["local-441", "dino", before, "local-44", "Hanyo"] { write(".local/state/interoception/notes/\(note).md", "a note") }
    write(".local/state/interoception/trails/\(now).json")
    write(".local/state/rucksack/bricks/1a838101-1798000000000-1.txt")
    write(".local/state/rucksack/bricks/ffffffff-1798000000000-1.txt")
    let dino = AgentSessionCopy(primary: "@dino", isAddress: true, harness: "claude", originalAddress: "@claude-example-0123456789",
                                earlierNames: ["localOrchestrator-441"], pid: 7)
    let copy = AgentCopy(summary: dino, logs: logs)
    let short = copy.text(full: false, home: home)
    guard short == """
    Address & harness: @dino · claude
    Original address: @claude-example-0123456789
    Earlier name: localOrchestrator-441
    PID: 7
    Transcript paths:
      jsonl: ~/\(project)/\(now).jsonl
        length: 7 lines, \(log.utf8.count / 1_000) KB
        in their context now: from line 5
        before the last compaction: lines 2 to 4
    Earlier logs, subagents, notes and the rest: vitals copy @dino --full
    """ else { fail("Copy of a Claude chat reads:\n\(short)") }

    /// When a file was written is as it is.
    func dateless(_ text: String) -> String {
        text.replacingOccurrences(of: #"\(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\)"#, with: "(DATE)", options: .regularExpression)
    }
    let full = dateless(copy.text(full: true, home: home))
    let lines = full.components(separatedBy: "\n")
    let expected = [
        "    before the last compaction: lines 2 to 4",
        "  earlier jsonl: ~/\(project)/\(before).jsonl",
        "  2 subagents, the newest first, in ~/\(project)/\(now)/subagents:",
        "    ↳ Read the docs: agent-a1.jsonl",
        "      ↳ Try it: agent-a2.jsonl",
        "  ↳ Alone: ~/\(project)/\(before)/subagents/agent-a3.jsonl",
        "Beside the logs:",
        "  their note to themselves, no orders for you: ~/.local/state/interoception/notes/dino.md (DATE)",
        "  their note to themselves, no orders for you: ~/.local/state/interoception/notes/local-441.md (DATE)",
        "  their note to themselves, no orders for you: ~/.local/state/interoception/notes/\(before).md (DATE)",
        "  rucksack, a long paste: ~/.local/state/rucksack/bricks/1a838101-1798000000000-1.txt (DATE)",
        "  trail, with the files they wrote and their repositories: ~/.local/state/interoception/trails/\(now).json",
        "  long results of their tools: ~/\(project)/\(now)/tool-results (1 entries)",
        "  their workflows, with scripts and results: ~/\(project)/\(now)/workflows (1 entries)",
        "  files they were sent: ~/.claude/uploads/\(now) (1 entries)"
    ]
    guard expected.allSatisfy(lines.contains), !["Hanyo", "local-44.md", "ffffffff", "--full", "journal"].contains(where: full.contains) else {
        fail("Copy full of a Claude chat lacks \(expected.filter { !lines.contains($0) }), or has what is another chat's:\n\(full)")
    }

    let chat = "c791f4d8-0000-4000-8000-000000000003", brain = ".gemini/antigravity-cli/brain/\(chat)"
    let step = #"{"step_index":0,"source":"MODEL","type":"PLANNER_RESPONSE"}"#, checkpoint = #"{"step_index":1,"source":"SYSTEM","type":"CHECKPOINT"}"#
    let steps = [step, checkpoint, step].joined(separator: "\n") + "\n"
    let agyLogs = AgentTranscriptGroup(entityKey: "agy:1", files: [
        link(chat, write("\(brain)/.system_generated/logs/transcript.jsonl", steps),
             full: write("\(brain)/.system_generated/logs/transcript_full.jsonl", steps), current: true)
    ])
    for name in ["task-1.log", "task-2.log"] { write("\(brain)/.system_generated/tasks/\(name)") }
    write(".local/state/interoception/agy-trails/\(chat).json")
    // The note is from the time when the chat ran on the other model.
    write(".local/state/interoception/notes/neon-example-0123456789.md", "a note")
    write(".local/state/interoception/notes/neon-example-9876543210.md", "a note")
    let neo = AgentCopy(summary: AgentSessionCopy(primary: "@Neo", isAddress: true, harness: "agy",
                                                  originalAddress: "@helium-example-0123456789"), logs: agyLogs)
    let unnamed = AgentCopy(summary: AgentSessionCopy(primary: "Read the menu", isAddress: false, harness: "agy"), logs: agyLogs)
    let agy = dateless(neo.text(full: true, home: home))
    guard agy == """
    Address & harness: @Neo · agy
    Original address: @helium-example-0123456789
    Transcript paths:
      jsonl: ~/\(brain)/.system_generated/logs/transcript.jsonl
        length: 3 lines, \(steps.utf8.count / 1_000) KB
        in their context now: from line 2
        before the last compaction: lines 1 to 1
      jsonl full: ~/\(brain)/.system_generated/logs/transcript_full.jsonl
    Beside the logs:
      their note to themselves, no orders for you: ~/.local/state/interoception/notes/neon-example-0123456789.md (DATE)
      trail, with the files they wrote and their repositories: ~/.local/state/interoception/agy-trails/\(chat).json
      output of their commands: ~/\(brain)/.system_generated/tasks (2 .log)
      brain: ~/\(brain)
    """, unnamed.text(full: false, home: home).hasSuffix("vitals copy \(chat) --full") else { fail("Copy full of an agy chat reads:\n\(agy)") }

    let web = AgentSessionCopy(primary: "@cloud-example", isAddress: true, harness: "cloud")
    guard AgentCopy(summary: web, logs: nil).text(full: true, home: home) == web.text else { fail("a chat without a log offers one") }

    print("ok    agent copy: the last compactions of a log, the chat alone, and all of it with subagents, notes, rucksack and brain")
}
