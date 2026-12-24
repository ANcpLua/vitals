import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

/// What an agent without a mail address offers on the board.
struct RoleOffer: Equatable, Sendable {
    /// The two buttons, Orchestrator and Worker.
    var choice = false
    /// What is to be said about it; empty when the buttons say it all.
    var note = ""

    static let choice = RoleOffer(choice: true)
    /// A prompt now would land in the middle of its work.
    static let busy = RoleOffer(note: "Busy. The choice comes when it waits for you.")
    /// A prompt now would answer its question.
    static let asksFirst = RoleOffer(note: "It asks you something in its terminal. The choice comes after your answer.")
    static func waking(_ role: AgentRole) -> RoleOffer { RoleOffer(note: "Woken as \(role.rawValue). Waiting for its name…") }
    /// Woken, and now it asks something itself, such as whether it may run `agent-mail`.
    static let asks = RoleOffer(note: "Woken. It asks something in its terminal.")
    static func noAnswer(_ role: AgentRole, choice: Bool) -> RoleOffer {
        RoleOffer(choice: choice, note: "No answer as \(role.rawValue) after a minute.")
    }
    static func refused(_ reason: TmuxPane.Refusal, choice: Bool) -> RoleOffer { RoleOffer(choice: choice, note: "Not woken. \(reason.rawValue).") }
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
    /// Whom a click made an orchestrator, by agent-mail's number. It calls them `local-45` like every chat that
    /// nobody stands above, so their name does not say it. The number stays after a `/clear`.
    private var appointed: Set<String>
    /// Sessions whose number is not known yet.
    private var appointing: Set<String> = []
    private let keep: (Set<String>) -> Void
    private let pane: (Int32) -> TmuxPane?
    private let submit: Submit
    var onChange: (() -> Void)?

    init(appointed: Set<String> = [], keep: @escaping (Set<String>) -> Void = { _ in },
         pane: @escaping (Int32) -> TmuxPane? = TmuxPane.of, submit: @escaping Submit = RoleDesk.type) {
        self.appointed = appointed
        self.keep = keep
        self.pane = pane
        self.submit = submit
    }

    /// The last look before the text and before the Return: the same session, idle and still not signed in.
    /// The row that was clicked is up to 5 s old.
    nonisolated static func type(_ line: String, into session: ClaudeSession, pane: TmuxPane) -> TmuxPane.Refusal? {
        pane.submit(line, to: session.pid) {
            guard let fresh = ClaudeSessionStore.load(home: ClaudeHome()).sessions
                .first(where: { $0.pid == session.pid && $0.sessionId == session.sessionId }) else { return false }
            return fresh.status == .idle && !RosterNames.isSignedIn(session.sessionId, in: MailDatabase.local.url)
        }
    }

    nonisolated static let type: Submit = { pane, session, line in type(line, into: session, pane: pane) }

    /// Whom a new worker reports to: every agent in the mail roster with orchestrator in one of its names, on the
    /// board or not, and those appointed here. agent-mail calls most of them by a number. The names are typed
    /// into a terminal, so only plain ones count.
    nonisolated static func orchestrators(in roster: [AgentMailPeer], appointed: Set<String> = []) -> [String] {
        roster.filter { peer in
            // Mail to a local agent that neither works nor waits for it is refused.
            guard peer.signedOut == nil, peer.harnessKind == .cloud || peer.live || peer.reachable else { return false }
            return appointed.contains(number(peer) ?? "")
                || ([peer.messagingName, peer.name, peer.label] + peer.aliases).contains { $0.localizedCaseInsensitiveContains("orchestrator") }
        }
        .map(\.messagingName).filter { $0.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private nonisolated static func number(_ peer: AgentMailPeer) -> String? {
        AgentRole.isNumbered(peer.address) ? peer.address.split(separator: "-").last.map(String.init) : nil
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
        for peer in roster where appointing.contains(peer.session) {
            guard let number = Self.number(peer) else { continue }
            appointing.remove(peer.session)
            appointed.insert(number)
            keep(appointed)
        }
        // Whoever carries out an order is none any more.
        let demoted = Set(roster.filter { AgentRole.of(address: $0.address) == .worker }.compactMap(Self.number)).intersection(appointed)
        if !demoted.isEmpty {
            appointed.subtract(demoted)
            keep(appointed)
        }
        orchestrators = Self.orchestrators(in: roster, appointed: appointed)
        let unlisted = model.rows.filter { model.place($0) == .unlisted }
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
            if let refusal = woken.refusal { return .refused(refusal, choice: turn == .done) }
            if turn == .needsYou || turn == .asksYou { return .asks }
            return now.timeIntervalSince(woken.at) > Self.patience ? .noAnswer(woken.role, choice: turn == .done) : .waking(woken.role)
        }
        return turn == .done ? .choice : turn == .needsYou || turn == .asksYou ? .asksFirst : .busy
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
        let line = Self.prompt(role, orchestrators: orchestrators)
        Task { [submit, id = row.stableID] in
            let refusal = await Task.detached(priority: .userInitiated) { submit(pane, session, line) }.value
            if let refusal {
                woken[id]?.refusal = refusal
                onChange?()
                return
            }
            if role == .orchestrator { appointing.insert(session.sessionId) } else { appointing.remove(session.sessionId) }
            onChange?()
            try? await Task.sleep(for: .seconds(Self.patience + 1))
            onChange?()
        }
    }
}
