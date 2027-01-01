import Foundation
import SQLite3
import VitalsCore
import VitalsKernel

/// `swift run selftest mail-queue-fixture DIRECTORY [MORE]`: an invented queue for a proof on the
/// installed app. Its two Claude sessions carry numbers, as agent-mail gives them, and MORE adds so
/// many unread notes, for a list that is longer than its window.
func writeMailQueueFixture(_ arguments: [String]) {
    let more = arguments.count > 1 ? Int(arguments[1]) : 0
    guard let path = arguments.first, path.hasPrefix("/"), let more, (0...2_000).contains(more), arguments.count <= 2 else {
        fail("usage: selftest mail-queue-fixture /absolute/folder [0...2000 more unread notes]")
    }
    do {
        let url = try MailQueueFixture.write(to: URL(fileURLWithPath: path, isDirectory: true), numbered: true, more: more)
        print("wrote an invented mail queue to \(url.path)")
        print("point the installed app at it: defaults write dev.ancplua.vitals \(MailQueueStore.directoryKey) -string \(path)")
    } catch {
        fail("mail queue fixture: \(error)")
    }
}

func runMailQueueChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("mail queue: \(message)") }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func row(_ number: Int64, to recipient: String, state: String, seen: Bool = false, shownAt: Double = 0,
             wantsReply: Bool = false, answers: String? = nil, kind: String = "message", quiet: Bool = false,
             sender: String = "builder", senderID: String = "claude:a", addressed: String = "reviewer",
             reason: String = "") -> MailQueueRow {
        MailQueueRow(number: number, messageID: "m\(number)", recipientID: recipient, addressed: addressed, sender: sender,
                     senderID: senderID, body: "\n  \nfirst line \(number)\nsecond line", sentAt: now, state: state,
                     seen: seen, shownAt: shownAt, wantsReply: wantsReply, answers: answers, kind: kind, quiet: quiet,
                     reason: reason)
    }

    // 1. Where a stored row is.
    let places: [(MailQueueRow, QueuedMail.Place?)] = [
        (row(1, to: "claude:b", state: "active"), .waiting),
        (row(2, to: "claude:b", state: "parked"), .parked),
        (row(3, to: "claude:b", state: "active", quiet: true), .parked),
        (row(4, to: "claude:b", state: "active", seen: true, shownAt: 12), .shown),
        (row(5, to: "cloud:web", state: "outbound"), .leaving),
        (row(6, to: "cloud:web", state: "outbound_blob"), .leaving),
        (row(7, to: "cloud:web", state: "forwarded"), .atRelay),
        (row(8, to: "cloud:web", state: "forwarded", seen: true), nil),
        (row(9, to: "cloud:web", state: "forwarded", seen: true, wantsReply: true), .unanswered),
        (row(10, to: "claude:b", state: "held"), .held),
        (row(11, to: "claude:b", state: "stopped"), .stopped),
        (row(12, to: "claude:b", state: "active", seen: true), nil),
        (row(13, to: "claude:b", state: "active", seen: true, wantsReply: true), .unanswered),
        (row(14, to: "human:local", state: "active"), nil),
        (row(15, to: "claude:b", state: "a state of a later agent-mail"), nil),
        (row(16, to: "cloud:web", state: "retracting"), .removing),
        // A removed row without the moment of its removal is none agent-mail wrote.
        (row(17, to: "claude:b", state: "removed"), nil),
        (MailQueueRow(number: 18, messageID: "m18", recipientID: "claude:b", sender: "builder", body: "text", sentAt: now,
                      state: "removed", removedAt: 1_799_999_900), .removed)
    ]
    for (stored, expected) in places {
        expect(QueuedMail.place(of: stored) == expected,
               "row \(stored.number) in state \(stored.state) is \(String(describing: QueuedMail.place(of: stored))), not \(String(describing: expected))")
    }
    for place in QueuedMail.Place.allCases {
        expect(!place.word.isEmpty && place.sentence(recipient: "@reviewer").hasSuffix("."),
               "\(place) has no word or no full sentence")
    }
    expect(QueuedMail.Place.allCases.filter { $0.group == .unread }
            == [.waiting, .parked, .shown, .leaving, .atRelay, .removing]
           && QueuedMail.Place.unanswered.group == .unanswered
           && QueuedMail.Place.held.group == .yours && QueuedMail.Place.stopped.group == .yours
           && QueuedMail.Place.removed.group == .removed,
           "the places do not fall into the three lists and the one of removed mail")

    // 2. Names, kinds and the row's line.
    let peers = [MailQueuePeer(id: "claude:a", name: "builder"), MailQueuePeer(id: "claude:b", name: "reviewer"),
                 MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 1)]
    let named = MailQueue(rows: [
        row(1, to: "claude:b", state: "active", wantsReply: true, addressed: ""),
        row(2, to: "claude:b", state: "active", answers: "r1", addressed: "@reviewer"),
        row(3, to: "claude:a", state: "active", kind: "dead_letter", sender: "agent-mail", senderID: "",
            addressed: "cloud-07", reason: "inbox expired"),
        row(4, to: "claude:a", state: "active", kind: "released", sender: "agent-mail", senderID: "", addressed: "reviewer"),
        row(5, to: "claude:b", state: "parked", kind: "vitals_event", sender: "vitals", senderID: "vitals"),
        row(6, to: "claude:b", state: "active", kind: "a kind of a later agent-mail")
    ], peers: peers) { ["builder": "builder-stale", "cloud-07": "cloud-07-renamed"][$0] }
    expect(named.mails.map(\.kind) == [.request, .answer, .deadLetter, .released, .vitalsEvent,
                                       .other("a kind of a later agent-mail")],
           "kinds were \(named.mails.map(\.kind))")
    // The store's name for an inbox is read with the mail and wins over the roster, which can be
    // older. The roster is asked only about a name the store has no inbox for.
    expect(named.mails[0].recipient == "@reviewer" && named.mails[0].sender == "@builder"
           && named.mails[1].recipient == "@reviewer",
           "an empty or @-prefixed address did not become the inbox's name, or the roster's name replaced the store's: "
            + "\(named.mails[0].sender) to \(named.mails[0].recipient), \(named.mails[1].recipient)")
    expect(named.mails[2].recipient == "@builder" && named.mails[2].sender == "agent-mail"
           && named.mails[2].note == "Tells @builder that their mail to @cloud-07-renamed was not delivered: inbox expired."
           && named.mails[3].note == "Tells @builder that you released their mail to @reviewer."
           && named.mails[4].sender == "Vitals" && named.mails[4].note != nil && named.mails[0].note == nil,
           "agent-mail's own records do not say what they tell whom: \(String(describing: named.mails[2].note))")
    expect(named.mails[0].firstLine == "first line 1"
           && named.mails[0].spoken == "Request from @builder to @reviewer, waits: first line 1"
           && named.mails[0].id == "m1|claude:b",
           "the row's line skips no empty lines or its spoken form changed: \(named.mails[0].spoken)")
    // A chat that agent-mail renamed is shown by its present name, also on mail from before; a
    // name the store has no inbox for stays as the row wrote it.
    let renamed = MailQueue(rows: [
        row(1, to: "claude:b", state: "active", sender: "local-01", senderID: "claude:a", addressed: "local-02"),
        row(2, to: "claude:b", state: "active", sender: "local-09", senderID: "claude:gone", addressed: "@local-02")
    ], peers: [MailQueuePeer(id: "claude:a", name: "localOrchestrator-1"), MailQueuePeer(id: "claude:b", name: "localWorker-2")])
    expect(renamed.mails.map(\.sender) == ["@localOrchestrator-1", "@local-09"]
           && renamed.mails.map(\.recipient) == ["@localWorker-2", "@localWorker-2"]
           && renamed.only("claude:b").mails.count == 2 && renamed.only("claude:a").mails.map(\.messageID) == ["m1"],
           "a renamed chat is not shown by its inbox's present name: \(renamed.mails.map(\.sender)) to \(renamed.mails.map(\.recipient))")
    expect(named.mails.filter(\.kind.isPeerMail).map(\.messageID) == ["m1", "m2"],
           "only a peer's message, request or answer may count as mail that can be taken back")
    // A chat with a number is called by it, as agent-mail's own list calls it, and the name it has
    // from its session stands beside it in the opened mail. With a name that a person gave it is the
    // other way round. A web chat's own name stands beside
    // its `cloud-17`. A second name that says the same again is left out.
    let numberedPeers = [
        MailQueuePeer(id: "claude:a", stored: "Local-session-from-a-project", numbered: "localWorker-35"),
        MailQueuePeer(id: "claude:b", stored: "reviewer", numbered: ""),
        MailQueuePeer(id: "cloud:sample-web-7k2p", stored: "cloud-17", numbered: ""),
        MailQueuePeer(id: "cloud:plain", stored: "cloud-plain", numbered: ""),
        MailQueuePeer(id: "claude:c", stored: "LOCALWORKER-36", numbered: "localWorker-36"),
        MailQueuePeer(id: "claude:d", stored: "dino", numbered: "localOrchestrator-37", chosen: true)
    ]
    expect(numberedPeers.map(\.name) == ["localWorker-35", "reviewer", "cloud-17", "cloud-plain", "localWorker-36", "dino"]
           && numberedPeers.map(\.also) == ["Local-session-from-a-project", nil, "sample-web-7k2p", nil, nil, "localOrchestrator-37"],
           "an inbox is not called by its number with its other name beside it: \(numberedPeers.map(\.name)), \(numberedPeers.map(\.also))")
    let twoNames = MailQueue(rows: [
        row(1, to: "cloud:sample-web-7k2p", state: "forwarded", sender: "Local-session-from-a-project",
            senderID: "claude:a", addressed: "cloud-17"),
        row(2, to: "claude:a", state: "active", kind: "vitals_event", sender: "vitals", senderID: "vitals"),
        row(3, to: "claude:b", state: "active", sender: "reviewer", senderID: "claude:b", addressed: "reviewer")
    ], peers: numberedPeers)
    let fromNumbered = twoNames.mails[0]
    expect(fromNumbered.sender == "@localWorker-35" && fromNumbered.recipient == "@cloud-17"
           && fromNumbered.spoken == "Message from @localWorker-35 to @cloud-17, at the relay: first line 1",
           "a mail does not name its chats by number: \(fromNumbered.spoken)")
    let otherNames = twoNames.mails.map { $0.otherNames ?? "none" }
    expect(otherNames == ["@localWorker-35 also goes by Local-session-from-a-project. @cloud-17 also goes by sample-web-7k2p.",
                          "@localWorker-35 also goes by Local-session-from-a-project.", "none"]
           && twoNames.mails[1].sender == "Vitals",
           "a mail does not say its chats' other names: \(otherNames)")
    let broadcast = MailQueue(rows: [
        MailQueueRow(number: 1, messageID: "same", recipientID: "claude:a", sender: "x", body: "", sentAt: now, state: "active"),
        MailQueueRow(number: 2, messageID: "same", recipientID: "claude:b", sender: "x", body: "", sentAt: now, state: "active"),
        MailQueueRow(number: 3, messageID: "", recipientID: "claude:b", sender: "x", body: "", sentAt: now, state: "active")
    ], peers: [])
    expect(Set(broadcast.mails.map(\.id)).count == 3 && broadcast.mails[2].id == "n3|claude:b"
           && broadcast.mails[0].firstLine == "(no text)" && broadcast.mails[0].recipient == "@claude:a",
           "a broadcast's rows share an identity, or a row without a message ID has none")

    // 3. What the relay counts decides which forwarded mail is still unread.
    func forwarded(_ unread: Int?) -> MailQueue {
        MailQueue(rows: [
            row(1, to: "cloud:web", state: "forwarded", addressed: "cloud-07"),
            row(2, to: "cloud:web", state: "forwarded", wantsReply: true, addressed: "cloud-07"),
            row(3, to: "cloud:web", state: "forwarded", addressed: "cloud-07"),
            row(4, to: "cloud:web", state: "outbound", addressed: "cloud-07")
        ], peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: unread)])
    }
    let uncounted = forwarded(nil)
    expect(uncounted.mails.map(\.place) == [.atRelay, .atRelay, .atRelay, .leaving] && uncounted.elsewhere.isEmpty,
           "without a count from the relay every forwarded mail stays unread")
    let oneLeft = forwarded(1)
    expect(oneLeft.mails.map(\.messageID) == ["m2", "m3", "m4"]
           && oneLeft.mails.map(\.place) == [.unanswered, .atRelay, .leaving] && oneLeft.elsewhere.isEmpty,
           "with one unread at the relay the two oldest were read, and only the request among them stays listed: "
            + "\(oneLeft.mails.map(\.messageID)) \(oneLeft.mails.map(\.place))")
    let more = forwarded(5)
    expect(more.mails.map(\.place) == [.atRelay, .atRelay, .atRelay, .leaving]
           && more.elsewhere == [MailQueue.Elsewhere(recipientID: "cloud:web", recipient: "@cloud-07", count: 2)]
           && more.elsewhere[0].sentence.hasPrefix("2 more mails wait at the relay for @cloud-07")
           && more.summary == MailQueueSummary(unread: 6, unanswered: 0, yours: 0),
           "mail the relay counts and this Mac did not send is not named: \(more.elsewhere)")
    // Rows that are only the newest of more: the relay's surplus can be this Mac's older mail, so
    // nothing is said to have bypassed this Mac, and the counts say that they are not all.
    let cut = MailQueue(rows: [row(1, to: "cloud:web", state: "forwarded")],
                        peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 3)], truncated: true)
    expect(cut.truncated && cut.elsewhere.isEmpty && cut.only("cloud:web").truncated
           && cut.summary == MailQueueSummary(unread: 1, unanswered: 0, yours: 0, truncated: true)
           && cut.summary.text == "1 not read · older mail not counted"
           && LauncherStatus.mailQueue(cut.summary).text == "1 not read · older mail not counted",
           "rows that are only the newest of more still claim mail that bypassed this Mac: \(cut.elsewhere), \(cut.summary.text)")
    expect(MailQueue(rows: [], peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 1)])
            .elsewhere.first?.sentence.hasPrefix("1 more mail waits at the relay") == true,
           "one mail elsewhere is not counted in the singular")
    // **Clear all**: what was there is hidden, a later mail and more mail at the relay are listed.
    let cleared = MailCleared(at: .distantFuture, of: more), early = MailCleared(at: .distantPast, of: MailQueue.empty)
    expect(more.since(nil) == more && more.since(early) == more && more.since(cleared).isEmpty,
           "Clear all hides \(more.since(early).summary.text) and leaves \(more.since(cleared).summary.text)")
    expect(forwarded(6).since(cleared).elsewhere.map(\.count) == [3], "more mail at the relay stays hidden after Clear all")

    // 4. One inbox's mail, the counts and the button.
    let both = MailQueue(rows: [
        row(1, to: "claude:b", state: "active"),
        row(2, to: "cloud:web", state: "forwarded", addressed: "cloud-07"),
        row(3, to: "claude:a", state: "active", seen: true, wantsReply: true, sender: "cloud-07", senderID: "cloud:web",
            addressed: "builder"),
        row(4, to: "claude:a", state: "held", sender: "cloud-other", senderID: "cloud:other", addressed: "builder")
    ], peers: [MailQueuePeer(id: "cloud:web", name: "cloud-07", unreadAtRelay: 2)])
    let web = both.only("cloud:web")
    expect(web.mails.map(\.messageID) == ["m2", "m3"] && web.elsewhere.count == 1
           && both.only("claude:zzz").isEmpty && !both.isEmpty && MailQueue.empty.isEmpty,
           "the mail of one inbox is what waits for it and what it sent: \(web.mails.map(\.messageID))")
    expect(both.summary == MailQueueSummary(unread: 3, unanswered: 1, yours: 1)
           && both.summary.text == "3 not read · 1 not answered · 1 held for you"
           && MailQueueSummary.empty.text == "no mail on its way"
           && MailQueueSummary(unread: -1, unanswered: 0, yours: 2).text == "2 held for you",
           "the counts or their words changed: \(both.summary.text)")
    expect(both.mails(in: .unread).count == 2 && both.mails(in: .unanswered).count == 1
           && both.mails(in: .yours).count == 1
           && both.mails(in: .removed).isEmpty
           && QueuedMail.Group.allCases.map(\.title)
               == ["Not read yet", "Read, no answer yet", "Waiting for you", "Removed, can be put back"],
           "the lists do not hold the mail by its place")
    let button = LauncherStatus.mailQueue(both.summary)
    expect(button.tone == .neutral && button.badge == "3" && button.text == both.summary.text,
           "mail on its way is counted on the button without a warning tone: \(button)")
    let calm = LauncherStatus.mailQueue(.empty, testQueue: true)
    expect(calm.tone == .neutral && calm.badge == nil && calm.text == "no mail on its way · test queue",
           "an empty queue shows no badge, and a test queue says so: \(calm)")
    let absent = LauncherStatus.mailQueue(.empty, unavailable: MailQueueReadError.missing.message)
    expect(absent.tone == .off && absent.badge == "–" && absent.text == "agent-mail has no mail store yet",
           "a Mac without agent-mail's store shows the button as off: \(absent)")
    let broken = LauncherStatus.mailQueue(both.summary, unavailable: "ignored", broken: "agent-mail's store cannot be read: sample")
    expect(broken.tone == .bad && broken.badge == "×" && broken.text == "agent-mail's store cannot be read: sample",
           "a store that cannot be read is not reported on the button: \(broken)")

    // 5. The reader on an invented store in agent-mail's layout.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-mail-queue-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        let url = try MailQueueFixture.write(to: root.appendingPathComponent("now"), now: now)
        let store = MailQueueStore(url: url)
        guard case let .success(snapshot)? = store.read() else { fail("mail queue: the invented store was not read") }
        expect(!snapshot.rows.contains { $0.recipientID == "human:local" },
               "Alexander's own mailbox was read; Messages shows it")
        expect(snapshot.keepsRemoved, "a store with agent-mail's column for a removal is not known to keep removed mail")
        let queue = MailQueue(rows: snapshot.rows, peers: snapshot.peers)
        // A group lists its newest mail first, by the time its row shows; `mails` keeps the store's order.
        let unread = queue.mails(in: .unread)
        expect(unread.map(\.place) == [.leaving, .shown, .waiting, .leaving, .atRelay, .atRelay, .parked]
               && unread.map(\.sentAt) == unread.map(\.sentAt).sorted(by: >)
               && queue.mails(in: .yours).map(\.place) == [.held, .stopped]
               && queue.mails(in: .unanswered).map(\.sender) == ["@cloud-07"]
               && queue.mails.first?.place == .waiting && queue.mails.last?.kind == .deadLetter,
               "the invented store's mail is in other places or another order: \(unread.map(\.place)), stored \(queue.mails.map(\.place))")
        expect(queue.summary == MailQueueSummary(unread: 8, unanswered: 1, yours: 2)
               && queue.elsewhere.map(\.count) == [1] && queue.elsewhere.first?.recipient == "@cloud-07",
               "the invented store counts \(queue.summary.text), elsewhere \(queue.elsewhere)")
        let locals = [MailQueueFixture.builder, MailQueueFixture.reviewer, MailQueueFixture.docs]
        expect(locals.map { store.unread(for: $0) } == locals.map { id in
            unread.filter { $0.recipientID == id && [.waiting, .parked].contains($0.place) }.count
        } && locals.contains { store.unread(for: $0) > 0 } && store.unread(for: "agy:nobody") == 0,
               "the unread mail of one inbox is not what the window lists: \(locals.map { store.unread(for: $0) })")
        let request = queue.mails[0]
        expect(request.kind == .request && request.sender == "@builder" && request.recipient == "@reviewer"
               && request.text.contains("\n\nThe fourth row") && abs(request.sentAt.timeIntervalSince(now) + 180) < 1,
               "the first invented mail lost its sender, its text or its time")
        let long = queue.mails.first { $0.longText != nil }
        expect(long?.longText == MailQueueFixture.longTextSHA256
               && store.longText(sha256: MailQueueFixture.longTextSHA256) == MailQueueFixture.longText
               && MailQueueFixture.longText.utf8.count > 16_000
               && store.longText(sha256: String(repeating: "0", count: 64)) == nil
               && store.longText(sha256: "'; DROP TABLE mail; --") == nil,
               "a long message's full text is not read by its SHA-256")
        let web = queue.only(MailQueueFixture.webChat)
        expect(web.mails.count == 5 && web.mails.last?.kind == .deadLetter
               && web.mails.last?.note == "Tells @cloud-07 that their mail to @reviewer was not delivered: dropped by Alexander.",
               "the web chat's own mail is \(web.mails.map(\.spoken))")

        // A count needs no mail text, and an unchanged store is not read twice.
        guard case let .success(counted)? = store.read(includeText: false) else { fail("mail queue: count read failed") }
        expect(counted.rows.count == snapshot.rows.count && counted.rows.allSatisfy(\.body.isEmpty)
               && MailQueue(rows: counted.rows, peers: counted.peers).summary == queue.summary,
               "a read without text counts differently or carries text")
        expect(store.read(onlyIfChanged: true) == nil, "an unchanged store was read again")
        var writer: OpaquePointer?
        guard sqlite3_open_v2(url.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(writer, "UPDATE mail SET seen=1 WHERE n=1", nil, nil, nil) == SQLITE_OK else {
            fail("mail queue: the invented store could not be changed")
        }
        sqlite3_close_v2(writer)
        guard case let .success(after)? = store.read(onlyIfChanged: true) else {
            fail("mail queue: a change to the store was not seen")
        }
        let afterQueue = MailQueue(rows: after.rows, peers: after.peers)
        expect(afterQueue.mails.first?.place == .unanswered && afterQueue.summary.unread == 7,
               "a request that its chat read did not move to the unanswered list")
        store.close()
        guard case .success? = store.read() else { fail("mail queue: the store was not read again after close()") }

        // agent-mail keeps a removed mail in the store with the moment of the removal. The reader
        // takes it with that moment, and the list for agents names the time until which Undo puts
        // it back, as the window does. It is in no count.
        var remover: OpaquePointer?
        let removedAt = now.timeIntervalSince1970 - 60
        guard sqlite3_open_v2(url.path, &remover, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(remover, "UPDATE mail SET state='removed',removed_at=\(removedAt),removed_from='parked' WHERE n=2",
                           nil, nil, nil) == SQLITE_OK else {
            fail("mail queue: no mail of the invented store could be marked as removed")
        }
        sqlite3_close_v2(remover)
        guard case let .success(withRemoved)? = store.read() else { fail("mail queue: the store with a removed mail was not read") }
        let removedQueue = MailQueue(rows: withRemoved.rows, peers: withRemoved.peers)
        let removedMail = removedQueue.mails(in: .removed)
        expect(removedMail.count == 1 && removedMail.first?.recipient == "@neon-docs"
               && removedMail.first?.undoUntil == Date(timeIntervalSince1970: removedAt + 600)
               && removedQueue.summary.unread == afterQueue.summary.unread - 1,
               "a mail agent-mail keeps as removed is not read with its time: \(removedMail.map(\.spoken))")
        let removedReport = MailQueueReport(removedQueue, testQueue: true, now: now) { _, _ in "7m" }
        expect(removedReport.groups.map(\.id) == ["unread", "unanswered", "yours", "removed"]
               && removedReport.groups.last?.title == "Removed, can be put back"
               && removedReport.groups.last?.mails.map(\.undoUntil) == [Date(timeIntervalSince1970: removedAt + 600)]
               && removedReport.groups.last?.mails.first?.tags == ["removed"]
               && removedReport.groups[0].mails.allSatisfy { $0.undoUntil == nil }
               && removedReport.unread == removedQueue.summary.unread,
               "an agent does not read the removed mail and its time as the window lists it: \(removedReport.groups.map(\.id))")
        // Ten minutes after the removal the list no longer names it, whether or not its row is gone.
        let afterUndo = MailQueueReport(removedQueue, testQueue: true, now: now.addingTimeInterval(540)) { _, _ in "7m" }
        expect(afterUndo.groups.map(\.id) == ["unread", "unanswered", "yours"],
               "the list for agents names a removed mail after its time for Undo: \(afterUndo.groups.map(\.id))")

        // A store that numbers its chats: the reader spells the number as agent-mail does, takes the
        // row that is still held, and leaves a chat without a number its name. Thirty more notes
        // make a list of 37 unread mails, the oldest last.
        let numberedURL = try MailQueueFixture.write(to: root.appendingPathComponent("numbered"), now: now,
                                                     numbered: true, more: 30)
        guard case let .success(numberedShot)? = MailQueueStore(url: numberedURL).read() else {
            fail("mail queue: a store that numbers its chats was not read")
        }
        func called(_ ids: [String], in shot: MailQueueSnapshot) -> [String] {
            ids.map { id in
                guard let peer = shot.peers.first(where: { $0.id == id }) else { return "missing" }
                return peer.also.map { "\(peer.name) (\($0))" } ?? peer.name
            }
        }
        let chats = called([MailQueueFixture.builder, MailQueueFixture.reviewer, MailQueueFixture.docs,
                            MailQueueFixture.webChat, "human:local"], in: numberedShot)
        // The docs chat holds row 0 of `names` beside its number 9: it is the chat that no rule
        // touches, under a name that is not `cordinator`, and is called by that name. A person named the reviewer.
        expect(chats == ["localWorker-12 (builder)", "reviewer (localOrchestrator-07)", "neon-docs",
                         "cloud-07 (sample-web-7k2p)", "human"],
               "the store's chats are not named by their numbers, or the chat in row 0 is: \(chats)")
        // Two chats with one name are told apart by their numbers, and an agent-mail from before 2026-12-31 does not
        // say which name a person gave. scripts/test_agents_adapter.py has the rest of the rule.
        for (change, names) in [
            ("UPDATE peers SET address='Reviewer', chosen=1 WHERE id='\(MailQueueFixture.builder)'",
             ["localWorker-12 (Reviewer)", "localOrchestrator-07 (reviewer)"]),
            ("UPDATE peers SET address='lead' WHERE id='\(MailQueueFixture.builder)'",
             ["lead (localWorker-12)", "reviewer (localOrchestrator-07)"]),
            ("ALTER TABLE peers DROP COLUMN chosen", ["localWorker-12 (lead)", "localOrchestrator-07 (reviewer)"])
        ] {
            var writer: OpaquePointer?
            guard sqlite3_open_v2(numberedURL.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  sqlite3_exec(writer, change, nil, nil, nil) == SQLITE_OK else {
                fail("mail queue: the numbered store could not be changed: \(change)")
            }
            sqlite3_close_v2(writer)
            guard case let .success(shot)? = MailQueueStore(url: numberedURL).read() else {
                fail("mail queue: the numbered store was not read after \(change)")
            }
            let found = called([MailQueueFixture.builder, MailQueueFixture.reviewer], in: shot)
            expect(found == names, "after \(change) the chats are called \(found)")
        }
        let numberedQueue = MailQueue(rows: numberedShot.rows, peers: numberedShot.peers)
        let manyUnread = numberedQueue.mails(in: .unread)
        expect(manyUnread.count == 37 && manyUnread.first?.place == .leaving
               && manyUnread.last?.text.hasPrefix("Invented note 30 of 30") == true,
               "a long queue is not listed newest first: \(manyUnread.count) unread, the last is \(manyUnread.last?.firstLine ?? "none")")
        let numberedFirst = numberedQueue.mails[0]
        expect(numberedFirst.sender == "@localWorker-12" && numberedFirst.recipient == "@reviewer"
               && numberedFirst.otherNames == "@localWorker-12 also goes by builder. @reviewer also goes by localOrchestrator-07.",
               "a mail in a numbered store is from \(numberedFirst.sender) to \(numberedFirst.recipient): \(numberedFirst.otherNames ?? "no other names")")
        // What an agent reads with `vitals mail-queue` is what the window lists: the same groups in
        // the same order, both names of a chat, the words on the row and the place's sentence. It
        // carries no mail text, also where the queue it is made from does.
        let report = MailQueueReport(numberedQueue, testQueue: true, now: now) { _, _ in "7m" }
        expect(report.groups.map(\.id) == ["unread", "unanswered", "yours"]
               && report.groups.map(\.title) == ["Not read yet", "Read, no answer yet", "Waiting for you"]
               && report.groups.map(\.count) == [37, 1, 2],
               "an agent reads other groups than the window lists: \(report.groups.map(\.title)), \(report.groups.map(\.count))")
        expect(report.summary == numberedQueue.summary.text && report.unread == 38 && report.unanswered == 1
               && report.heldForYou == 2 && report.testQueue && !report.olderMailLeftOut
               && report.atRelayOnly.map(\.count) == [1] && report.atRelayOnly.first?.to.also == "sample-web-7k2p",
               "an agent reads other counts than the window's header: \(report.summary)")
        expect(report.groups[0].mails.map(\.id) == manyUnread.map(\.messageID)
               && report.groups[2].mails.map(\.tags) == [["held for you"], ["stopped"]],
               "an agent reads the mail in another order than the window lists it")
        let reported = report.groups[0].mails[0]
        expect(reported.from.address == "@localWorker-12" && reported.from.also == "builder"
               && reported.from.inbox == MailQueueFixture.builder && reported.to.address == "@cloud-07"
               && reported.to.also == "sample-web-7k2p" && reported.to.inbox == MailQueueFixture.webChat,
               "an agent does not read both names of a mail's chats: \(reported.from), \(reported.to)")
        expect(reported.tags == ["leaving"] && reported.age == "7m ago" && reported.note == nil
               && reported.state == "On this Mac, on its way to the relay for @cloud-07."
               && report.groups[1].mails.first?.tags == ["no answer yet", "Request", "urgent"]
               && report.groups[0].mails.contains { $0.from.address == "agent-mail" && $0.from.inbox.isEmpty && $0.note != nil },
               "an agent does not read the row's words and the place's sentence: \(reported.tags), \(reported.state)")
        let reportEncoder = JSONEncoder()
        reportEncoder.outputFormatting = [.sortedKeys]
        let printed = String(decoding: (try? reportEncoder.encode(report)) ?? Data(), as: UTF8.self)
        expect(printed.contains("\"also\":\"builder\"") && printed.contains("\"tags\":[\"leaving\"]")
               && !printed.contains("Invented note") && !printed.contains("launcher spacing")
               && !printed.contains("cleanup script") && !printed.contains("second sample"),
               "what an agent reads lacks a name or a tag, or carries mail text")
        // Without --unlimited the 20 that have waited longest stay, in the window's order, and the counts stay whole.
        let limited = report.limited()
        expect(limited.groups.map(\.count) == [37, 1, 2] && limited.groups.reduce(0) { $0 + $1.mails.count } == 20
               && limited.mailsLeftOut == 20 && report.mailsLeftOut == 0
               && limited.groups[0].mails == Array(report.groups[0].mails.suffix(limited.groups[0].mails.count)),
               "the limited queue is not the 20 longest waiting: \(limited.groups.map(\.mails.count)), \(limited.mailsLeftOut) left out")
        // What goes to the relay for a web chat is the same list with fewer fields: no note, no
        // inbox and no path, and each time as text.
        let relayed = MailQueueRelayReport(report)
        let relayedText = String(decoding: (try? relayed.json()) ?? Data(), as: UTF8.self)
        let relayedObject = (try? JSONSerialization.jsonObject(with: Data(relayedText.utf8))) as? [String: Any]
        let relayedMails = (relayedObject?["groups"] as? [[String: Any]])?.flatMap { $0["mails"] as? [[String: Any]] ?? [] } ?? []
        expect(MailQueueRelayReport.groupIDs == ["unread", "unanswered", "yours"]
               && relayed.groups.map(\.id) == MailQueueRelayReport.groupIDs
               && relayed.groups.map(\.count) == report.groups.prefix(3).map(\.count)
               && relayed.groups.map(\.mails.count) == [20, 0, 0]
               && relayed.groups[0].mails.map(\.id) == report.groups[0].mails.suffix(20).reversed().map(\.id)
               && relayed.summary == report.summary && relayed.unread == report.unread && relayed.testQueue
               && relayed.atRelayOnly.map(\.count) == report.atRelayOnly.map(\.count),
               "the list for the relay is not the list an agent reads on the Mac")
        expect(Set(relayedObject?.keys.map { $0 } ?? [])
               == ["testQueue", "summary", "unread", "unanswered", "heldForYou", "olderMailLeftOut", "groups", "atRelayOnly"]
               && relayedMails.count == AnswerLimit.rows
               && relayedMails.allSatisfy { Set($0.keys) == ["id", "from", "to", "sentAt", "age", "tags", "state"] }
               && relayedMails.allSatisfy { ($0["sentAt"] as? String)?.hasSuffix("Z") == true }
               && relayedMails.allSatisfy { mail in
                   ["from", "to"].allSatisfy { Set((mail[$0] as? [String: Any] ?? [:]).keys).isSubset(of: ["address", "also"]) }
               },
               "the list for the relay has other fields than the relay passes on, or a time that is no text")
        expect(relayedText.contains("\"also\":\"builder\"") && !relayedText.contains("\"note\"") && !relayedText.contains("\"inbox\"")
               && !relayedText.contains("mailText") && !relayedText.contains(MailQueueFixture.builder) && !relayedText.contains("Invented note")
               && !relayedText.contains("launcher spacing") && !relayedText.contains("second sample"),
               "the list for the relay carries a note, an inbox or mail text")
        // Under the limit every mail is named, and over it the longest waiting of all groups are.
        func relayedMail(_ rows: [MailQueueRow]) -> [[String]] {
            MailQueueRelayReport(MailQueueReport(MailQueue(rows: rows, peers: []), testQueue: true, now: now) { _, _ in "7m" })
                .groups.map { $0.mails.map(\.id) }
        }
        func waiting(_ number: Int64, minutes: Double, state: String = "active") -> MailQueueRow {
            MailQueueRow(number: number, messageID: "m\(number)", recipientID: "claude:b", addressed: "reviewer", sender: "builder",
                         senderID: "claude:a", body: "x", sentAt: now.addingTimeInterval(-60 * minutes), state: state)
        }
        let waitingLong = (1...21).map { waiting(Int64($0), minutes: Double(100 - $0)) }
        expect(relayedMail(waitingLong) == [(1...20).map { "m\($0)" }], "the relay does not get the 20 longest waiting, oldest first")
        expect(relayedMail(Array(waitingLong.prefix(20))) == [(1...20).map { "m\($0)" }], "20 mails do not all go to the relay")
        expect(relayedMail(waitingLong + [waiting(22, minutes: 200, state: "held"), waiting(23, minutes: 1, state: "held")])
               == [(1...19).map { "m\($0)" }, ["m22"]],
               "the limit does not count the groups together")
        // A dead letter's reason can be what a chat wrote with `agent-mail close --reason`. The
        // window shows it; the list for agents names only the reasons agent-mail writes itself.
        let closed = MailQueue(rows: [
            row(1, to: "claude:a", state: "active", kind: "dead_letter", reason: "request expired"),
            row(2, to: "claude:a", state: "active", kind: "dead_letter", reason: "invented words of a chat"),
            row(3, to: "claude:a", state: "active", kind: "dead_letter"),
        ], peers: [MailQueuePeer(id: "claude:a", name: "builder")])
        let closedNotes = MailQueueReport(closed, testQueue: true, now: now) { _, _ in "7m" }.groups[0].mails.map(\.note)
        expect(closed.mails.map(\.note) == [
            "Tells @builder that their mail to @reviewer was not delivered: request expired.",
            "Tells @builder that their mail to @reviewer was not delivered: invented words of a chat.",
            "Tells @builder that their mail to @reviewer was not delivered.",
        ], "the window does not show a dead letter's reason: \(closed.mails.map(\.note))")
        expect(closedNotes == [
            "Tells @builder that their mail to @reviewer was not delivered.",
            "Tells @builder that their mail to @reviewer was not delivered, for a reason the chat wrote. "
                + "The Mail queue window shows it.",
            "Tells @builder that their mail to @reviewer was not delivered: request expired.",
        ], "the list for agents prints a chat's own reason, or drops agent-mail's: \(closedNotes)")
        expect(QueuedMail.ownReasons.contains("removed by Alexander") && QueuedMail.ownReasons.contains("superseded")
               && !QueuedMail.ownReasons.contains(""),
               "agent-mail's own reasons are not the ones the list for agents names")
        guard case let .success(plainShot)? = store.read() else { fail("mail queue: the store was not read for its names") }
        let plainBuilder = plainShot.peers.first { $0.id == MailQueueFixture.builder }
        let plainWeb = plainShot.peers.first { $0.id == MailQueueFixture.quietWebChat }
        expect(plainBuilder?.name == "builder" && plainBuilder?.also == nil && plainWeb?.also == "sample-notes-4m9x",
               "a store without numbers does not keep its chats' names")

        // An older store without the newer columns still reads; what it cannot know stays unread.
        let legacyURL = try MailQueueFixture.write(to: root.appendingPathComponent("legacy"), now: now, legacy: true)
        guard case let .success(old)? = MailQueueStore(url: legacyURL).read() else {
            fail("mail queue: a store without the newer columns was not read")
        }
        let oldQueue = MailQueue(rows: old.rows, peers: old.peers)
        expect(!old.keepsRemoved, "a store from before agent-mail kept removed mail is said to keep it")
        expect(oldQueue.elsewhere.isEmpty && oldQueue.mails.allSatisfy { $0.longText == nil && $0.place != .shown }
               && oldQueue.mails.filter { $0.place == .atRelay }.count == 3,
               "a store without the relay's counts was reconciled anyway: \(oldQueue.mails.map(\.place))")

        // No store, a file that is none, and a store without a needed column.
        expect(MailQueueStore(url: root.appendingPathComponent("absent/mail.sqlite")).read() == .failure(.missing),
               "a missing store is not reported as missing")
        let junk = root.appendingPathComponent("junk.sqlite")
        try Data("not a database, only invented bytes".utf8).write(to: junk)
        if case .failure(.unreadable)? = MailQueueStore(url: junk).read() {} else {
            fail("mail queue: a file that is no database was not reported as unreadable")
        }
        let bare = root.appendingPathComponent("bare.sqlite")
        var made: OpaquePointer?
        guard sqlite3_open_v2(bare.path, &made, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              sqlite3_exec(made, "CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, sender TEXT, body TEXT, "
                           + "timestamp REAL, seen INTEGER, reply_to TEXT, msg_id TEXT); CREATE TABLE peers(id TEXT, name TEXT)",
                           nil, nil, nil) == SQLITE_OK else {
            fail("mail queue: the bare store could not be made")
        }
        sqlite3_close_v2(made)
        // More rows than one read takes: the newest stay, the snapshot says that older ones are
        // missing, and a mail's text is whole past a NUL inside it.
        let many = root.appendingPathComponent("many.sqlite")
        var crowd: OpaquePointer?
        let more = MailQueueStore.rowLimit + 1
        guard sqlite3_open_v2(many.path, &crowd, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              sqlite3_exec(crowd, "CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, sender TEXT, body TEXT, "
                           + "timestamp REAL, seen INTEGER, reply_to TEXT, msg_id TEXT, state TEXT); "
                           + "CREATE TABLE peers(id TEXT, name TEXT); INSERT INTO peers VALUES('claude:b','reviewer'); "
                           + "WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i < \(more)) "
                           + "INSERT INTO mail SELECT i,'claude:b','builder','invented ' || i,0,0,NULL,'m' || i,'active' FROM c; "
                           + "UPDATE mail SET body = CAST(x'696e76656e746564006d61696c' AS TEXT) WHERE n = \(more)",
                           nil, nil, nil) == SQLITE_OK else {
            fail("mail queue: the store with many rows could not be made")
        }
        sqlite3_close_v2(crowd)
        guard case let .success(newest)? = MailQueueStore(url: many).read() else {
            fail("mail queue: the store with many rows was not read")
        }
        expect(newest.truncated && newest.rows.count == MailQueueStore.rowLimit
               && newest.rows.first?.number == 2 && newest.rows.last?.number == Int64(more),
               "a store with more rows than one read takes did not keep the newest and say so: "
                + "\(newest.rows.count) rows from \(newest.rows.first?.number ?? 0) to \(newest.rows.last?.number ?? 0)")
        expect(newest.rows.last?.body == "invented\u{0}mail", "a mail's text ended at a NUL inside it")
        expect(MailQueue(rows: newest.rows, peers: newest.peers, truncated: newest.truncated).summary.text
               == "\(MailQueueStore.rowLimit) not read · older mail not counted",
               "the counts of a cut read do not say that older mail is missing")
        expect(MailQueueStore(url: bare).read() == .failure(.unknownSchema("mail.state"))
               && MailQueueReadError.unknownSchema("mail.state").message.contains("mail.state"),
               "a store without a needed column is not named")
    } catch {
        fail("mail queue: \(error)")
    }

    // 6. The app reads agent-mail's store unless a preference names an invented one.
    let suite = "vitals-mail-queue-check-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: root.appendingPathComponent(suite).path) else {
        fail("mail queue: no scratch preferences")
    }
    expect(MailQueueStore.configured(defaults).isTest == false
           && MailQueueStore.configured(defaults).url == MailQueueStore.agentMailURL(),
           "without the preference the window does not read agent-mail's store")
    defaults.set("relative/folder", forKey: MailQueueStore.directoryKey)
    expect(!MailQueueStore.configured(defaults).isTest, "a relative folder was taken for a test queue")
    defaults.set("/tmp/sample queue", forKey: MailQueueStore.directoryKey)
    expect(MailQueueStore.configured(defaults).isTest
           && MailQueueStore.configured(defaults).url.path == "/tmp/sample queue/mail.sqlite",
           "the preference does not point the window at the invented store")
    print("ok    mail queue: places, names, the relay's count, one inbox, the button, and the reader on an invented store")
}
