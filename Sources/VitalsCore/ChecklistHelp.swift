import Foundation

/// "I have time now, do this with me": one item that waits for Alexander, as a message to an agent that goes
/// through it with them. A tick alone came too early, when they had not read the item yet, or too late, when it was
/// done and nobody needed the tick. So the agent leads, Alexander says what they did, mostly a part of it,
/// and the agent ticks that part and leaves the rest open.
public struct ChecklistHelp: Sendable {
    public let list: WorkChecklist
    public let item: ChecklistItem

    /// Nil for an item nobody has to help with, and on agent-mail's two lists, where only Alexander's own tick
    /// releases or continues a mail.
    public init?(with item: ChecklistItem, in list: WorkChecklist) {
        guard item.forHuman, !item.done, list.finishedAt == nil, !list.isKeptForAgentMail else { return nil }
        self.list = list
        self.item = item
    }

    public var message: String {
        """
        I have time now and need your help with this item. Go through it with me here in your chat: first say in one or \
        two plain sentences what it is about, then give me one step at a time and wait for my answer. Do what you can do \
        yourself. Often I only get through a part. When I have told you in my own words what is done, you keep the list: \
        tick the item if all of it is done, else add the done part as a ticked line and shorten the item to what is left, \
        so that we go on there next time. If it no longer matters, say so.

        “\(item.text)”
        Checklist “\(list.title)”: `vitals checklist show \(list.id)`
        All done: `vitals checklist check \(list.id) \(item.id)`
        A part done: `vitals checklist add \(list.id) "<what is done>"` and `check` that line, then \
        `vitals checklist edit \(list.id) \(item.id) "Human: <what is left>"`
        """
    }

    /// Whether the agent wrote the item or made the list, or works in the list's folder.
    public func knows(_ peer: AgentMailPeer) -> Bool {
        authors.contains { WorkChecklist.peer(of: $0, among: [peer]) != nil } || works(peer)
    }

    /// Who wrote the item, else who made the list, else a warm agent in the list's folder. Alexander goes to that chat
    /// themself, so it need not be one that mail wakes. Nil when they are gone or cold.
    public func agent(among found: [(peer: AgentMailPeer, contact: MailContact)]) -> AgentMailPeer? {
        let ready = found.filter { if case .cold = $0.contact { false } else { $0.contact.takesMail } }
        for author in authors {
            if let peer = WorkChecklist.peer(of: author, among: ready.map(\.peer)) { return peer }
        }
        return ready.filter { ($0.contact == .works || $0.contact == .wakes) && works($0.peer) }.map(\.peer)
            .min { $0.messagingName < $1.messagingName }
    }

    private var authors: [ChecklistActor] { [item.addedBy, list.creator].compactMap(\.self).filter { $0.origin != .click } }

    private func works(_ peer: AgentMailPeer) -> Bool { !list.workspace.isEmpty && peer.cwd == list.workspace }
}
