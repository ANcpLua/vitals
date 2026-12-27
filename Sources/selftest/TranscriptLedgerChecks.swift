import Foundation
import SQLite3
import VitalsCore
import VitalsKernel

func runTranscriptLedgerChecks() {
    let fm = FileManager.default
    let t0 = Date(timeIntervalSince1970: 1_796_400_000)
    let procStartA = Date(timeIntervalSince1970: 1_796_399_000)
    let procStartB = Date(timeIntervalSince1970: 1_796_405_000)
    let temp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vitals-transcript-checks-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: temp) }

    do {
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let s1 = temp.appendingPathComponent("11111111-1111-4111-8111-111111111111.jsonl")
        let s2 = temp.appendingPathComponent("22222222-2222-4222-8222-222222222222.jsonl")
        let s3 = temp.appendingPathComponent("33333333-3333-4333-8333-333333333333.jsonl")
        let sub1 = temp.appendingPathComponent("agent-a1.jsonl")
        let sub2 = temp.appendingPathComponent("agent-a2.jsonl")
        for url in [s1, s2, s3, sub1, sub2] {
            try Data("{}\n".utf8).write(to: url)
        }

        // 1. Single terminal entity across /rename, /compact (tail scrolls off custom-title),
        //    and session rotation (/clear or /compact new sessionId) keeps every .jsonl file.
        var ledger = TranscriptEntityLedger()
        let g1 = ledger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 500,
            processStartedAt: procStartA,
            sessionId: "11111111-1111-4111-8111-111111111111",
            currentFile: TranscriptLink(
                sessionId: "11111111-1111-4111-8111-111111111111",
                path: s1.path,
                firstSeenAt: t0,
                modifiedAt: t0,
                knownTitle: "initial"
            ),
            subagents: [SubagentTranscript(
                id: "agent-a1",
                label: "First helper",
                parentSessionId: "11111111-1111-4111-8111-111111111111",
                path: sub1.path,
                depth: 1,
                modifiedAt: t0
            )],
            customTitle: "My Renamed Agent",
            observedAt: t0
        ))
        guard g1.files.count == 1, g1.current?.path == s1.path, g1.stickyCustomTitle == "My Renamed Agent",
              g1.subagents.count == 1 else {
            fail("initial transcript group mismatch: \(g1)")
        }

        // After /rename and /compact, customTitle falls out of the 1 MB tail (nil here); sticky title & link stay.
        let gRenamed = ledger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 500,
            processStartedAt: procStartA.addingTimeInterval(1), // 1 s clock rounding tolerance
            sessionId: "11111111-1111-4111-8111-111111111111",
            currentFile: TranscriptLink(
                sessionId: "11111111-1111-4111-8111-111111111111",
                path: s1.path,
                firstSeenAt: t0,
                modifiedAt: t0.addingTimeInterval(120),
                knownTitle: "renamed-in-registry"
            ),
            subagents: [SubagentTranscript(
                id: "agent-a1",
                label: "First helper",
                parentSessionId: "11111111-1111-4111-8111-111111111111",
                path: sub1.path,
                depth: 1,
                modifiedAt: t0
            )],
            customTitle: nil,
            observedAt: t0.addingTimeInterval(120)
        ))
        guard ledger.entities.count == 1,
              gRenamed.files.count == 1,
              gRenamed.current?.path == s1.path,
              gRenamed.stickyCustomTitle == "My Renamed Agent" else {
            fail("transcript link or sticky title did not survive /rename and /compact: \(gRenamed)")
        }

        // Same terminal process switches to a second sessionId (e.g. /clear, /resume or compact rotation).
        let gRotated = ledger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 500,
            processStartedAt: procStartA,
            sessionId: "22222222-2222-4222-8222-222222222222",
            currentFile: TranscriptLink(
                sessionId: "22222222-2222-4222-8222-222222222222",
                path: s2.path,
                firstSeenAt: t0.addingTimeInterval(240),
                modifiedAt: t0.addingTimeInterval(240)
            ),
            subagents: [SubagentTranscript(
                id: "agent-a2",
                label: "Second helper",
                parentSessionId: "22222222-2222-4222-8222-222222222222",
                path: sub2.path,
                depth: 2,
                modifiedAt: t0.addingTimeInterval(240)
            )],
            observedAt: t0.addingTimeInterval(240)
        ))
        guard ledger.entities.count == 1,
              gRotated.current?.path == s2.path,
              gRotated.earlier.map(\.path) == [s1.path],
              Set(gRotated.subagents.map(\.path)) == [sub1.path, sub2.path],
              gRotated.compactLine == "jsonl: 22222222….jsonl · +1 earlier · 2 subagents" else {
            fail("session rotation inside one terminal dropped earlier .jsonl or subagent: \(gRotated)")
        }

        // 2. New process resumes session 2 (`claude --resume s2`): merges into same entity, keeps s1 + s2.
        let gResumed = ledger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 777,
            processStartedAt: procStartB,
            sessionId: "22222222-2222-4222-8222-222222222222",
            currentFile: TranscriptLink(
                sessionId: "22222222-2222-4222-8222-222222222222",
                path: s2.path,
                firstSeenAt: t0.addingTimeInterval(400),
                modifiedAt: t0.addingTimeInterval(400)
            ),
            observedAt: t0.addingTimeInterval(400)
        ))
        guard ledger.entities.count == 1,
              gResumed.files.map(\.path) == [s2.path, s1.path],
              Set(gResumed.subagents.map(\.path)) == [sub1.path, sub2.path] else {
            fail("resume in new PID did not preserve prior .jsonl chain: \(gResumed)")
        }

        // 3. PID 500 reused much later for an unrelated session must NOT merge into the first entity.
        let gReusedPID = ledger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 500,
            processStartedAt: procStartB,
            sessionId: "33333333-3333-4333-8333-333333333333",
            currentFile: TranscriptLink(
                sessionId: "33333333-3333-4333-8333-333333333333",
                path: s3.path,
                firstSeenAt: t0.addingTimeInterval(500),
                modifiedAt: t0.addingTimeInterval(500)
            ),
            observedAt: t0.addingTimeInterval(500)
        ))
        guard ledger.entities.count == 2,
              gReusedPID.files.map(\.path) == [s3.path],
              gReusedPID.subagents.isEmpty else {
            fail("reused PID with different start time merged into wrong entity: \(gReusedPID)")
        }

        // 4. Missing-file flagging without loss and desktop hostSessionId continuity across restarts.
        try fm.removeItem(at: s1)
        let gAfterDelete = ledger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 777,
            processStartedAt: procStartB,
            sessionId: "22222222-2222-4222-8222-222222222222",
            currentFile: TranscriptLink(
                sessionId: "22222222-2222-4222-8222-222222222222",
                path: s2.path,
                firstSeenAt: t0.addingTimeInterval(400),
                modifiedAt: t0.addingTimeInterval(400)
            ),
            observedAt: t0.addingTimeInterval(405)
        ))
        guard gAfterDelete.earlier.first?.path == s1.path,
              gAfterDelete.earlier.first?.exists == false else {
            fail("deleted earlier .jsonl should remain listed with exists=false: \(gAfterDelete)")
        }

        let hostA = temp.appendingPathComponent("host-a.jsonl")
        let hostB = temp.appendingPathComponent("host-b.jsonl")
        try Data("{\"type\":\"user\"}\n".utf8).write(to: hostA)
        try Data("{\"type\":\"user\"}\n".utf8).write(to: hostB)
        var hostLedger = TranscriptEntityLedger()
        _ = hostLedger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 801,
            processStartedAt: t0,
            hostSessionId: "local_desktop_tab_1",
            sessionId: "44444444-4444-4444-8444-444444444444",
            currentFile: TranscriptLink(
                sessionId: "44444444-4444-4444-8444-444444444444",
                path: hostA.path,
                firstSeenAt: t0,
                modifiedAt: t0
            ),
            observedAt: t0
        ))
        let gHostRestart = hostLedger.record(AgentTranscriptObservation(
            harness: "claude",
            pid: 902,
            processStartedAt: t0.addingTimeInterval(600),
            hostSessionId: "local_desktop_tab_1",
            sessionId: "55555555-5555-4555-8555-555555555555",
            currentFile: TranscriptLink(
                sessionId: "55555555-5555-4555-8555-555555555555",
                path: hostB.path,
                firstSeenAt: t0.addingTimeInterval(600),
                modifiedAt: t0.addingTimeInterval(600)
            ),
            observedAt: t0.addingTimeInterval(600)
        ))
        guard hostLedger.entities.count == 1,
              gHostRestart.current?.path == hostB.path,
              gHostRestart.earlier.map(\.path) == [hostA.path] else {
            fail("hostSessionId restart did not merge transcripts into one entity: \(gHostRestart)")
        }

        // 5. TranscriptLedgerStore atomic round-trip and idle no-op write skipping.
        let storeURL = temp.appendingPathComponent("agent-transcripts.json")
        let store = TranscriptLedgerStore(fileURL: storeURL)
        store.update { $0 = ledger }
        let mtime1 = try storeURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let inode1 = try fm.attributesOfItem(atPath: storeURL.path)[.systemFileNumber] as? NSNumber
        // Same observation 10 s later (under 5 min throttle) must skip rewriting the file.
        store.update { state in
            _ = state.record(AgentTranscriptObservation(
                harness: "claude",
                pid: 777,
                processStartedAt: procStartB,
                sessionId: "22222222-2222-4222-8222-222222222222",
                currentFile: TranscriptLink(
                    sessionId: "22222222-2222-4222-8222-222222222222",
                    path: s2.path,
                    firstSeenAt: t0.addingTimeInterval(400),
                    modifiedAt: t0.addingTimeInterval(400)
                ),
                observedAt: t0.addingTimeInterval(415)
            ))
        }
        let inode2 = try fm.attributesOfItem(atPath: storeURL.path)[.systemFileNumber] as? NSNumber
        let mtime2 = try storeURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard inode1 == inode2, mtime1 == mtime2, store.load() == ledger else {
            fail("TranscriptLedgerStore rewrote disk on unchanged observation or lost data on round-trip")
        }

        // The file is decoded once, also by another store's write only once more. A transcript that
        // merely grew waits in memory; a new title goes to disk at once, and release() writes the rest.
        func observe(_ seconds: TimeInterval, title: String? = nil) {
            store.update { state in
                _ = state.record(AgentTranscriptObservation(
                    harness: "claude", pid: 777, processStartedAt: procStartB,
                    sessionId: "22222222-2222-4222-8222-222222222222",
                    currentFile: TranscriptLink(sessionId: "22222222-2222-4222-8222-222222222222", path: s2.path,
                                                firstSeenAt: t0.addingTimeInterval(400), modifiedAt: t0.addingTimeInterval(seconds)),
                    customTitle: title, observedAt: t0.addingTimeInterval(seconds)
                ))
            }
        }
        func inode() throws -> NSNumber? { try fm.attributesOfItem(atPath: storeURL.path)[.systemFileNumber] as? NSNumber }
        func onDisk() -> TranscriptEntityLedger { TranscriptLedgerStore(fileURL: storeURL).load() }
        for seconds in 420..<440 { observe(TimeInterval(seconds)) }
        guard try inode() == inode1, store.load() != onDisk(), store.load().recordsTheSame(as: onDisk()),
              store.decodings.withLock({ $0 }) == 0 else {
            fail("a transcript that only grew was written, or the ledger was decoded again (\(store.decodings.withLock { $0 }))")
        }
        observe(440, title: "a-new-title")
        guard try inode() != inode1, store.load() == onDisk() else { fail("a new title did not reach the disk at once") }
        observe(441)
        store.release()
        guard onDisk().entities.contains(where: { $0.files.contains { $0.modifiedAt == t0.addingTimeInterval(441) } }) else {
            fail("release() lost the times that waited")
        }
        TranscriptLedgerStore(fileURL: storeURL).update { $0.entities.removeAll { $0.stickyCustomTitle == "a-new-title" } }
        guard !store.load().entities.contains(where: { $0.stickyCustomTitle == "a-new-title" }), store.decodings.withLock({ $0 }) == 1 else {
            fail("what another process wrote was not read")
        }

        // 6. Pruning drops only retired entities whose tracked .jsonl files are all gone.
        var prunable = ledger
        prunable.prune(now: t0.addingTimeInterval(40 * 86_400))
        guard prunable.entities.count == 2 else {
            fail("prune dropped entities that still have existing .jsonl files on disk")
        }
        try fm.removeItem(at: s3)
        prunable.prune(now: t0.addingTimeInterval(40 * 86_400))
        guard prunable.entities.count == 1 else {
            fail("prune did not drop expired entity after its .jsonl file was deleted")
        }

        // 7. Antigravity (agy) transcript.jsonl + transcript_full.jsonl + child/nested subagent discovery.
        let agyRoot = temp.appendingPathComponent("agy", isDirectory: true)
        let gHome = GeminiHome(root: agyRoot)
        try fm.createDirectory(at: gHome.presenceDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: gHome.annotationsDirectory, withIntermediateDirectories: true)
        let rootID = "aaaaaaaa-0000-4000-8000-000000000001"
        let childID = "bbbbbbbb-0000-4000-8000-000000000002"
        let grandID = "cccccccc-0000-4000-8000-000000000003"
        let lockURL = gHome.presenceDirectory.appendingPathComponent("\(rootID).lock")
        try Data().write(to: lockURL)
        for cid in [rootID, childID, grandID] {
            let logs = gHome.transcriptURL(for: cid).deletingLastPathComponent()
            try fm.createDirectory(at: logs, withIntermediateDirectories: true)
            try Data("{\"type\":\"planner_response\",\"status\":\"done\"}\n".utf8)
                .write(to: gHome.transcriptURL(for: cid))
            try Data("{\"type\":\"planner_response\",\"full\":true}\n".utf8)
                .write(to: gHome.fullTranscriptURL(for: cid))
        }
        try Data("title: \"Parent Neon Chat\"\n".utf8).write(to: gHome.annotationURL(for: rootID))
        try Data("title: \"Tool Researcher\"\n".utf8).write(to: gHome.annotationURL(for: childID))

        var db: OpaquePointer?
        guard sqlite3_open(gHome.summariesDatabaseURL.path, &db) == SQLITE_OK, let db else {
            fail("could not open synthetic conversation_summaries.db")
        }
        let schema = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT '',
                workspace_uris TEXT NOT NULL DEFAULT '[]',
                last_modified_time TEXT NOT NULL DEFAULT '',
                agent_name TEXT NOT NULL DEFAULT '',
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0,
                killed INTEGER NOT NULL DEFAULT 0
            );
            INSERT INTO conversation_summaries VALUES
              ('\(rootID)', 'Root', 'CASCADE_RUN_STATUS_RUNNING', '["file:///example"]', '2026-12-04T17:00:00Z', '', '', 0, 0),
              ('\(childID)', '', 'CASCADE_RUN_STATUS_RUNNING', '["file:///example"]', '2026-12-04T17:01:00Z', 'self', '\(rootID)', 1, 0),
              ('\(grandID)', 'Deep Check', 'CASCADE_RUN_STATUS_IDLE', '["file:///example"]', '2026-12-04T17:02:00Z', 'research', '\(childID)', 2, 0);
            PRAGMA wal_checkpoint(TRUNCATE);
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            fail("failed seeding synthetic conversation_summaries.db")
        }
        sqlite3_close(db)

        let loaded = GeminiSessionStore.loadAntigravity(
            home: gHome,
            agyPIDs: [getpid()],
            now: t0,
            isLockHeld: { $0.lastPathComponent == lockURL.lastPathComponent },
            pidsByLockPath: { pids, _ in [lockURL.path: pids[0]] },
            lostTerminal: { _ in false }
        )
        guard loaded.count == 1,
              let root = loaded.first,
              root.transcriptPath == gHome.transcriptURL(for: rootID).path,
              root.fullTranscriptPath == gHome.fullTranscriptURL(for: rootID).path,
              root.subagents.count == 2,
              let direct = root.subagents.first(where: { $0.id == childID }),
              direct.label == "Tool Researcher",
              direct.depth == 1,
              direct.status == "working",
              direct.fullPath == gHome.fullTranscriptURL(for: childID).path,
              let nested = root.subagents.first(where: { $0.id == grandID }),
              nested.label == "Deep Check",
              nested.depth == 2,
              nested.status == "idle" else {
            fail("agy transcript and nested subagent discovery mismatch: \(loaded)")
        }
        GeminiSessionStore.clearCaches()

        // 8. The chats of the shared agy server have one process and stay apart. A chat in a terminal of its own
        //    keeps the file from before /clear.
        func helper(_ id: String, of parent: String, depth: Int = 1) -> SubagentTranscript {
            SubagentTranscript(id: id, label: id, parentSessionId: parent, path: temp.appendingPathComponent("\(id).jsonl").path, depth: depth)
        }
        func chat(_ id: String, helpers: [SubagentTranscript] = [], shared: Bool = true) -> GeminiSession {
            GeminiSession(environment: .antigravity, sessionId: id, pid: 900, title: "title of \(id)", status: .idle,
                          processStartedAt: t0, subagents: helpers, isSharedServer: shared)
        }
        func see(_ session: GeminiSession, in ledger: inout TranscriptEntityLedger) -> AgentTranscriptGroup {
            let file = TranscriptLink(sessionId: session.sessionId, path: temp.appendingPathComponent("\(session.sessionId).jsonl").path,
                                      firstSeenAt: t0, modifiedAt: t0, knownTitle: session.title, isCurrent: true)
            return ledger.record(AgentTranscriptObservation(agy: session, currentFile: file, observedAt: t0))
        }
        func names(_ group: AgentTranscriptGroup) -> [String] { group.allPaths.map { URL(fileURLWithPath: $0).lastPathComponent } }
        let one = chat("one", helpers: [helper("one-a", of: "one"), helper("one-b", of: "one-a", depth: 2)]), two = chat("two")
        var served = TranscriptEntityLedger()
        guard names(see(one, in: &served)) == ["one.jsonl", "one-a.jsonl", "one-b.jsonl"], names(see(two, in: &served)) == ["two.jsonl"],
              served.entities.count == 2 else {
            fail("two chats of one agy server share their transcripts: \(served.entities)")
        }
        var terminal = TranscriptEntityLedger()
        _ = see(chat("before", shared: false), in: &terminal)
        guard names(see(chat("after", shared: false), in: &terminal)) == ["after.jsonl", "before.jsonl"] else {
            fail("an agy chat in its own terminal lost its earlier transcript")
        }

        // 9. A ledger in which they were mixed: each running chat gets its own files back, and the file of a chat
        //    that is gone stays in the ledger.
        var mixed = TranscriptEntityLedger()
        for old in [chat("gone", shared: false), chat("one", helpers: one.subagents, shared: false), chat("two", shared: false)] { _ = see(old, in: &mixed) }
        let before = Set(mixed.entities.flatMap { $0.files.map(\.path) + $0.subagents.map(\.path) })
        guard mixed.entities.count == 1, before.count == 5 else { fail("the mixed ledger of this check is not mixed") }
        let apart = [see(chat("one"), in: &mixed), see(two, in: &mixed)]
        guard apart.map(names) == [["one.jsonl", "one-a.jsonl", "one-b.jsonl"], ["two.jsonl"]],
              apart.map(\.stickyCustomTitle) == ["title of one", "title of two"],
              mixed.entities.count == 3, mixed.entities[0].files.map(\.sessionId) == ["gone"], mixed.entities[0].stickyCustomTitle == "title of gone",
              Set(mixed.entities.flatMap { $0.files.map(\.path) + $0.subagents.map(\.path) }) == before else {
            fail("mixed agy transcripts did not come apart without a loss: \(mixed.entities)")
        }
        let settled = mixed
        _ = [see(chat("one"), in: &mixed), see(two, in: &mixed)]
        guard mixed == settled else { fail("a second scan changed transcripts that were apart already") }
        print("ok    transcript ledger: /rename, /compact, multi-.jsonl grouping, resume, PID reuse, store no-op, agy full+subagents, chats of one agy server apart")
    } catch {
        fail("transcript ledger fixture error: \(error)")
    }
}
