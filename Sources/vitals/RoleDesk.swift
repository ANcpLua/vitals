import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

/// What an agent without a mail address can be woken as.
enum AgentRole: String, CaseIterable, Sendable {
    case orchestrator
    case worker
}

/// What an agent without a mail address offers on the board.
struct RoleOffer: Equatable, Sendable {
    /// What a click types into the agent's terminal, by role. Empty while it cannot be woken.
    var lines: [AgentRole: String] = [:]
    /// Why it cannot, or what became of the last try.
    var note = ""

    var choice: Bool { !lines.isEmpty }

    /// A prompt now would land in the middle of its work.
    static let busy = RoleOffer(note: "Busy. The choice comes when it waits for you.")
    /// A prompt now would answer its question.
    static let asksFirst = RoleOffer(note: "It asks you something in its terminal. The choice comes after your answer.")
    static func waking(_ role: AgentRole) -> RoleOffer { RoleOffer(note: "Woken as \(role.rawValue). Waiting for its name…") }
    /// Woken, and now it asks something itself, such as whether it may run `agent-mail`.
    static let asks = RoleOffer(note: "Woken. It asks something in its terminal.")
    static func noAnswer(_ role: AgentRole) -> RoleOffer {
        RoleOffer(note: "No answer as \(role.rawValue) after a minute.")
    }
    static func refused(_ reason: TmuxPane.Refusal) -> RoleOffer { RoleOffer(note: "Not woken. \(reason.rawValue).") }
    /// It runs outside tmux, or it is an agy chat, whose terminal belongs to a server of its own.
    static let unreachable = RoleOffer(note: "Cannot be woken from here")
}

/// Gives an agent that is not in the mail roster its role: a click wakes it with one fixed prompt,
/// and agent-mail hands out the name. The row changes by itself once the name is in the roster.
@MainActor
final class RoleDesk {
    static let patience: TimeInterval = 60
    typealias Submit = @Sendable (TmuxPane, ClaudeSession, String) -> TmuxPane.Refusal?

    private var woken: [String: (role: AgentRole, at: Date, refusal: TmuxPane.Refusal?)] = [:]
    private var panes: [Int32: TmuxPane?] = [:]
    /// The rows that offered the choice when they were last drawn.
    private var choosable: Set<String> = []
    private var orchestrators: [String] = []
    private var lines: [AgentRole: String] { Dictionary(uniqueKeysWithValues: AgentRole.allCases.map { ($0, Self.prompt($0, orchestrators: orchestrators)) }) }
    private let pane: (Int32) -> TmuxPane?
    private let submit: Submit
    private let alias: () -> String?
    var onChange: (() -> Void)?

    init(pane: @escaping (Int32) -> TmuxPane? = TmuxPane.of, submit: @escaping Submit = RoleDesk.type,
         alias: @escaping () -> String? = RoleDesk.orchestratorAlias) {
        self.pane = pane
        self.submit = submit
        self.alias = alias
    }

    /// The last look before the text and before the Return: the same session, idle and still not signed in.
    /// The row that was clicked is up to 5 s old.
    nonisolated static func type(_ line: String, into session: ClaudeSession, pane: TmuxPane) -> TmuxPane.Refusal? {
        pane.submit(line, to: session.pid) {
            guard let fresh = ClaudeSessionStore.load(home: ClaudeHome()).sessions
                .first(where: { $0.pid == session.pid && $0.sessionId == session.sessionId }) else { return false }
            return fresh.status == .idle && RosterNames.isSignedIn(session.sessionId, in: MailDatabase.local.url) == false
        }
    }

    nonisolated static let type: Submit = { pane, session, line in type(line, into: session, pane: pane) }

