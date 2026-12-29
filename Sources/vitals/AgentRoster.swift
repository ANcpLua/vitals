import Foundation
import VitalsCore
import VitalsKernel
import VitalsMail

/// The agents that agent-mail lists, and who of them asks a question, while the menu, **Agents** or a checklist window
/// shows them. Alexander's own mailbox is read by Pigeon alone: agent-mail hands a mail over once.
@MainActor
final class AgentRoster {
    private let client: AgentMailClient
    private let database: MailDatabase
    private var menuOpenedAt: ContinuousClock.Instant?
    private var menuOpen: Bool { menuOpenedAt != nil }
    private var checklistOpen = false
    private var agentsOpen = false
    private var observing = false
    private(set) var listing = false
    private var listAgain = false
    private lazy var observation = AgentMailObservation(database: database, includeInbox: false, apart: min(ScanPace.mail, pause)) { [weak self] roster, _ in
        switch roster {
        case .names: self?.namesPace.request()
        case .states: self?.statesPace.request()
        case nil: break
        }
    }
    /// A new name, role or sign-out: only agent-mail can tell what it is, and asking it starts a program.
    private lazy var namesPace = Paced { [weak self] in
        min(ScanPace.names, self?.pause ?? ScanPace.names)
    } action: { [weak self] in
        self?.refresh()
    }
    /// Working agents change who works with every turn. That comes from the reading that noticed it.
    private lazy var statesPace = Paced { [weak self] in
        guard let self else { return ScanPace.window }
        // The locked menu can stay open for days.
        return min(ScanPace.pause(menuOpenFor: menuOpenedAt.map { $0.duration(to: .now) }), pause)
    } action: { [weak self] in
        self?.readStates()
    }
    private let pause: Duration
    let questions: AgentQuestionsModel
    private(set) var peers: [AgentMailPeer] = []
    /// The roster on show is from before the mail store was watched again.
    var onStale: (() -> Void)?
    var onChange: (([AgentMailPeer]) -> Void)?

    init(client: AgentMailClient = AgentMailClient(), database: MailDatabase = .local, questions: AgentQuestionsModel? = nil,
         pause: Duration = ScanPace.window) {
        self.client = client
        self.database = database
        self.pause = pause
        self.questions = questions ?? AgentQuestionsModel(client: client)
    }

    func setMenuOpen(_ open: Bool) {
        guard open != menuOpen else { return }
        menuOpenedAt = open ? .now : nil
        update(opening: open)
    }

    func setChecklistOpen(_ open: Bool) {
        guard open != checklistOpen else { return }
        checklistOpen = open
        update(opening: open)
    }

    func setAgentsOpen(_ open: Bool) {
        guard open != agentsOpen else { return }
        agentsOpen = open
        update(opening: open)
    }

    private func update(opening: Bool) {
        // The checklist window shows agents' names. Their questions, and with them their transcripts, are read only
        // where questions show: the menu and Agents.
        questions.setPaused(!(menuOpen || agentsOpen))
        let shown = menuOpen || agentsOpen || checklistOpen
        if shown != observing {
            observing = shown
            resetPaces()
            if shown {
                onStale?()
                observation.start()
            } else {
                observation.stop()
            }
        } else if opening {
            resetPaces()
            refresh()
        }
    }

    private func resetPaces() {
        namesPace.reset()
        statesPace.reset()
    }

    private func refresh() {
        guard !listing else { listAgain = true; return }
        listing = true
        Task {
            defer {
                listing = false
                if listAgain { listAgain = false; refresh() }
            }
            // What cannot be read now is read with the next change; until then the last list stays.
            guard let listed = try? await client.roster(snapshot: true) else { return }
            show(observation.states.flatMap(listed.taking) ?? listed)
        }
    }

    private func readStates() {
        guard let states = observation.states, let updated = peers.taking(states) else { return namesPace.request() }
        show(updated)
    }

    private func show(_ updated: [AgentMailPeer]) {
        peers = updated
        questions.update(peers: updated)
        onChange?(updated)
    }
}
