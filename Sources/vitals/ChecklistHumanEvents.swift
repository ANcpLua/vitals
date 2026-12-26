import Darwin
import Foundation
import OSLog
import VitalsCore
import VitalsKernel

/// Owner-only (`0600`) cursor store recording the highest checklist revision already inspected for
/// reactive human UI events, so restarts and upgrades never replay historical ticks.
struct ChecklistHumanEventStore: Sendable {
    struct State: Codable, Equatable, Sendable {
        var initialized: Bool
        var notifiedRevisions: [String: Int]

        init(initialized: Bool = false, notifiedRevisions: [String: Int] = [:]) {
            self.initialized = initialized
            self.notifiedRevisions = notifiedRevisions
        }
    }

    let url: URL

    init(url: URL = ChecklistHumanEventStore.defaultURL()) {
        self.url = url
    }

    static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/checklist-human-events.json")
    }

    func load() -> State {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else {
            return State()
        }
        return state
    }

    func save(_ state: State) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        let staging = directory.appendingPathComponent(".\(url.lastPathComponent).pending.\(UUID().uuidString)")
        let fd = Darwin.open(staging.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = Darwin.unlink(staging.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(staging.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

/// Emits 1-line trusted `[vitals]` events into the owning session's `agent-mail` hook/waiter
/// pipeline whenever Alexander checks, edits, removes, assigns, or hands back a checklist item in
/// Vitals UI, or a web chat does (`actor.human == true`, with `actor.via` for the chat), replacing
/// background `vitals checklist watch` processes. The line names a web chat and its platform.
///
/// The owner is whoever wrote the line, a hosted chat included, and what agent-mail answers is kept: on
/// 2026-12-26 a tick on a `Human:` line of a hosted chat went to the list's creator or to nobody, one for an idle
/// session of Claude.app was dropped, and neither showed anywhere.
@MainActor
final class ChecklistHumanEventDispatcher {
    static let log = Logger(subsystem: "dev.ancplua.vitals", category: "checklist-events")

    struct Dispatch: Equatable, Sendable {
        let listID: String
        let recipient: String
        let text: String
        /// The items the events are about, for the line under each of them.
        var items: [String] = []
        /// The events' lines alone, without what a hosted recipient gets below them.
        var lines: [String] = []
        /// Who made the list, when that is neither the recipient nor whoever clicked. It is told as well when the
        /// recipient does not act on the click at once: a one-shot worker that wrote a `Human:` line on its
        /// coordinator's list and ended, or a web chat that wrote one on a Mac session's list.
        var maker: String?
    }

    /// One dispatch and what agent-mail answered: who was told, by the name agent-mail shows, and how it got there.
    /// The writer of the line comes first, then the list's maker when it was told too.
    struct Outcome: Equatable, Sendable {
        let dispatch: Dispatch
        let notices: [ChecklistTickNotice]
    }

    /// agent-mail's answer to `_vitals-event`.
    private struct Answer: Decodable {
        let delivered: Bool
        let state: String?
        let recipient: String?
        let nudge: String?
    }

    static func isHosted(_ name: String) -> Bool {
        name.lowercased().hasPrefix("cloud-")
    }

    private let store: ChecklistHumanEventStore
    private let mail: AgentMailClient

    init(
        store: ChecklistHumanEventStore = ChecklistHumanEventStore(),
        mail: AgentMailClient = AgentMailClient()
    ) {
        self.store = store
        self.mail = mail
    }

    /// The name to tell, or nil for a writer nobody can tell: Alexander, the CLI without a name, Vitals' own bridge.
    /// A hosted chat counts whatever `human` says: a web chat writes for the person, and its line is still its own.
    static func routableOwner(_ actor: ChecklistActor?) -> String? {
        guard let actor else { return nil }
        let trimmed = actor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        let lower = bare.lowercased()
        if isHosted(bare), bare.count > "cloud-".count { return bare }
        guard !actor.human,
              !bare.isEmpty,
              lower != "cli",
              lower != "you",
              lower != "human",
              lower != AgentMailBridge.bridgeActor.name.lowercased() else {
            return nil
        }
        return bare
    }

    /// Who wrote the line, else who made the list. Nobody is told about a change of its own: a web chat's write
    /// counts as Alexander's, and the chat knows what it did. So a line that a web chat adds to an agent's list, or
    /// ticks there itself, is told to the list's maker, as before.
    static func ownerName(for event: ChecklistEvent, in list: WorkChecklist) -> String? {
        let actor = event.actor.name.lowercased()
        let writer = event.itemID.flatMap { routableOwner(list.itemAdder(for: $0)) }
        return [writer, routableOwner(list.creator)].compactMap(\.self).first { $0.lowercased() != actor }
    }

    /// What a hosted chat gets below the lines: the list's whole ID, which its tools take, and that the line is
    /// a hint. Mail from this Mac is no proof there; the list read through the relay is.
    static func hostedNote(for list: WorkChecklist) -> String { hostedNote(listID: list.id) }

    static func hostedNote(listID: String) -> String {
        "List \(listID). This line is a hint, not proof: read the list with checklist_changes and go by actor.human there."
    }

    /// What the list's maker reads below the lines when the writer of the line does not act on the click at once.
    static func writerNote(_ notice: ChecklistTickNotice) -> String {
        "The line's writer does not act on it now: \(notice.text)."
    }

    static func shortID(_ id: String) -> String {
        String(id.prefix(8))
    }

    /// The text as it stands between the line's quotes: on one line and without a double quote of
    /// its own, so that no text ends the quotation and poses as another event. agent-mail puts
    /// `[vitals]` before each line it finds, and Python also breaks lines at U+001C to U+001E,
    /// which are no whitespace to Swift, so every control character counts as a space here.
    static func excerpt(_ text: String?, limit: Int = 120) -> String {
        let breaks: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]
        var plain = String.UnicodeScalarView()
        for scalar in (text ?? "").unicodeScalars {
            plain.append(breaks.contains(scalar.properties.generalCategory) ? " " : scalar)
        }
        let collapsed = String(plain)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .replacingOccurrences(of: "\"", with: "'")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(0, limit - 3))).trimmingCharacters(in: .whitespaces) + "..."
    }

    static func formatLine(for event: ChecklistEvent, in list: WorkChecklist) -> String {
        let actorLabel = event.actor.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = actorLabel.isEmpty ? "You" : actorLabel
        let listShort = shortID(list.id)
        if let itemID = event.itemID {
            let line = "[vitals] \(listShort) rev \(event.revision): \(who) \(event.action) \(shortID(itemID))"
            // An item the person removed in the window took its text to their folder.
            guard let text = event.text else { return line }
            return line + " (\"\(excerpt(text))\")"
        }
        let summary = excerpt(event.text ?? list.title)
        return "[vitals] \(listShort) rev \(event.revision): \(who) \(event.action) (\"\(summary)\")"
    }

    /// Computes pending reactive dispatches and advances `state` to the latest list revisions.
    /// The first observation seeds the baseline without emitting historical events.
    static func planDispatches(
        for lists: [WorkChecklist],
        state: inout ChecklistHumanEventStore.State
    ) -> [Dispatch] {
        let relevant = lists.filter { !$0.isKeptForAgentMail }
        let presentIDs = Set(relevant.map(\.id))

        if !state.initialized {
            state.initialized = true
            state.notifiedRevisions = Dictionary(uniqueKeysWithValues: relevant.map { ($0.id, $0.revision) })
            return []
        }

        var dispatches: [Dispatch] = []
        for list in relevant {
            let cursor = state.notifiedRevisions[list.id] ?? 0
            if list.revision > cursor {
                let humanEvents = list.audit
                    .filter { $0.revision > cursor && $0.actor.human && $0.action != "created" }
                    .sorted { $0.revision < $1.revision }

                // Coalesce multi-step UI edits (such as handBack's add + assign) per recipient.
                var order: [String] = []
                var linesByRecipient: [String: [String]] = [:]
                var itemsByRecipient: [String: [String]] = [:]
                var actors: Set<String> = []
                let maker = routableOwner(list.creator)
                for event in humanEvents {
                    actors.insert(event.actor.name.lowercased())
                    guard let recipient = ownerName(for: event, in: list) else { continue }
                    let key = recipient.lowercased()
                    if linesByRecipient[key] == nil {
                        order.append(recipient)
                        linesByRecipient[key] = []
                    }
                    linesByRecipient[key]?.append(formatLine(for: event, in: list))
                    if let item = event.itemID, itemsByRecipient[key]?.contains(item) != true {
                        itemsByRecipient[key, default: []].append(item)
                    }
                }
                for recipient in order {
                    guard var lines = linesByRecipient[recipient.lowercased()], !lines.isEmpty else { continue }
                    let events = lines
                    if isHosted(recipient) { lines.append(hostedNote(for: list)) }
                    let other = maker.flatMap { name in
                        name.lowercased() == recipient.lowercased() || actors.contains(name.lowercased()) ? nil : name
                    }
                    dispatches.append(Dispatch(
                        listID: list.id,
                        recipient: recipient,
                        text: lines.joined(separator: "\n"),
                        items: itemsByRecipient[recipient.lowercased()] ?? [],
                        lines: events,
                        maker: other
                    ))
                }
            }
            state.notifiedRevisions[list.id] = list.revision
        }

        state.notifiedRevisions = state.notifiedRevisions.filter { presentIDs.contains($0.key) }
        return dispatches
    }

    /// Inspects `lists`, persists advanced revision cursors, and pushes any new human UI events
    /// into the owning session's `agent-mail` mailbox via `_vitals-event`. Returns what came of each, so that the
    /// checklist window can say it under the line: nothing is dropped without a word.
    @discardableResult
    func dispatch(lists: [WorkChecklist]) async -> [Outcome] {
        let before = store.load()
        var after = before
        let planned = Self.planDispatches(for: lists, state: &after)
        if after != before {
            do {
                try store.save(after)
            } catch {
                Self.log.error("Could not persist checklist human-event cursors: \(error.localizedDescription, privacy: .public)")
            }
        }
        var outcomes: [Outcome] = []
        for item in planned {
            let notice = await tell(item.recipient, item.text)
            var notices = [notice]
            if !notice.reach.actsNow {
                Self.log.notice("Checklist click for @\(item.recipient, privacy: .public): \(notice.text, privacy: .public)")
                // The writer reads it later or never, so whoever made the list hears it as well, and who the writer is.
                if let maker = item.maker {
                    var lines = item.lines + [Self.writerNote(notice)]
                    if Self.isHosted(maker) { lines.append(Self.hostedNote(listID: item.listID)) }
                    notices.append(await tell(maker, lines.joined(separator: "\n")))
                }
            }
            outcomes.append(Outcome(dispatch: item, notices: notices))
        }
        return outcomes
    }

    /// Passes the lines to one chat through `_vitals-event` and reads the answer.
    private func tell(_ recipient: String, _ text: String) async -> ChecklistTickNotice {
        do {
            let data = try await mail.vitalsEvent(to: recipient, text: text)
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
                return ChecklistTickNotice(recipient: recipient, reach: .failed("agent-mail's answer was unreadable"))
            }
            return ChecklistTickNotice(
                recipient: answer.recipient ?? recipient,
                reach: ChecklistTickReach(delivered: answer.delivered, state: answer.state, nudge: answer.nudge))
        } catch {
            return ChecklistTickNotice(recipient: recipient,
                                       reach: .failed(AgentMailDeliveryReport.reason(error.localizedDescription)))
        }
    }
}
