import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

/// Looks up a mail's recipient in agent-mail's present list, for the mail that is open in **Mail queue**. It
/// starts agent-mail, so one list serves every mail opened within `keeps`, and nothing runs without a question.
@MainActor
final class MailContactReader {
    struct Found: Equatable {
        let contact: MailContact
        let peer: AgentMailPeer?
    }

    private let keeps: TimeInterval
    private let client: AgentMailClient
    private let home: ClaudeHome
    private var last: (at: Date, peers: [AgentMailPeer])?

    init(client: AgentMailClient = AgentMailClient(), home: ClaudeHome = ClaudeHome(), keeps: TimeInterval = 15) {
        self.client = client
        self.home = home
        self.keeps = keeps
    }

    /// The inbox is the key, never the name: a new chat can have the name of one that ended.
    func find(_ inboxID: String) async throws -> Found {
        let peers: [AgentMailPeer]
        if let last, Date().timeIntervalSince(last.at) < keeps {
            peers = last.peers
        } else {
            peers = try await client.roster(snapshot: true)
            last = (Date(), peers)
        }
        let peer = peers.first { "\($0.harness):\($0.session)" == inboxID }
        guard let peer, peer.harnessKind == .claude, !peer.live else {
            return Found(contact: MailContact(peer), peer: peer)
        }
        let home = home
        let contact = await Task.detached(priority: .utility) {
            let cache = ColdWake.cache(of: peer, home: home)
            let kept = ColdWake.transcript(of: peer, home: home)
                .map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            let cold = cache.flatMap { $0.warm ? nil : (idle: $0.idle, tokens: $0.recacheTokens) }
            return MailContact(peer, cold: cold,
                               reopen: kept && UUID(uuidString: peer.session) != nil
                                   ? ClaudeSessionExit.resumeCommand(sessionID: peer.session, cwd: peer.cwd) : nil)
        }.value
        return Found(contact: contact, peer: peer)
    }
}
