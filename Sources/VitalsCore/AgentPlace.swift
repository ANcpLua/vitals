/// Who started an agent, as far as the process list tells.
public enum AgentStarter: Equatable, Sendable {
    /// Another agent, still running above it.
    case agent(Int32)
    /// tmux: on this Mac agents start their workers in it, people work in terminal tabs (2026-12-24).
    case tmux

    /// Nil when a person did, in a terminal tab or an app, or when nothing can be read.
    /// - Parameters:
    ///   - process: A running process's parent and name.
    ///   - isAgent: Whether a process is an agent. Claude Code hosts its background sessions in processes of its
    ///     own that are called `claude` too and are none.
    public static func of(_ pid: Int32, process: (Int32) -> (parent: Int32, name: String)?, isAgent: (Int32) -> Bool) -> AgentStarter? {
        var current = process(pid)?.parent ?? 0
        var steps = 0
        while current > 1, steps < 32, let above = process(current) {
            if above.name == "claude" || above.name == "agy", isAgent(current) { return .agent(current) }
            if above.name == "tmux" { return .tmux }
            current = above.parent
            steps += 1
        }
        return nil
    }
}

/// The role in a mail address, `localWorker-47` or `localOrchestrator-46`, which agent-mail settles by who
/// gave whom an order. `local-45` has none: a chat that Alexander talks to.
public enum AgentRole: String, CaseIterable, Sendable {
    case orchestrator
    case worker

    public static func of(address: String) -> AgentRole? {
        let parts = address.lowercased().split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return allCases.first { parts[0] == "local" + $0.rawValue }
    }

    /// Whether an address is one of agent-mail's numbers, with a role or, as `local-45`, without.
    public static func isNumbered(_ address: String) -> Bool {
        address.wholeMatch(of: /local(Worker|Orchestrator)?-[0-9]+/.ignoresCase()) != nil
    }
}

/// Where an agent stands on the board. Names come from the mail roster and from nowhere else.
public enum AgentPlace: Equatable, Sendable {
    /// Nobody stands above it.
    case main(name: String)
    /// It works for another agent.
    case helper(name: String)
    /// A local agent that is not in the mail roster: it has no name, only the choice of a role.
    case unlisted

    /// Whom agent-mail names above an agent whose orderer it does not know.
    private static let unknown = "@unbekannt"

    /// - Parameters:
    ///   - address: Its name in the mail roster, nil when it is not in there.
    ///   - chain: Who gave whom the order down to this agent, from agent-mail (`mail_names.py`).
    ///   - starter: What the process list says.
    ///   - detached: It runs in the background or in a scratchpad.
    public static func of(address: String?, chain: [String] = [], starter: AgentStarter? = nil, detached: Bool = false) -> AgentPlace {
        guard let address, !address.isEmpty else { return .unlisted }
        let name = "@" + address
        // agent-mail gives a role only to those who carry out an order, also when it cannot name who gave it.
        if !orderers(chain).isEmpty || AgentRole.of(address: address) != nil { return .helper(name: name) }
        if case .agent = starter { return .helper(name: name) }
        // agent-mail knows this one and nobody above it: a chat that Alexander talks to, in tmux or not.
        if AgentRole.isNumbered(address) { return .main(name: name) }
        return starter != nil || detached ? .helper(name: name) : .main(name: name)
    }

    /// The agents above, nearest first.
    public static func orderers(_ chain: [String]) -> [String] { chain.dropLast().reversed().filter { $0 != unknown } }

    public var isHelper: Bool { if case .helper = self { true } else { false } }
}

public enum AgentBoardOrder {
    /// Each main agent followed by its helpers; helpers nobody here started come at the end, before
    /// the agents without a name.
    /// - Parameter boss: The index of the main agent a helper belongs to.
    public static func arranged<Row>(_ rows: [Row], place: (Row) -> AgentPlace, boss: (Row) -> Int?) -> [Row] {
        var helpers: [Int: [Row]] = [:]
        var free: [Row] = []
        var unlisted: [Row] = []
        for row in rows {
            switch place(row) {
            case .main: continue
            case .unlisted: unlisted.append(row)
            case .helper:
                if let index = boss(row), rows.indices.contains(index), case .main = place(rows[index]) {
                    helpers[index, default: []].append(row)
                } else {
                    free.append(row)
                }
            }
        }
        var result: [Row] = []
        for (index, row) in rows.enumerated() {
            guard case .main = place(row) else { continue }
            result.append(row)
            result += helpers[index] ?? []
        }
        return result + free + unlisted
    }
}
