import Foundation
import VitalsCore

/// What a message to a mail's recipient would meet, and the line it begins with. Invented agents and mail only.
func runMailContactChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("mail contact: \(message)") }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func peer(_ harness: String = "claude", live: Bool = false, reachable: Bool = true, parked: Bool = false,
              oneshot: Bool = false, ended: Bool = false) -> AgentMailPeer {
        AgentMailPeer(name: "reviewer", label: "reviewer", harness: harness, session: "s", live: live, cwd: "/work",
                      reachable: reachable, signedOut: ended ? now : nil, parked: parked, oneshot: oneshot)
    }
    let cold = (idle: TimeInterval(3 * 3_600), tokens: 123_400)
    expect(MailContact(peer(live: true), cold: cold) == .works, "a working agent counts as cold")
    expect(MailContact(peer()) == .wakes, "an idle agent with a warm cache")
    expect(MailContact(peer(), cold: cold) == .cold(idle: cold.idle, tokens: cold.tokens), "an idle agent with a cold cache")
    expect(MailContact(peer(parked: true), cold: cold) == .nextTurn, "an agent that nothing wakes is said to be woken")
    expect(MailContact(peer("cloud")) == .hosted, "a web chat")
    expect(MailContact(peer(reachable: false, ended: true), reopen: "command").reopen == "command", "an ended agent lost its command")
    expect(MailContact(peer(reachable: false), reopen: "command").reopen == "command" && MailContact(peer(reachable: false)) == .closed,
           "a session that no process has open does not offer the way back, or claims one")
    expect(MailContact(peer(reachable: false, oneshot: true)) == .ended(reopen: nil), "a one-shot run that is over")
    expect(MailContact(nil) == .gone, "an inbox that is not listed")

    let states: [MailContact] = [.works, .wakes, .cold(idle: cold.idle, tokens: cold.tokens), .nextTurn, .hosted,
                                 .ended(reopen: "command"), .ended(reopen: nil), .closed, .gone]
    expect(states.map(\.takesMail) == [true, true, true, true, true, false, false, false, false], "who takes a message")
    expect(Set(states.map(\.sentence)).count == states.count, "two states read the same")
    let price = states[2].sentence
    expect(price.contains("3 h") && price.contains("123k tokens"), "the price of a cold wake is not named: \(price)")

    let row = MailQueueRow(number: 7, messageID: "m7", recipientID: "claude:s", addressed: "reviewer", sender: "builder",
                           senderID: "claude:a", body: "words of another agent", sentAt: now, state: "active",
                           seen: true, wantsReply: true)
    let nameless = MailQueueRow(number: 8, messageID: "", recipientID: "claude:s", addressed: "reviewer", sender: "builder",
                                senderID: "claude:a", body: "words of another agent", sentAt: now, state: "active")
    let lines = MailQueue(rows: [row, nameless], peers: []).mails.map { MailContact.reference(to: $0, timeZone: .gmt) }
    expect(lines.count == 2 && lines[0].hasPrefix("About the mail from @builder to you, sent 2027-01-15T08:00:00")
           && lines[0].hasSuffix(", ID m7:\n\n") && !lines[1].contains("ID"), "the line about the mail: \(lines)")
    expect(!lines.contains { $0.contains("words of another agent") }, "the line quotes the mail")
    print("ok    mail contact: how the recipient is before a message, and a line that names the mail without quoting it")
}
