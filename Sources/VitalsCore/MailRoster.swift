import Foundation

/// One inbox as agent-mail's database holds it.
///
/// Vitals reads who works and who rests from here. Starting `agent-mail list` for it took 0.12 s of CPU
/// (measured 2026-12-24 at ab8ec6e, about three times that on the efficiency cores), and working agents change it
/// with every turn. agent-mail is asked only for what it alone knows: names, roles, sign-outs and
/// who stands above whom.
public struct MailInboxRow: Equatable, Sendable {
    /// `claude:<session>`, `agy:<conversation>`, `cloud:<label>`.
    public var id: String
    /// The original address, which never changes.
    public var name: String
    public var address: String
    /// Everything else that agent-mail makes the names, the roles and the sign-out from, as the database spells it.
    public var naming: [String]
    public var active: Bool
    /// When the registration lapses, in seconds since 1970 like the other times here.
    public var until: Double
    public var oneshot: Bool
    public var lastCall: Double
    public var unreadCount: Int
    public var openRequests: Int
    /// The process that waits for this chat's mail: nil without one, 0 when agent-mail did not note which it is.
    public var waiter: Int32?
    /// Whether this is the chat that no rule of agent-mail touches: the held row 0 of its table `names`. That
    /// row names a session, so the chat stays the one when Alexander renames it. Until 2026-12-26 the name
    /// `cordinator` was asked for as well, and the chat lost its place here with a new name.
    public var isUntouched: Bool

    public init(id: String, name: String, address: String = "", naming: [String] = [], active: Bool = false,
                until: Double = 0, oneshot: Bool = false, lastCall: Double = 0, unreadCount: Int = 0,
                openRequests: Int = 0, waiter: Int32? = nil, isUntouched: Bool = false) {
        self.id = id
        self.name = name
        self.address = address
        self.naming = naming
        self.active = active
        self.until = until
        self.oneshot = oneshot
        self.lastCall = lastCall
        self.unreadCount = unreadCount
        self.openRequests = openRequests
        self.waiter = waiter
        self.isUntouched = isUntouched
    }

    var harness: AgentHarness { AgentHarness(rawValue: String(id.prefix { $0 != ":" })) }
}

/// What an inbox does at one moment. The rules are agent-mail's own: `roster_json`, `reachable` and `waiter_live` in
/// its `mail_roster.py` and `CLOUD_LIVE_TTL` in its `mail.py`, read at dotfiles a0b113a (2026-12-24).
public struct MailInboxState: Equatable, Sendable {
    /// A hosted chat has no hook that says it is done, so it counts as working for ten minutes after its last call.
    static let hostedWork: Double = 600

    public let id: String
    public let name: String
    public let harness: AgentHarness
    /// In a turn, whatever its registration says.
    public let active: Bool
    public let live: Bool
    /// Within its registration. A Claude Code chat past it can still read mail: `AgentMailPeer.taking`.
    public let reachable: Bool
    /// Something waits for this chat's mail and starts a turn for it.
    public let wakes: Bool
    /// The chat that no rule touches is always on the relay's list, under whatever name it has.
    public let untouched: Bool
    public let lastCall: Double
    public let unreadCount: Int
    public let openRequests: Int

    /// - Parameter runs: Whether a process is still there.
    public init(_ row: MailInboxRow, now: Double, runs: (Int32) -> Bool) {
        let registered = row.until > now
        let hosted = row.harness == .cloud
        id = row.id
        name = row.name
        harness = row.harness
        active = row.active
        live = registered && (hosted ? row.lastCall > 0 && now - row.lastCall < Self.hostedWork : row.active)
        wakes = row.waiter.map { $0 <= 0 || runs($0) } == true
        let read = row.active || row.harness == .agy || (row.harness == .claude && wakes)
        reachable = registered && !row.oneshot && !hosted && read
        untouched = row.isUntouched
        lastCall = row.lastCall
        unreadCount = row.unreadCount
        openRequests = row.openRequests
    }

    /// When a state changes by time alone, without a write to the database. `@human` is left out: agent-mail renews
    /// that registration with each command of Vitals.
    static func end(of row: MailInboxRow, now: Double) -> Double? {
        guard row.id != "human:local" else { return nil }
        let end = row.harness == .cloud ? min(row.until, row.lastCall + hostedWork) : row.until
        return end > now ? end : nil
    }
}

