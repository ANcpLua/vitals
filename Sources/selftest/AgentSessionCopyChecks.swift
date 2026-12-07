import Foundation
import VitalsCore

func runAgentSessionCopyChecks() {
    guard AgentSessionCopy.hasEffort(forDisplayModel: "neon xhigh"),
          AgentSessionCopy.hasEffort(forDisplayModel: "neon high"),
          AgentSessionCopy.hasEffort(forDisplayModel: "neon medium"),
          AgentSessionCopy.hasEffort(forDisplayModel: "neon low"),
          !AgentSessionCopy.hasEffort(forDisplayModel: "neon"),
          !AgentSessionCopy.hasEffort(forDisplayModel: "gemini-2.5-pro") else {
        fail("AgentSessionCopy.hasEffort misclassified effort tiers")
    }

    let agy = AgentSessionCopy(
        primary: "@neon-agents-relay-ea5c00359c",
        isAddress: true,
        harness: "agy",
        model: "neon xhigh",
        hasEffort: true,
        state: "idle",
        pid: 58_067,
        workspace: "/Users/example/agents-relay",
        conversationId: "d9775a1c-b13d-471d-9e6b-0915b2135477",
        titles: [.init(label: "title", value: "neon-aspect-pointcut")],
        contextBurn: "×13 · 46k (5%) ctx",
        cacheStats: "implicit cache · hit 83% · 13 reqs",
        transcriptPaths: [
            "jsonl: ~/.gemini/antigravity-cli/brain/d9775a1c/transcript.jsonl",
            "jsonl full: ~/.gemini/antigravity-cli/brain/d9775a1c/transcript_full.jsonl"
        ]
    )
    let expectedAgy = """
    Address & harness: @neon-agents-relay-ea5c00359c · agy
    Model & effort: neon xhigh
    State & PID: idle · pid 58067
    Workspace: /Users/example/agents-relay
    Conversation: d9775a1c-b13d-471d-9e6b-0915b2135477
    Title: neon-aspect-pointcut
    Context & burn: ×13 · 46k (5%) ctx
    Cache stats: implicit cache · hit 83% · 13 reqs
    Transcript paths:
      jsonl: ~/.gemini/antigravity-cli/brain/d9775a1c/transcript.jsonl
      jsonl full: ~/.gemini/antigravity-cli/brain/d9775a1c/transcript_full.jsonl
    """
    guard agy.text == expectedAgy else {
        fail("agy AgentSessionCopy mismatch:\n\(agy.text)")
    }

    let unregistered = AgentSessionCopy(
        primary: "Fixture Web Chat",
        isAddress: false,
        harness: "gemini.app · Chrome",
        state: "active tab",
        url: "https://gemini.google.com/app/deadbeef12345678",
        titles: [.init(label: "title", value: "Fixture Web Chat")]
    )
    let expectedWeb = """
    Name & harness: Fixture Web Chat · gemini.app · Chrome
    State: active tab
    URL: https://gemini.google.com/app/deadbeef12345678
    """
    guard unregistered.text == expectedWeb else {
        fail("unregistered web AgentSessionCopy mismatch:\n\(unregistered.text)")
    }

    let renamedClaude = AgentSessionCopy(
        primary: "@Onboarding-guide",
        isAddress: true,
        harness: "claude (interactive, Claude Code 2.1.337)",
        originalAddress: "@claude-example-0123456789",
        earlierNames: ["example-6b", "example-old"],
        model: "gemini-2.5-pro",
        hasEffort: false,
        state: "idle (asks you)",
        pid: 64_779,
        workspace: "/example",
        sessionId: "8fda8e42-ad9a-4e43-9a38-11f4af698120",
        titles: [
            .init(label: "your rename", value: "Onboarding guide"),
            .init(label: "auto title", value: "Track prompt cache changes")
        ],
        autoFixLines: ["Working · PR #42", "2 checks passed"],
        cacheStats: "● 45m left · 12 reqs · hit 88%",
        cacheDetailLines: ["prompt cache: TTL 1h"],
        cacheHint: "subagents get 5m",
        transcriptPaths: ["jsonl: ~/.claude/projects/-example/8fda8e42.jsonl"]
    )
    let expectedClaude = """
    Address & harness: @Onboarding-guide · claude (interactive, Claude Code 2.1.337)
    Original address: @claude-example-0123456789
    Earlier names: example-6b, example-old
    Model: gemini-2.5-pro
    State & PID: idle (asks you) · pid 64779
    Workspace: /example
    Session: 8fda8e42-ad9a-4e43-9a38-11f4af698120
    Your rename: Onboarding guide
    Auto title: Track prompt cache changes
    Auto-fix: Working · PR #42
      2 checks passed
    Cache stats: ● 45m left · 12 reqs · hit 88%
      prompt cache: TTL 1h
    Cache hint: subagents get 5m
    Transcript paths:
      jsonl: ~/.claude/projects/-example/8fda8e42.jsonl
    """
    guard renamedClaude.text == expectedClaude else {
        fail("renamed Claude AgentSessionCopy mismatch:\n\(renamedClaude.text)")
    }

    guard AgentSessionCopy.joinBlocks([]) == "",
          AgentSessionCopy.joinBlocks(["", "  "]) == "",
          AgentSessionCopy.joinBlocks([unregistered.text, "", agy.text]) == "\(expectedWeb)\n\n\(expectedAgy)\n" else {
        fail("AgentSessionCopy.joinBlocks did not separate blocks with a blank line")
    }

    print("ok    agent session copy: labeled headers, effort detection, disambiguation and multi-block joins")
}
