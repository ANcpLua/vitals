import Foundation
import SQLite3
import VitalsCore
import VitalsKernel

/// The archive in the Mail queue window: what a chat that ended had not read. Invented mail only.
func runMailArchiveChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("mail archive: \(message)") }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hourAgo = now.timeIntervalSince1970 - 3_600
    func row(_ number: Int64, state: String = "archived", shows: Int = 0, kind: String = "message", quiet: Bool = false,
             wantsReply: Bool = false, archivedAt: Double? = nil, removedAt: Double = 0, reason: String = "") -> MailQueueRow {
        MailQueueRow(number: number, messageID: "a\(number)", recipientID: "claude:gone", addressed: "tester",
                     sender: kind == "dead_letter" ? "agent-mail" : "builder", senderID: kind == "dead_letter" ? "" : "claude:a",
                     body: "archived line \(number)", sentAt: now.addingTimeInterval(-90_000), state: state,
                     wantsReply: wantsReply, kind: kind, quiet: quiet, reason: reason, removedAt: removedAt, shows: shows,
                     archivedAt: archivedAt ?? hourAgo)
    }

    // 1. Where an archived row is: never read by form and word, apart from what may have been read.
    expect(QueuedMail.place(of: row(1)) == .neverRead && QueuedMail.place(of: row(2, shows: 3)) == .maybeRead,
           "an archived row is not never read without a show and maybe read with one")
    expect(QueuedMail.place(of: row(3, archivedAt: 0)) == nil, "an archived row without the moment it was archived is listed")
    expect(QueuedMail.Place.neverRead.word == "never read" && QueuedMail.Place.maybeRead.word == "maybe read"
           && QueuedMail.Place.neverRead.group == nil && QueuedMail.Place.maybeRead.group == nil,
           "the archive's places have other words, or stand in a list of the queue")
    expect(QueuedMail.Place.neverRead.sentence(recipient: "@tester").hasPrefix("Never read:")
           && QueuedMail.Place.maybeRead.sentence(recipient: "@tester").hasPrefix("Maybe read:"),
           "the archive's sentences do not begin with what is known about the reading")

    // 2. The lists. What was archived last stands first, a removed mail stands apart while Undo can
    //    put it back, and what no chat wrote for another is automatic whether it was shown or not.
    let waiting = MailQueueRow(number: 20, messageID: "q20", recipientID: "claude:b", addressed: "reviewer", sender: "builder",
                               senderID: "claude:a", body: "on its way", sentAt: now, state: "active")
    let rows = [
        row(1, archivedAt: hourAgo + 60), row(2, wantsReply: true), row(3, shows: 2), row(4, quiet: true),
        row(5, shows: 1, kind: "dead_letter", reason: "request expired"),
        row(6, state: "removed", removedAt: now.timeIntervalSince1970 - 120),
        row(7, state: "removed", removedAt: now.timeIntervalSince1970 - 720),
        waiting
    ]
    let peers = [MailQueuePeer(id: "claude:a", name: "builder"), MailQueuePeer(id: "claude:b", name: "reviewer")]
    let archive = MailArchive(rows: rows, peers: peers, count: MailArchive.Count(total: 5, neverRead: 2))
    func ids(_ list: MailArchive.List, in archive: MailArchive) -> [String] { archive.mails(in: list).map(\.messageID) }
    expect(ids(.neverRead, in: archive) == ["a1", "a2"] && ids(.maybeRead, in: archive) == ["a3"]
           && ids(.automatic, in: archive) == ["a5", "a4"] && ids(.removed, in: archive) == ["a7", "a6"],
           "the archive's lists are \(MailArchive.List.allCases.map { ids($0, in: archive) })")
    expect(ids(.removed, in: archive.current(at: now)) == ["a6"] && archive.current(at: now).mails.count == 6,
           "a mail removed from the archive stays listed after its time for Undo")
    expect(MailArchive.List.allCases.map(\.title)
            == ["Never read", "Shown, maybe read", "Automatic notes", "Removed, can be put back"],
           "the archive's lists have other titles")
    let never = archive.mails(in: .neverRead)
    let automatic = archive.mails(in: .automatic)
    expect(never.map(\.tags) == [["never read"], ["never read", "Request"]]
           && automatic.map(\.tags) == [["maybe read", "Dead letter"], ["never read", "quiet note"]]
           && archive.mails(in: .maybeRead)[0].tags == ["maybe read"],
           "the rows' words are \(never.map(\.tags)), \(automatic.map(\.tags))")
    expect(never[0].recipient == "@tester" && never[0].sender == "@builder" && never[0].isArchived
           && never[0].archivedAt == Date(timeIntervalSince1970: hourAgo + 60) && !never[0].automatic && automatic[1].automatic,
           "an archived mail is from \(never[0].sender) to \(never[0].recipient), archived \(String(describing: never[0].archivedAt))")
    expect(never[0].spoken == "Message from @builder to @tester, never read: archived line 1",
           "an archived row reads to VoiceOver as: \(never[0].spoken)")

    // 3. Nothing of the archive is mail on its way: not in the queue, its counts or the list for agents.
    let queue = MailQueue(rows: rows, peers: peers)
    expect(queue.mails.map(\.messageID) == ["q20"] && queue.summary.unread == 1,
           "archived mail stands in the queue: \(queue.mails.map(\.messageID))")
    let report = MailQueueReport(queue, testQueue: true, now: now) { _, _ in "7m" }
    let printed = (try? JSONEncoder().encode(report)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    expect(report.groups.map(\.id) == ["unread"] && !printed.isEmpty && !printed.lowercased().contains("archiv")
           && !printed.contains("never read"),
           "the list for agents tells of the archive: \(report.groups.map(\.id))")

    // 4. How much it holds, in words.
    expect(MailArchive.Count(total: 5, neverRead: 2).text == "5 mails · 2 never read"
           && MailArchive.Count(total: 1, neverRead: 1).text == "1 mail · 1 never read"
           && MailArchive.Count(total: 0, neverRead: 0).text == "no mail"
           && MailArchive.Count(total: 2, neverRead: 9).neverRead == 2,
           "the archive's count reads \(MailArchive.Count(total: 5, neverRead: 2).text)")

    // 5. Removing there: everything in the archive can go, nobody is told, and Undo puts it back.
    let deadLetter = automatic[0]
    expect(MailRemoval.offer(for: never[1], relayTakesRetract: false) == .offered
           && MailRemoval.offer(for: deadLetter, relayTakesRetract: false) == .offered,
           "a mail in the archive, or a record agent-mail wrote, cannot be removed there")
    expect(MailRemoval.question(for: never[1], keepsRemoved: true)
            == "Remove it from your archive? You can undo it for 10 minutes. Nobody is told."
           && MailRemoval.question(for: never[1], keepsRemoved: false) == "Remove it from your archive? This cannot be undone.",
           "the question before a removal in the archive is: \(MailRemoval.question(for: never[1], keepsRemoved: true))")
    let removed = archive.mails(in: .removed)[1]
    expect(removed.isArchived && MailRemoval.canUndo(removed, now: now) && removed.sentence.hasPrefix("You removed it from your archive.")
           && never[0].sentence == QueuedMail.Place.neverRead.sentence(recipient: "@tester"),
           "a mail removed from the archive says: \(removed.sentence)")
    expect(MailRemoval.sentence(of: .removed, for: never[0]) == "Removed from your archive."
           && MailRemoval.sentence(of: .restored, for: never[0]) == "Put back into your archive."
           && MailRemoval.sentence(of: .removed, for: queue.mails[0]) == MailRemoval.Outcome.removed.sentence(recipient: "@reviewer"),
           "the sentence after a removal in the archive is: \(MailRemoval.sentence(of: .removed, for: never[0]))")
    expect(MailRemoval.departure(removed: true, archived: true).sentence == "No longer in your archive: you removed it."
           && MailRemoval.departure(removed: false, archived: true).word == "not listed now"
           && MailRemoval.departure(removed: false).word == "left the queue",
           "a mail that left the archive is said to have left the queue")
    // A mail that is open while agent-mail archives it leaves the queue unread: the sentence says
    // so where an archive is kept, and only there.
    let leftQueue = MailRemoval.departure(removed: false, archives: true).sentence
    expect(leftQueue == "No longer in the queue: its chat has read it, or it was answered or taken back, "
            + "or its chat ended and the mail is in your archive. This is the text as Vitals last saw it."
           && !MailRemoval.departure(removed: false).sentence.contains("archive")
           && !MailRemoval.departure(removed: true, archives: true).sentence.contains("archive"),
           "a mail that left the queue for the archive is said to have been read: \(leftQueue)")

    // 6. The reader on an invented store in agent-mail's layout.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-mail-archive-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        let url = try MailQueueFixture.write(to: root.appendingPathComponent("now"), now: now)
        let store = MailQueueStore(url: url)
        guard case let .success(plain)? = store.read(), case let .success(full)? = store.read(archive: true) else {
            fail("mail archive: the invented store was not read")
        }
        expect(plain.archive == MailArchiveSnapshot(total: MailQueueFixture.archived, neverRead: MailQueueFixture.archivedNeverRead),
               "a read for the queue brings \(String(describing: plain.archive)) of the archive")
        expect(full.archive?.rows?.count == MailQueueFixture.archived && full.archive?.truncated == false
               && full.archive?.total == MailQueueFixture.archived && full.rows == plain.rows,
               "a read for the archive brings \(full.archive?.rows?.count ?? -1) of its mails, or another queue")
        expect(!plain.rows.contains { $0.archivedAt > 0 || $0.state == "archived" }, "archived mail is among the rows of the queue")
        let kept = MailArchive(rows: full.archive?.rows ?? [], peers: full.peers,
                               count: MailArchive.Count(total: full.archive?.total ?? 0, neverRead: full.archive?.neverRead ?? 0))
        expect(kept.mails(in: .neverRead).count == MailQueueFixture.archivedNeverRead && kept.mails(in: .maybeRead).count == 1
               && kept.mails(in: .automatic).map(\.kind) == [.deadLetter, .message],
               "the invented archive lists \(MailArchive.List.allCases.map { kept.mails(in: $0).count })")
        // The chat that ended has no inbox in the store, as in agent-mail's own a day after a
        // chat's end. A mail to it is named as its sender wrote it, and a record agent-mail wrote,
        // which carries no such name, by the inbox's ID where the store has no number for it.
        expect(!full.peers.contains { $0.id == MailQueueFixture.ended } && full.archive?.ended.isEmpty == true
               && plain.archive?.ended.isEmpty == true
               && kept.mails.filter { $0.kind.isPeerMail }.allSatisfy { $0.recipient == "@tester" }
               && kept.mails.filter { !$0.kind.isPeerMail }.map(\.recipient) == ["@" + MailQueueFixture.ended],
               "the archive names the chat that ended as \(Set(kept.mails.map(\.recipient)))")
        // In a store with agent-mail's numbers the chat keeps the one it had, also after its end.
        let numberedURL = try MailQueueFixture.write(to: root.appendingPathComponent("numbered"), now: now, numbered: true)
        guard case let .success(counted)? = MailQueueStore(url: numberedURL).read(archive: true),
              case let .success(countedQueue)? = MailQueueStore(url: numberedURL).read() else {
            fail("mail archive: the numbered store was not read")
        }
        let gone = "localWorker-\(MailQueueFixture.endedNumber)"
        let named = MailArchive(rows: counted.archive?.rows ?? [], peers: counted.peers + (counted.archive?.ended ?? []),
                                count: MailArchive.Count(total: counted.archive?.total ?? 0, neverRead: counted.archive?.neverRead ?? 0))
        expect(counted.archive?.ended == [MailQueuePeer(id: MailQueueFixture.ended, name: gone)]
               && countedQueue.archive?.ended.isEmpty == true && !counted.peers.contains { $0.id == MailQueueFixture.ended }
               && named.mails.count == MailQueueFixture.archived && named.mails.allSatisfy { $0.recipient == "@" + gone },
               "a chat that ended is not named by the number it had: \(Set(named.mails.map(\.recipient)))")
        expect(kept.mails(in: .neverRead).first?.kind == .message && kept.mails(in: .neverRead).last?.kind == .request,
               "the archive's newest mail of one moment does not stand first")

        // A mail removed there stays with the archive while it can be put back, and is counted out.
        let target = kept.mails(in: .neverRead)[0]
        var writer: OpaquePointer?
        guard sqlite3_open_v2(url.path, &writer, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(writer, "UPDATE mail SET state='removed',removed_from='archived',removed_at=\(now.timeIntervalSince1970 - 60) "
                           + "WHERE msg_id='\(target.messageID)'", nil, nil, nil) == SQLITE_OK else {
            fail("mail archive: the invented store could not be changed")
        }
        guard case let .success(after)? = store.read(archive: true) else { fail("mail archive: the changed store was not read") }
        let afterwards = MailArchive(rows: after.archive?.rows ?? [], peers: after.peers,
                                     count: MailArchive.Count(total: after.archive?.total ?? 0, neverRead: after.archive?.neverRead ?? 0))
        expect(after.archive?.total == MailQueueFixture.archived - 1 && after.archive?.neverRead == MailQueueFixture.archivedNeverRead - 1
               && afterwards.mails(in: .removed).map(\.id) == [target.id] && afterwards.mails(in: .removed)[0].isArchived
               && after.rows == plain.rows,
               "a mail removed from the archive is counted, lost, or stands in the queue: \(String(describing: after.archive?.total))")

        // More than one read takes: the last archived are read, and the count stays whole.
        let more = MailQueueStore.archiveLimit + 1
        guard sqlite3_exec(writer, "WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i < \(more)) "
                           + "INSERT INTO mail(n,recipient,sender,body,timestamp,tag,msg_id,state,archived_at) "
                           + "SELECT 5000+i,'claude:gone','builder','invented ' || i,0,'old' || i,'old' || i,'archived',100+i FROM c",
                           nil, nil, nil) == SQLITE_OK else {
            fail("mail archive: the store with a large archive could not be made")
        }
        sqlite3_close_v2(writer)
        guard case let .success(large)? = store.read(archive: true) else { fail("mail archive: the large archive was not read") }
        expect(large.archive?.truncated == true && large.archive?.rows?.count == MailQueueStore.archiveLimit
               && large.archive?.total == MailQueueFixture.archived - 1 + more
               && large.archive?.rows?.first?.number == Int64(5000 + more - (MailQueueStore.archiveLimit - MailQueueFixture.archived) + 1),
               "a large archive is read as \(large.archive?.rows?.count ?? -1) of \(large.archive?.total ?? -1) from row \(large.archive?.rows?.first?.number ?? 0)")

        // A store from before the archive has none, and the window offers no way to one.
        let old = try MailQueueFixture.write(to: root.appendingPathComponent("legacy"), now: now, legacy: true)
        guard case let .success(legacy)? = MailQueueStore(url: old).read(archive: true) else {
            fail("mail archive: the legacy store was not read")
        }
        expect(legacy.archive == nil, "a store without agent-mail's column for the archive is said to keep one")
    } catch {
        fail("mail archive: \(error)")
    }
    print("ok    mail archive: never read apart from maybe read, the lists, the count, removal with Undo, and the reader on an invented store")
}
