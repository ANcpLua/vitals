import Foundation
import VitalsCore

/// Who works, who rests and who reads mail comes from agent-mail's database; its program runs for a new name, role or
/// sign-out only. Synthetic inboxes throughout.
func runMailRosterChecks() {
    func expect(_ condition: Bool, _ message: String) { if !condition { fail("mail roster: \(message)") } }
    let now = 1_000_000.0
    let alive: (Int32) -> Bool = { $0 == 77 }
    func state(_ row: MailInboxRow, at time: Double = now) -> MailInboxState { MailInboxState(row, now: time, runs: alive) }
    func claude(_ session: String = "a", active: Bool = false, waiter: Int32? = nil) -> MailInboxRow {
        MailInboxRow(id: "claude:" + session, name: "claude-" + session, address: "local-" + session,
                     active: active, until: now + 60, waiter: waiter)
    }

    // The same rules as `reachable` and `roster_json` in agent-mail.
    expect(state(claude(active: true)).live && state(claude(active: true)).reachable, "a chat in a turn does not work")
    expect(!state(claude()).live && !state(claude()).reachable, "an idle chat that nobody wakes reads mail")
    expect(state(claude(waiter: 77)).reachable && !state(claude(waiter: 77)).live, "an idle chat with a waiter does not read mail")
    expect(state(claude(waiter: 0)).reachable, "a waiter without a noted process does not count")
    expect(!state(claude(waiter: 78)).reachable, "a waiter whose process is gone counts")
    expect(!state(claude(active: true), at: now + 60).live && !state(claude(waiter: 77), at: now + 60).reachable,
           "a lapsed registration counts")
    var once = claude(active: true)
    once.oneshot = true
    expect(state(once).live && !state(once).reachable, "a one-shot run reads mail")
    let agy = MailInboxRow(id: "agy:b", name: "neon-b", until: now + 60)
    expect(state(agy).reachable && !state(agy).live, "an idle agy chat does not read mail")
    let app = MailInboxRow(id: "app:c", name: "app-c", until: now + 60)
    expect(!state(app).reachable, "an idle app reads mail")
    let hosted = MailInboxRow(id: "cloud:web", name: "cloud-web", until: now + 9_000, lastCall: now - 599, unreadCount: 2, openRequests: 1)
    expect(state(hosted).live && !state(hosted, at: now + 1).live && !state(hosted).reachable,
           "a hosted chat does not work for ten minutes after its last call, or stands on the relay's own list")
    expect(!state(MailInboxRow(id: "cloud:new", name: "cloud-new", until: now + 9_000)).live, "a hosted chat without a call works")
    // agent-mail keeps the chat that no rule touches in row 0 of `names`. The row names a session, so
    // a new name changes nothing, and the old name alone gives another chat nothing.
    var kept = claude("k")
    kept.address = "Cordinator"
    kept.isUntouched = true
    expect(state(kept).untouched && !state(kept).reachable, "the chat that no rule touches is not known by its row")
    kept.address = "renamed"
    expect(state(kept).untouched, "the chat that no rule touches lost its place with a new name")
    kept.isUntouched = false
    kept.address = "cordinator"
    expect(!state(kept).untouched, "a chat that only has the name counts as the one no rule touches")

    // What starts agent-mail.
    func reading(_ rows: [MailInboxRow], at time: Double = now) -> MailRosterReading { MailRosterReading(rows, now: time, runs: alive) }
    func change(_ edit: (inout MailInboxRow) -> Void) -> MailRosterReading.Change? {
        var row = claude(waiter: 77)
        let before = reading([row])
        edit(&row)
        return reading([row]).change(since: before)
    }
    expect(reading([]).change(since: nil) == .names, "the first reading does not ask")
    expect(change { $0.until += 60 } == nil, "a renewed registration counts as a change")
    expect(change { $0.active = true } == .states && change { $0.waiter = nil } == .states, "a turn starts agent-mail")
    expect(change { $0.lastCall = now } == .states && change { $0.unreadCount = 1 } == .states, "a call or unread mail starts agent-mail")
    expect(change { $0.naming = ["localWorker-45"] } == .names && change { $0.address = "x" } == .names
           && change { $0.oneshot = true } == .names && change { $0.isUntouched = true } == .names,
           "a new name or role does not start agent-mail")
    expect(reading([claude(), agy]).change(since: reading([claude()])) == .names, "a new inbox does not start agent-mail")
    expect(reading([claude()], at: now + 60).change(since: reading([claude(waiter: 77)])) == .states, "a lapse starts agent-mail")

    // When time alone changes something.
    let human = MailInboxRow(id: "human:local", name: "human", active: true, until: now + 5)
    expect(reading([claude(), hosted, human]).nextExpiry == now + 1, "a hosted chat's ten minutes do not end by themselves")
    expect(reading([human]).nextExpiry == nil, "the registration of @human, which Vitals renews itself, sets a timer")
    expect(reading([claude()], at: now + 60).nextExpiry == nil, "a lapsed registration sets a timer")

    // What a chat leaves behind when it is ended.
    func leaves(_ unread: Int, _ json: String = "") -> String? {
        let peer = try? JSONDecoder().decode(AgentMailPeer.self, from: Data(#"{"name":"n","label":"n","harness":"agy","session":"s","live":true,"cwd":""\#(json)}"#.utf8))
        return peer?.leftBehind(unread: unread)
    }
    expect(leaves(0) == nil && leaves(0, #","reportTo":"@boss","reported":true"#) == nil && leaves(0, #","reportTo":"@boss""#) == nil,
           "a chat that owes nothing leaves something behind")
    expect(leaves(1) == "1 unread mail" && leaves(2, #","reportTo":"@boss","reported":false"#) == "2 unread mails, a report owed",
           "Exit does not say what a chat leaves behind")

    // The panel's list keeps agent-mail's names and takes the rest from the database.
    let listed = [
        AgentMailPeer(name: "claude-a", label: "A", harness: "claude", session: "a", live: true, cwd: "/work", address: "local-45", aliases: ["old"],
                      reportTo: "@local-44", reported: false, chain: ["@local-44", "@local-45"]),
        AgentMailPeer(name: "cloud-web", label: "web", harness: "cloud", session: "web", live: false, cwd: "", via: "claude.ai"),
    ]
    expect((try? JSONDecoder().decode([AgentMailPeer].self, from: JSONEncoder().encode(listed))) == listed, "a saved roster lost a field")
    let taken = listed.taking(reading([claude(waiter: 77), hosted]).states)
    expect(taken?[0].address == "local-45" && taken?[0].aliases == ["old"] && taken?[0].chain == ["@local-44", "@local-45"] && taken?[0].reportTo == "@local-44" && taken?[0].reported == false
           && taken?[0].live == false && taken?[0].reachable == true
           && taken?[0].lastCallAt == nil, "an agent lost its name or its orderer, or kept its old state")
    expect(taken?[1].live == true && taken?[1].via == "claude.ai" && taken?[1].unreadCount == 2 && taken?[1].openRequests == 1
           && taken?[1].lastCallAt == Date(timeIntervalSince1970: now - 599), "a hosted chat kept its old state")
    expect(listed.taking(reading([claude()]).states) == nil && listed.taking(reading([claude(), agy]).states) == nil
           && listed.taking([]) == nil, "a list of other inboxes was taken for this one")
    // An idle session that nothing wakes: agent-mail takes its mail while a process has it open, also once its
    // registration has lapsed. The database must not close an address that agent-mail lists as open.
    func reach(_ listed: AgentMailPeer, _ row: MailInboxRow, at time: Double = now) -> AgentMailReach? {
        [listed].taking([MailInboxState(row, now: time, runs: alive)]).map { AgentMailReach($0[0]) }
    }
    func session(live: Bool = false, reachable: Bool = true, parked: Bool = false, oneshot: Bool = false, ended: Bool = false) -> AgentMailPeer {
        AgentMailPeer(name: "claude-a", label: "A", harness: "claude", session: "a", live: live, cwd: "/work", reachable: reachable,
                      signedOut: ended ? Date(timeIntervalSince1970: now) : nil, parked: parked, oneshot: oneshot)
    }
    expect(reach(session(parked: true), claude()) == .nextTurn && reach(session(parked: true), claude(), at: now + 600) == .nextTurn
           && reach(session(live: true), claude(), at: now + 600) == .nextTurn, "an open session that nothing wakes lost its address")
    expect(reach(session(parked: true), claude(waiter: 77)) == .wakes && reach(session(parked: true), claude(active: true)) == .readsNow,
           "a session that is woken or works still waits for its next turn")
    expect(reach(session(reachable: false), claude()) == AgentMailReach.none(.closed)
           && reach(session(ended: true), claude()) == AgentMailReach.none(.ended)
           && reach(session(live: true, oneshot: true), claude()) == AgentMailReach.none(.oneShot),
           "a session that is gone, or a one-shot run that is over, takes mail")
    let neon = AgentMailPeer(name: "neon-b", label: "B", harness: "agy", session: "b", live: true, cwd: "/work")
    expect(reach(neon, agy) == .nextTurn && reach(neon, agy, at: now + 60) == AgentMailReach.none(.closed),
           "an agy chat without a waiter is said to be woken, or keeps its address after its registration")

    // The relay's list.
    var relay = MailReachableRoster()
    expect(relay.current(reading([claude(active: true)]).states) == nil, "an inbox that agent-mail never named has a name")
    let answer = relay.learn([
        AgentMailReachablePeer(address: "zeta", harness: "claude", state: "working", name: "Claude-A", folder: "work"),
        AgentMailReachablePeer(address: "neon-b", harness: "agy", state: "parked"),
    ])
    let both = [claude(active: true), agy, hosted]
    expect(relay.current(reading(both).states) == answer, "agent-mail's answer and the database's differ without a change")
    expect(relay.current(reading([claude(waiter: 77), agy, hosted]).states)?.map(\.address) == ["neon-b", "zeta"],
           "the relay's list is not in one order")
    func rested(_ rows: [MailInboxRow], at time: Double = now) -> [String]? {
        relay.current(reading(rows, at: time).states)?.map { "\($0.address) \($0.state)" }
    }
    expect(rested([claude(), agy]) == ["neon-b parked", "zeta parked"] && rested([claude(), agy], at: now + 600) == ["zeta parked"],
           "an open session that nothing wakes fell off the relay's list, or an agy chat stays after its registration")
    expect(rested([claude(waiter: 77)]) == ["zeta waiting"], "a session that mail wakes is said to be parked")
    var older = claude("old")
    older.name = "claude-a"
    expect(rested([older, claude(active: true)]) == ["zeta working"], "an older chat with the same name took a working one's place")
    expect(rested([claude(active: true), claude("gone")]) == ["zeta working"], "an idle chat that agent-mail did not name is on the relay's list")
    expect(relay.current(reading(both).states)?.first?.folder == "work", "an inbox that came back has to be named again")
    expect(relay.current(reading(both + [claude("new", active: true)]).states) == nil, "a new inbox goes out without a name")
    var apart = claude()
    apart.address = "renamed"
    apart.isUntouched = true
    expect(relay.current(reading([apart]).states)?.map(\.state) == ["parked"],
           "the chat that no rule touches fell off the relay's list under a new name")

    // Seventeen agents that start and end a turn each second, for a minute.
    var asked = 0
    var seen: MailRosterReading?
    for second in 0..<60 {
        let next = reading((0..<17).map { claude("\($0)", active: ($0 + second) % 2 == 0, waiter: 77) })
        if next.change(since: seen) == .names { asked += 1 }
        seen = next
    }
    expect(asked == 1, "working agents ran agent-mail \(asked) times in a minute, not once")
    // agent-mail itself may take half a second and the reading before it 0.06 s. A reading that waits for its distance
    // comes before the pause of the names is over, or long after it.
    expect(ScanPace.names + .milliseconds(560) + ScanPace.names / 10 < .seconds(3)
           && ScanPace.mail * 11 / 10 + ScanPace.burst * 11 / 10 + .milliseconds(560) < .seconds(3), "a new name can take three seconds")
    print("ok    mail roster: who works comes from the database, agent-mail runs for names, roles and sign-outs")
}
