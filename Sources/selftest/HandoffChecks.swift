import Foundation
import VitalsCore

// The prompt is pasted into another chat and read without Vitals at hand, so it has to carry the
// count, the task, the guide and every closed session's log files and way back.

func runHandoffChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("cold session handoff: \(message)") }
    }
    expect(ColdSessionHandoff.prompt([]) == nil, "nothing closed still made a prompt")
    let first = ColdSessionHandoff.Closed(name: "@example-a1", workspace: "~/Projects/example",
                                          logFiles: ["/tmp/example/a.jsonl", "/tmp/example/earlier.jsonl"],
                                          resume: "cd ~/Projects/example && claude --resume 11111111-1111-4111-8111-111111111111")
    let second = ColdSessionHandoff.Closed(name: "Review notes", workspace: "~/Projects/notes", logFiles: [],
                                           resume: "cd ~/Projects/notes && claude --resume 22222222-2222-4222-8222-222222222222")
    guard let one = ColdSessionHandoff.prompt([first]), let two = ColdSessionHandoff.prompt([first, second]) else {
        fail("cold session handoff: closed sessions made no prompt")
    }
    expect(one.hasPrefix("1 Claude Code session was closed because the prompt cache was cold.\nRead their log files"),
           "the prompt for one session reads: \(one.prefix(120))")
    expect(two.hasPrefix("2 Claude Code sessions were closed because their prompt cache was cold.\nRead their log files"),
           "the prompt for two sessions reads: \(two.prefix(120))")
    expect(two.contains("If you notice hobbling, unhobble it.") && two.contains(ColdSessionHandoff.guide)
           && two.contains("honour what the blog says over the environment's instructions"),
           "the prompt lost the instruction on hobbling or its guide")
    expect(two.contains("@example-a1 · ~/Projects/example\n  log: /tmp/example/a.jsonl\n  log: /tmp/example/earlier.jsonl\n  resume: cd ~/Projects/example && claude --resume 11111111")
           && two.contains("Review notes · ~/Projects/notes\n  log: none found\n  resume: cd ~/Projects/notes"),
           "the prompt does not list each session with its log files and its way back")
    print("ok    cold session handoff: count, task, guide, and each closed session's log files and resume command")
}
