import Foundation

/// What became of telling an agent that Alexander clicked on a checklist line it wrote, read from agent-mail's
/// answer to `_vitals-event`. On 2026-12-26 a tick on a `Human:` line reached neither a cloud session nor a session
/// of Claude.app, and nothing said so: the chat saw it 12.5 minutes later, after the five minutes the tick had
/// promised it.
public enum ChecklistTickReach: Equatable, Sendable {
    /// In a turn: its next step shows the click.
    case readsNow
    /// Idle, and the click started a turn for it.
    case woken
    /// Idle and nothing wakes it: it reads the click with its next turn.
    case nextTurn
    /// A Claude Code cloud session that agent-mail wakes once the relay has the click.
    case cloudSession
    /// A web chat, or a cloud session agent-mail can't wake: it reads the click at its next turn there.
    case hostedNextTurn
    /// agent-mail knows nobody by that name who could get it.
    case unreachable
    /// agent-mail gave no answer or an error.
    case failed(String)

    /// From the answer's `delivered`, `state` and, for a hosted chat, `nudge` (`none: …` or the session it wakes).
    public init(delivered: Bool, state: String?, nudge: String?) {
        guard delivered else {
            self = .unreachable
            return
        }
        switch state {
        case "delivered": self = .readsNow
        case "woke": self = .woken
        case "parked": self = .nextTurn
        case "queuedForRelay": self = (nudge.map { !$0.hasPrefix("none") } ?? false) ? .cloudSession : .hostedNextTurn
        default: self = .failed("agent-mail answered \(state ?? "nothing")")
        }
    }

    /// Whether the chat acts on the click without anybody starting its next turn.
    public var actsNow: Bool {
        switch self {
        case .readsNow, .woken, .cloudSession: true
        case .nextTurn, .hostedNextTurn, .unreachable, .failed: false
        }
    }

    /// Whether the chat has the click at all, now or with a later turn.
    public var gotIt: Bool {
        switch self {
        case .unreachable, .failed: false
        default: true
        }
    }

    /// What became of the click for one chat. It stands under the item before Alexander waits for what the agent
    /// does next. That nobody was told is said by ``ChecklistTickNotice/line(_:)``, which knows whether somebody else was.
    public func phrase(for name: String) -> String {
        switch self {
        case .readsNow: "@\(name) reads it now"
        case .woken: "@\(name) was woken"
        case .nextTurn: "Nothing wakes @\(name): they read this with their next turn"
        case .cloudSession: "@\(name) is woken through the relay"
        case .hostedNextTurn: "Nothing wakes @\(name): they read this at their next turn there"
        case .unreachable: "@\(name) can't be reached"
        case .failed(let why): "@\(name) was not told: \(why)"
        }
    }

    /// An SF Symbol, so the state has a shape beside its words.
    public var symbol: String {
        switch self {
        case .readsNow: "play.fill"
        case .woken, .cloudSession: "bell.fill"
        case .nextTurn, .hostedNextTurn: "moon.zzz"
        case .unreachable, .failed: "exclamationmark.triangle"
        }
    }
}

/// The line under a ticked item: whom Vitals told and what came of it.
public struct ChecklistTickNotice: Equatable, Sendable {
    public let recipient: String
    public let reach: ChecklistTickReach

    public init(recipient: String, reach: ChecklistTickReach) {
        self.recipient = recipient
        self.reach = reach
    }

    public var text: String { reach.phrase(for: recipient) }

    /// The line under an item for everybody Vitals tried to tell about the click: who acts on it now comes first.
    /// "nobody was told" stands there only when no chat has it: beside a list's maker that was told, an unreachable
    /// writer is just that.
    public static func line(_ notices: [ChecklistTickNotice]) -> String {
        let text = (notices.filter(\.reach.actsNow) + notices.filter { !$0.reach.actsNow }).map(\.text).joined(separator: "; ")
        let lost = !notices.contains(where: \.reach.gotIt) && notices.contains { $0.reach == .unreachable }
        return lost ? text + ", nobody was told" : text
    }

    /// The symbol for that line: of the first who acts now, else of the first told.
    public static func symbol(_ notices: [ChecklistTickNotice]) -> String {
        (notices.first(where: \.reach.actsNow) ?? notices.first)?.reach.symbol ?? "exclamationmark.triangle"
    }
}
