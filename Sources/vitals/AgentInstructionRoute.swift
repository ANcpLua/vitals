import Foundation
import VitalsClaude
import VitalsCore

struct AgentInstructionRoute: Identifiable {
    var id: String { name }
    let name: String
    let guidance: String
    let url: URL?
    var linkTitle: String {
        url?.path == "/code" ? "Open Claude Code sessions" : "Open @\(name) in Remote Control"
    }

    static func routes(for recipients: [AgentMailPeer], home: ClaudeHome) -> [Self] {
        let sessions = recipients.contains { $0.harnessKind == .claude } ? ClaudeSessionStore.load(home: home).sessions : []
        return recipients.map { Self(peer: $0, home: home, sessions: sessions) }
    }

    private init(peer: AgentMailPeer, home: ClaudeHome, sessions: [ClaudeSession]) {
        name = peer.name
        switch peer.harnessKind {
        case .claude:
            let session = sessions.first {
                UUID(uuidString: peer.session) != nil && $0.sessionId == peer.session
            }
            // Only use an explicit link from the matching live Claude registry
            // record. The local UUID and the web session ID are different.
            if let session,
               let data = try? Data(contentsOf: home.sessionsDirectory.appendingPathComponent("\(session.pid).json")),
               let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               record["sessionId"] as? String == peer.session,
               let raw = record["remoteControlUrl"] as? String ?? record["sessionUrl"] as? String,
               let link = Self.remoteURL(raw) {
                url = link
                guidance = "Open Remote Control for @\(peer.messagingName) and type your instruction there."
            } else {
                url = URL(string: "https://claude.ai/code")
                let label = session?.registryName ?? peer.label
                let process = session.map { ", pid \($0.pid)" } ?? ""
                guidance = "Choose \(label) in the Claude Code session list and type there. If absent, open its local chat in \(peer.cwd) (session \(peer.session)\(process)) and run /remote-control. Open the link that chat displays."
            }
        case .cloud:
            url = nil
            guidance = "Open the hosted chat for @\(peer.messagingName) and type your instruction there."
        case .app:
            url = nil
            guidance = "Open Claude.app and type in the chat named \(peer.label) (@\(peer.messagingName))."
        case .agy, .other:
            url = nil
            guidance = "Open \(peer.harness) and type in the chat named \(peer.label) (@\(peer.messagingName))."
        }
    }

    static func remoteURL(_ raw: String) -> URL? {
        guard let parts = URLComponents(string: raw), parts.scheme == "https", parts.host == "claude.ai",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.percentEncodedPath.range(of: #"^/code/session_[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
        else { return nil }
        return parts.url
    }
}