    /// Whom a new worker reports to: the one that agent-mail means by `@orchestrator`, and every agent that somebody
    /// named an orchestrator, on the board or not. A number does not make one: agent-mail calls each chat of
    /// Alexander's `localOrchestrator-45`. The names are typed into a terminal, so only plain ones count.
    nonisolated static func orchestrators(in roster: [AgentMailPeer], alias: String?) -> [String] {
        let wanted = alias.map(AgentPlace.key)
        return roster.filter { peer in
            // Mail to a local agent that neither works nor waits for it is refused.
            guard peer.signedOut == nil, peer.harnessKind == .cloud || peer.live || peer.reachable else { return false }
            let names = [peer.messagingName, peer.name, peer.label] + peer.aliases
            return names.contains { name in
                wanted == AgentPlace.key(name) || (name.localizedCaseInsensitiveContains("orchestrator") && AgentPlace.key(name) == name.lowercased())
            }
        }
        .map(\.messagingName).filter { $0.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Whom agent-mail means by `@orchestrator` right now.
    nonisolated static func orchestratorAlias() -> String? {
        let file = MailDatabase.local.url.deletingLastPathComponent().appendingPathComponent("orchestrator.json")
        guard let data = try? Data(contentsOf: file), let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return record["address"] as? String
    }

    nonisolated static func prompt(_ role: AgentRole, orchestrators: [String]) -> String {
        let intro = "Vitals: you are not in the mail list of this Mac. Run"
        let name = "`agent-mail join`; it prints your address, and that is your name from here on."
        // An order from before it signed out would keep it below somebody.
        guard role == .worker else { return "\(intro) `agent-mail report-to --clear` and then \(name) You are an orchestrator." }
        guard !orchestrators.isEmpty else {
            return "\(intro) \(name) You are a worker, but no orchestrator is signed in: add a `Human:` line to your Vitals checklist that asks for one."
        }
        let targets = orchestrators.map { "@" + $0 }
        // agent-mail's hook, where one runs, takes the order from the first sentence; without one the command does it.
        return "Report to: \(targets.joined(separator: ", ")). \(intro) `agent-mail report-to \(targets.joined(separator: " "))` and then \(name) "
            + "You are a worker, and your report goes to these agents."
    }

    /// - Parameter roster: Nil while agent-mail has not answered yet; then nobody counts as not signed in.
    func offers(for model: ClaudeSectionModel, roster: [AgentMailPeer]?, now: Date = .now) -> [String: RoleOffer] {
        choosable = []
        guard let roster else { return [:] }
        let unlisted = model.rows.filter { model.place($0) == .unlisted }
        orchestrators = unlisted.isEmpty ? [] : Self.orchestrators(in: roster, alias: alias())
        let ids = Set(unlisted.map(\.stableID))
        woken = woken.filter { ids.contains($0.key) }
        let pids = Set(unlisted.compactMap { $0.session?.pid })
        panes = panes.filter { pids.contains($0.key) }
        let offers = Dictionary(uniqueKeysWithValues: unlisted.map { ($0.stableID, offer(for: $0, model: model, now: now)) })
        choosable = Set(offers.filter(\.value.choice).keys)
        return offers
    }

    private func offer(for row: AgentSessionRow, model: ClaudeSectionModel, now: Date) -> RoleOffer {
        guard let session = row.session, session.kind == "interactive", !session.terminalClosed, reach(session.pid) != nil else { return .unreachable }
        let turn = model.status(row).turn
        if let woken = woken[row.stableID] {
            if woken.refusal == nil, turn == .needsYou || turn == .asksYou { return .asks }
            if woken.refusal == nil, now.timeIntervalSince(woken.at) <= Self.patience { return .waking(woken.role) }
            var again = woken.refusal.map(RoleOffer.refused) ?? .noAnswer(woken.role)
            if turn == .done { again.lines = lines }
            return again
        }
        return turn == .done ? RoleOffer(lines: lines) : turn == .needsYou || turn == .asksYou ? .asksFirst : .busy
    }

    private func reach(_ pid: Int32) -> TmuxPane? {
        if let known = panes[pid] { return known }
        let found = pane(pid)
        panes[pid] = .some(found)
        return found
    }

    func assign(_ role: AgentRole, to row: AgentSessionRow) {
        // One role only: a second click changes nothing while the first is under way.
        guard choosable.remove(row.stableID) != nil, let session = row.session,
              let pane = reach(session.pid) else { return }
        woken[row.stableID] = (role, .now, nil)
        onChange?()
        let line = lines[role] ?? ""
        Task { [submit, id = row.stableID] in
            let refusal = await Task.detached(priority: .userInitiated) { submit(pane, session, line) }.value
            if let refusal {
                woken[id]?.refusal = refusal
                onChange?()
                return
            }
            try? await Task.sleep(for: .seconds(Self.patience + 1))
            onChange?()
        }
    }
}
