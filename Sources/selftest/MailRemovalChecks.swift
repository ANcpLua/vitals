import Darwin
import Foundation
import VitalsCore
import VitalsKernel

/// Taking a mail back: what agent-mail's and the relay's answers mean, when the button is there,
/// and that the words stay true when the chat was faster. Invented mail only.
func runMailRemovalChecks() async {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("mail removal: \(message)") }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func row(_ number: Int64, to recipient: String, state: String, seen: Bool = false, shownAt: Double = 0,
             wantsReply: Bool = false, kind: String = "message", id: String? = nil) -> MailQueueRow {
        MailQueueRow(number: number, messageID: id ?? "m\(number)", recipientID: recipient, addressed: "reviewer",
                     sender: "builder", senderID: "claude:a", body: "text \(number)", sentAt: now, state: state,
                     seen: seen, shownAt: shownAt, wantsReply: wantsReply, kind: kind)
    }

    // 1. agent-mail's answer.
    func answer(_ json: String) -> QueueDropAnswer? { QueueDropAnswer(json: Data(json.utf8)) }
    expect(answer(#"{"id":"m1","state":"removed"}"#) == .removed, "removed is not read")
    expect(answer(#"{"id":"m1","state":"delivered"}"#) == .delivered, "delivered is not read")
    expect(answer(#"{"id":"m1","state":"gone"}"#) == .gone, "gone is not read")
    expect(answer(#"{"id":"m1","state":"atRelay","chat":"sample-web-7k2p","key":"m1"}"#)
           == .atRelay(chat: "sample-web-7k2p", key: "m1"), "atRelay lost its chat or key")
    for junk in [#"{"id":"m1","state":"atRelay","key":"m1"}"#, #"{"id":"m1","state":"atRelay","chat":"","key":"m1"}"#,
                 #"{"id":"m1","state":"a later state"}"#, #"{"id":"m1"}"#, "[]", "no json"] {
        expect(answer(junk) == nil, "an answer Vitals does not know counted as one: \(junk)")
    }
    expect(MailRemoval.outcome(of: QueueDropAnswer.removed) == .removed
           && MailRemoval.outcome(of: QueueDropAnswer.delivered) == .delivered
           && MailRemoval.outcome(of: QueueDropAnswer.gone) == .gone
           && MailRemoval.outcome(of: QueueDropAnswer.atRelay(chat: "c", key: "k")) == .underway,
           "an answer became another outcome")
    expect(MailRemoval.outcome(of: RelayRetractStatus.removed) == .removed
           && MailRemoval.outcome(of: RelayRetractStatus.read) == .readAtRelay
           && MailRemoval.outcome(of: RelayRetractStatus.gone) == .goneAtRelay, "a relay status became another outcome")
    expect(Set(RelayRetractStatus.allCases.map(\.rawValue)) == ["removed", "read", "gone"],
           "the relay's statuses are not removed, read and gone")

    // 2. The words: only `removed` says that the mail is out, and nothing claims a mail never arrived.
    let outcomes: [MailRemoval.Outcome] = [.removed, .delivered, .gone, .underway, .readAtRelay, .goneAtRelay,
                                           .failed("no such inbox")]
    for outcome in outcomes {
        let sentence = outcome.sentence(recipient: "@reviewer")
        expect(!outcome.word.isEmpty && sentence.hasSuffix(".") || sentence.hasSuffix("no such inbox"),
               "\(outcome) has no word or no full sentence")
        expect(outcome.took == (outcome == .removed), "\(outcome) says wrongly whether the mail is out")
        expect(outcome.isFinal == (outcome != .underway), "\(outcome) says wrongly whether more will come")
        if !outcome.took, outcome != .underway {
            expect(sentence.contains("Nothing was removed") || sentence.hasPrefix("Not removed"),
                   "\(outcome) does not say that nothing was removed: \(sentence)")
        }
        expect(!sentence.lowercased().contains("never"), "\(outcome) claims that a mail never arrived: \(sentence)")
    }
    expect(MailRemoval.failure("usage: agent-mail …\nagent-mail: error: argument command: invalid choice: '_queue-drop' (choose from …)")
           == .failed("agent-mail on this Mac cannot take mail back yet."), "an agent-mail without the command is not named")
    expect(MailRemoval.failure("Traceback\nValueError: this message is held: use _held-drop or _stopped-dismiss")
           == .failed("ValueError: this message is held: use _held-drop or _stopped-dismiss"), "agent-mail's reason is lost")
    expect(MailRemoval.failure("  \n") == .failed("agent-mail gave no reason."), "an empty reason is shown empty")

    // 3. When the button is there.
    let rows = [
        row(1, to: "claude:b", state: "active"),
        row(2, to: "claude:b", state: "parked"),
        row(3, to: "claude:b", state: "active", seen: true, shownAt: 12),
        row(4, to: "claude:b", state: "active", seen: true, wantsReply: true),
        row(5, to: "claude:b", state: "held"),
        row(6, to: "claude:b", state: "stopped"),
        row(7, to: "cloud:web", state: "outbound"),
        row(8, to: "cloud:web", state: "forwarded"),
        row(9, to: "cloud:web", state: "retracting"),
        row(10, to: "cloud:web", state: "forwarded", id: "asked"),
        row(11, to: "claude:b", state: "active", kind: "dead_letter"),
        row(12, to: "claude:b", state: "active", id: "")
    ]
    let peers = [MailQueuePeer(id: "claude:b", name: "reviewer"), MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 2)]
    let queue = MailQueue(rows: rows, peers: peers, removing: ["asked"])
    func mail(_ number: Int) -> QueuedMail {
        guard let found = queue.mails.first(where: { $0.text == "text \(number)" }) else {
            fail("mail removal: invented mail \(number) is not listed")
        }
        return found
    }
    expect(mail(9).place == .removing, "a mail agent-mail holds back for the relay is not shown as being removed")
    expect(mail(10).place == .removing && mail(8).place == .atRelay,
           "a mail at the relay that was taken back is not shown as being removed, or another one is")
    func offer(_ number: Int, relay: Bool = true) -> MailRemoval.Offer {
        MailRemoval.offer(for: mail(number), relayTakesRetract: relay, underway: ["asked"])
    }
    func refused(_ offer: MailRemoval.Offer, naming word: String) -> Bool {
        if case .refused(let reason) = offer { return reason.contains(word) && reason.hasSuffix(".") }
        return false
    }
    expect(offer(1) == .offered && offer(2) == .offered, "unread local mail cannot be taken back")
    expect(offer(1, relay: false) == .offered, "local mail waits for the relay")
    expect(refused(offer(3), naming: "shown"), "a mail its chat was shown offers removal")
    expect(refused(offer(4), naming: "read"), "a read request offers removal")
    expect(refused(offer(5), naming: "Waiting for you") && refused(offer(6), naming: "Waiting for you"),
           "held or stopped mail got a second way to drop it")
    expect(offer(7) == .offered && offer(8) == .offered, "unread mail to a web chat cannot be taken back")
    expect(refused(offer(7, relay: false), naming: "relay") && refused(offer(8, relay: false), naming: "relay"),
           "mail to a web chat offers removal without a relay that takes it back")
    expect(offer(9) == .underway && offer(9, relay: false) == .underway && offer(10) == .underway,
           "a mail that is being removed offers removal again")
    expect(refused(offer(11), naming: "record"), "agent-mail's own record offers removal")
    expect(refused(offer(12), naming: "ID"), "a mail without an ID offers removal")
    // The relay counts one unread mail: the older of the two this Mac handed over was read, so
    // only the newer is at the relay, and taking the read one back is not offered.
    let read = MailQueue(rows: [row(1, to: "cloud:web", state: "forwarded", wantsReply: true, id: "old"),
                                row(2, to: "cloud:web", state: "forwarded", id: "new")],
                         peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 1)], removing: ["old"])
    expect(read.mails.map(\.place) == [.unanswered, .atRelay],
           "a mail the web chat has read is shown as being removed: \(read.mails.map(\.place))")

    // 4. What waits for the relay survives in an owner-only file, without any mail text.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-mail-removal-\(getpid())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let waiting = MailRetractionStore(url: folder.appendingPathComponent("deep/mail-retractions.json"))
    expect(waiting.load().isEmpty, "an absent file is not an empty list")
    let asked = [MailRetraction(key: "k1", chat: "sample-web-7k2p", recipient: "@cloud-07", askedAt: now),
                 MailRetraction(key: "k2", chat: "sample-web-9m4x", recipient: "@cloud-09", askedAt: now.addingTimeInterval(5))]
    do {
        try waiting.save(asked)
        expect(waiting.load() == asked, "the retractions do not come back as saved")
        var info = stat()
        expect(stat(waiting.url.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "the file is not owner-only")
        let text = String(decoding: try Data(contentsOf: waiting.url), as: UTF8.self)
        expect(!text.contains("text"), "the file holds more than keys, chats and names")
        try waiting.save([])
        expect(waiting.load().isEmpty, "an emptied list still holds a retraction")
        try Data("no json".utf8).write(to: waiting.url)
        expect(waiting.load().isEmpty, "an unreadable file is not an empty list")
    } catch {
        fail("mail removal: the retraction file could not be written: \(error)")
    }

    // 5. The two commands as agent-mail takes them, and a test mailbox of its own.
    let helper = folder.appendingPathComponent("agent-mail")
    let script = """
    #!/bin/sh
    printf '{"state":"atRelay","chat":"%s","key":"%s"}' "${AGENT_MAIL_STATE:-none}" "$*"
    """
    do {
        try Data(script.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let client = AgentMailClient(executable: helper, state: folder)
        let dropped = QueueDropAnswer(json: try await client.queueDrop(messageID: "m1", recipientID: "claude:b"))
        expect(dropped == .atRelay(chat: folder.path, key: "_queue-drop m1 claude:b"),
               "queueDrop does not call _queue-drop MSG_ID RECIPIENT_ID in the test mailbox: \(String(describing: dropped))")
        let recorded = QueueDropAnswer(json: try await client.queueRelayRemoved(key: "m1", status: "read"))
        expect(recorded == .atRelay(chat: folder.path, key: "_queue-drop m1 --relay-removed read"),
               "queueRelayRemoved does not call _queue-drop KEY --relay-removed STATUS: \(String(describing: recorded))")
        let plain = QueueDropAnswer(json: try await AgentMailClient(executable: helper).queueDrop(messageID: "m1", recipientID: "claude:b"))
        if ProcessInfo.processInfo.environment["AGENT_MAIL_STATE"] == nil {
            expect(plain == .atRelay(chat: "none", key: "_queue-drop m1 claude:b"),
                   "a client without a test mailbox names one: \(String(describing: plain))")
        }
    } catch {
        fail("mail removal: the stand-in for agent-mail could not be run: \(error)")
    }
    print("ok    mail removal: agent-mail's and the relay's answers, the words, when Remove is offered, the kept question and the two commands")
}
