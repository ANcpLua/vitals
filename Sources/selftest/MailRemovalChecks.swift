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
    // Since 2026-12-26 a removal's answer names the time until which it can be undone. It is
    // still a removal; the window takes that time from the store.
    expect(answer(#"{"id":"m1","state":"removed","undoUntil":"2027-01-15T08:10:00Z"}"#) == .removed,
           "a removal that can be undone is not read as a removal")
    // agent-mail's answer to Undo.
    func restored(_ json: String) -> QueueRestoreAnswer? { QueueRestoreAnswer(json: Data(json.utf8)) }
    expect(restored(#"{"id":"m2","state":"restored","recipient":"cloud:web"}"#) == .restored(id: "m2", recipientID: "cloud:web"),
           "restored lost the ID or the inbox the mail has now")
    expect(restored(#"{"id":"m1","state":"gone"}"#) == .gone && restored(#"{"id":"m1","state":"atRelay"}"#) == .atRelay
           && restored(#"{"id":"m1","state":"notRemoved"}"#) == .notRemoved, "an answer to Undo is not read")
    for junk in [#"{"id":"m1","state":"restored"}"#, #"{"id":"","state":"restored","recipient":"claude:b"}"#,
                 #"{"id":"m1","state":"removed"}"#, #"{"id":"m1"}"#, "no json"] {
        expect(restored(junk) == nil, "an answer to Undo that Vitals does not know counted as one: \(junk)")
    }
    expect(MailRemoval.outcome(of: QueueRestoreAnswer.restored(id: "m2", recipientID: "cloud:web")) == .restored
           && MailRemoval.outcome(of: QueueRestoreAnswer.gone) == .undoOver,
           "an answer to Undo became another outcome")
    for unsettled in [QueueRestoreAnswer.atRelay, .notRemoved] {
        if case .undoFailed(let why) = MailRemoval.outcome(of: unsettled) {
            expect(why.hasSuffix("."), "\(unsettled) gives no full reason: \(why)")
        } else {
            fail("mail removal: \(unsettled) is not told as an Undo that did not happen")
        }
    }

    // 2. The words: only `removed` says that the mail is out, and nothing claims a mail never arrived.
    let unrecorded = MailRemoval.Outcome.unrecorded(.removed, "agent-mail exited with status 1.")
    let outcomes: [MailRemoval.Outcome] = [.removed, .delivered, .gone, .underway, .readAtRelay, .goneAtRelay,
                                           unrecorded, .failed("no such inbox")]
    for outcome in outcomes {
        let sentence = outcome.sentence(recipient: "@reviewer")
        // More comes while the relay is asked, and while its answer is not recorded.
        let open = outcome == .underway || outcome == unrecorded
        expect(!outcome.word.isEmpty && sentence.hasSuffix(".") || sentence.hasSuffix("no such inbox"),
               "\(outcome) has no word or no full sentence")
        expect(outcome.took == (outcome == .removed), "\(outcome) says wrongly whether the mail is out")
        expect(outcome.isFinal == !open, "\(outcome) says wrongly whether more will come")
        if !outcome.took, !open {
            expect(sentence.contains("Nothing was removed") || sentence.hasPrefix("Not removed"),
                   "\(outcome) does not say that nothing was removed: \(sentence)")
        }
        expect(!sentence.lowercased().contains("never"), "\(outcome) claims that a mail never arrived: \(sentence)")
        // Only a mail that was removed is said to be still readable, and to have been removed.
        expect((outcome.stillShown != nil) == outcome.took, "\(outcome) says wrongly that the removed mail can still be read")
        let departure = MailRemoval.departure(after: outcome)
        expect((departure.word == "removed") == outcome.took && departure.sentence.contains("you removed it") == outcome.took,
               "\(outcome) names a mail that left the queue wrongly: \(departure.word)")
    }
    expect(MailRemoval.Outcome.removed.stillShown?.hasPrefix("Removed.") == true
           && MailRemoval.Outcome.removed.stillShown?.contains("until you select another mail or close the window") == true,
           "a removed mail that is still open does not say that it can be read, and until when")
    // A removal says only what is true of every mail and every agent-mail: who is told, and
    // when, the opened mail says while Undo can put it back.
    expect(MailRemoval.Outcome.removed.sentence(recipient: "@reviewer") == "Removed before @reviewer read it.",
           "a removal claims more than that the mail is out: \(MailRemoval.Outcome.removed.sentence(recipient: "@reviewer"))")
    // Undo: none of its outcomes says that the mail is out, and each is the last word.
    for outcome in [MailRemoval.Outcome.restored, .undoOver, .undoFailed("agent-mail does not hold it as removed.")] {
        let sentence = outcome.sentence(recipient: "@reviewer")
        expect(!outcome.word.isEmpty && sentence.hasSuffix("."), "\(outcome) has no word or no full sentence")
        expect(!outcome.took && outcome.isFinal && outcome.stillShown == nil
               && MailRemoval.departure(after: outcome).word == "left the queue",
               "\(outcome) counts as a removal")
    }
    expect(MailRemoval.Outcome.restored.word == "put back"
           && MailRemoval.Outcome.restored.sentence(recipient: "@reviewer").hasPrefix("Put back:")
           && MailRemoval.Outcome.undoOver.sentence(recipient: "@reviewer").hasPrefix("Too late to undo:")
           && MailRemoval.Outcome.undoFailed("sample.").sentence(recipient: "@reviewer") == "Not put back: sample.",
           "Undo's outcomes are not told in their own words")
    // An agent-mail from before 2026-12-26 knows the removal and not its Undo, and names both.
    expect(MailRemoval.undoFailure("usage: agent-mail …\nagent-mail: error: argument command: invalid choice: '_queue-restore' (choose from '_held-drop', '_queue-drop')")
           == .undoFailed("agent-mail on this Mac cannot put mail back yet."), "an agent-mail without Undo is not named")
    let quiet: [MailRemoval.Outcome] = [.removed, .restored]
    let spoken: [MailRemoval.Outcome] = [.delivered, .gone, .underway, .readAtRelay, .goneAtRelay, .failed("x"), .undoOver, .undoFailed("x")]
    expect(quiet.allSatisfy { !$0.needsWords } && spoken.allSatisfy(\.needsWords),
           "the window writes out what worked, or is silent about what did not")
    let unknown = MailRemoval.departure(after: nil)
    expect(unknown.word == "left the queue" && unknown.symbol != MailRemoval.departure(after: .removed).symbol
           && unknown.sentence.hasSuffix("This is the text as Vitals last saw it."),
           "a mail that left the queue without a removal is not told apart from a removed one")
    // The lock of a window: both states differ in symbol and words, and a press turns one into the other.
    let unlocked = WindowLock(isLocked: false), locked = WindowLock(isLocked: true)
    expect(unlocked.symbol != locked.symbol && unlocked.value != locked.value && unlocked.value.hasPrefix("unlocked")
           && locked.value.hasPrefix("locked") && unlocked.toggled == locked && locked.toggled == unlocked,
           "a window's lock does not tell its two states apart by symbol and words")
    expect(WindowLock.toolTip.contains("⌘L") && WindowLock.help.contains("Command-L") && !WindowLock.label.isEmpty,
           "a window's lock does not name its key")
    expect(MailRemoval.failure("usage: agent-mail …\nagent-mail: error: argument command: invalid choice: '_queue-drop' (choose from …)")
           == .failed("agent-mail on this Mac cannot take mail back yet."), "an agent-mail without the command is not named")
    expect(MailRemoval.failure("Traceback\nValueError: this message is held: use _held-drop or _stopped-dismiss")
           == .failed("ValueError: this message is held: use _held-drop or _stopped-dismiss"), "agent-mail's reason is lost")
    expect(MailRemoval.failure("  \n") == .failed("agent-mail gave no reason."), "an empty reason is shown empty")
    // An agent-mail from before 2026-12-26 takes a row number for a broken message ID.
    let noRows = "Traceback (most recent call last):\n  File \"mail_bridge.py\"\nValueError: badly formed hexadecimal UUID string"
    expect(MailRemoval.failure(noRows, byRow: true) == .failed("agent-mail on this Mac cannot remove a mail without an ID yet.")
           && MailRemoval.undoFailure(noRows, byRow: true) == .undoFailed("agent-mail on this Mac cannot put back a mail without an ID yet.")
           && MailRemoval.failure(noRows) == .failed("ValueError: badly formed hexadecimal UUID string")
           && MailRemoval.undoFailure(noRows) == .undoFailed("ValueError: badly formed hexadecimal UUID string"),
           "an agent-mail that does not know a mail by its row is not named, or a broken ID is told as that")
    expect(unrecorded.sentence(recipient: "@cloud-07")
           == "The relay answered \"removed\" for @cloud-07, and agent-mail could not record it: "
            + "agent-mail exited with status 1. Vitals asks again when the relay link connects anew.",
           "an answer agent-mail did not record is not told as it is: \(unrecorded.sentence(recipient: "@cloud-07"))")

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
        row(12, to: "claude:b", state: "active", id: ""),
        row(13, to: "cloud:web", state: "outbound", id: "")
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
    expect(offer(10) == .underway && offer(10, relay: false) == .underway
           && MailRemoval.offer(for: mail(9), relayTakesRetract: true, underway: ["asked", "m9"]) == .underway,
           "a mail whose question to the relay is out offers removal again")
    // agent-mail holds mail 9 back and no question to the relay is on record, as after a lost
    // file: it is not stranded, removing it again asks anew.
    expect(offer(9) == .offered && refused(offer(9, relay: false), naming: "relay"),
           "a mail agent-mail holds back without a question on record cannot be asked for again")
    expect(refused(offer(11), naming: "record"), "agent-mail's own record offers removal")
    // An old mail without an ID is named by its row, which agent-mail takes for an inbox on this
    // Mac. The relay knows a mail by its ID alone.
    expect(offer(12) == .offered && mail(12).key == "n12" && mail(12).id == "n12|claude:b" && mail(1).key == "m1",
           "a mail without an ID in an inbox on this Mac is not named by its row: \(offer(12)), \(mail(12).key)")
    expect(refused(offer(13), naming: "ID") && refused(offer(13, relay: false), naming: "ID"),
           "a mail to a web chat without an ID offers removal")
    // The relay counts one unread mail: the older of the two this Mac handed over was read, so
    // only the newer is at the relay, and taking the read one back is not offered.
    let read = MailQueue(rows: [row(1, to: "cloud:web", state: "forwarded", wantsReply: true, id: "old"),
                                row(2, to: "cloud:web", state: "forwarded", id: "new")],
                         peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 1)], removing: ["old"])
    expect(read.mails.map(\.place) == [.unanswered, .atRelay],
           "a mail the web chat has read is shown as being removed: \(read.mails.map(\.place))")

    // A mail agent-mail holds back can have reached the relay just before. The relay counts it
    // then, and it is not counted a second time as mail that did not pass through this Mac.
    func heldBack(unread: Int) -> MailQueue {
        MailQueue(rows: [row(1, to: "cloud:web", state: "retracting")],
                  peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: unread)])
    }
    expect(heldBack(unread: 1).elsewhere.isEmpty && heldBack(unread: 1).summary.unread == 1
           && heldBack(unread: 0).elsewhere.isEmpty && heldBack(unread: 0).mails.map(\.place) == [.removing],
           "a mail that is held back was counted twice, or left the list: \(heldBack(unread: 1).elsewhere)")
    expect(heldBack(unread: 3).elsewhere.map(\.count) == [2] && heldBack(unread: 3).summary.unread == 3,
           "mail at the relay beyond the held-back one is not named: \(heldBack(unread: 3).elsewhere)")

    // 3b. A removed mail. agent-mail keeps it for ten minutes: so long it stands in a list of its
    // own, no count includes it, and Undo is offered.
    expect(MailRemoval.undoWindow == 600 && MailRemoval.undoMinutes == 10,
           "the time for Undo is not agent-mail's ten minutes: \(MailRemoval.undoWindow)")
    let removedAt = now.timeIntervalSince1970 - 120
    func removedRow(_ number: Int64, to recipient: String, at: Double) -> MailQueueRow {
        MailQueueRow(number: number, messageID: "r\(number)", recipientID: recipient, addressed: "reviewer", sender: "builder",
                     senderID: "claude:a", body: "text \(number)", sentAt: now.addingTimeInterval(-900), state: "removed",
                     removedAt: at)
    }
    let plainPeers = [MailQueuePeer(id: "claude:b", name: "reviewer"), MailQueuePeer(id: "cloud:web", name: "cloud-07")]
    let kept = MailQueue(rows: [row(1, to: "claude:b", state: "active"), removedRow(2, to: "claude:b", at: removedAt),
                                removedRow(3, to: "cloud:web", at: removedAt - 600), removedRow(4, to: "claude:b", at: 0)],
                         peers: plainPeers)
    expect(kept.mails.map(\.messageID) == ["m1", "r2", "r3"] && kept.mails.map(\.place) == [.waiting, .removed, .removed],
           "a removed mail is not listed while agent-mail keeps it, or one without a time is: \(kept.mails.map(\.place))")
    let waits = kept.mails[0], undoable = kept.mails[1]
    expect(undoable.undoUntil == Date(timeIntervalSince1970: removedAt + 600) && waits.undoUntil == nil
           && MailRemoval.canUndo(undoable, now: now) && !MailRemoval.canUndo(undoable, now: now.addingTimeInterval(480))
           && MailRemoval.canUndo(undoable, now: now.addingTimeInterval(479)) && !MailRemoval.canUndo(waits, now: now),
           "Undo is not offered for ten minutes after the removal, or for a mail that was not removed")
    expect(QueuedMail.Place.removed.group == .removed && kept.mails(in: .removed).map(\.messageID) == ["r3", "r2"]
           && kept.mails(in: .unread).map(\.messageID) == ["m1"]
           && kept.summary == MailQueueSummary(unread: 1, unanswered: 0, yours: 0),
           "a removed mail is counted as mail on its way: \(kept.summary.text)")
    expect(undoable.tags == ["removed"] && undoable.place.sentence(recipient: "@reviewer").contains("Undo puts it back for 10 minutes")
           && undoable.id == QueuedMail.id(messageID: "r2", recipientID: "claude:b"),
           "a removed mail does not say that Undo puts it back: \(undoable.place.sentence(recipient: "@reviewer"))")
    // When the time is over the mail leaves the list, also before agent-mail's sweep deletes its row.
    expect(kept.current(at: now).mails.map(\.messageID) == ["m1", "r2"]
           && kept.current(at: now.addingTimeInterval(480)).mails.map(\.messageID) == ["m1"]
           && kept.current(at: now.addingTimeInterval(-3_600)) == kept,
           "a removed mail stays listed after its time for Undo, or leaves before: \(kept.current(at: now).mails.map(\.messageID))")
    expect(refused(MailRemoval.offer(for: undoable, relayTakesRetract: true), naming: "Undo"),
           "a removed mail offers Remove again")
    expect(MailRemoval.wasRemoved(undoable, after: nil) && MailRemoval.wasRemoved(waits, after: .removed)
           && !MailRemoval.wasRemoved(waits, after: nil) && !MailRemoval.wasRemoved(waits, after: .restored)
           && !MailRemoval.wasRemoved(waits, after: .delivered),
           "the window does not know a removed mail by the store or by its own removal")
    expect(MailRemoval.strip(undoUntil: "08:10") == "Removed. Undo puts it back until 08:10."
           && MailRemoval.strip(undoUntil: nil) == MailRemoval.Outcome.removed.stillShown,
           "the strip over a removed mail does not say until when Undo puts it back")
    // The question before a removal says whether it can be undone, and who is told.
    let ownRequest = MailQueue(rows: [MailQueueRow(number: 1, messageID: "h1", recipientID: "claude:b", sender: "human",
                                                   senderID: "human:local", body: "text", sentAt: now, state: "active",
                                                   wantsReply: true)], peers: plainPeers).mails[0]
    expect(MailRemoval.question(for: waits, keepsRemoved: false) == "Remove it before @reviewer reads it? This cannot be undone."
           && MailRemoval.question(for: waits, keepsRemoved: true)
               == "Remove it before @reviewer reads it? You can undo it for 10 minutes. Nobody is told."
           && MailRemoval.question(for: ownRequest, keepsRemoved: true).hasSuffix("Nobody is told."),
           "the question before a removal does not say whether it can be undone: \(MailRemoval.question(for: waits, keepsRemoved: true))")
    let asking = MailRemoval.question(for: mail(4), keepsRemoved: true)
    expect(mail(4).kind == .request && asking.contains("You can undo it for 10 minutes.")
           && asking.contains("@builder, which asked for an answer, is told if its chat is still there"),
           "the question before removing a request does not name who is told: \(asking)")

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

    // 5. The three commands as agent-mail takes them, and a test mailbox of its own.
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
        let putBack = QueueDropAnswer(json: try await client.queueRestore(messageID: "m1", recipientID: "claude:b"))
        expect(putBack == .atRelay(chat: folder.path, key: "_queue-restore m1 claude:b"),
               "queueRestore does not call _queue-restore MSG_ID RECIPIENT_ID in the test mailbox: \(String(describing: putBack))")
        let plain = QueueDropAnswer(json: try await AgentMailClient(executable: helper).queueDrop(messageID: "m1", recipientID: "claude:b"))
        if ProcessInfo.processInfo.environment["AGENT_MAIL_STATE"] == nil {
            expect(plain == .atRelay(chat: "none", key: "_queue-drop m1 claude:b"),
                   "a client without a test mailbox names one: \(String(describing: plain))")
        }
    } catch {
        fail("mail removal: the stand-in for agent-mail could not be run: \(error)")
    }
    print("ok    mail removal: agent-mail's and the relay's answers, the words, when Remove and Undo are offered, the kept question and the three commands")
}
