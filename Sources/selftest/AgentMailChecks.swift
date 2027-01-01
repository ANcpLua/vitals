import Foundation
import VitalsCore
import VitalsKernel

private struct MailCheckFailure: LocalizedError {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}

func runAgentMailChecks() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("vitals-mail-\(UUID().uuidString)")
    try manager.createDirectory(at: root, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    let helper = root.appendingPathComponent("test agent-mail")
    let fixture = #"""
    #!/usr/bin/python3
    import json, sys
    args = sys.argv[1:]
    body = sys.stdin.buffer.read().decode("utf-8")
    if args == ["list", "--json"] and not body:
        sys.stderr.write("fixture diagnostic\n" * 8000)
        result = [{"name":"fixture-one","label":"Build review","harness":"other",
                   "session":"sample-session","live":True,"cwd":"/tmp/" + "a"*100000}]
    elif args == ["list", "--json", "--snapshot", "--reachable"] and not body:
        result = [{"address":"fixture-one","harness":"claude","state":"working","folder":"repo","title":"Build review"},
                  {"address":"human","harness":"human","state":"working"}]
    elif args == ["--human","read"] and not body:
        result = [{"from":"fixture-one","text":"plain"},
                  {"kind":"dead_letter","dead":"request expired","id":"sample-letter","recipient":"fixture-one","preview":"status?"},
                  {"from":"fixture-two","text":"question","reply_id":"sample-id"}]
    elif args == ["--human","send","--request-reply","--","@fixture-one"]:
        assert body == "-option 📡\n'quote' $(fixture)\n"
        result = {"acceptedByLocalInbox":["fixture-one"]}
    elif args == ["--human","all","--request-reply"] and body == "status":
        result = {"acceptedByLocalInbox":["fixture-one","fixture-two"]}
    elif args == ["--human","reply","--","sample-id"] and body == "answer":
        result = {"acceptedByLocalInbox":["fixture-two"],"inReplyTo":"sample-id"}
    elif args == ["--human","send","--","@gone"]:
        sys.stderr.write("agent-mail: no unique live recipient\n")
        sys.exit(1)
    elif args == ["--human","all"] and body == "malformed":
        print("{}")
        sys.exit(0)
    else:
        sys.stderr.write("Unexpected fixture arguments or input")
        sys.exit(2)
    print(json.dumps(result))
    """#
    try Data(fixture.utf8).write(to: helper)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let client = AgentMailClient(executable: helper)
    let roster = try await client.roster()
    guard roster.count == 1, roster[0].id == "fixture-one", roster[0].label == "Build review",
          roster[0].harness == "other", roster[0].session == "sample-session", roster[0].live,
          roster[0].cwd.count == 100005 else { throw MailCheckFailure("roster") }
    // A roster from before agent-mail named sessions has no address; a newer one does.
    let named = try JSONDecoder().decode([AgentMailPeer].self, from: Data(#"""
    [{"name":"claude-example-0123456789","address":"onboarding","ref":"00cf40","aliases":["consoleapp1-56"],
      "label":"onboarding","harness":"claude","session":"sample","live":true,"cwd":"/tmp"},
     {"name":"cloud-gemini-skillcheck-4m9x","address":"cloud-gemini-skillcheck-4m9x","ref":"92ae49","aliases":[],
      "label":"gemini-skillcheck-4m9x","harness":"cloud","session":"gemini-skillcheck-4m9x","live":false,"cwd":"",
      "via":"gemini-web","lastCallAt":"2026-12-07T21:29:42Z"}]
    """#.utf8))
    let expectedLastCall = GeminiSessionParser.parseTimestamp("2026-12-07T21:29:42Z")
    guard roster[0].address.isEmpty, roster[0].aliases.isEmpty, roster[0].messagingName == "fixture-one",
          roster[0].harnessKind == .other("other"), roster[0].harnessKind.rawValue == "other",
          !roster[0].hasRedundantCloudLabel,
          roster[0].via == nil, roster[0].lastCallAt == nil,
          named.count == 2,
          let peer = named.first, peer.harnessKind == .claude, peer.messagingName == "onboarding", peer.ref == "00cf40",
          ["@onboarding", "Onboarding", "consoleapp1-56", "@claude-example-0123456789", "onboarding [00cf40]"]
            .allSatisfy(peer.answers(to:)),
          !peer.answers(to: "onboarding [ffffff]"), !peer.answers(to: "other"),
          try JSONDecoder().decode(AgentMailPeer.self, from: JSONEncoder().encode(peer)) == peer,
          let cloudPeer = named.last, cloudPeer.harnessKind == .cloud, cloudPeer.hasRedundantCloudLabel,
          AgentHarness(rawValue: "agy") == .agy, AgentHarness(rawValue: "app") == .app,
          cloudPeer.via == "gemini-web", cloudPeer.lastCallAt == expectedLastCall,
          try JSONDecoder().decode(AgentMailPeer.self, from: JSONEncoder().encode(cloudPeer)) == cloudPeer else {
        throw MailCheckFailure("session names")
    }
    try checkAuthorsAreCheap()
    let reachable = try await client.reachableRoster()
    guard reachable == [AgentMailReachablePeer(address: "fixture-one", harness: "claude", state: "working",
                                               folder: "repo", title: "Build review"),
                        AgentMailReachablePeer(address: "human", harness: "human", state: "working")],
          let shortForm = String(data: try JSONEncoder().encode(reachable[1]), encoding: .utf8),
          !shortForm.contains("folder"), !shortForm.contains("title") else {
        throw MailCheckFailure("reachable roster")
    }
    let messages = try await client.read()
    // A dead letter has neither `from` nor `text`. It made the whole read unreadable; now it is a line from agent-mail,
    // because agent-mail deletes it once read and a request that its recipient closed is told nowhere else.
    let letter = AgentMailMessage(from: "agent-mail", text: "Your mail to @fixture-one reached nobody: request expired. It began: “status?”")
    guard messages == [AgentMailMessage(from: "fixture-one", text: "plain"), letter,
                       AgentMailMessage(from: "fixture-two", text: "question", replyID: "sample-id")],
          letter.isRecord, !messages[0].isRecord,
          AgentMailMessage.record(kind: "released", recipient: "x", dead: nil, preview: nil) == nil else {
        throw MailCheckFailure("inbox: \(messages)")
    }
    let sent = try await client.send(to: "fixture-one", text: "-option 📡\n'quote' $(fixture)\n", requestReply: true)
    let all = try await client.broadcast(text: "status", requestReply: true)
    let reply = try await client.reply(to: "sample-id", text: "answer")
    guard sent.acceptedByLocalInbox == ["fixture-one"], sent.inReplyTo == nil,
          all.acceptedByLocalInbox == ["fixture-one", "fixture-two"],
          reply.acceptedByLocalInbox == ["fixture-two"], reply.inReplyTo == "sample-id" else {
        throw MailCheckFailure("delivery receipts")
    }
    do {
        _ = try await client.send(to: "@gone", text: "hello")
        throw MailCheckFailure("expected a failed send")
    } catch AgentMailError.failed(let detail) where detail == "agent-mail: no unique live recipient" {}
    do {
        _ = try await client.broadcast(text: "malformed")
        throw MailCheckFailure("expected an invalid receipt")
    } catch AgentMailError.invalidResponse {}
    do {
        _ = try await client.send(to: "fixture-one", text: String(repeating: "📡", count: 4001))
        throw MailCheckFailure("expected UTF-8 byte limit")
    } catch AgentMailError.invalidMessage {}
    print("ok    agent-mail roster, human delivery, tracked replies and error feedback")
    try checkAudienceAndReceipt()
    try checkTickNotice()
}

/// Who a message from the window goes to, who is left out and what the receipt says. On 2026-12-26 "All agents"
/// offered a session of Claude.app whose address agent-mail had closed, left the project's hosted coordinator out
/// as quiet without a word, and named the recipients by addresses the list does not show.
private func checkAudienceAndReceipt() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
    func chat(_ name: String, harness: String = "claude", live: Bool = false, reachable: Bool = false, parked: Bool = false,
              oneshot: Bool = false, signedOut: Date? = nil, lastCall: Date? = nil) -> AgentMailPeer {
        AgentMailPeer(name: name, label: name, harness: harness, session: name, live: live, cwd: "/example",
                      address: "local-" + name, lastCallAt: lastCall, reachable: reachable, signedOut: signedOut,
                      parked: parked, oneshot: oneshot)
    }
    let roster = [
        chat("working", live: true, reachable: true),
        chat("waiter", reachable: true),
        chat("desktop", reachable: true, parked: true),
        chat("closed"),
        chat("ended", signedOut: ago(30)),
        chat("run-over", oneshot: true),
        chat("run", live: true, oneshot: true),
        chat("child", harness: "agy", live: true, reachable: true),
        chat("sleeper", reachable: true),
        chat("child-closed", harness: "agy"),
        chat("coordinator", harness: "cloud", lastCall: ago(90)),
        chat("old", harness: "cloud", lastCall: ago(4_320)),
        chat("notes", harness: "cloud", lastCall: ago(4_320)),
        chat("human", harness: "human", live: true),
    ]
    let reach = Dictionary(uniqueKeysWithValues: roster.map { ($0.name, AgentMailReach($0)) })
    guard reach["working"] == .readsNow, reach["waiter"] == .wakes, reach["desktop"] == .nextTurn,
          reach["closed"] == AgentMailReach.none(.closed), reach["ended"] == AgentMailReach.none(.ended),
          reach["run-over"] == AgentMailReach.none(.oneShot), reach["run"] == .readsNow,
          reach["coordinator"] == .hosted, reach["working"]?.phrase == nil,
          reach["desktop"]?.phrase == "Reads it with their next message", reach["closed"]?.takesMail == false else {
        throw MailCheckFailure("how mail reaches an inbox: \(reach)")
    }
    // A roster from an agent-mail before 2026-12-26 has no `parked`: an idle session of Claude.app is out of reach there.
    let older = try JSONDecoder().decode(AgentMailPeer.self, from: Data(
        #"{"name":"claude-x","label":"x","harness":"claude","session":"s","live":false,"cwd":"/x","reachable":false}"#.utf8))
    let newer = try JSONDecoder().decode(AgentMailPeer.self, from: Data(
        #"{"name":"claude-x","label":"x","harness":"claude","session":"s","live":false,"cwd":"/x","reachable":true,"parked":true}"#.utf8))
    guard AgentMailReach(older) == AgentMailReach.none(.closed), AgentMailReach(newer) == .nextTurn,
          try JSONDecoder().decode(AgentMailPeer.self, from: JSONEncoder().encode(newer)) == newer else {
        throw MailCheckFailure("the roster's parked field")
    }

    let activity = AgentMailActivity(subagentSessions: ["child", "child-closed"], lastActive: [
        "working": ago(1), "waiter": ago(10), "desktop": ago(20), "closed": ago(5), "ended": ago(31),
        "child": ago(2), "sleeper": ago(200), "coordinator": ago(90), "old": ago(4_320), "notes": ago(4_320), "child-closed": ago(3),
    ])
    func audience(_ filter: AgentMailRecipientFilter) -> (to: [String], out: [String]) {
        let found = AgentMailRecipients.audience(roster, activity: activity, filter: filter, now: now)
        return (found.members.map(\.peer.name), found.leftOut.map { "\($0.peer.name): \($0.reason(now: now))" })
    }
    let filtered = audience(AgentMailRecipientFilter())
    let unfiltered = audience(AgentMailRecipientFilter(skipSubagents: false, skipQuiet: false))
    guard audience(AgentMailRecipientFilter(skipWeb: true)).to == ["working", "run", "waiter", "desktop"],
          audience(AgentMailRecipientFilter(skipWeb: true, chosen: ["coordinator"])).to.contains("coordinator") else {
        throw MailCheckFailure("Ignore all web agents keeps a web chat, or drops one that was chosen")
    }
    // Only the chats that Alexander named: the rest is gone without a word, and the other filters hold for the named ones.
    func named(_ name: String, _ address: String, harness: String = "claude") -> AgentMailPeer {
        AgentMailPeer(name: name, label: name, harness: harness, session: name, live: false, cwd: "/example", address: address, reachable: true)
    }
    let mixed = [named("waiter", "river"), named("desktop", "local-05"), named("sleeper", "stone", harness: "agy"), named("child", "local-06", harness: "agy"),
                 named("coordinator", "cloud-07", harness: "cloud")]
    func onlyNamed(_ filter: AgentMailRecipientFilter) -> [[String]] {
        let found = AgentMailRecipients.audience(mixed, activity: activity, filter: filter, now: now)
        return [found.members.map(\.peer.messagingName), found.leftOut.map { "\($0.peer.messagingName): \($0.reason(now: now))" }]
    }
    guard onlyNamed(AgentMailRecipientFilter(onlyNamed: true)) == [["river"], ["stone: quiet for 3 h"]],
          onlyNamed(AgentMailRecipientFilter(skipQuiet: false, onlyNamed: true, chosen: ["desktop"])) == [["river", "local-05", "stone"], []] else {
        throw MailCheckFailure("Only renamed: \(onlyNamed(AgentMailRecipientFilter(onlyNamed: true)))")
    }
    // Nobody is offered whom agent-mail can't reach, with or without filters; the hosted chat, 90 minutes after its
    // last call, is no quiet agent; an agent out of reach that worked five minutes ago is named, an ended one is not.
    // A subagent out of reach is named only while subagents are not ignored.
    guard filtered.to == ["working", "run", "waiter", "desktop", "coordinator", "notes", "old"],
          filtered.out == ["child: subagent", "closed: idle, and agent-mail has closed their address", "sleeper: quiet for 3 h"],
          unfiltered.to == ["working", "child", "run", "waiter", "desktop", "coordinator", "sleeper", "notes", "old"],
          unfiltered.out == ["child-closed: idle, and agent-mail has closed their address",
                             "closed: idle, and agent-mail has closed their address"] else {
        throw MailCheckFailure("who gets a message and who is left out: \(filtered) \(unfiltered)")
    }

    let report = AgentMailDeliveryReport(entries: [
        .init(name: "localOrchestrator-01", outcome: .accepted(state: "delivered", nudge: nil)),
        .init(name: "cordinator", outcome: .accepted(state: "woke", nudge: nil)),
        .init(name: "localOrchestrator-03", outcome: .accepted(state: "parked", nudge: nil)),
        .init(name: "cloud-01", hosted: true, outcome: .accepted(state: "queuedForRelay", nudge: "none: no session known")),
        .init(name: "cloud-12", hosted: true, outcome: .accepted(state: "queuedForRelay", nudge: "session_01, once the relay has the mail")),
        .init(name: "cloud-13", hosted: true, outcome: .accepted(
            state: "queuedForRelay", nudge: "session_02, once the relay has the mail. The last one failed (2026-12-25T23:00:00Z): no answer")),
        .init(name: "localWorker-35", outcome: .refused("agent-mail: no unique live recipient; use an address from agent-mail list")),
        .init(name: "localWorker-36", outcome: .accepted(state: "delivered", nudge: nil)),
    ], signed: true, leftOut: [("localOrchestrator-09", "quiet for 3 h")])
    let expected = """
        Sent to 7 of 8.
        Reads it now: @localOrchestrator-01, @localWorker-36.
        Woken for it: @cordinator.
        Waits for their next message: @localOrchestrator-03.
        Waits at the relay for their next turn there, as peer mail only because the relay carries no signature: @cloud-01.
        At the relay, and agent-mail wakes their cloud session, as peer mail only because the relay carries no signature: @cloud-12.
        At the relay; agent-mail tries to wake their cloud session, which failed the last time, as peer mail only because the relay carries no signature: @cloud-13.
        Not sent: @localWorker-35 (no unique live recipient).
        Left out: @localOrchestrator-09 (quiet for 3 h).
        """
    // Every recipient stands in exactly one sentence, and a hosted one without a state in its receipt is still hosted.
    var unsigned = report
    unsigned.signed = false
    let once = report.entries.allSatisfy { entry in report.text.components(separatedBy: "@" + entry.name).count == 2 }
    let stateless = AgentMailDeliveryReport(entries: [.init(name: "cloud-01", hosted: true, outcome: .accepted(state: nil, nudge: nil))], signed: true)
    guard once, !unsigned.text.contains("peer mail"),
          stateless.text == "Waits at the relay for their next turn there, as peer mail only because the relay carries no signature: @cloud-01." else {
        throw MailCheckFailure("the receipt names a recipient twice or loses the remark on peer mail:\n\(report.text)\n\(stateless.text)")
    }
    let single = AgentMailDeliveryReport(entries: [.init(name: "localOrchestrator-01", outcome: .accepted(state: nil, nudge: nil))])
    let nobody = AgentMailDeliveryReport(entries: [.init(name: "gone", outcome: .refused("The agent left.\nTry again."))])
    guard report.text == expected, single.text == "Accepted: @localOrchestrator-01.",
          nobody.text == "No inbox accepted the message.\nNot sent: @gone (The agent left).",
          AgentMailDeliveryReport().text == "No inbox accepted the message.",
          AgentMailDeliveryReport.reason("Cannot launch executable at /x.") == "Cannot launch executable at /x" else {
        throw MailCheckFailure("the receipt:\n\(report.text)\n\(single.text)\n\(nobody.text)")
    }
    print("ok    Message agents: who is reached and how, who is left out, and a receipt for every recipient")
}

/// What Vitals says under a checklist line after Alexander's click, from agent-mail's answer to `_vitals-event`.
/// Until 2026-12-26 the answer was thrown away: a tick for a chat that nothing wakes looked like any other.
func checkTickNotice() throws {
    func notice(_ delivered: Bool, _ state: String?, nudge: String? = nil) -> ChecklistTickNotice {
        ChecklistTickNotice(recipient: "localWorker-07", reach: ChecklistTickReach(delivered: delivered, state: state, nudge: nudge))
    }
    let said = [
        notice(true, "delivered"), notice(true, "woke"), notice(true, "parked"),
        notice(true, "queuedForRelay", nudge: "session_01, once the relay has the mail"),
        notice(true, "queuedForRelay", nudge: "none: agent-mail knows no cloud session for this chat"),
        notice(true, "queuedForRelay"), notice(false, "notReachable"), notice(true, "held"),
    ]
    guard said.map(\.text) == [
        "@localWorker-07 reads it now",
        "@localWorker-07 was woken",
        "Nothing wakes @localWorker-07: they read this with their next turn",
        "@localWorker-07 is woken through the relay",
        "Nothing wakes @localWorker-07: they read this at their next turn there",
        "Nothing wakes @localWorker-07: they read this at their next turn there",
        "@localWorker-07 can't be reached",
        "@localWorker-07 was not told: agent-mail answered held",
    ], said.map(\.reach.actsNow) == [true, true, false, true, false, false, false, false],
       said[2].reach.symbol == "moon.zzz", said[6].reach.symbol == "exclamationmark.triangle" else {
        throw MailCheckFailure("what a click's notice says: \(said.map(\.text))")
    }
    // The writer does not act at once and the list's maker was told too: who acts now stands first.
    let both = [said[4], ChecklistTickNotice(recipient: "coord1", reach: .woken)]
    guard ChecklistTickNotice.line(both) == "@coord1 was woken; Nothing wakes @localWorker-07: they read this at their next turn there",
          ChecklistTickNotice.symbol(both) == "bell.fill", ChecklistTickNotice.symbol([said[6]]) == "exclamationmark.triangle",
          ChecklistTickNotice.line([said[0]]) == said[0].text,
          // "nobody was told" only when no chat has the click.
          ChecklistTickNotice.line([said[6]]) == "@localWorker-07 can't be reached, nobody was told",
          ChecklistTickNotice.line([said[6], ChecklistTickNotice(recipient: "coord1", reach: .readsNow)])
              == "@coord1 reads it now; @localWorker-07 can't be reached",
          ChecklistTickNotice.line([said[6], ChecklistTickNotice(recipient: "coord1", reach: .nextTurn)])
              == "@localWorker-07 can't be reached; Nothing wakes @coord1: they read this with their next turn",
          ChecklistTickNotice.line([said[7]]) == said[7].text else {
        throw MailCheckFailure("the line for two who were told: \(ChecklistTickNotice.line(both))")
    }
    print("ok    checklist click: the line under it says whom Vitals told and whether that chat acts on it now")
}

/// The open checklist window looks up the author of each list among all inboxes with every drawing. On
/// 2026-12-24 that spelled each name out anew and took 9 to 13 % of a core.
private func checkAuthorsAreCheap() throws {
    func inbox(_ number: Int) -> AgentMailPeer {
        AgentMailPeer(name: "claude-example-folder-\(number)", label: "", harness: "claude", session: "s\(number)", live: false, cwd: "/example",
                      address: "local-\(number)", aliases: ["example-folder-\(number)", "An earlier title \(number)"])
    }
    func cpu() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
    let inboxes = (0..<200).map(inbox)
    let authors = (0..<100).map { ChecklistActor(name: $0.isMultiple(of: 2) ? "local-\(199 - $0)" : "gone-\($0)", human: false) }
    let begun = cpu()
    let live = authors.filter { WorkChecklist.displayCreator($0, peers: inboxes).label.hasPrefix("@") }.count
    let spent = cpu() - begun
    // 0.4 ms in a release build. The way before took 0.7 s in a debug build.
    guard live == 50, spent < 0.1 else {
        throw MailCheckFailure("100 authors among 200 inboxes took \(spent) s of CPU, \(live) found")
    }
    print("ok    authors of 100 lists among 200 inboxes: \(String(format: "%.1f", spent * 1_000)) ms of CPU")
}
