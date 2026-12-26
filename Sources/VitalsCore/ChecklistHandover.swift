import Foundation

/// The open lists of one project in one message to one agent. Writing about each list to whoever made it can wake
/// a cold session every time, which reads its whole context again; one warm agent reads this in about 1,000 tokens.
public struct ChecklistHandover: Equatable, Sendable {
    public let project: String
    /// The lists that still have something to do, in the window's order.
    public let lists: [ChecklistSummary]

    /// What can be handed over with this list, or nil when fewer than two lists of its project are still open.
    public init?(with id: String, lists: [ChecklistSummary], groups: [String: ChecklistGroups.Group]) {
        guard let project = groups[id]?.name else { return nil }
        let open = lists.filter { list in
            groups[list.id]?.name == project && list.finishedAt == nil
                && (list.itemCount == 0 || list.completedCount < list.itemCount)
        }
        guard open.count > 1 else { return nil }
        self.project = project
        self.lists = open
    }

    public var message: String {
        let rows = lists.map { "- \($0.id) · \($0.completedCount)/\($0.itemCount) ticked · “\($0.title)”" }
        return """
            These \(lists.count) open checklists seem to belong together (\(project)). Vitals sorted them by folder, title and \
            maker, so say if one does not fit. Read each with `vitals checklist show ID`. Then tell me in a few sentences what \
            is connected, what is double or already done, and what you would do first. Do not wake the agents who made them.

            \(rows.joined(separator: "\n"))
            """
    }

    /// Whether the agent has to do with these lists: it made one, or works in a folder of theirs.
    public func knows(_ peer: AgentMailPeer) -> Bool { made(by: peer) > 0 || works(peer) }

    /// The agent to suggest: one that reads the message now or is woken warm. Whoever made most of the lists comes
    /// first. Nil when every agent that knows them is cold, ended or reads only with its next turn.
    public func agent(among found: [(peer: AgentMailPeer, contact: MailContact)]) -> AgentMailPeer? {
        found.filter { knows($0.peer) && ($0.contact == .works || $0.contact == .wakes) }.map(\.peer).min {
            let (left, right) = (made(by: $0), made(by: $1))
            return left != right ? left > right : $0.messagingName < $1.messagingName
        }
    }

    private func made(by peer: AgentMailPeer) -> Int {
        lists.filter { list in
            guard let maker = list.createdBy, !maker.human else { return false }
            return peer.answers(to: maker.name)
        }.count
    }

    private func works(_ peer: AgentMailPeer) -> Bool {
        !peer.cwd.isEmpty && lists.contains { $0.workspace == peer.cwd }
    }
}