/// One reading of the mail database.
public struct MailRosterReading: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        /// A name, a role, an orderer, a sign-out or an inbox is new or gone: ask agent-mail.
        case names
        /// Somebody started or finished a turn, waits for mail or stopped waiting: `states` has it.
        case states
    }

    public let states: [MailInboxState]
    public let nextExpiry: Double?
    private let naming: [[String]]

    public init(_ rows: [MailInboxRow], now: Double, runs: (Int32) -> Bool) {
        states = rows.map { MailInboxState($0, now: now, runs: runs) }
        nextExpiry = rows.compactMap { MailInboxState.end(of: $0, now: now) }.min()
        naming = rows.map { [$0.id, $0.name, $0.address, $0.oneshot ? "1" : "0", $0.isUntouched ? "1" : "0"] + $0.naming }
    }

    /// What is different from the reading before, nil when nothing is. A renewed registration is no change.
    public func change(since earlier: Self?) -> Change? {
        guard let earlier, earlier.naming == naming else { return .names }
        return earlier.states == states ? nil : .states
    }
}

extension AgentMailPeer {
    /// agent-mail also takes mail for an idle Claude Code chat whose registration has lapsed, as long as a process has
    /// its session open: nothing wakes it, and it reads the mail with its next turn. The database does not tell, so
    /// such a chat stays as agent-mail listed it, until it signs out and agent-mail is asked again. Until
    /// 2026-12-26 this reading closed its address two minutes after each turn, and **Mail queue** said otherwise.
    func taking(_ state: MailInboxState) -> AgentMailPeer {
        let hosted = harnessKind == .cloud
        let open = harnessKind == .claude && reachable && signedOut == nil && !oneshot
        let reads = state.reachable || open
        let local = harnessKind == .claude || harnessKind == .agy
        return AgentMailPeer(
            name: name, label: label, harness: harness, session: session, live: state.live, cwd: cwd,
            address: address, ref: ref, aliases: aliases, via: via,
            lastCallAt: hosted && state.lastCall > 0 ? Date(timeIntervalSince1970: state.lastCall) : nil,
            reachable: reads, signedOut: signedOut,
            unreadCount: hosted ? state.unreadCount : 0, openRequests: hosted ? state.openRequests : 0,
            reportTo: reportTo, reported: reported, chain: chain,
            parked: reads && local && !state.active && !state.wakes, oneshot: oneshot
        )
    }
}

extension [AgentMailPeer] {
    /// These agents as they are now. Nil when the database holds other inboxes than this list: then only agent-mail
    /// can name them.
    public func taking(_ states: [MailInboxState]) -> [AgentMailPeer]? {
        let now = Dictionary(states.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        guard now.count == count else { return nil }
        var result: [AgentMailPeer] = []
        result.reserveCapacity(count)
        for peer in self {
            guard let state = now["\(peer.harness):\(peer.session)"] else { return nil }
            result.append(peer.taking(state))
        }
        return result
    }
}

/// The relay's list of the inboxes that read mail now. agent-mail names them, once; who works, who waits and who
/// is gone from the list comes from the database after that. An idle Claude Code chat that nothing wakes stays as
/// agent-mail named it, for the reason at `AgentMailPeer.taking`.
public struct MailReachableRoster: Sendable {
    /// By original address, in lower case.
    private var named: [String: AgentMailReachablePeer] = [:]

    public init() {}

    /// Keeps agent-mail's answer and returns it in the order that `current` keeps too.
    public mutating func learn(_ peers: [AgentMailReachablePeer]) -> [AgentMailReachablePeer] {
        named = Dictionary(peers.map { (($0.name ?? $0.address).lowercased(), $0) }, uniquingKeysWith: { _, last in last })
        return Self.ordered(peers)
    }

    /// Nil when an inbox reads mail now that agent-mail has not named yet.
    public func current(_ states: [MailInboxState]) -> [AgentMailReachablePeer]? {
        var seen: Set<String> = []
        var result: [AgentMailReachablePeer] = []
        func add(_ state: MailInboxState) -> Bool {
            let key = state.name.lowercased()
            guard let peer = named[key], peer.harness == state.harness.rawValue, seen.insert(key).inserted else { return false }
            let parked = !state.wakes && (state.harness == .claude || state.harness == .agy)
            result.append(AgentMailReachablePeer(
                address: peer.address, harness: peer.harness, state: state.active ? "working" : parked ? "parked" : "waiting",
                name: peer.name, aliases: peer.aliases, folder: peer.folder, title: peer.title
            ))
            return true
        }
        for state in states where state.reachable || state.untouched {
            guard add(state) else { return nil }
        }
        // After the others, so that an older chat with the same name takes nobody's place.
        for state in states where !state.reachable && !state.untouched && state.harness == .claude { _ = add(state) }
        return Self.ordered(result)
    }

    /// Working ones first, as agent-mail has it, so that one list never goes out twice in two orders.
    private static func ordered(_ peers: [AgentMailReachablePeer]) -> [AgentMailReachablePeer] {
        peers.sorted {
            let working = ($0.state == "working", $1.state == "working")
            return working.0 != working.1 ? working.0 : $0.address.lowercased() < $1.address.lowercased()
        }
    }
}
