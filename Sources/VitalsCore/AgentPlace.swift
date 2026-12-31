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

/// Where an agent stands on the board. Names come from the mail roster and from nowhere else.
public enum AgentPlace: Equatable, Sendable {
    /// Nobody stands above it.
    case main(name: String)
    /// It works for another agent.
    case helper(name: String)
    /// A local agent that is not in the mail roster: it has no name.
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
        // agent-mail names whoever stands above, or `@unbekannt` when it cannot. The role in the address does not say it:
        // a chat that Alexander talks to is called an orchestrator too.
        if chain.count > 1 { return .helper(name: name) }
        if case .agent = starter { return .helper(name: name) }
        // agent-mail knows this one and nobody above it, in tmux or not.
        if chain.count == 1 { return .main(name: name) }
        return starter != nil || detached ? .helper(name: name) : .main(name: name)
    }

    /// The agents above, nearest first.
    public static func orderers(_ chain: [String]) -> [String] { chain.dropLast().reversed().filter { $0 != unknown } }

    /// One key for every spelling of an address. The number in it stays while the role before it changes:
    /// `@local-45`, `@localWorker-45` and `@localOrchestrator-45` are the same agent.
    public static func key(_ address: String) -> String {
        let name = AgentMailPeer.target(address).key
        return number(name) ?? name
    }

    /// `@local-45` for `@localOrchestrator-45`, which agent-mail takes as well, and a name as it is. For a line that would
    /// lose the number at its end.
    public static func short(_ address: String) -> String {
        number(AgentMailPeer.target(address).key).map { "@" + $0 } ?? address
    }

    /// `local-45` for an address in lower case that is agent-mail's number for a chat, nil for a name.
    static func number(_ name: String) -> String? {
        // By hand: every drawing of the board asks for each of an agent's names, and as a regular expression this was
        // 9 % of what the open menu used (2026-12-26).
        let place = name.prefix(5)
        guard place == "local" || place == "cloud" else { return nil }
        var rest = name.dropFirst(5)
        for role in ["worker", "orchestrator"] where rest.hasPrefix(role) { rest = rest.dropFirst(role.count); break }
        guard rest.hasPrefix("-"), rest.count > 1, rest.dropFirst().utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return String(place + rest)
    }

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
