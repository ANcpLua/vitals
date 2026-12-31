import Foundation
import VitalsCore

// The board must never show a helper like a main agent, nor any name but the one in the mail roster.

func runAgentPlaceChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("agent place: \(message)") }
    }
    let list: [(Int32, Int32, String)] = [
        (100, 1, "ghostty"), (110, 90, "zsh"), (111, 110, "claude"),          // a person's tab; login (90) is not readable
        (120, 111, "zsh"), (121, 120, "claude"),                              // started by 111 in a shell
        (130, 1, "tmux"), (131, 130, "claude"), (132, 130, "zsh"), (133, 132, "agy"),
        (140, 1, "Claude"), (141, 140, "disclaimer"), (142, 141, "claude"),   // the desktop app
        (150, 151, "claude"), (151, 150, "zsh"),                              // a loop must end
        (160, 1, "claude"), (161, 160, "claude"), (162, 161, "claude")        // a background session below Claude Code's own hosts
    ]
    let processes = Dictionary(uniqueKeysWithValues: list.map { ($0.0, (parent: $0.1, name: $0.2)) })
    func starter(_ pid: Int32) -> AgentStarter? { AgentStarter.of(pid, process: { processes[$0] }, isAgent: { $0 != 160 && $0 != 161 }) }
    expect(starter(111) == nil && starter(142) == nil, "an agent in a tab or in the app counts as started by an agent")
    expect(starter(162) == nil, "Claude Code's host of a background session counts as an agent")
    expect(starter(121) == .agent(111), "an agent started by another reads \(String(describing: starter(121)))")
    expect(starter(131) == .tmux && starter(133) == .tmux, "an agent in tmux does not count as a helper")
    expect(starter(999) == nil && starter(150) == .agent(150), "a missing process or a loop breaks the walk")

    expect(["@local-45", "localWorker-45", "@localOrchestrator-45 [00cf40]"].allSatisfy { AgentPlace.key($0) == "local-45" }
           && AgentPlace.key("@cloud-07") == "cloud-07" && AgentPlace.key("cordinator") == "cordinator" && AgentPlace.key("vitals-45") == "vitals-45",
           "an agent's number is not its key in every spelling")
    expect(AgentPlace.key("@cloudOrchestrator-07") == "cloud-07" && ["local-", "localworker", "localworker-4a", "locally-12", "local-1-2", "localworkerorchestrator-1", "loca"]
        .allSatisfy { AgentPlace.key($0) == $0 }, "a name that only looks like a number loses a part")
    expect(["@localOrchestrator-45", "@Dino", "@local-45"].map(AgentPlace.short) == ["@local-45", "@Dino", "@local-45"],
           "a line shortens an address wrongly")

    // A name that a person gave stands as the address; agent-mail decides that. A number is none, nor is the address a chat
    // had from the start, and nobody names a web chat or one that has signed out here.
    func named(_ address: String, _ harness: String = "claude", signedOut: Date? = nil) -> Bool {
        AgentMailPeer(name: "Claude-example-1a2b", label: "x", harness: harness, session: "s", live: true, cwd: "/example", address: address, signedOut: signedOut).isNamed
    }
    expect(named("river") && named("river", "agy") && named("local-river") && named("river [00cf40]"), "a chat with a name of its own counts as one without")
    expect(["", "claude-example-1a2b", "local-45", "localWorker-45", "localOrchestrator-45 [00cf40]"].allSatisfy { !named($0) }
           && !named("river", "cloud") && !named("river", "app") && !named("river", signedOut: Date()), "a chat that nobody named counts as named")

    // agent-mail's word comes first, then the process list.
    func place(_ address: String?, _ chain: [String] = [], _ starter: AgentStarter? = nil, detached: Bool = false) -> AgentPlace {
        AgentPlace.of(address: address, chain: chain, starter: starter, detached: detached)
    }
    expect(place("local-45", ["@local-45"]) == .main(name: "@local-45"), "a chat Alexander talks to is no main agent")
    expect(place("local-45", ["@local-45"], .tmux) == .main(name: "@local-45") && place("local-45", ["@local-45"], detached: true) == .main(name: "@local-45"),
           "a chat Alexander talks to is a helper in tmux or in the background")
    expect(place("local-48", ["@local-48"], .agent(7)) == .helper(name: "@local-48"), "an agent that another one started looks like a main agent")
    expect(place("localWorker-47", ["@localOrchestrator-45", "@localWorker-47"]).isHelper && place("localWorker-47", ["@unbekannt", "@localWorker-47"]).isHelper,
           "a worker looks like a main agent")
    expect(place("localOrchestrator-46", ["@localOrchestrator-45", "@localOrchestrator-46"]).isHelper
           && place("localOrchestrator-46", ["@unbekannt", "@localOrchestrator-46"]).isHelper, "an orchestrator with somebody above it looks like a main agent")
    expect(place("localOrchestrator-45", ["@localOrchestrator-45"], .tmux) == .main(name: "@localOrchestrator-45"), "an orchestrator that nobody stands above is no main agent")
    expect(place("vitals-08") == .main(name: "@vitals-08") && place("vitals-08", [], .tmux).isHelper && place("vitals-08", [], detached: true).isHelper,
           "a name from before the numbers is judged wrong")
    expect(place(nil, [], .agent(7)) == .unlisted && place("") == .unlisted, "an agent without an address got a name")
    expect(AgentPlace.orderers(["@unbekannt", "@localOrchestrator-46", "@localWorker-47"]) == ["@localOrchestrator-46"]
           && AgentPlace.orderers(["@local-45", "@localOrchestrator-46", "@localWorker-47"]) == ["@localOrchestrator-46", "@local-45"], "the agents above are read wrong")

    let rows = ["a", "w1", "?", "b", "w2", "lost"]
    let places: [String: AgentPlace] = ["a": .main(name: "@a"), "b": .main(name: "@b"), "?": .unlisted,
                                        "w1": .helper(name: "@w1"), "w2": .helper(name: "@w2"), "lost": .helper(name: "@lost")]
    let arranged = AgentBoardOrder.arranged(rows, place: { places[$0]! }, boss: { ["w1": 3, "w2": 0, "lost": 4][$0] })
    expect(arranged == ["a", "w2", "b", "w1", "lost", "?"], "the board reads \(arranged)")
    print("ok    agent places: main agents, helpers below them, and agents without a mail address")
}
