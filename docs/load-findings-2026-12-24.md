# Was in Vitals dauernd Last macht

Stand: main bei 368a190, gelesen am 2026-12-24 in einer Cloud-Sitzung unter Linux. Nichts davon ist auf dem Mac gemessen: „bewiesen“ heißt, der Code tut es nachweislich; wie viel CPU es kostet, ist geschätzt. Sortiert nach erwarteter Wirkung. Doppelte Funde aus zwei Suchläufen stehen beide da, sie bestätigen einander.

| Nr. | Wirkung | Wann | Stelle | Fund |
| --- | --- | --- | --- | --- |
| 1 | sehr groß | always | GeminiSessionStore.swift:149 | agy transcripts above 4 MiB lose the incremental path: the last 4 MiB are read and JSON-decoded again on every change |
| 2 | sehr groß | other window open | QuestionObservation.swift:242 | Each time a Claude session starts a turn, its whole transcript is read from byte 0 and every line JSON-decoded |
| 3 | sehr groß | other window open | QuestionObservation.swift:242 | The question scanner forgets an agent's read position when its turn ends and re-reads and re-parses the whole transcript when the next turn starts |
| 4 | sehr groß | menu open | ClaudeSectionView.swift:622 | Open menu in Columns mode (the default) throws away and rebuilds the whole agent board on every scan and every 2 s tick |
| 5 | groß | menu open | SessionTranscriptScanner.swift:196 | Opening the menu or a window more than 60 s after the last one closed re-parses the 1 MB tail of every live session AND of every subagent transcript those sessions ever wrote, including ones finished long ago |
| 6 | groß | agents window open | SessionTranscriptScanner.swift:301 | Every appended line makes the next scan read and parse that transcript's last 1 MB from scratch; nothing is incremental |
| 7 | groß | other window open | MenuBar.swift:42 | An open Checklists window runs the whole mail and question machinery: roster watch at 60 ms plus transcript watch of every working Claude session |
| 8 | groß | always | HostedAgentsLink.swift:435 | With every window closed, each checklist write by any agent re-encodes all checklists with their activity on the main actor and sends them to the relay |
| 9 | groß | other window open | AgentMailPanel.swift:113 | An open Checklists window starts the whole Messages pipeline: mail polling at 60 ms, FSEvents on ~/.claude, and a watch on every live agent's transcript |
| 10 | groß | agents window open | AgentsPanel.swift:193 | Agents window: every push invalidates the whole SwiftUI tree and every realized card, also when nothing changed |
| 11 | groß | always | pack.sh:98 | No step of ./pack.sh check or CI measures load. The existing counters count file reads per call, never scans, model builds or redraws over time |
| 12 | groß | agents window open | MenuInteractionChecks.swift:965 | The closest check, checkRegistryEvents, only waits for at least one event. It has no upper limit and never connects the observer to ClaudeMonitor |
| 13 | groß | rare event | install.sh:420 | install.sh keeps the previous app only until the script ends. restore() could bring it back, but nothing measures between start and deletion, and the restart closes the window that causes the load |
| 14 | groß | always | ClaudeMonitor.swift:247 | Vitals never reads its own CPU time and has no brake: with an agent window open, the refresh rate depends only on how often others write |
| 15 | mittel | agents window open | TranscriptLedgerStore.swift:33 | The transcript ledger is decoded in full twice per scan and rewritten to disk on practically every scan while any agent writes, although it is meant to stay idle |
| 16 | mittel | agents window open | SessionTranscriptScanner.swift:416 | Each scan walks every live session's folder and re-reads and re-parses the .meta.json of every subagent, current and earlier, although those files do not change |
| 17 | mittel | agents window open | AutoFix.swift:83 | Any event in the session registry, the browsers' Sessions folders or agy's daemon folder repeats the full discovery, which reads and decodes every desktop-app session record ever made, archived ones included |
| 18 | mittel | menu open | ClaudeMonitor.swift:241 | Caches that hold only small parsed summaries are dropped 60 s after the last window closes, so the next menu opening reparses every live agy transcript and every browser session file |
| 19 | mittel | agents window open | ClaudeMonitor.swift:327 | The whole Gemini and browser scan runs on every scan, also when only a Claude transcript changed |
| 20 | mittel | agents window open | SessionRegistryObserver.swift:36 | A browser tab change or an agy annotation, presence or daemon file forces a full Claude discovery |
| 21 | mittel | agents window open | GeminiSessionStore.swift:256 | A Chromium session file of up to 32 MB is read, copied and parsed completely after each tab change |
| 22 | mittel | agents window open | GeminiSessionStore.swift:151 | If the last line is unfinished or has no newline when it is read, the next change reparses the whole transcript, also below 4 MiB |
| 23 | mittel | always | AgentMailObservation.swift:508 | With every window closed, mail.sqlite is re-read up to 4 times per second, each time with a full scan of the mail table |
| 24 | mittel | always | HostedAgentsLink.swift:435 | Every checklist change re-encodes and uploads all of about 120 checklists with their activity, on the main thread |
| 25 | mittel | other window open | ChecklistPanelModel.swift:179 | The open Checklists window reloads on the main thread, waits there for the writer's lock and redraws everything two times per write |
| 26 | mittel | agents window open | MenuBar.swift:145 | Each claude.onChange builds two complete ClaudeSectionModels on the main thread for agent-mail alone, plus up to four more for the visible views; each model reads and decodes a file in /private/tmp |
| 27 | mittel | other window open | TranscriptsMenu.swift:43 | Open Transcripts window rebuilds its complete menu tree on the main thread at every session change, also while covered |
| 28 | mittel | other window open | MenuBar.swift:91 | System window left open but covered or on another Space keeps the 2 s sampling loop, per-process footprint calls, header and row redraws, and optionally nettop |
| 29 | mittel | menu open | MenuBar.swift:193 | Opening the menu starts a burst of subprocesses and parses all MCP configuration on the main thread; the MCP parse repeats whenever the set of session folders changes while the menu is open |
| 30 | mittel | always | ClaudeSectionView.swift:1274 | Every card builds its full tooltip text, and in the menu also its full copy text with all subagent paths, on every update although nobody hovers or copies |
| 31 | mittel | always | MenuBar.swift:143 | ClaudeMonitor.model() is built 3 to 6 times per onChange, each time with a disk read and JSON decode of the web chat shadow on the main thread |
| 32 | mittel | menu open | MenuBar.swift:193 | Opening the menu fires about a dozen model builds and at least three full board builds within the first seconds |
| 33 | mittel | menu open | ClaudeSectionView.swift:390 | List mode, or only one platform lane: a full set of new cards is built on each update just to compare height and id, then discarded |
| 34 | mittel | agents window open | MenuBar.swift:143 | AgentsPanel is never built, opened or closed by a check, and its wiring sits in MenuBarController.start(), where no check can reach it. One change there builds the model three times |
| 35 | mittel | agents window open | ClaudeMonitor.swift:48 | ClaudeMonitor accepts no clock, scan function, home or event source. scanSessions takes two roots but still reads the real Claude desktop folder |
| 36 | mittel | rare event | install.sh:369 | The updater installs any new main that passes the local gate. It asks neither for CI nor for a load result, and would rebuild a rolled-back version on every run |
| 37 | mittel | always | CHANGELOG.md:169 | Load was measured by hand, last on 2026-12-10, and no script for it is in the repository. 52 commits, 38 of them in Sources, followed without a reading |
| 38 | klein | agents window open | SessionTranscriptScanner.swift:83 | For each session id without a transcript at the expected path, every scan lists ~/.claude/projects and probes every project folder, and dead ids stay in the ledger |
| 39 | klein | rare event | AutoFix.swift:451 | For a session with an auto-fix pull request the whole transcript is read from byte 0 again after each cache release |
| 40 | klein | agents window open | SessionRegistryObserver.swift:18 | Watch paths, instruction-file checks and settings.json are recomputed on every scan although a transcript append cannot change them |
| 41 | klein | always | ClaudeMonitor.swift:208 | Each change builds the whole section model 2 to 4 times on the main thread, and each build reads and decodes the web-chat file from /private/tmp |
| 42 | klein | agents window open | GeminiSessionStore.swift:860 | conversation_summaries.db is opened, schema-parsed, queried without a reusable page cache and closed two to three times per scan |
| 43 | klein | agents window open | GeminiSessionStore.swift:625 | Each scan tries flock on every presence lock file and asks the kernel for the path of every open file of every agy process |
| 44 | klein | agents window open | SessionRegistryObserver.swift:28 | The FSEvents stream covers the whole antigravity-cli folder, and transcript_full.jsonl starts scans although its content is never read |
| 45 | klein | rare event | GeminiSessionStore.swift:387 | `vitals agy-is-neon` without a usable hook model parses up to 4 MiB of transcript in a new process to find one model name |
| 46 | klein | always | HostedAgentsLink.swift:440 | Every turn start, turn end and waiter arm or release starts a Python agent-mail process for the relay's roster, also with all windows closed |
| 47 | klein | rare event | HostedAgentsLink.swift:595 | Every hosted call and every hosted_roster frame starts two more agent-mail processes to look for notices and outbound rows |
| 48 | klein | agents window open | MenuBar.swift:143 | One ClaudeMonitor change builds the full section model two to six times on the main thread, each time reading and decoding a file from /private/tmp |
| 49 | klein | menu open | AgentQuestionsModel.swift:118 | Saved question polls are never dropped, so the transcript of every agent that ever had a poll stays watched and is replayed |
| 50 | klein | always | HostedAgentsLink.swift:440 | Each roster flip of any agent starts a Python agent-mail process for the relay mirror, with every window closed |
| 51 | klein | always | HostedAgentsLink.swift:104 | The hosted link re-queries the agent-mail database up to about 4 times per second for as long as agents write to it |
| 52 | klein | always | ChecklistStore.swift:221 | One checklist write causes six full folder reads by two watchers with all windows closed, eight with the Checklists window |
| 53 | klein | rare event | HostedAgentsLink.swift:595 | Every call from a web chat starts two extra Python processes to drain queues the database watch already covers |
| 54 | klein | other window open | ProcessMenu.swift:101 | System window rewrites hidden submenu items for every member process of the top groups on every tick, and looks up fonts per row |
| 55 | klein | always | Sampler.swift:93 | Purgeable disk space is queried continuously although nothing displays it while the System window is closed |
| 56 | klein | always | ClaudeMonitor.swift:113 | agy usage --json is started every 5 minutes with every window closed |
| 57 | klein | always | MenuBar.swift:202 | Checklist folder watch does a main-thread load, plan and fsynced save per checklist revision change |
| 58 | klein | always | MenuBar.swift:174 | Base loop with everything closed: full process enumeration and per-process history on the main thread every 5 s |
| 59 | klein | rare event | PlacementPanel.swift:107 | Placement window keeps its 4 Hz loop, ping, idle upload thread and audio engine running after the 300 s auto-stop |
| 60 | klein | always | GeminiSessionParser.swift:238 | Working agy chats are ordered by last transcript step, so their rows swap places at nearly every scan and defeat reuse by position |
| 61 | klein | other window open | TranscriptsMenu.swift:70 | Transcripts window: each onChange builds the complete submenu tree for every transcript and subagent file again |
| 62 | klein | menu open | ClaudeSectionView.swift:1270 | Card, header and launcher updates write every property without comparing, so unchanged labels, symbols and buttons are redrawn |
| 63 | klein | other window open | AgentMailPanel.swift:95 | Messages window: each API request of any agent republishes all recipient states, and every warm recipient runs its own one-second countdown |
| 64 | klein | agents window open | SessionRegistryObserver.swift:128 | Observers and panels: what a check can already replace, and what is missing |
| 65 | winzig | always | GeminiUsageClient.swift:67 | `agy usage --json` is started as a subprocess every 5 minutes, with every window closed too |
| 66 | winzig | always | ClaudeMonitor.swift:208 | The web chat file is read and decoded on the main thread each time the section model is built, several times per update |
| 67 | winzig | rare event | HostedAgentsLink.swift:243 | Each reconnect attempt builds the 2 MB snapshot before the socket is open, and a link that died silently resets the backoff |
| 68 | winzig | other window open | MenuListPanel.swift:111 | Every open MenuListPanel polls once a second and builds a signature of all its items, also while covered |
| 69 | winzig | other window open | MenuListPanel.swift:107 | Each open list window polls its menu once per second |
| 70 | winzig | rare event | pack.sh:115 | Some of the seen spikes may belong to other processes named vitals: the gate's selftests and the agents' CLI calls use the same binary name |

## 1. agy transcripts above 4 MiB lose the incremental path: the last 4 MiB are read and JSON-decoded again on every change

- Stelle: `Sources/VitalsKernel/GeminiSessionStore.swift:149`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any scan in which a live agy conversation's transcript.jsonl has a new (dev, ino, size, mtime) and is larger than 4 MiB. The scan itself is started by any watched file: that transcript, transcript_full.jsonl, the summaries DB or any Claude transcript.
- Häufigkeit: Once per scan per large transcript that changed. From the constants: FSEvents latency 0.3 s (SessionRegistryObserver.swift:218) plus 200 ms debounce (ClaudeMonitor.swift:252) plus scan time, so about 1 to 3 per second under constant appends. With the other session's limit: once per 5 s.
- Kosten je Lauf: Per large transcript: 4 MiB read, 4 MiB String, then JSONSerialization of every line into [String: Any], content strings included. Estimated 30 to 100 ms on a performance core, more on an efficiency core (the scan runs at .utility). While changes keep arriving the scan loop's duty is about T/(T + 0.2 to 0.5 s): 3 such transcripts at 100 ms give T = 0.3 s, so 37 to 60 % of a core. Not measured on the Mac.
- Risiko für die Korrektheit: Nothing gets later. For files above 4 MiB, misses, compactions and hit ratio become cumulative since the first read instead of covering a sliding 4 MiB window, so they can differ from a cold read. An in-place rewrite with the same inode that ends larger would be misread, exactly as it is today below 4 MiB. ParserFuzzChecks already covers reading in two pieces.
- Seit: 3a261fd 2026-12-04 (before 2026-12-10); more conversations read since f463e47 2026-12-23

Fix:

Make the incremental path depend on the size of the delta, not of the file, and store an absolute offset:
```swift
private struct CachedTranscript: Sendable {
    let revision: FileRevision
    let complete: GeminiSessionParser.ParsedAgyTranscript // whole lines only
    let shown: GeminiSessionParser.ParsedAgyTranscript    // complete + unterminated last line
    let completeEnd: off_t                                // absolute offset after the last "\n"
}
if let existing, existing.revision.dev == revision.dev, existing.revision.ino == revision.ino,
   revision.size > existing.revision.size,
   revision.size - existing.completeEnd <= off_t(maxTranscriptReadBytes) {
    // read completeEnd..<size, split after the last newline
    var complete = existing.complete; complete.append(head)
    var shown = complete; if !rest.isEmpty { shown.append(rest) }
}
```
readTailSnapshot must return `offset + raw.count`; today parsedBytes is only raw.count, which is wrong as an offset once truncated. Drop plannerCalls older than about 1 h in append so the array stays bounded. This also fixes GEM-6.

Anmerkung der Gegenprüfung: Works with the types. The 1 h cut-off for plannerCalls must use the newest createdAt in the file, because append() does not know `now`. Add a short fingerprint before completeEnd, as AutoFixEventReader has, since the fix widens the in-place rewrite case to all file sizes.

## 2. Each time a Claude session starts a turn, its whole transcript is read from byte 0 and every line JSON-decoded

- Stelle: `Sources/vitals/QuestionObservation.swift:242`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: A roster refresh in which a peer's `live` flag went false and true again (turn end, then next turn, or an expired lease), or any other field of the peer changed (label, address, aliases, reachable). Also the first menu open after launch: one replay for every live session, one after the other.
- Häufigkeit: Once per turn start of any Claude session while the menu, Messages or Checklists window is open. Estimated for 15 to 20 agents with turns of a few minutes: one replay every 6 to 20 s. None while all three are closed or only the Agents window is open.
- Kosten je Lauf: O(whole transcript): 128 KB chunks, a per-byte Swift loop over Data, a copy per line, and JSONSerialization of every line of the file. For transcripts of tens of MB that is an estimated 0.1 to 1 s of one core per replay. The loop has no autoreleasepool, so chunks and JSON trees can pile up until the queue block ends (suspected memory peak).
- Risiko für die Korrektheit: 1 and 2 change no result. 3 could miss an AskUserQuestion that is still open but lies more than 4 MB before the end of the file; the main transcript hardly grows while a question is open. Without step 3 nothing is lost. Waiting for you and alarms do not use this path.
- Seit: 67ca230, 2026-11-28; reachable for hours at a time since 6cd57a3, 2026-12-14 (Checklists window)

Fix:

1) AgentQuestion.swift, start of consume(): `guard !calls.isEmpty || line.range(of: Self.marker) != nil else { return }` with `private static let marker = Data("AskUserQuestion".utf8)`. With no open call finish() and clear() do nothing and only an AskUserQuestion row can change state, so the result is the same and almost no line is decoded. 2) Keep readers across idle turns: pass all Claude peers of the roster as `retained` and filter by identity (name, harness, session, cwd) instead of the full struct, so the next turn continues at the old offset. 3) For a new reader on a file over 4 MB start at size - 4 MB, after the first newline. 4) Find newlines with memchr and wrap each chunk in autoreleasepool.

Anmerkung der Gegenprüfung: Steps 1, 2 and 4 are sound: with no open call only an AskUserQuestion row can change state. Leave out step 3, because it can hide a question that is still open.

## 3. The question scanner forgets an agent's read position when its turn ends and re-reads and re-parses the whole transcript when the next turn starts

- Stelle: `Sources/vitals/QuestionObservation.swift:242`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: With the Checklists window, the menu or the Messages window open: any Claude agent goes idle and then starts a turn again, or a field of its roster row changes (label, address, aliases, cwd). Also each time one of these is opened, for every agent that started or changed since.
- Häufigkeit: Once per turn start of each Claude agent. With 15 to 20 agents estimated at several per minute; at window open or app restart, all live agents in one go on one serial queue.
- Kosten je Lauf: Whole file from offset 0: a byte loop in search of newlines plus JSONSerialization of every line. Grows linearly with transcript size. Estimated at about 100 MB/s, so 0.2 s of one full core for 20 MB, about 1 s for 100 MB, and several seconds when 15 agents are read at open. Not measured.
- Risiko für die Korrektheit: None for alarms or Waiting for you. update() already detects truncation and replacement by inode, size and the 128-byte suffix, so a kept reader stays correct. The filter in step 2 is equivalent as long as the tool name stands unescaped in the line.
- Seit: 67ca230, 2026-11-28 (before 2026-12-10); reached from the Checklists window since 6cd57a3, 2026-12-14

Fix:

1) Keep the readers of idle agents: compare identity only and drop a reader when its session has left the full roster: `readers.filter { name, r in roster.contains { $0.name == name && $0.session == r.peer.session && $0.harness == r.peer.harness } && (found[name] == nil || found[name] == files[name]) }`, and keep the URL of a dormant reader in `files`. The transcript reducer uses only name, harness and session of the peer. 2) Skip JSON for lines that cannot matter, at the top of QuestionTranscript.consume: `guard !calls.isEmpty || line.range(of: Data("AskUserQuestion".utf8)) != nil else { return }`. With no open call every other row is a no-op in claude(_:). 3) Apply CL-1, so that the checklist window does not start this at all.

Anmerkung der Gegenprüfung: QuestionObservation receives only the monitored (live) list, not the roster, so update(peers:) needs the full roster as a second argument before `roster.contains {...}` can be written. The AskUserQuestion prefilter is equivalent, but it leaves the byte-by-byte newline loop in place, which still walks the whole file on a first read; use memchr/firstIndex on the buffer as well.

## 4. Open menu in Columns mode (the default) throws away and rebuilds the whole agent board on every scan and every 2 s tick

- Stelle: `Sources/vitals/ClaudeSectionView.swift:622`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: updateClaudeView(): (a) every 2 s refresh tick, (b) every claude.onChange, i.e. after every ClaudeMonitor scan, plus roster, question, telemetry and PR changes
- Häufigkeit: Tick: 0.5/s (MenuBar.swift:177, .seconds(2)). Scans: once detailsDirty stays set, the cycle is 200 ms sleep + scan time (ClaudeMonitor.swift:252, :293), so estimated 2 to 3/s with 15 to 20 writing agents. The other session's 5 s limit removes only the scan part; the 2 s tick stays at 30 board rebuilds per minute.
- Kosten je Lauf: One new AgentsBoardView with a new AgentCardView per visible agent. Each card creates 29 NSViews in init (1 + 3 NSView, 9 NSTextField, 1 NSImageView, and 5 PillButtons of 3 views each), so 14 NSTextFields, 6 NSImageViews, 6 SF Symbol lookups and 7 to 8 fonts. 20 visible agents = about 580 views and 120 symbol lookups per run, plus removeItem/insertItem on the open NSMenu (menu relayout), text measuring and first drawing of every label. All on the main thread. Estimated 20 to 100 ms per run, not measured. Grows linearly with visible agents.
- Risiko für die Korrektheit: None for alarms or Waiting for you: they do not pass through this code. Fixing it also removes a functional fault that the code shows: `armed`, `exiting` and the pressed state live in the card (ClaudeSectionView.swift:990-991, 1624), so in Columns mode the first click on Exit is forgotten at the next rebuild (at most 2 s instead of the intended 5 s), and a mouse-down can lose its mouse-up. A card must still be replaced or relaid out when its height changes, because an open menu item cannot resize itself.
- Seit: 368a190 2026-12-23 (board); 5f60f98 2026-12-23 introduced build-then-compare

Fix:

Keep the board and its cards, keyed by rowID. In ClaudeSectionView hold `private var cardsByID: [String: AgentCardView]`. In reconcileContentItems, before building anything:
```swift
if viewOptions.layout == .columns, let board = contentItems.first?.view as? AgentsBoardView {
    let lanes = model.displayedLanes(for: viewOptions)
    if lanes.count >= 2, board.update(lanes: lanes, model: model, expanded: viewOptions.isExpanded) { return }
}
```
AgentsBoardView.update: return false if the lane list, a lane's set of stableIDs, or the total height changed; otherwise call card.update for each card, reorder `column.cards` to the new order and set needsLayout, set dot colour and count. When it returns false, build the new board but take existing cards from cardsByID and create only missing ones. Combine with UI-4 so that a card whose display values did not change does nothing.

Anmerkung der Gegenprüfung: AgentLaneColumnView.cards and naturalHeight are let, and the dot and count are set in init, so they must become mutable for update(). The card width is fixed when the card is made and depends on the number of lanes, so reused cards need the new width before update. cardsByID must be pruned, and stableID must be unique. The armed state of Exit must survive the reuse and still end after its 5 s.

## 5. Opening the menu or a window more than 60 s after the last one closed re-parses the 1 MB tail of every live session AND of every subagent transcript those sessions ever wrote, including ones finished long ago

- Stelle: `Sources/VitalsClaude/SessionTranscriptScanner.swift:196`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: First scan after clearCache(): menuWillOpen, openAgentsWindow or openMail calls refreshSessions() -> scanIfNeeded(), with an empty scanner cache.
- Häufigkeit: Once per opening, if all three surfaces had been closed for 60 s (+-10 s tolerance, ClaudeMonitor.swift:238), and once after each app start. Not periodic.
- Kosten je Lauf: Reads min(size, 1 MB) of every main transcript and every nested *.jsonl, plus UTF-8 decode, line split, a Data copy per line and JSON decode of the selected lines. 20 sessions with 5-100 MB transcripts = 20 MB for the mains alone, plus up to 1 MB per subagent file. Shape check on one real session (this cloud container's own log, not the Mac): 1 main + 7 finished-size subagent files of 0.8-1.4 MB each, so about 7.8 MB of tails for ONE session with ONE workflow. 20 such sessions = 100-160 MB, single-threaded in one utility task. CPU estimated at several seconds at up to 100 % of one core; not measured.
- Risiko für die Korrektheit: None for alarms or Waiting for you. A transcript row is written at or after its own timestamp, so a file with mtime older than 30 min has no row inside either window. When an old subagent writes again, its mtime changes and it is read in the next scan. asks-you / needs-you come from the main transcript and the registry, which stay as they are.
- Seit: Reading every child: 1c2622e 2026-11-27. Dropping the cache after 60 s: 3a261fd 2026-12-04. Both before 2026-12-10; cost grows with the number of subagent files, not with a later commit.

Fix:

a) Skip the tail of old children. Pass `now` into State.load and make TranscriptFile.tail optional:
```swift
let horizon = now.addingTimeInterval(-max(ClaudeBurn.window, PromptCacheScanner.subagentWindow)) // 30 min
guard let rev = TranscriptRevision(url) else { continue }
let child = rev.modified < horizon
    ? TranscriptFile(url: url, revision: rev, tail: nil)          // listed, never read
    : file(at: url, includesFacts: false, previous: previous, readTail: readTail)
```
BurnWindow and burn() skip nil tails.
b) With (a) the cache holds only small facts (about 20 mains + recent children, estimated a few MB), so keep it: raise the release delay in scheduleCacheRelease from 60 s to 30 min, or drop only `caches` and children.
c) Wrap the body of the line loop in TranscriptTail.init in `autoreleasepool { }`.
The selftest fixture `stale` (claude-selftest/main.swift, mtime t0-3600 but rows stamped t0) describes a state that cannot occur and must get rows of its own age.

Anmerkung der Gegenprüfung: Works with the types once TranscriptFile.tail is optional and nil-tail entries are not stored in `tails`. Two gaps. State.load is also called by the public static burn(for:home:now:window:) (161-165, ClaudeBurn.burn), which takes an arbitrary window, so the horizon must be max(window, 30 min) and not ClaudeBurn.window. The claude-selftest read counters (reads == 4, 5, 6, 9, main.swift:731-772) and calls == 4 change in several places, not only for the `stale` fixture.

## 6. Every appended line makes the next scan read and parse that transcript's last 1 MB from scratch; nothing is incremental

- Stelle: `Sources/VitalsClaude/SessionTranscriptScanner.swift:301`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any change of size or mtime of a live main or subagent transcript, seen by the next scan.
- Häufigkeit: Per changed transcript per scan. Today a scan starts 200 ms after the previous one ends while agents keep writing (ClaudeMonitor.swift:252 and :293), so the share of a core is about T/(T+0.2 s) for a scan of T seconds: T = 0.2 s already gives 50 %. With the 5 s limit being added elsewhere it becomes T/5.
- Kosten je Lauf: Up to 1 MB per changed file, independent of whether the transcript is 5 or 100 MB. In the container sample a main tail of 1024 KB had 256 lines, 76 of them JSON-decoded with 921 KB (90 % of the bytes); subagent tails had 207-257 KB decoded, but the full 1 MB is still read, converted to String, split, copied and searched. An agent appends a few KB, so over 99 % of the work repeats. Estimated 10-40 ms per changed file on an E-core; 15-20 agents plus parallel workflow subagents make 20-40 changed files in one scan = 0.2-1.5 s. Not measured on the Mac.
- Risiko für die Korrektheit: No delay: every scan still sees each complete line. A last line without a newline must be parsed provisionally, as AutoFixEventReader does, or asks-you could lag by one write. Titles would stay known after they leave the 1 MB window, which is better than today. A file truncated and regrown under the same inode is caught by the fingerprint and read in full.
- Seit: 1c2622e 2026-11-27 (tail logic older, a9a7843 2026-11-15); before 2026-12-10. What changed since then is that the Agents window of 5f60f98 (2026-12-23) can stay open for hours and keeps the scan running.

Fix:

Keep the parse state and feed only the new bytes:
```swift
if var old = tails[url] ?? previous.tails[url],
   old.revision.device == revision.device, old.revision.inode == revision.inode,
   revision.size > old.consumed,                       // consumed = offset after the last complete line
   let delta = readDelta(url, from: old.consumed, boundary: old.boundary) { // same 128-byte fingerprint as AutoFixEventReader
    old.tail.append(delta.completeLines, at: old.consumed)
    old.tail.dropEvents(before: revision.size - (1 << 20)) // events carry their byte offset: same numbers as today
    old.revision = revision; old.consumed = delta.end; old.boundary = delta.boundary
    tails[url] = old; return old
}
// otherwise (first read, truncated, replaced, delta > 1 MB): today's full tail
```
TranscriptTail.init's loop becomes `mutating func append`. Keep `lastText` only as the Bool of endsOnQuestion. In ClaudeTranscripts.date use GeminiSessionParser.parseTimestamp first.

Anmerkung der Gegenprüfung: The injected reader is `(URL) -> String?`, so it cannot return the start offset the byte-offset scheme needs. The package init and its selftests must change. TranscriptTail.facts and events are `let`, and asksUser is computed only after the loop, so the running state must be stored. The snippet omits the unterminated last line: it has to be applied to a copy, otherwise asks-you is one write late or a line is counted twice.

## 7. An open Checklists window runs the whole mail and question machinery: roster watch at 60 ms plus transcript watch of every working Claude session

- Stelle: `Sources/vitals/MenuBar.swift:42`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Checklists window opened, or restored at app start because it was open at the last quit. It then stays 'open' behind other windows or on another Space, with no occlusion check.
- Häufigkeit: As long as the window is open. AgentMailObservation with its default 60 ms coalescing re-reads mail.sqlite after database writes, ceiling about 1/(60 ms + read time) = 12 to 16 reads/s, actual rate = agent-mail commit rate up to that. QuestionObservation runs once per append of every live Claude transcript (vnode source, no throttle) and again per FSEvents batch (latency 0.15 s) for all of ~/.claude. With 20 agents appending several times per second that is an estimated 60 to 100 snapshots/s.
- Kosten je Lauf: Per append: open + fstat + seek + read of a 128 byte suffix + read of the new bytes + byte-wise newline scan + JSONSerialization of every new line, also of multi-hundred-KB tool results. The FSEvents pass repeats open and fstat for the same append. On top: one agent-mail Python process and one full roster decode per roster change, and the replays of mail-2.
- Risiko für die Korrektheit: With only the Checklists window open, poll votes and question badges update when the menu or Messages opens next; nothing in that window shows them. agent-mail keeps the replies (`read --retain-replies`). The live dot and renamed agents would lag up to 5 s. Waiting for you comes from the checklist folder watch (MenuBar.swift:115) and is not touched. Alarms are not touched.
- Seit: 6cd57a3, 2026-12-14 (setChecklistOpen). The question observer itself: 67ca230, 2026-11-28

Fix:

In AgentMailModel tie the questions to the surfaces that show them: `private func visibilityChanged(opening: Bool) { questions.setPaused(!(menuOpen || panelOpen)); let any = menuOpen || panelOpen || checklistOpen; if any != observing { observing = any; any ? observation.start() : observation.stop() } else if opening { refreshRoster(); if menuOpen || panelOpen { readInbox() } } }`, called from all three setters. For the Checklists window alone the roster is enough: skip readInbox() and use a coalesce of about 5 s. Report `occlusionState.contains(.visible)` instead of open/closed (NSWindow.didChangeOcclusionStateNotification).

Anmerkung der Gegenprüfung: AgentMailObservation.coalesce is a `let`, so it must become switchable. If the menu opens during a 5 s sleep, schedule() returns because `pending` is set, so the pending task must be cancelled. setPaused(true) does not clear `pending`, so with the Agents and Checklists windows open the Agents window would keep showing old 'asks you' marks as current. Count the Agents window as a question surface, or publish an empty set on pause. The first inspection also reports inbox = true, so gate readInbox().

## 8. With every window closed, each checklist write by any agent re-encodes all checklists with their activity on the main actor and sends them to the relay

- Stelle: `Sources/vitals/HostedAgentsLink.swift:435`
- Status: Verdacht, braucht eine Messung, gegengeprüft, stimmt teilweise
- Auslöser: Any change in ~/Library/Application Support/Vitals/checklists (an agent adds, ticks or edits a line) while the hosted-agents link is connected.
- Häufigkeit: Once per checklist revision change, with no debounce: observe -> connection.mark(.checklists) -> next loop pass. An agent adding ten lines by CLI causes up to ten full frames within seconds. The rate with 20 agents is not known from code.
- Kosten je Lauf: Two store.lists() (one open + fstat per file, decoding cached), then JSONEncoder over all lists including finished ones and up to 128 activity events each, JSONSerialization parse of that output, JSONSerialization encode of the frame, String copy, WebSocket send. The CHANGELOG of 2026-12-10 gives 116 lists and 2 MB of JSON. A synthetic 2 MB encode + parse + encode took 42 ms in CPython on this Linux machine; for JSONEncoder on the Mac I estimate 50 to 100 ms per write. Grows with the number of lists.
- Risiko für die Korrektheit: Hosted chats would see a checklist change up to 2 s later. handleChecklistEvents (release or drop of held mail after a click) must stay immediate. Waiting for you uses the separate watch in MenuBar.swift:115 and is not delayed.
- Seit: 2537954, 2026-11-29 (full mirror per change); shape changed by 3e50325, 2026-12-23. In place before 2026-12-10, so the share grows with the number of lists and writes

Fix:

Cache the encoded JSON per list and join: `private var encoded: [String: (revision: Int, json: Data)]`. For each list reuse the entry when the revision matches, else encode only that list, off the main actor. Build the frame as `{"type":"checklists","checklists":[` + entries joined by `,` + `]}`; the frame content stays the same. Throttle only the send to one per 2 s with a trailing send. Leave `bridge.handleChecklistEvents` directly behind the event.

Anmerkung der Gegenprüfung: The per-list cache keyed by revision is sound and keeps the frame equal. The 2 s send throttle is the risk: hosted chats read lists and activity from the relay's mirror (HostedAgentsProtocol.swift:38-42), so a chat could write a line and read the old list. Send the first change at once, throttle only what follows, and skip the throttle after a hosted checklist_update. Do not sleep inside writeFrames, because it also carries the call replies.

Was nicht stimmt: The full re-encode of all lists per revision change is proven (HostedAgentsLink.swift:423-436). HostedAgentsConnection is @MainActor, so Wire.json and Wire.encode run on the main thread with no debounce. But it is not 'always', and the effect class is too high.

## 9. An open Checklists window starts the whole Messages pipeline: mail polling at 60 ms, FSEvents on ~/.claude, and a watch on every live agent's transcript

- Stelle: `Sources/vitals/AgentMailPanel.swift:113`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: The Checklists window opens, by a click on YOU n, a banner or the launcher, or by itself at app start if it was open before (MenuBar.swift:107). It then runs until the window is closed. Minimised, hidden or fully covered makes no difference: nothing in this path reads occlusionState.
- Häufigkeit: Per transcript append: one vnode event per write(), so with 15 to 20 agents appending several times per second roughly 50 to 100 snapshots/s (estimated from the task's description). FSEvents callbacks at most about 7/s (latency 0.15). Mail database: one read per 60 ms plus query time while commits arrive. Commit rate estimated at several per second: the CHANGELOG of 2026-12-07 says five idle waiters alone caused about 3.4 spawns/s at two spawns per database change.
- Kosten je Lauf: Per append: loop over all live peers, open and close the file, check the last 128 bytes, then JSONSerialization of every appended line, tool results included. Per mail commit burst: about 3 stat, 3 fstat and a path check on the main thread, plus the SQLite queries for peers, waiters and human inbox. Per roster change: one agent-mail process (list --json --snapshot), then two full ClaudeSectionModel builds on the main thread. At open: every live transcript is read from byte 0 (see CL-2). CPU share is estimated at several percent of a core continuously and needs measurement.
- Risiko für die Korrektheit: Agent names and the green live dot in the checklist window would be up to 5 s old. YOU n, the banner and the waiting items do not come through here (they use MenuBar.checklistWatch), so they are not delayed. Pending AskUserQuestion marks would no longer update while only the checklist window is open; the same is already true today when only the Agents window is open.
- Seit: 6cd57a3, 2026-12-14 (setChecklistOpen); the question scanner itself is 67ca230, 2026-11-28

Fix:

Give the checklist window names only. In updateObservation: `questions.setPaused(!(menuOpen || panelOpen))`, and start or stop `observation` on `menuOpen || panelOpen || checklistOpen`. In the observation callback: `if roster { refreshRoster() }; if inbox, menuOpen || panelOpen { readInbox() }`. When the menu or Messages opens while the checklist window is already open, unpause the questions first, then call refreshRoster() and readInbox(). While only the checklist window is open, limit refreshRoster() to once per 5 s, trailing edge. Also send onVisibilityChange(false) when `!occlusionState.contains(.visible)` on NSWindow.didChangeOcclusionStateNotification, and true again when it returns.

Anmerkung der Gegenprüfung: This version is the better of the two because it keeps the 60 ms observer and limits only refreshRoster(). Two gaps: the 5 s limit must be bypassed when the menu or Messages opens, and with the Agents window open beside Checklists the paused questions leave the last 'asks you' marks standing as current (setPaused does not clear `pending`; ClaudeSectionModel.swift:509, 532 use it). Treat the Agents window as a question surface or clear the marks on pause.

## 10. Agents window: every push invalidates the whole SwiftUI tree and every realized card, also when nothing changed

- Stelle: `Sources/vitals/AgentsPanel.swift:193`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: claude.onChange while agentsPanel.isVisible (MenuBar.swift:148)
- Häufigkeit: Once per scan. ClaudeMonitor.swift:292 calls onChange?() unconditionally after each scan, without comparing with lastScan. Estimated 2 to 3/s today, 0.2/s after the 5 s limit. The 2 s tick does not touch this window.
- Kosten je Lauf: Root body once: displayedRows computed 3 times and displayedLanes 2 times (contentList:429, :461, :462), hiddenDetachedRows, coldRows, status() for all rows in summaryLine and up to 2x per row in laneColumn. Then the body of every realized card: status() about 9 times, title() 3 to 4 times, one full tooltip text (UI-3), and SwiftUI diff, layout and commit. The model calls are cheap (microseconds); SwiftUI diff and layout are probably the larger part. Estimated 10 to 40 ms per push for 20 to 30 cards, not measured. Grows with the number of agents.
- Risiko für die Korrektheit: Text that depends on the clock (`38m`, `42s ago`, cold after the TTL) must stay part of the compared value, so that it still changes when its visible text changes. Alarms and Waiting for you are not involved.
- Seit: 5f60f98 2026-12-23

Fix:

1. Give each card a value and no store observation:
```swift
struct AgentCardDisplay: Equatable { let id, name, badge: String; let status: AgentRowStatus.Turn...; let subtitle, workspace, context: String?; let chip: CompactCacheChip?; let alert: AgentCardAlert?; let detail: [String] }
ForEach(lane.cards) { AgentSwiftUICard(card: $0, expanded: ..., actions: actions).equatable() }
```
with `actions` a plain `let` reference, not @ObservedObject. 2. Quantize the gauge in compactCacheChip: `.gauge((cache.fractionLeft(now: now) * 28).rounded() / 28)`. 3. In update(): compute the display list once (lanes, counts, summary) and assign only if it differs: `if display != store.display { store.display = display }`, `if refreshHint != store.refreshHint { store.refreshHint = refreshHint }`. Keep the full model in a non-published property for Copy, Exit and Close cold.

Anmerkung der Gegenprüfung: The display list also depends on options (scope, search, layout, expansion), so it must be recomputed when options change and not only in update(). Header and filter bar read store.section too, so their values belong in the display value. The turn type is ClaudeSessionsSnapshot.Turn, not AgentRowStatus.Turn. Times shown as text must stay in the compared value, as the finding says, so between scans the text is as old as today.

## 11. No step of ./pack.sh check or CI measures load. The existing counters count file reads per call, never scans, model builds or redraws over time

- Stelle: `pack.sh:98`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: Every ./pack.sh check: CI on each push, ./install.sh, and install.sh --published-main run by the updater
- Häufigkeit: Once per revision, 18 check commands, none with a load limit
- Kosten je Lauf: None at runtime. This is the gap that let 5f60f98 through
- Risiko für die Korrektheit: None for the app. The lower bound (at least 2 scans) keeps the check from passing on a window that no longer updates.
- Seit: Gap since the gate exists (1c2622e, 2026-11-27); exposed by 5f60f98, 2026-12-23

Fix:

Part (1), a new check.

pack.sh, after line 124:
    "$products/vitals" load-selftest

main.swift, after the menu-overflow-selftest case:
    case "load-selftest":
        AccessoryApplication.shared()
        try LoadChecks.run()
        Printer.out("PASS  load: rescans, models and redraws stay bounded while 20 agents write")

Counters in the style of ChecklistStore.decodes:
- ClaudeSectionModel: `static let builds = OSAllocatedUnfairLock(initialState: 0)`, incremented in init (ClaudeSectionModel.swift:112)
- AgentsBrowser: `static let bodies = OSAllocatedUnfairLock(initialState: 0)`, first line of body (AgentsPanel.swift:246) `let _ = Self.bodies.withLock { $0 += 1 }`
- scans: counted by the injected scan closure (GATE-4)

New file Sources/vitals/LoadChecks.swift:

@MainActor enum LoadChecks {
    static func run() throws {
        let fixture = try LoadFixture(agents: 20, transcriptBytes: 1_300_000) // temporary folder, above the 1 MiB tail
        defer { fixture.remove() }
        let scans = OSAllocatedUnfairLock(initialState: 0)
        var visible = true
        let monitor = ClaudeMonitor(fixture.surroundings { scans.withLock { $0 += 1 } })
        let surfaces = AgentSurfaces(monitor: monitor, mail: fixture.mail)              // GATE-3
        let panel = AgentsPanel(initialModel: monitor.model(), rememberingAutosave: false)
        panel.alphaValue = 0
        surfaces.agentsPanel = panel
        monitor.isVisible = { visible }
        monitor.onChange = { surfaces.publish() }
        panel.open(activating: false); monitor.refreshSessions()

        // appends one line to each of the 20 files every 100 ms and pumps RunLoop.main
        func hold(_ seconds: Double) throws -> (scans: Int, models: Int, bodies: Int) { ... }
        let seconds = 12.0, every = 5.0                   // `every` is the live minimum interval, not a test value
        let most = 2 + Int(seconds / every)               // 4
        let open = try hold(seconds)
        guard open.scans >= 2 else { throw CommandError.failure("The open window stopped following its agents.") }
        guard open.scans <= most, open.models <= open.scans + 2, open.bodies <= 2 * open.models + 2 else {
            throw CommandError.failure("20 writing agents caused \(open) in \(seconds) s, allowed \(most) scans.") }
        visible = false                                   // covered
        guard try hold(3).scans <= 1 else { throw CommandError.failure("A covered window kept scanning.") }
        visible = true; monitor.refreshSessions()
        panel.close(); visible = false; monitor.scheduleCacheRelease()
        let closed = try hold(3)
        guard closed.scans == 0, closed.models == 0, !monitor.isObserving else { throw CommandError.failure("A closed window kept working: \(closed).") }
    }
}

Print the CPU time of the 12 s (getrusage) as information only: CI runners are too uneven for a CPU limit, counts are not. Prove the check once by removing the minimum interval and seeing it fail. It adds about 20 s to the gate.

## 12. The closest check, checkRegistryEvents, only waits for at least one event. It has no upper limit and never connects the observer to ClaudeMonitor

- Stelle: `Sources/vitals/MenuInteractionChecks.swift:965`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: menu-overflow-selftest
- Häufigkeit: Once per gate run, about 5 single file writes
- Kosten je Lauf: The untested path is FSEvents, invalidate, scanSessions, onChange. With constant writes the constants allow about 3.3 scans/s, or one per (scan time + 0.2 s) when a scan takes longer than 0.1 s (derived, not measured)
- Risiko für die Korrektheit: None, checks only.
- Seit: checkRegistryEvents and the 200 ms / 0.3 s constants: f77876d, 2026-11-28

Fix:

Two halves.

End to end: LoadChecks in GATE-1, with real FSEvents and real files.

Exact and fast, without FSEvents: give the monitor a fake event source (GATE-4) and drive it by hand:

final class EventHose: SessionFileWatching {
    private(set) var isObserving = false
    var fire: (@MainActor @Sendable (Bool) -> Void)?
    func observe(_ paths: SessionEventPaths, since: FSEventStreamEventId, changed: @escaping @MainActor @Sendable (Bool) -> Void) { isObserving = true; fire = changed }
    func stop() { isObserving = false; fire = nil }
}

With an injected sleep that records its argument, fire 1,000 events during one interval and require one recorded sleep and one scan, then require the next recorded sleep to be at least the live minimum (5 s).

## 13. install.sh keeps the previous app only until the script ends. restore() could bring it back, but nothing measures between start and deletion, and the restart closes the window that causes the load

- Stelle: `install.sh:420`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: ./install.sh or the updater's install.sh --published-main
- Häufigkeit: Once per installed revision
- Kosten je Lauf: Proposed measurement: about 8 to 10 minutes per new build, mostly sleeping
- Risiko für die Korrektheit: A rollback starts Vitals twice more, so alarms pause for about a second each time. An older build can drop newer data: CHANGELOG 2026-12-23 says a list written by an older Vitals loses addedAt, addedBy and changedAt. Opening any mail surface reads the @human inbox, so leave Messages out of the unattended run. Limits that are too tight would hold back good updates.
- Seit: Swap and restore: 1c2622e, 2026-11-27; stale-bundle cleanup: b0eb07a, 2026-12-11

Fix:

Part (2).

A. Let the running app hold its windows for the measurement. In MenuBarController.start() observe a distributed notification `dev.ancplua.vitals.measure` whose object is `agents-open`, `agents-covered`, `system-open` or `closed`. Open with activating: false, close only what the measurement opened, and for `covered` put a borderless opaque NSWindow of the panel's frame and level in front of it. A CLI command `vitals measure-window STATE` posts it. The app logs `occlusionState.contains(.visible)` per state, so "covered" is proven and not assumed.

B. scripts/measure_load.py --pid PID --limits scripts/load-limits.json --report FILE:

lib = ctypes.CDLL('/usr/lib/libproc.dylib')
class Usage(ctypes.Structure):      # rusage_info_v1
    _fields_ = [('uuid', ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        'user', 'system', 'pkg_idle', 'interrupt', 'pageins', 'wired', 'resident', 'footprint', 'start', 'exit',
        'child_user', 'child_system', 'child_pkg_idle', 'child_interrupt', 'child_pageins', 'child_elapsed')]
def cpu_seconds(pid):
    u = Usage()
    if lib.proc_pid_rusage(pid, 1, ctypes.byref(u)): sys.exit(3)
    return (u.user + u.system + u.child_user + u.child_system) * timebase.numer / timebase.denom / 1e9

65 s warm-up, then per state 10 s to settle and 60 s in slices of 10 s: closed, system-open, agents-open, agents-covered, closed again (the last one finds work that lives on after a close). Keep the mean and the worst slice, because a mean hides 50 % spikes. Starting limits, to be set after the first real run: closed and covered mean 1 % and slice 3 %, open mean 3 % and slice 8 %. For comparison, 2026-12-10 measured 0.342 % closed, 1.531 % menu, 1.103 % System.

Exit 0 within limits, 1 over a limit, 3 not measured. Return 3 when the display is asleep or locked, when Alexander typed or clicked within the last 2 minutes, or when fewer than 5 transcripts grew during a state: an idle Mac proves nothing.

C. install.sh, after line 423 (stop_stray_instances):

if [[ $packed == yes && -e "$stage/Vitals.app" ]]; then
    load=0
    python3 scripts/measure_load.py --pid "$new_pid" --limits scripts/load-limits.json --report "$stage/load.json" || load=$?
    mkdir -p "$load_dir"; cp "$stage/load.json" "$load_dir/$wanted_digest.json" 2>/dev/null || true
    if [[ $load == 1 ]] && previous_was_lighter; then
        : > "$load_dir/$wanted_digest.rejected"
        start_handoff_awake
        echo "Vitals ${wanted_digest:0:12} is over the load limit. Restoring the previous version." >&2
        exit 76          # cleanup() calls restore()
    fi
fi

start_handoff_awake is needed because line 421 has already dropped the sleep assertion and restore() unloads the agent again.

previous_was_lighter compares with the stored report of the previous bundle's VitalsSourceDigest, read from "$stage/Vitals.app/Contents/Info.plist". Without it the first run would be harmful: the installed build is 368a190 with 9 to 10 %, and a repaired build at 3.5 % would be thrown out for the worse one. With no stored report, keep the new build and only report.

## 14. Vitals never reads its own CPU time and has no brake: with an agent window open, the refresh rate depends only on how often others write

- Stelle: `Sources/vitals/ClaudeMonitor.swift:247`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: Any regression that reaches the installed app
- Häufigkeit: Would run on the existing 5 s tick (2 s while the menu or System is open), so no new timer or wakeup
- Kosten je Lauf: Two getrusage calls per tick
- Risiko für die Korrektheit: In slow or crawl, a row's own turn (working, needs you) in the menu and the Agents window can be 20 to 60 s old. Opening a window must still scan at once. The Refresh button must too: today manualRefresh() (131-136) fetches usage and redraws but does not rescan sessions, although the button's help says "Refresh usage and sessions" (AgentsPanel.swift:308). Let it set detailsDirty and call scanIfNeeded(). Pending questions reach the rows through setPendingQuestions and are not slowed.
- Seit: Never existed; 200 ms constant: f77876d, 2026-11-28

Fix:

Part (3).

// Sources/VitalsCore/LoadBreaker.swift, pure and tested in selftest
public struct LoadBreaker: Sendable {
    public enum Pace: Int, Sendable { case normal, slow, crawl
        public var refreshEvery: Duration { switch self { case .normal: .seconds(5); case .slow: .seconds(20); case .crawl: .seconds(60) } } }
    public private(set) var pace = Pace.normal
    public private(set) var share = 0.0           // of one core, last 60 s
    private var samples: [(at: UInt64, cpu: UInt64)] = []
    private var changedAt: UInt64 = 0, hold: UInt64 = 600_000_000_000
    public init() {}
    /// True when the pace changed.
    public mutating func record(cpuNanos: UInt64, uptimeNanos now: UInt64) -> Bool {
        samples.append((now, cpuNanos)); samples.removeAll { now - $0.at > 60_000_000_000 }
        guard let first = samples.first, now - first.at >= 45_000_000_000 else { return false }
        share = Double(cpuNanos - first.cpu) / Double(now - first.at)
        if share > 0.04, pace != .crawl, pace == .normal || now - changedAt > 120_000_000_000 { step(+1, now); return true }
        if share < 0.015, pace != .normal, now - changedAt > hold { step(-1, now); return true }
        return false
    }
}

step(+1) within an hour of the last step back doubles `hold`, up to one hour. Without that the pace would swing, because slowing down is what lowers the reading.

// Sources/VitalsKernel/OwnLoad.swift
getrusage(RUSAGE_SELF) plus getrusage(RUSAGE_CHILDREN), user and system time in nanoseconds. No timebase conversion is needed here, unlike proc_pid_rusage.

MenuBar.swift, in refresh() after line 282:
if breaker.record(cpuNanos: OwnLoad.cpuNanos(), uptimeNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) {
    claude.pace = breaker.pace
    Self.loadLog.notice("load \(breaker.share) of a core, windows refresh every \(breaker.pace.refreshEvery), scans \(claude.scans)")
    updateLauncher()
}

ClaudeMonitor: `var pace = LoadBreaker.Pace.normal`, used only as the minimum interval in invalidate. That is its only reader, so alarms, Stay awake, checklistsChanged, the waiting item, usage alerts, mail and the relay cannot be slowed.

Visible: refreshHint (97-102) returns "Slowed to every 20 s · Vitals used 9% CPU" while pace is not normal; that caption already stands in the menu and in the Agents window. The System button takes the attention tone with the same words.

If the breaker trips with no agent window on screen, slowing cannot help: log it and show it on the System button.

selftest rows: 60 s at 3 % stays normal; 60 s at 9 % becomes slow; 2 more minutes at 9 % becomes crawl; 0.5 % right after a trip stays slow until hold ends; a gap from sleep causes no trip.

## 15. The transcript ledger is decoded in full twice per scan and rewritten to disk on practically every scan while any agent writes, although it is meant to stay idle

- Stelle: `Sources/VitalsKernel/TranscriptLedgerStore.swift:33`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Every scan (load() and update()); the write whenever one live transcript has an mtime in a new whole second.
- Häufigkeit: 2 full decodes per scan, 1 full encode + atomic write per scan while agents work; the write is limited only by the whole-second rounding, so up to about once per second today.
- Kosten je Lauf: JSONDecoder with iso8601 dates over the whole file twice, then JSONEncoder with sorted keys, temp file and rename. Estimated about 420 bytes per remembered subagent and 350 per transcript, so 3,000 subagents = 1.3 MB per read and per write. The file only grows: entries are dropped after 30 days AND only when all their files are gone. Real size unknown; `ls -l ~/Library/Application\ Support/Vitals/agent-transcripts.json` on the Mac decides whether this is 1 ms or 100+ ms per scan. It is the same cost for every scan, so it raises the average, not single spikes.
- Risiko für die Korrektheit: Only the stored modifiedAt of an ended session can be up to 5 min old after a crash, which affects the sort order of its files. No alarm, no Waiting for you and no session state is read from this file. New sessions, new files and renames still write at once.
- Seit: 89e662d 2026-12-04, before 2026-12-10; cost grows with the ledger's age.

Fix:

Cache the decoded ledger by file identity and persist time-only changes lazily:
```swift
public final class TranscriptLedgerStore: Sendable {
  private struct Memory { var revision: Revision; var ledger: TranscriptEntityLedger; var savedAt: Date }
  private let memory = OSAllocatedUnfairLock<Memory?>(initialState: nil)
  // decode(): stat; same (dev, ino, size, mtime) -> memory.ledger; else read and decode
  // update(): if updated.structure != original.structure || now - savedAt >= 300 { write } else { memory only }
}
```
`structure` = the entities with modifiedAt and lastSeenAt set to nil. The rename gives a new inode, so a write by `vitals transcripts` is noticed. Flush in scheduleCacheRelease. Look up subagents by a [path: index] dictionary built once per record().

Anmerkung der Gegenprüfung: Correctness is fine, but `structure` as described does not fit the types: Entity.lastSeenAt is a non-optional Date and modifiedAt is `let` on TranscriptLink and SubagentTranscript. Building copies runs their initialisers, which standardise every path as a URL, and for thousands of entries that can cost what the fix saves. Compare field by field and skip the two dates. TranscriptRevision lives in VitalsClaude, so VitalsKernel needs its own file identity.

## 16. Each scan walks every live session's folder and re-reads and re-parses the .meta.json of every subagent, current and earlier, although those files do not change

- Stelle: `Sources/VitalsClaude/SessionTranscriptScanner.swift:416`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Every scan, regardless of which file changed.
- Häufigkeit: Per scan: one directory walk per live session and per earlier or ancestor session in the ledger; one open + read + close + JSON decode per subagent file.
- Kosten je Lauf: Grows with the number of subagents a session ever started, not with transcript size. Per subagent and scan: stat, meta.json read and decode, two URL standardizations, ledger upsert. Estimated 100-150 us, so 200 subagents = 20-30 ms and 1,000 = 100-150 ms per scan. Constant from scan to scan, so it lifts the average; alone it does not make a spike. File counts on the Mac are unknown: `find ~/.claude/projects -name '*.meta.json' | wc -l`.
- Risiko für die Korrektheit: A subagent's label is written with its start; if meta.json were rewritten later, the old label would stay until the session closes (key by its revision to avoid that, one stat instead of a read). Nothing related to alarms or Waiting for you.
- Seit: 89e662d 2026-12-04 (meta for all children, earlier sessions); before 2026-12-10.

Fix:

Cache in State: `metas: [URL: (label: String, depth: Int?)]`, filled once the file was readable (a missing meta is retried). Cache the list of an earlier session by the revisions of its directories: `listings: [URL: (dirs: [URL: TranscriptRevision], files: [SubagentTranscript])]`; a new file changes its directory's mtime, so comparing the directory stats is enough. TranscriptRevision accepts only regular files today, so give it a directory variant. In both walks: `if url.lastPathComponent == "tool-results" { files.skipDescendants(); continue }`. In BurnWindow.init skip files whose tail.latestUsage is before `since`.

Anmerkung der Gegenprüfung: Caching an earlier session's list by directory mtimes alone freezes each file's modifiedAt, because an append does not change the directory. An 'earlier' id can belong to a session that is still running, such as a fork parent. Both then share one ledger entity, and the stale value can overwrite the fresh one (upsertSubagent takes incoming.modifiedAt). Cache the names, but keep one stat per file.

## 17. Any event in the session registry, the browsers' Sessions folders or agy's daemon folder repeats the full discovery, which reads and decodes every desktop-app session record ever made, archived ones included

- Stelle: `Sources/VitalsClaude/AutoFix.swift:83`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: requiresDiscovery() == true: a write below ~/.claude/sessions, ~/Library/Application Support/Claude/claude-code-sessions, agy presence/, daemon/, annotations/, or a running Chromium browser's profile Sessions/ folder.
- Häufigkeit: Not limited on its own: any such event before a scan makes that scan a discovery. ~/.claude/sessions/<pid>.json is rewritten on each status change, so with 15-20 busy agents and browsers that append to their session files, probably most scans (estimated).
- Kosten je Lauf: One directory walk, then open + read + JSON decode of every local_*.json under all accounts and orgs; also all sessions/*.json and argv of each claude pid (cheap). Grows with the number of desktop Code sessions ever created. Number and size on the Mac unknown: `find ~/Library/Application\ Support/Claude/claude-code-sessions -name 'local_*.json' | wc -l` and `du -sh` on that folder.
- Risiko für die Korrektheit: Low. The session registry must stay in the discovery set, because waiting / needs-you comes from it. Gemini rows are loaded on every scan independent of the flag, so they do not get later. Browser and agy process start and exit still arrive through ClaudeMonitor.processes.
- Seit: DesktopSessionStore.load: f4125eb 2026-10-07. Browser folders in the discovery set: 5e9f486 2026-12-04. agy daemon/ in the discovery set: f463e47 2026-12-23 (after 2026-12-10).

Fix:

a) Cache desktop records by (dev, ino, size, mtime) per file, as GeminiSessionStore.cachedChromiumTabs does, and drop entries whose file is gone. b) Split the trees: `discoveryTrees = [sessions, desktop]`; put presence, annotations, `daemon/cli-server.json` (as a file) and the browser folders into transcriptTrees/files, so they return false (rescan without Claude discovery). c) Read the desktop records only if an event path lies below `desktop`; keep them otherwise.

Anmerkung der Gegenprüfung: Not entirely risk-free: ClaudeSession.terminalClosed is read only during a discovery (ClaudeSessionStore.load, ClaudeSessions.swift:312), and a lost terminal raises no file event. Today a browser or agy event reveals it by accident. After the split it waits for the next registry change. Re-check lostTerminal for known pids on ordinary scans, or force a discovery at least every 30 s.

## 18. Caches that hold only small parsed summaries are dropped 60 s after the last window closes, so the next menu opening reparses every live agy transcript and every browser session file

- Stelle: `Sources/vitals/ClaudeMonitor.swift:241`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Opening the menu, the Agents window or the Messages window after all of them were closed for more than 60 s.
- Häufigkeit: Once per opening after a pause of 60 to 70 s (sleep 60 s, tolerance 10 s).
- Kosten je Lauf: Sum over all live agy conversations of min(file size, 4 MiB) JSON-decoded, plus one whole read of the newest Session_* file (up to 32 MB) per profile of each running Chromium browser. Estimated 0.2 to over 1 s of CPU with 10 to 20 agy chats, as one burst right after the click.
- Risiko für die Korrektheit: None for freshness: each hit is checked against the file's current revision. Memory stays higher by an estimated few tens to hundreds of KB while closed.
- Seit: 3a261fd 2026-12-04 (before 2026-12-10)

Fix:

Remove `GeminiSessionStore.clearCaches()` from scheduleCacheRelease, or run it only after hours. Entries are keyed by (dev, ino, size, mtime), and every scan already evicts what is no longer live (GeminiSessionStore.swift:570-577 and :600-603). With GEM-1's offset, a reopening then parses only what was appended since.

Anmerkung der Gegenprüfung: Eviction is not guaranteed on every scan. loadAntigravity returns at line 478 when no conversation is live, before the eviction at 570-577, so the last entries stay until agy is used again. That is only kilobytes; move the eviction above the guard if clearCaches is removed.

## 19. The whole Gemini and browser scan runs on every scan, also when only a Claude transcript changed

- Stelle: `Sources/vitals/ClaudeMonitor.swift:327`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Every scan. With 15 to 20 Claude sessions appending several times per second almost every scan is caused by a Claude transcript and changes nothing on the Gemini side.
- Häufigkeit: Each scan: about 1 to 3 per second while a surface is visible and agents write; once per 5 s with the other session's limit.
- Kosten je Lauf: Also runs for the menu and the Messages window. Per scan: open + flock + close for each presence/*.lock; daemon/cli-server.json read and decoded; 2 to 3 SQLite open/schema/query/close rounds; every fd of every agy process; settings.json; 3 to 5 stats per conversation and subagent; the data directory of each running browser listed twice and each Sessions directory once. Estimated 5 to 20 ms without any reparse, so 1 to 4 % of a core at 2 scans per second.
- Risiko für die Korrektheit: An agy question (asks you) comes from its transcript, whose event sets .agy, so it is not delayed. A lock released without its process ending produces no file event; today the next Claude append happens to reveal it, afterwards the 30 s age limit does. The 15-minute call window and the 600 s stale rule also need that age limit.
- Seit: 5e9f486 2026-12-04 (before 2026-12-10); one more SQLite round and the server file since f463e47 2026-12-23

Fix:

Return an OptionSet instead of Bool from the path classifier and pass the earlier snapshot in:
```swift
struct SessionChange: OptionSet, Sendable { let rawValue: Int
  static let claude = Self(rawValue: 1), discovery = Self(rawValue: 2),
             agy = Self(rawValue: 4), browser = Self(rawValue: 8) }
// scanSessions(..., priorGemini: GeminiSessionsSnapshot?)
let gemini = (changes.isDisjoint(with: [.agy, .browser]) && priorIsYoungerThan30s)
    ? priorGemini! : GeminiSessionStore.load(...)
```
Treat a change of agyPIDs, runningBrowsers or detachedSharedIDs as .agy or .browser. Return the profile directories from load instead of listing them twice.

Anmerkung der Gegenprüfung: The 30 s age limit is only checked when a scan runs, so it is not a timer. An agy 'terminal closed' state (lostTerminal, line 514) has no file event and would now appear up to 30 s later than the next scan. The lost-events path (MustScanSubDirs, RootChanged) must map to all flags.

## 20. A browser tab change or an agy annotation, presence or daemon file forces a full Claude discovery

- Stelle: `Sources/vitals/SessionRegistryObserver.swift:36`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any file event below <profile>/Sessions of a running Chromium browser (Session_* and also Tabs_*), or below presence/, daemon/ or annotations/ of antigravity-cli.
- Häufigkeit: Browser: at most about one write per 2.5 s and profile, from Chromium's save delay as I remember it, not checked here. Whether FSEvents reports writes to a file Chromium keeps open is not shown by this code and must be measured. agy: on each title, lock or server change.
- Kosten je Lauf: Also runs for the menu and the Messages window. ClaudeSessionStore.load (each sessions/<pid>.json), the KERN_PROCARGS2 buffer of every claude process parsed byte by byte, and DesktopSessionStore.load, which reads and decodes every local_*.json ever kept under claude-code-sessions. Grows with the desktop app's session history. Estimated 5 to 50 ms.
- Risiko für die Korrektheit: None: the Claude registry has its own watched tree, and agy or browser start and exit reach invalidate(discovery: true) through the process sample (ClaudeMonitor.swift:31-36).
- Seit: 5e9f486 2026-12-04 (before 2026-12-10); daemon added by f463e47 2026-12-23

Fix:

Keep these directories in the watched roots but in a separate set that does not mean discovery:
```swift
var geminiTrees: Set<String> = []   // presence, daemon, annotations, browser Sessions
if discoveryTrees.contains(where: covers) { return true }
if geminiTrees.contains(where: covers) { return false }
```
and add geminiTrees to `roots`. For browser folders match only names that start with `Session_`, so Tabs_* starts no scan.

Anmerkung der Gegenprüfung: 'None' is not quite right. Claude's terminalClosed is computed only in a discovery, and these foreign events currently refresh it by accident. Pair the change with a light lostTerminal check or a minimum discovery age.

## 21. A Chromium session file of up to 32 MB is read, copied and parsed completely after each tab change

- Stelle: `Sources/VitalsKernel/GeminiSessionStore.swift:256`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: A scan that finds the newest Session_* file of a running browser's profile with a new size or mtime. Background tabs that change title or URL write to it as well.
- Häufigkeit: Per profile at most once per scan and at most once per Chromium flush (about 2.5 s, from memory, not checked here), so up to about 0.4 per second and profile. It needs no FSEvent of its own, because any Claude-triggered scan compares the revision.
- Kosten je Lauf: Also runs for the menu and the Messages window. Whole file as Data, a second full copy as [UInt8], then URL and title of every navigation of every tab decoded, although only gemini.google.com/app/<id> is used later. Page state inside a record is skipped. Estimated 5 to 20 ms for a 5 MB file and 50 to 150 ms near 32 MB, with up to 64 MB of short-lived memory.
- Risiko für die Korrektheit: A newly opened or closed gemini.app row appears up to 15 s later. These rows carry no alarm and no question state. Separate existing effect: above 32 MB the code falls back to the older Session_* file and shows old tabs.
- Seit: 7bb5e34 2026-12-04, whole-file read since 5e9f486 2026-12-04 (before 2026-12-10)

Fix:

In this order: (1) reparse a profile at most every 15 s and return the cached tabs in between; (2) `Data(contentsOf: url, options: .mappedIfSafe)` and parse in withUnsafeBytes instead of `Array(data)`; (3) in parseUpdateTabNavigation compare the URL bytes with `https://gemini.google.com/` before decoding, and for other URLs store an empty entry, because prune and selected index need the navigation to exist; (4) cache a failed parse with its revision (`tabs: nil`).

Anmerkung der Gegenprüfung: The 15 s throttle needs a trailing rescan. If the last tab event falls inside the 15 s and nothing else changes, a closed tab stays listed as open with no upper bound. mappedIfSafe is risky on a file another process may truncate: touching a lost page ends the app with SIGBUS. Read into Data and parse with withUnsafeBytes instead. Caching a failed parse needs CachedTabs.tabs to become optional.

## 22. If the last line is unfinished or has no newline when it is read, the next change reparses the whole transcript, also below 4 MiB

- Stelle: `Sources/VitalsKernel/GeminiSessionStore.swift:151`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: A scan reads transcript.jsonl while agy is in the middle of writing a line, or agy leaves the file without a final newline.
- Häufigkeit: Unknown. If agy writes each line with its newline in one write call: almost never. If long lines go out in several writes: now and then. If it puts the newline before the next record: at every change of every live agy transcript.
- Kosten je Lauf: Also runs for the menu and the Messages window. A full parse of min(file size, 4 MiB), as in GEM-1.
- Risiko für die Korrektheit: None: an unfinished line is shown as today and is parsed again once it is complete.
- Seit: 3a261fd 2026-12-04 (before 2026-12-10)

Fix:

The structure from GEM-1 covers it: keep the parsed state up to the last newline (`completeEnd`), apply an unfinished tail only to a copy for display, and next time read from `completeEnd`.

## 23. With every window closed, mail.sqlite is re-read up to 4 times per second, each time with a full scan of the mail table

- Stelle: `Sources/vitals/AgentMailObservation.swift:508`
- Status: Verdacht, braucht eine Messung, gegengeprüft, stimmt teilweise
- Auslöser: Any commit to mail.sqlite: lease heartbeats of agent-mail waiters, hooks at turn start and end, mail. The hosted-agents link keeps this observer running from app start to quit.
- Häufigkeit: Ceiling 1/(250 ms + read time), just under 4 reads/s; below it one read per commit burst. The CHANGELOG of 2026-12-07 reports about 3.4 spawns/s from five idle waiters, at two spawns per drain about 1.7 database changes/s. With 15 to 20 agents the loop would then run near its ceiling (extrapolated). The 2026-12-10 baseline showed only about 2 interrupt wakeups/s in total, so the rate must be measured today.
- Kosten je Lauf: PRAGMA data_version, the peers query (every row as a [String] array, about 10 columns), then a scan of `mail` by state/recipient. A commit by another process invalidates the connection's page cache, so pages are read again. Synthetic SQLite test on Linux: peers (150 rows) 0.3 ms; mail scan 0.7 ms for 5,000 rows of 300 bytes, 4.5 ms for 5,000 rows of 3 KB, 18 ms for 20,000 rows of 3 KB. At 4 reads/s that is 0.4 %, 2 % and 7 % of a core. Also one main-queue wakeup per vnode event.
- Risiko für die Korrektheit: Notices become `Human:` lines on 'Agent mail: held' and 'dead letters', which count in Waiting for you, so their query must keep the 250 ms path. Mail to hosted chats and the relay's roster mirror would be up to 2 s later.
- Seit: 2537954, 2026-11-29 (link observer); mail scan a18bab6, 2026-12-07; extra peer and waiter columns 9f5437b, 2026-12-20

Fix:

Split the read by cost. Notices and cancellations (small tables) keep the 250 ms. The peers and mail-scan part runs at most every 2 s, first event at once and one trailing read: in schedule() `let wait = max(coalesce, heavyInterval - (ContinuousClock.now - lastHeavyRead))` for that part, with a Task.sleep tolerance. Put the dispatch sources on a utility queue and hop to the main actor only when the signature differs. In agent-mail (dotfiles) add `CREATE INDEX IF NOT EXISTS mail_state ON mail(state, recipient)`.

Anmerkung der Gegenprüfung: The split needs a reworked MailDatabase.Signature: one struct, one cached data_version and one includeBridge flag cover peers, outbound, notices and cancellations today. Notices must keep the 250 ms path, as the finder says. The index on (state, recipient) would serve both OR branches.

Was nicht stimmt: The loop is real: HostedAgentsLink starts the observer at 250 ms (103-105, 136), schedule() repeats while dirty with no minimum pause, and any foreign commit changes data_version, so all queries run again. The full scan of `mail` is not proven here.

## 24. Every checklist change re-encodes and uploads all of about 120 checklists with their activity, on the main thread

- Stelle: `Sources/vitals/HostedAgentsLink.swift:435`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any revision change of any checklist, by an agent's `vitals checklist add/check/edit`, a click or a web chat, while the hosted agents link is connected.
- Häufigkeit: Once per write, single flight, so writes during a running send are merged. Rate of writes estimated: a few per minute with 15 to 20 agents, and 5 to 20 within seconds when an agent fills a list item by item.
- Kosten je Lauf: About 2 MB of JSON handled three times: JSONEncoder, JSONSerialization parse back into Foundation objects, JSONSerialization write, then a String copy and a 2 MB WebSocket send with masking and TLS. Estimated 0.1 to 0.3 s of main-thread CPU and 2 MB upload per change. Grows with the number of lists and their activity (up to 128 events each), not with what changed.
- Risiko für die Korrektheit: With the cache alone nothing gets later. With the 2 s limit only the relay's mirror for web chats lags up to 2 s; the local badge and banner use MenuBar.checklistWatch and are untouched. Encode the bytes in the same field form as today, because the relay parses them.
- Seit: 2537954, 2026-11-29 (before 2026-12-10); d4c356f, 2026-12-04 added the second read; 3e50325, 2026-12-23 only changed the item form

Fix:

Keep each list's encoded bytes by revision and join them, off the main actor, without the JSONSerialization round trip: `private var mirrored: [String: (revision: Int, json: Data)] = [:]`; in a Task.detached(.utility): for each list reuse `mirrored[id]` if the revision matches, otherwise encode ChecklistView with JSONEncoder(.iso8601); build `{"type":"checklists","checklists":[` + joined fragments + `]}`. Then only the changed list (about 17 KB on average) is encoded. Use the same helper for the snapshot. Optionally send at most once per 2 s, trailing edge, to merge a batch into one 2 MB upload. A frame with changed lists only would need a change in agents-relay.

Anmerkung der Gegenprüfung: The 2 s trailing limit delays the relay mirror for other web chats. The reply to checklist_update carries the new list itself, so the caller is not affected, but a second chat can read a list up to 2 s old as current. The per-revision byte cache alone has no such effect and should come first.

## 25. The open Checklists window reloads on the main thread, waits there for the writer's lock and redraws everything two times per write

- Stelle: `Sources/vitals/ChecklistPanelModel.swift:179`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any write to any checklist while the window is open, covered or not. Also each changed roster result (updatePeers).
- Häufigkeit: Two directory events per write (see CL-7), so two reloads and two published changes; plus one redraw per roster change, estimated 10 to 60 per minute.
- Kosten je Lauf: Reload: folder listing, 120 open, fstat and close, and a decode of the changed file, estimated 2 to 5 ms, plus the wait for the writer's fsync. Redraw: the sidebar resolves each list's creator by a linear search over the roster (65 inboxes on 2026-12-05) with trimming and lowercasing per candidate; each visible item builds a calendar and a Date.FormatStyle and lays out two variants in ViewThatFits. Estimated 10 to 50 ms per redraw, unmeasured.
- Risiko für die Korrektheit: The window would show a change some milliseconds later. YOU n and the banner are separate and unaffected. The selection check in reload() must stay in the same main-actor step as the assignment.
- Seit: reload: 1c2622e, 2026-11-27 (before 2026-12-10); redraws on roster changes with only this window open: 6cd57a3, 2026-12-14; item history line: 3e50325, 2026-12-23

Fix:

Read off the main thread and publish only a real change, with the same dirty and task pattern as MenuBar.checklistsChanged: `let fresh = try await Task.detached { try store.lists() }.value; if fresh.map({ [$0.id, String($0.revision)] }) != lists.map({ [$0.id, String($0.revision)] }) { lists = fresh }`. Build a `[String: AgentMailPeer]` index of lowercased names once in updatePeers and use it in displayCreator. Create the calendar and FormatStyle once per body and pass them to history().

Anmerkung der Gegenprüfung: (a) The first reload in startObserving() must stay synchronous: openForYou() selects .forYou right after open() and needs loaded lists. (b) An async read that started before a local save() can finish after it and put an older revision over the newer list, so the result needs a guard (drop it when dirty, or keep the higher revision per list). (c) loadError must also be compared, otherwise each reload still publishes.

## 26. Each claude.onChange builds two complete ClaudeSectionModels on the main thread for agent-mail alone, plus up to four more for the visible views; each model reads and decodes a file in /private/tmp

- Stelle: `Sources/vitals/MenuBar.swift:145`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: ClaudeMonitor.onChange, i.e. after every session rescan (watched transcript changed while menu, Agents or Messages window isVisible), and after roster, pending-question, telemetry and quota changes
- Häufigkeit: Once per rescan. With the known 200 ms coalescing plus scan time that is estimated at several times per second with 15-20 writing agents. In addition updateClaudeView runs every 2 s while the menu is open (MenuBar.swift:290). With everything closed only the 60 s poll and 5 min quota results trigger it.
- Kosten je Lauf: 2 models with all consumers closed, 3 with the Agents window open, more with the menu open. Each: one Data(contentsOf:) plus JSONDecoder of the web-chat shadow file, AgentSessionRow.merge (sorts and sets over sessions, peers, Gemini sessions), burn projection per session. Grows with number of sessions and calls in the burn window. Milliseconds per model is an estimate.
- Risiko für die Korrektheit: The x and + actions on web chats must invalidate the cached shadow, otherwise a hidden or added chat shows late. Alarms do not use the model. Before gating the two agent-mail setters, check that no Waiting for you path reads them while the Messages panel is closed; passing one shared model is safe in any case.
- Seit: double model 99b9659 2026-11-28 and eb2c032 2026-12-04; shadow file read per model 2d8de40 2026-12-16; Agents window path 5f60f98 2026-12-23

Fix:

Build one model per change and pass it on: `let model = claude.model(); agentMail.setRowStatuses(model.statusByPeerName); agentMail.setActivity(model.mailActivity); transcripts.refreshWindow(model); agentsPanel?.update(model, ...)`; hand the same model to updateLauncher and updateClaudeView. Skip setRowStatuses/setActivity while the Messages panel is closed and compute them once when it opens. Keep the shadow in memory and reload it only when inode/mtime of the file changed or after updateShadow. Count files without building the array.

Anmerkung der Gegenprüfung: Skipping setRowStatuses/setActivity while Messages is closed is not neutral: AgentMailModel.refreshRoster() calls keepSelectionToRecipients() (AgentMailPanel.swift:103-105, 197) also when only the menu or the Checklists window is open, and stale activity can drop recipients from a kept selection. Sharing one model is safe. LauncherSlice.entry() takes no model, so the Transcripts slice needs a cached last model.

## 27. Open Transcripts window rebuilds its complete menu tree on the main thread at every session change, also while covered

- Stelle: `Sources/vitals/TranscriptsMenu.swift:43`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: claude.onChange -> transcripts.refreshWindow() while the Transcripts window exists
- Häufigkeit: Same as claude.onChange: estimated several times per second only when the menu, Agents or Messages window also keeps rescans running; with only the Transcripts window open about once a minute (60 s poll).
- Kosten je Lauf: One more ClaudeSectionModel plus 3-6 NSMenuItems per transcript and per subagent file and a FileManager.fileExists per full path. Grows with sessions x subagents, because the ledger keeps earlier files and has only a time-based prune.
- Risiko für die Korrektheit: File list in a covered window is stale until it is visible again; nothing about alarms or Waiting for you.
- Seit: 46fd194 2026-12-10 (window form); no commit to the file since

Fix:

Make the [Entry] list Equatable (label plus group), keep the last one, and return early when equal. Build each agent's submenu lazily in NSMenuDelegate.menuNeedsUpdate. Skip while the panel's occlusionState does not contain .visible and refresh once when it becomes visible.

Anmerkung der Gegenprüfung: Equality on label plus group almost never holds while agents write, because the group holds modifiedAt (whole seconds) and subagent status; use the display key described at drawing-8. Lazy filling through menuNeedsUpdate works, since the row opens the real NSMenu with popUp, but the row keeps the old item, so the delegate must look up the current group by entity key instead of capturing it. checkTranscriptsMenu (MenuInteractionChecks.swift:949-958) reads the agent submenu without opening it and must call the delegate first.

## 28. System window left open but covered or on another Space keeps the 2 s sampling loop, per-process footprint calls, header and row redraws, and optionally nettop

- Stelle: `Sources/vitals/MenuBar.swift:91`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: refresh loop timer while system.isVisible
- Häufigkeit: Every 2 s, tolerance 300 ms (MenuBar.swift:177-178), instead of every 5 s with 1 s tolerance
- Kosten je Lauf: proc_listpids plus proc_pidinfo per pid, plus one proc_pid_rusage per pid for the footprint, Derive.snapshot, then main-thread header and row updates (see F4). With the network switch on also one nettop child per tick, which the source comment puts at a few hundred milliseconds of CPU per call. Grows with the number of processes.
- Risiko für die Korrektheit: Numbers in a covered window are stale until it is visible again. Title and alarms keep running every 5 s as with the window closed.
- Seit: 46fd194 2026-12-10

Fix:

Define `var showsLiveNumbers: Bool { isVisible && panel.occlusionState.contains(.visible) }` on the System window, use it at MenuBar.swift:91, 267 and 268 and before `processes.update`, and observe NSWindow.didChangeOcclusionStateNotification to cancel refreshSleepTask and refresh at once when it becomes visible again.

Anmerkung der Gegenprüfung: visibilityChanged(true) runs before the panel is ordered in, when occlusionState does not contain .visible yet, so the first sample would run without footprints. The notification handler must therefore call refresh(refreshPurgeableDisk: true), because a plain refresh() is dropped while a sample is running (MenuBar.swift:261-264). The third reader, showsLiveNumbers at :301, must use the same condition. The panel is private in WindowSlot and has to be exposed there.

## 29. Opening the menu starts a burst of subprocesses and parses all MCP configuration on the main thread; the MCP parse repeats whenever the set of session folders changes while the menu is open

- Stelle: `Sources/vitals/MenuBar.swift:193`
- Status: Verdacht, braucht eine Messung, gegengeprüft, stimmt teilweise
- Auslöser: menuNeedsUpdate and menuWillOpen; for MCP also claude.onChange with menuIsOpen and changed sessionDirectories
- Häufigkeit: MCP: every menu opening and every folder-set change while open. Dotfiles: on opening when the last check is 5 min old or older. Key checks: on opening when the last check is 600 s old or older.
- Kosten je Lauf: Dotfiles: chezmoi verify, chezmoi source-path, brew bundle check and about 7-9 git calls. Keys: one /usr/bin/security per keychain key plus python3 credential_health.py. MCP: reads and parses the whole ~/.claude.json, settings, installed_plugins and each project's and plugin's .mcp.json, uncached, on main. The MCP part grows with ~/.claude.json and with the number of session folders.
- Risiko für die Korrektheit: Dotfiles, key and MCP tile states can be older. No alarm or Waiting for you path involved.
- Seit: before 2026-12-10 (mcp.reload in MenuBar.swift: 1c2622e 2026-11-27, touched f77876d 2026-11-28; no commits since 2026-12-10 in DotfilesMenu, CredentialMenu, KeyChecks, MCPConfig)

Fix:

Cache the MCP snapshot by inode/mtime/size of its input files and load it in a detached task. Start dotfiles and key checks when their own window opens, or from the menu only when the last result is hours old and after the menu has been open for a second or so. Show 'checked at' on the tile.

Anmerkung der Gegenprüfung: 'No alarm path involved' is wrong: finishKeys() delivers the 'Vitals credential check' notification (CredentialMenu.swift:124-137), and refresh() from menuNeedsUpdate is its only automatic trigger. Starting key checks only with their own window would delay or lose that alert; opening that window does not even call refresh() today (:163-172). A dotfiles tile that is hours old would show green 'In sync' as current, because LauncherStatus.dotfiles has no age. An mtime cache for ~/.claude.json rarely hits while Claude Code sessions run and rewrite it; the detached load is the useful part. It needs a 'reading' state, since an empty snapshot shows as 'no servers', and fillWindow() (MCPMenu.swift:52-59) uses the result in the next line and must be filled again when it arrives.

Was nicht stimmt: The starts are as cited: MenuBar.swift:193-199, 240-243 and 152-156, 5 min for dotfiles and 600 s for keys, and MCPConfigStore.load reads and parses all files synchronously on the main actor without a cache. Two statements are not right: python does not run for every register, and the key check does sit on an alert path.

## 30. Every card builds its full tooltip text, and in the menu also its full copy text with all subagent paths, on every update although nobody hovers or copies

- Stelle: `Sources/vitals/ClaudeSectionView.swift:1274`
- Status: bewiesen aus dem Code, gegengeprüft, stimmt teilweise
- Auslöser: AgentCardView.update (menu) and AgentSwiftUICard.body (Agents window)
- Häufigkeit: Menu: per card per updateClaudeView, 0.5/s plus one per onChange. Window: per realized card per push, and again on each hover change, because `hovered` is state of the same body.
- Kosten je Lauf: Per card: sessionCopy() once (window) or twice (menu), each with about 20 strings that are trimmed, joined and formatted, one DateFormatter.localizedString in the tooltip (a new formatter each time if Foundation does not cache it), one regular expression search per effort tier for agy models (up to 4), and one line per transcript path. copyText uses maxSubagents nil, so its size grows with every subagent the entity ever had. Estimated 0.1 to 0.3 ms per card, more for sessions with hundreds of subagents. Not measured.
- Risiko für die Korrektheit: Copy would take the text of the last model instead of a precomputed copy of the same model: same content. The tooltip becomes fresher. Nothing else gets later.
- Seit: 5f60f98 2026-12-23 (both surfaces for every card); labeled tooltip format b188659 2026-12-08

Fix:

Menu card: keep `row` and the model snapshot, build text on demand. `private func copySession() { copyText(model.copyText(for: row)) }`, and replace `toolTip = ...` with one `addToolTip(bounds, owner: self, userData: nil)` whose owner method `view(_:stringForToolTip:point:userData:)` returns `model.tooltipLines(for: row)...`. Window card: `.help(hovered ? model.tooltipLines(for: row).joined(separator: "\n") : "")`; check once on the Mac that the tooltip still appears. Cache displayModel per raw model string in a small static dictionary.

Anmerkung der Gegenprüfung: menu-overflow-selftest reads card.toolTip (MenuInteractionChecks.swift:556, 832, 943), so replacing it by addToolTip with an owner breaks these checks unless they ask the owner. addToolTip(bounds,...) must be renewed when the card is resized. A .help text set only once hovering has begun may not appear for that hover; that needs a try on the Mac.

Was nicht stimmt: The work per card is as described: copyText with all subagent paths and the tooltip are built in each AgentCardView.update (ClaudeSectionView.swift:1274, 1437), and .help builds the tooltip text in each body of a realized window card (AgentsPanel.swift:591). 'active_when: always' is wrong.

## 31. ClaudeMonitor.model() is built 3 to 6 times per onChange, each time with a disk read and JSON decode of the web chat shadow on the main thread

- Stelle: `Sources/vitals/MenuBar.swift:143`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: claude.onChange, the 2 s tick with an open menu, and every launcher redraw
- Häufigkeit: Exact count of model() = count of WebChatShadowStore().load(). Per onChange: 2 always (statusByPeerName, mailActivity), also with no window open; +1 Agents window visible; +1 Transcripts window open; +2 menu open (transcripts slice in updateLauncher, updateClaudeView). So: only Agents window 3, only menu 4, menu + Agents window 5, with Transcripts window 6; +2 more when updateClaudeView falls back to render() (own model + transcripts slice). Per 2 s tick with the menu open: 1. Per tick with the menu closed: 0. Per SwiftUI body evaluation: 0.
- Kosten je Lauf: One model(): merge() sorts and lowercases all peers and sessions; burns(at:) walks every request event of the last 15 minutes of every session and its subagents into a string-keyed dictionary; one Data(contentsOf:) of /private/tmp/vitals-<uid>-webchats.json, a new JSONDecoder and a decode. Estimated 1 to 3 ms with 20 busy sessions (several thousand events), so 3 to 18 ms per onChange. Grows with sessions x requests in 15 minutes, not with transcript size. Not measured.
- Risiko für die Korrektheit: Recipient filters in Messages would be stale at opening if the push in openMail() were forgotten. A shadow file changed by hand from outside would be seen only after + or Hide or a restart. onAuthentication and the alert evaluation are separate calls in ClaudeMonitor and stay untouched, so alarms are not delayed.
- Seit: 99b9659 2026-11-28 (first), eb2c032 2026-12-04 (second), 46fd194 2026-12-10 (transcripts slice), 2d8de40 2026-12-16 (shadow read), 5f60f98 2026-12-23 (Agents window)

Fix:

Build once per onChange and pass it on:
```swift
claude.onChange = { [weak self] in
    guard let self else { return }
    let model = claude.model(); lastModel = model
    if mailPanel?.isVisible == true { agentMail.setRowStatuses(model.statusByPeerName); agentMail.setActivity(model.mailActivity) }
    transcripts.refreshWindow(model)
    if agentsPanel?.isVisible == true { agentsPanel?.update(model, ...) }
    guard menuIsOpen else { return }
    updateLauncher(); updateClaudeView(model)
}
```
Return early if neither the mail panel, the Agents window, the Transcripts window nor the menu is open. In openMail() push both mail values once before `mailPanel?.open()`. Transcripts slice: use `lastModel`. Shadow: keep `private var shadow` in ClaudeMonitor, load it in start() and in shadowChanged(), and use `shadow.current(Date())` in model(); only ClaudeSectionView:214 and AgentsPanel:29 write the file, and both call onShadowChange -> claude.shadowChanged().

Anmerkung der Gegenprüfung: The gate `mailPanel?.isVisible` has the same problem as in always-on-1: refreshRoster() filters the kept selection with rowStatuses/activity also while only the menu or the Checklists window is open. The cached shadow must keep applying current(Date()), as the fix says, because hidden rows end with the day.

## 32. Opening the menu fires about a dozen model builds and at least three full board builds within the first seconds

- Stelle: `Sources/vitals/MenuBar.swift:193`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Click on the status item: menuNeedsUpdate, menuWillOpen and their callbacks
- Häufigkeit: Once per opening. Counted from the code: menuNeedsUpdate render() = 2 models (own + transcripts slice) + 1 board; scan finished -> onChange = 4 models + 1 board; immediate refresh tick = 1 model + 1 board; roster read, if any peer field changed -> setRoster -> onChange = 4 models + 1 board; a stale dotfiles check -> 2 x updateLauncher = 2 models; credential check finished -> 1 model per updateLauncher.
- Kosten je Lauf: About 7 to 14 model() builds and 3 to 4 complete boards (UI-1) on the main thread, on top of synchronous main-thread work before the menu shows: KeyRegisterStore.load and MCPConfigStore.load, which parses ~/.claude.json, settings.json, installed plugins and one .mcp.json per project and plugin. Estimated 0.1 to 0.5 s of main-thread time spread over 1 to 2 s, not measured.
- Risiko für die Korrektheit: The MCP count on its button would appear a moment later than now; 250 ms coalescing delays live numbers in the menu by at most that. Alarms are evaluated in refresh() itself (MenuBar.swift:291-293) and must stay outside the coalescing.
- Seit: render on open and slices: 46fd194 2026-12-10; board cost: 368a190 2026-12-23

Fix:

Coalesce redraw requests while the menu is open: replace direct updateLauncher()/updateClaudeView() calls by `scheduleMenuUpdate()` that sets a flag and runs once per main-loop turn or at most every 250 ms, using one model for both. With UI-1 and UI-4 each remaining run gets cheap. Move mcp.reload into a detached task and apply its result through mcp.onChange; keep the previous snapshot until then.

Anmerkung der Gegenprüfung: The first render in menuNeedsUpdate must stay synchronous, otherwise the menu opens empty. A detached mcp.reload needs a 'reading' state, because an empty snapshot is shown as 'no servers' (Launcher.swift:99-100), and MCPMenu.fillWindow() needs its result at once. A flag per main-loop turn is enough for most of the gain and adds no visible delay.

## 33. List mode, or only one platform lane: a full set of new cards is built on each update just to compare height and id, then discarded

- Stelle: `Sources/vitals/ClaudeSectionView.swift:390`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Same as UI-1 when layout is .list or fewer than 2 lanes are visible
- Häufigkeit: Same as UI-1: 0.5/s tick plus one per onChange
- Kosten je Lauf: N new AgentCardViews (29 NSViews each, including AgentCardView.update with tooltip and copy text), then a second AgentCardView.update on each existing card: twice the update work plus N x 29 views allocated and freed. No menu item churn unless a card's height or position changed. Estimated about the same creation cost as UI-1 without first drawing.
- Risiko für die Korrektheit: A card whose height changed must get a new menu item, as today. No delay for anything.
- Seit: 5f60f98 2026-12-23

Fix:

Compare without building: if `existing.rowID == row.stableID`, call `existing.update(...)` first, then check whether `existing.frame.height` changed; only then re-wrap the same view in a new NSMenuItem. Create a card only when no card with that rowID exists (same cardsByID dictionary as in UI-1).

Anmerkung der Gegenprüfung: Update first and then compare the height works, since NSMenuItem.wrapping sets item.view directly and the same view can be re-wrapped. It must be taken off the old item before it goes to the new one, and rows that changed position need the lookup by id, not by position.

## 34. AgentsPanel is never built, opened or closed by a check, and its wiring sits in MenuBarController.start(), where no check can reach it. One change there builds the model three times

- Stelle: `Sources/vitals/MenuBar.swift:143`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: claude.onChange after each scan, roster change, question change, telemetry poll and Refresh
- Häufigkeit: Per change: 3 model builds with the Agents window open, 3 with only the menu open, 2 with nothing open, 1 more if the Transcripts window is open
- Kosten je Lauf: Each build merges all sessions, peers and Gemini rows, projects burns, and reads and decodes /private/tmp/vitals-UID-webchats.json on the main thread. Grows with sessions and tabs
- Risiko für die Korrektheit: Low. Row statuses, mail filters and the window then show the same instant instead of three slightly different ones.
- Seit: AgentsPanel and the third build: 5f60f98, 2026-12-23; two builds per change: eb2c032, 2026-12-04; shadow file read per build: 2d8de40, 2026-12-16

Fix:

1. Move the closure into a type that a check can build, with one model per change:

// Sources/vitals/AgentSurfaces.swift
@MainActor final class AgentSurfaces {
    let monitor: ClaudeMonitor, mail: AgentMailModel
    var agentsPanel: AgentsPanel?
    var menu: ((ClaudeSectionModel) -> Void)?          // set while the menu is open
    var transcripts: ((ClaudeSectionModel) -> Void)?
    init(monitor: ClaudeMonitor, mail: AgentMailModel) { self.monitor = monitor; self.mail = mail }
    var isVisible: Bool { ... }                        // the rule now at MenuBar.swift:139-141
    func publish() {
        let model = monitor.model()
        mail.setRowStatuses(model.statusByPeerName)
        mail.setActivity(model.mailActivity)
        transcripts?(model)
        if let agentsPanel, agentsPanel.isVisible { agentsPanel.update(model, refreshHint: MenuBarController.refreshCaption(monitor.refreshHint)) }
        menu?(model)
    }
}

Delete ClaudeMonitor.statusByPeerName and mailActivity, and let checkAgentRows (line 594) read `controller.model().statusByPeerName`.

2. AgentsPanel.swift:198: `func open(options: AgentViewOptions? = nil, activating: Bool = true)`, using `orderFront(nil)` when false, as MenuListPanel.open(activating:) does.

3. In LoadChecks, open and close AgentsPanel and require: visibility callbacks [true, false], contentView == nil after the next main-loop turn, no scan afterwards.

4. CLAUDE.md, under "Verify and ship": a change to a window, watcher or timer names in CHANGELOG.md what the window costs open, covered and closed, measured with scripts/measure_load.py.

## 35. ClaudeMonitor accepts no clock, scan function, home or event source. scanSessions takes two roots but still reads the real Claude desktop folder

- Stelle: `Sources/vitals/ClaudeMonitor.swift:48`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: Writing any rate check
- Häufigkeit: Not applicable
- Kosten je Lauf: Not applicable
- Risiko für die Korrektheit: None if the defaults stay as they are. The session that is fixing the scan rate edits the same lines (247-295), so this should land after that change or together with it.
- Seit: 1c2622e, 2026-11-27 (fixed members and the desktop folder); f77876d, 2026-11-28 (observer)

Fix:

One value with live defaults, so `ClaudeMonitor()` in MenuBar stays as it is:

struct Surroundings {
    var home = ClaudeHome()
    var geminiHome = GeminiHome()
    var desktop = DesktopSessionStore.directory()
    var ledger = TranscriptLedgerStore()
    var shadow: () -> WebChatShadow? = { WebChatShadowStore().load() }
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var watcher: any SessionFileWatching = SessionRegistryObserver()
    var scan: @Sendable (ScanRequest) -> Scan = { ClaudeMonitor.scanSessions($0) }
}
init(_ surroundings: Surroundings = Surroundings())

@MainActor protocol SessionFileWatching: AnyObject {
    var isObserving: Bool { get }
    func observe(_ paths: SessionEventPaths, since: FSEventStreamEventId, changed: @escaping @MainActor @Sendable (Bool) -> Void)
    func stop()
}
extension SessionRegistryObserver: SessionFileWatching {}

The default for `watcher` needs Surroundings or its initializer to be @MainActor. ScanRequest is a Sendable struct with today's parameters plus `desktop`. scanSessions gains `desktop: URL = DesktopSessionStore.directory()` and passes it at 362 and through discover to `DesktopSessionStore.load(directory: desktop)` at 424. Also expose `var isObserving: Bool { watcher.isObserving }`.

The fixture's scan closure counts, then calls the real function with `discovery: fixtureDiscovery`, `runningBrowsers: []`, `agyPIDs: []`, so the check runs the real reading code on synthetic files.

## 36. The updater installs any new main that passes the local gate. It asks neither for CI nor for a load result, and would rebuild a rolled-back version on every run

- Stelle: `install.sh:369`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: install.sh --published-main REMOTE COMMIT, started by the dotfiles' updater
- Häufigkeit: On the updater's schedule, which lives in the dotfiles and was not read. main had 11 commits on 2026-12-23, three of them within 77 minutes (16:51 to 18:08)
- Kosten je Lauf: One release build with 2 jobs plus the full gate per changed revision
- Risiko für die Korrektheit: A rejected build also holds back its bug fixes until the next Sources change. The rejection must therefore be visible, not only in a log.
- Seit: 7524bd2, 2026-11-28

Fix:

After line 371:

if [[ $mode == --if-needed && -e "$load_dir/$wanted_digest.rejected" ]]; then
    echo "Vitals ${wanted_digest:0:12} was over the load limit, see $load_dir/$wanted_digest.json. The previous version stays." >&2
    exit 76
fi

`load_dir="$HOME/Library/Application Support/Vitals/load"`. A plain ./install.sh ignores the marker, so a person can always override it. `--status` prints `rejected` in that case.

In the dotfiles' updater: treat 76 like 75 (no retry storm) and report it once to Alexander, for example as a `Human:` line. How it handles unknown exit codes today must be read there first.

Put the limits under Sources/ or add scripts/load-limits.json to source_digest, so that a new limit is measured.

## 37. Load was measured by hand, last on 2026-12-10, and no script for it is in the repository. 52 commits, 38 of them in Sources, followed without a reading

- Stelle: `CHANGELOG.md:169`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: A person or agent decides to measure
- Häufigkeit: Runs recorded for November 27 and for 2026-12-09/10
- Kosten je Lauf: Not applicable
- Risiko für die Korrektheit: None.
- Seit: Method: 4c459a4, about 2026-11-28; missing since 2026-12-10

Fix:

Commit scripts/measure_load.py and scripts/load-limits.json (GATE-6). Give the script an --observe mode without window control, for long runs: one line per 10 s with CPU share, wakeups, footprint and which Vitals windows are on screen (CGWindowListCopyWindowInfo by owner PID gives this without window names).

Let each accepted install store its report as load/<digest>.json, so there is a series instead of single tables.

Write the first table for Agents open, covered and closed after the scan-rate fix, and set the limits from it.

## 38. For each session id without a transcript at the expected path, every scan lists ~/.claude/projects and probes every project folder, and dead ids stay in the ledger

- Stelle: `Sources/VitalsClaude/SessionTranscriptScanner.swift:83`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: resolveTranscriptURL when `<projects>/<slug(cwd)>/<id>.jsonl` does not exist: deleted earlier transcripts, ids that never got a file, sessions whose cwd slug differs.
- Häufigkeit: Per scan and per such id; once for a main session, twice for a missing ancestor (line 217 and again line 242), once for each other earlier id.
- Kosten je Lauf: One directory listing with a sort, then one URL build and fileExists per project folder. Estimated 3-5 ms per id with 300 project folders. With 20-40 missing ids that is 60-200 ms per scan. Number of folders and dead ids unknown.
- Risiko für die Korrektheit: A transcript that appears in a sibling folder, not at the expected path, could show its context and asks-you up to 60 s later; the retry on discovery avoids that for a new or changed session. The registry's waiting state is not affected.
- Seit: 89e662d 2026-12-04, before 2026-12-10; grows with ledger age and project folders.

Fix:

Add `resolved: [String: (url: URL, exists: Bool, checkedAt: Date)]` keyed by "cwd|id" to State. Always try the preferred path first (one stat). For a found sibling keep the URL while it exists. For a miss repeat the sweep after 60 s at the earliest, or at once when the scan runs with a new discovery and the id is a main session. Resolve each id once per scan, and list projects/ once per scan. Hand the resolved URLs to SessionEventPaths.

Anmerkung der Gegenprüfung: A sibling-folder transcript raises no watched event, so the 60 s negative cache can hide its asks-you state until some later scan. Hand the resolved URL to SessionEventPaths in the same change, and never negative-cache the main session id of a live process.

## 39. For a session with an auto-fix pull request the whole transcript is read from byte 0 again after each cache release

- Stelle: `Sources/VitalsClaude/AutoFix.swift:451`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: First scan after clearCache() (menu or window opened more than 60 s after everything closed) while a live desktop session has an open auto-fix PR.
- Häufigkeit: Once per opening and per auto-fix session; incremental afterwards.
- Kosten je Lauf: The full 5-100 MB, line by line with one Data per line and one search for the marker, up to seven searches per line after an event was found. This is the only reader in the scan path whose cost grows with transcript size. Estimated 0.5-2 s for 100 MB on an E-core; no cost without an auto-fix session.
- Risiko für die Korrektheit: None: the reader checks inode, size and the 128-byte fingerprint before it resumes, and starts over otherwise.
- Seit: Incremental reader 1c2622e 2026-11-27, dropped with the cache since 3a261fd 2026-12-04; before 2026-12-10.

Fix:

Keep the readers over the release, they hold only an offset and a small struct:
```swift
public func clearCache() {
    state.withLock { old in let events = old.events; old = State(); old.events = events }
}
```
scan() already drops readers of sessions that are gone, because it builds `current` anew.

## 40. Watch paths, instruction-file checks and settings.json are recomputed on every scan although a transcript append cannot change them

- Stelle: `Sources/vitals/SessionRegistryObserver.swift:18`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Every scan.
- Häufigkeit: Per scan, for each live session, not deduplicated by working directory.
- Kosten je Lauf: 20 sessions x 7 instruction files = 140 paths, each through standardizedFileURL and realpath (for missing files again for the parent), and 7 per session through fileExists, two mtime reads and resolvingSymlinksInPath; settings.json is parsed twice. Estimated 5-12 ms per scan. If the measured 9-10 % means scans of roughly 25-50 ms, that is a visible part of each one.
- Risiko für die Korrektheit: If paths are reused too long, a new session's transcript would not be watched; a new session always arrives through the registry, that is with a new discovery, so rebuild there. The instructions-edited hint must be recomputed when a vnode source fires.
- Seit: f77876d 2026-11-28 and a18bab6 2026-12-07; before 2026-12-10.

Fix:

Pass the previous SessionEventPaths into scanSessions and reuse it when the discovery was reused and the set of agy session ids and browser folders is equal. Build instruction files per distinct cwd (`Set(sessions.map(\.cwd))`). Compute `latest instruction mtime` once per cwd and scan and compare it with session.startedAt. Decode settings.json once and keep the two results by the file's revision.

Anmerkung der Gegenprüfung: Sound. One edge: an instruction file newly created as a symlink changes its physical path. Today that is noticed on any scan; with reuse it is noticed only on the next discovery. That affects only the 'instructions edited' hint.

## 41. Each change builds the whole section model 2 to 4 times on the main thread, and each build reads and decodes the web-chat file from /private/tmp

- Stelle: `Sources/vitals/ClaudeMonitor.swift:208`
- Status: bewiesen aus dem Code, gegengeprüft, stimmt teilweise
- Auslöser: claude.onChange: end of every scan, each telemetry and quota answer, roster and pending-question changes; also the 2 s refresh while the menu is open.
- Häufigkeit: Per onChange: 2 builds always (statusByPeerName, mailActivity), +1 with the Agents window, +1 with the Transcripts window, +1 with the menu. Runs also with everything closed, then only about twice a minute from the 60 s poll plus roster changes.
- Kosten je Lauf: Burn projection for all sessions, AgentSessionRow.merge over sessions, peers and Gemini rows, one file read and JSON decode. Estimated 1-3 ms each on the main thread. Follows the scan rate, so the 5 s limit reduces it as well.
- Risiko für die Korrektheit: None if the shadow is reloaded in shadowChanged() and at the change of day. Alarms and Waiting for you do not use this model.
- Seit: Double build eb2c032 2026-12-04; file read per build 2d8de40 2026-12-16; window update 5f60f98 2026-12-23.

Fix:

In onChange build it once: `let model = claude.model(); agentMail.setRowStatuses(model.statusByPeerName); agentMail.setActivity(model.mailActivity); agentsPanel?.update(model, ...)` and hand the same value to updateClaudeView and refreshWindow. Keep the shadow in ClaudeMonitor and reload it in shadowChanged() or when the file's revision or the day changes.

Anmerkung der Gegenprüfung: The one model must also go into transcripts.model and the transcripts slice, otherwise two builds remain with the menu open. The only writers of the shadow file are ClaudeSectionView and AgentsPanelModel, and both call shadowChanged, so caching it is safe.

Was nicht stimmt: The double build (ClaudeMonitor.swift:180-181, MenuBar.swift:145-146) and the file read per build (ClaudeMonitor.swift:208) are real, but the count is too low with the menu open.

## 42. conversation_summaries.db is opened, schema-parsed, queried without a reusable page cache and closed two to three times per scan

- Stelle: `Sources/VitalsKernel/GeminiSessionStore.swift:860`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Every scan with at least one live agy conversation, or with a live shared server.
- Häufigkeit: 3 opens per scan with a shared server (readRunningTopLevelSummaries :453, readSummaries :481, readDescendantSummaries :489), otherwise 2. About 1 to 3 scans per second today.
- Kosten je Lauf: Also runs for the menu and the Messages window. The descendant query runs once per nesting level (maximum 8) and reads the whole table unless agy has an index on parent_conversation_id. My benchmark of equivalent queries on Linux with SQLite 3.55 and invented 1.5 KB rows without that index: 1.1 ms CPU per scan with 400 rows, 6.3 ms with 4,000 rows. Not the Mac and not agy's real schema.
- Risiko für die Korrektheit: Low: every commit writes to the -wal or the db file and changes its mtime. A connection kept open must end each read transaction, otherwise it blocks agy's checkpoint.
- Seit: 89e662d 2026-12-04 (before 2026-12-10); the third open since f463e47 2026-12-23

Fix:

Skip the queries when nothing changed: keep the last rows with FileRevision(db), FileRevision(-wal) and the ID set, and reuse them while all three are equal. Otherwise run all three queries on one connection. The repository already has the stronger pattern in MailDatabaseReader (Sources/vitals/AgentMailObservation.swift:44): one read-only connection, prepared statements and PRAGMA data_version.

Anmerkung der Gegenprüfung: Reuse on equal db and -wal revisions is sound. Do not cache a result that came from a failed or busy query, because `?? [:]` would then hold an empty answer as current.

## 43. Each scan tries flock on every presence lock file and asks the kernel for the path of every open file of every agy process

- Stelle: `Sources/VitalsKernel/GeminiSessionStore.swift:625`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Every scan. The fd walk needs at least one live conversation, the lock test needs only files in presence/.
- Häufigkeit: Each scan, about 1 to 3 per second today.
- Kosten je Lauf: Also runs for the menu and the Messages window. (number of *.lock files) x (open, flock, close) plus (vnode fds over all agy processes) x proc_pidfdinfo with a 1 KB path. Estimated 2 to 5 ms for 10 agy processes with 100 fds each. If agy leaves lock files behind, the first part grows with all conversations ever opened, about 4 ms at 361 files.
- Risiko für die Korrektheit: If one live agy process hands a conversation to another while both keep running, the row shows the old pid for up to 30 s. AgySessionExit.end resolves the pid itself (AgySessionExit.swift:50), so Exit can not signal the wrong process.
- Seit: 5e9f486 2026-12-04 (before 2026-12-10)

Fix:

Keep [lock path: pid] from the last scan. Reuse an entry while its lock is still held and its pid is still in agyPIDs; call openLockPIDs only when a held lock has no entry, and again after 30 s. Stop the walk as soon as every wanted path is found. GEM-3 removes most calls anyway.

Anmerkung der Gegenprüfung: With a reused stale pid, Exit signals nobody and returns .notRunning, which the Agents window shows as 'Exited' (AgentsPanel.swift:152) while the chat still runs. That is a false state. Re-resolve the owner before Exit, or skip the 30 s reuse when more than one agy pid exists. pidsByLockPath also needs a new parameter for the wanted paths.

## 44. The FSEvents stream covers the whole antigravity-cli folder, and transcript_full.jsonl starts scans although its content is never read

- Stelle: `Sources/vitals/SessionRegistryObserver.swift:28`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any file agy changes anywhere below ~/.gemini/antigravity-cli, and each write to transcript_full.jsonl.
- Häufigkeit: One path comparison per file event; estimated some tens per second with several agy sessions. Callback batches every 0.3 s.
- Kosten je Lauf: Also runs for the menu and the Messages window. Per event about 100 string concatenations and prefix tests with 20 sessions, estimated 10 to 20 microseconds. A transcript_full write that arrives apart from transcript.jsonl costs a complete extra scan.
- Risiko für die Korrektheit: The `(+full)` label appears one transcript.jsonl event later. Nothing else depends on the file.
- Seit: 5e9f486 2026-12-04, transcript_full 89e662d 2026-12-04 (before 2026-12-10)

Fix:

Drop :33. If a sample shows the filter itself, test exact membership first (`files.contains(path)`) and precompute each tree with its trailing slash so that `covers` does not build strings per event.

Anmerkung der Gegenprüfung: Dropping line 33 is safe for files that exist together. When only transcript_full.jsonl exists (563), the row's file entry waits for the first transcript.jsonl event.

## 45. `vitals agy-is-neon` without a usable hook model parses up to 4 MiB of transcript in a new process to find one model name

- Stelle: `Sources/VitalsKernel/GeminiSessionStore.swift:387`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: An outside caller runs `vitals agy-is-neon <uuid>` without --hook-model, or with an empty or `auto` value.
- Häufigkeit: Unknown: the caller is not in this repository. Once per call, without any cache, because each call is its own process.
- Kosten je Lauf: Process start plus a full decode of min(transcript size, 4 MiB), estimated 30 to 100 ms at the upper end. It shows up as a separate short-lived `vitals` process, not in the menu-bar app's own figure, and independently of any window.
- Risiko für die Korrektheit: None if the search keeps the rule of the last PLANNER_RESPONSE with a model.
- Seit: d4c356f 2026-12-04 (before 2026-12-10)

Fix:

Read the tail backwards in 64 KB blocks and stop at the last line of type PLANNER_RESPONSE with a non-empty model; fall back to the full parse if none is found within 4 MiB.

Anmerkung der Gegenprüfung: A backward search for the last PLANNER_RESPONSE with a non-empty model gives the same result as lastModel (AgyTranscriptParser.swift:113-117). Keep the fallback to the CLI model and settings when none is found.

## 46. Every turn start, turn end and waiter arm or release starts a Python agent-mail process for the relay's roster, also with all windows closed

- Stelle: `Sources/vitals/HostedAgentsLink.swift:440`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: A difference in the roster projection of mail.sqlite: active/live, unexpired, signed_out, oneshot, waiter row present, name, label, cwd, address. The rows of @human and cloud:* count too.
- Häufigkeit: About 2 to 4 projection changes per agent turn, merged only when they fall within 250 ms, one process at a time. Estimate for 20 agents with one turn each per 2 to 5 min: 8 to 40 spawns per minute. With the menu, Messages or Checklists window open AgentMailModel starts a second process for the same change (`list --json --snapshot`). Countable part: notice-level log lines 'Roster pushed to the relay' (subsystem dev.ancplua.vitals, category hosted-agents).
- Kosten je Lauf: In Vitals: three tmpfile(), posix_spawn, waitpid on a utility thread, a small JSON decode. The larger cost is the Python start and its database read, which belong to the child process: they load the Mac but do not show in Vitals' own CPU figure.
- Risiko für die Korrektheit: Hosted chats would see 'working' or 'waiting' and sign-outs up to 5 s late. Alarms and Waiting for you do not depend on it.
- Seit: 2537954, 2026-11-29; waiter, signed_out, oneshot and unexpired columns added by 9f5437b, 2026-12-20, which raises the number of wakes per turn

Fix:

Debounce .roster in writeFrames: at most one reachableRoster() per 5 s with a trailing run. For the link add `WHERE id<>'human:local' AND id NOT LIKE 'cloud:%'` to the peers query, once it is confirmed that `--reachable` never lists those rows. While both observers run, let one roster result serve both.

Anmerkung der Gegenprüfung: The peers SQL is shared with AgentMailModel's reader, which needs the cloud rows, so the WHERE clause must be a flag of the link's reader only. Whether --reachable never lists cloud rows cannot be checked in this repository.

## 47. Every hosted call and every hosted_roster frame starts two more agent-mail processes to look for notices and outbound rows

- Stelle: `Sources/vitals/HostedAgentsLink.swift:595`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: An answered call from a hosted chat (mail_wait, mail_read, mail_send, mail_reply, checklist_update) or a hosted_roster frame from the relay.
- Häufigkeit: Per hosted mail call at least 3 processes (the call itself, `_notices-pop`, `_outbound-list --blobs`); per hosted_roster frame 3 (`_sync-hosted` and the same two). A hosted chat that loops mail_wait causes this once per wait. The rate depends on the relay and the chats, not on local agents.
- Kosten je Lauf: Python start-ups in child processes; in Vitals only spawn, waitpid and a small decode. While a wait runs, one GCD utility thread is blocked per chat, at most 16.
- Risiko für die Korrektheit: The reader sees committed rows, so nothing is missed; if the read fails (nil) drain as today. Notices feed Waiting for you, so do not add a delay here, only skip empty work.
- Seit: d4c356f, 2026-12-04

Fix:

Before drainMailBridge() read `outboundReader.signature(includeInbox: false, includeBridge: true, allowCachedVersion: true)?.bridge` off the main actor. Run `_notices-pop` only when notices or cancellations are non-empty and `_outbound-list` only when outbound is non-empty. Keep the unconditional drain at connect.

Anmerkung der Gegenprüfung: 'Nothing is missed' is not proven. The drain after hosted calls is today's safety net: until 2026-12-11 the signature query lacked the state outbound_blob and such a row waited four minutes for exactly this drain (AgentMailObservation.swift:294-296). _notices-pop may also create or expire notices itself, and its source is not in this repository. Notices feed Waiting for you, so keep an unconditional drain at least once a minute, or skip only _outbound-list.

## 48. One ClaudeMonitor change builds the full section model two to six times on the main thread, each time reading and decoding a file from /private/tmp

- Stelle: `Sources/vitals/MenuBar.swift:143`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: claude.onChange: end of a session scan, setRoster with a changed roster, setPendingQuestions, telemetry result, Gemini usage, pull request status.
- Häufigkeit: All windows closed: only the telemetry poll (60 s) and Gemini usage (300 s), 2 builds each, negligible. Agents window open: at least 3 builds per scan, today several scans per second. Menu open: 4, up to 6 when it re-renders. Checklists window alone: 2 per roster change.
- Kosten je Lauf: model(): dictionaries, burns(at:) projection over all sessions, AgentSessionRow.merge (sort and dictionaries over all peers), a peers filter, and WebChatShadowStore().load() = Data(contentsOf:) + JSONDecoder + Calendar. Grows with sessions and peers, not with transcript size.
- Risiko für die Korrektheit: None for alarms or Waiting for you. openMail() must fill rowStatuses and activity before the window shows, because the 60 min filter and the selection depend on them.
- Seit: 99b9659, 2026-11-28 and eb2c032, 2026-12-04; shadow file read 2d8de40, 2026-12-16; Agents window call 5f60f98, 2026-12-23

Fix:

In onChange: `let model = claude.model()` once, then pass it to setRowStatuses(model.statusByPeerName), setActivity(model.mailActivity), the Agents panel, the transcripts slice and updateClaudeView(model). Do the first two only while mailPanel?.isVisible == true and once in openMail(). Cache the shadow by file revision, as AgentMailLinkStore does.

Anmerkung der Gegenprüfung: Works. rowStatuses and activity must be filled in openMail() before the panel opens, as the finder says, and again whenever the panel is visible, because the selection is derived from them.

## 49. Saved question polls are never dropped, so the transcript of every agent that ever had a poll stays watched and is replayed

- Stelle: `Sources/vitals/AgentQuestionsModel.swift:118`
- Status: bewiesen aus dem Code, gegengeprüft, stimmt teilweise
- Auslöser: First roster refresh after app start with the menu, Messages or Checklists window open, and whenever such an asker's roster row changes.
- Häufigkeit: Once per saved poll per app start, then a stat, open and fstat per roster update. Grows with the number of polls ever sent; how many exist is unknown (question-polls.json).
- Kosten je Lauf: One full transcript read and decode per old poll (see mail-2), plus one open descriptor and vnode source for each while a window is open. For a poll without a stored cwd whose asker has left the roster: a listing of ~/.claude/projects and a fileExists per project folder on each discovery.
- Risiko für die Korrektheit: A very late vote on a dropped poll would no longer be counted. No effect on alarms or Waiting for you.
- Seit: 7da7171, 2026-11-28

Fix:

Add a ballot to the sources only while it can still count a vote: `where ballot.poll.accepted.values.contains { $0.requestID != nil && $0.vote == nil } || pending.contains(ballot.poll.question)`. In load() drop ballots whose question is no longer unresolved and that are older than 7 days.

Anmerkung der Gegenprüfung: The 7-day rule cannot be written with the types as they are: neither Ballot nor QuestionPoll stores a date (AgentQuestionsModel.swift:9-18, AgentQuestion.swift:98-107). It needs a new optional field, and old ballots stay without one. The source filter can also hide a fully voted question after an app restart when its asker still waits but its lease has expired, because `pending` starts empty.

Was nicht stimmt: load() and save() keep all ballots, and sources() adds a source for each ballot whose address is not already listed (AgentQuestionsModel.swift:118-129). A saved asker is therefore watched and replayed once.

## 50. Each roster flip of any agent starts a Python agent-mail process for the relay mirror, with every window closed

- Stelle: `Sources/vitals/HostedAgentsLink.swift:440`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: A row of `peers` changes in a watched field: turn start or end (live), a waiter armed or released, lease expiry, sign-out, cwd, label or address. While the menu, Messages or the Checklists window is open a second process (list --json --snapshot) starts for the same change.
- Häufigkeit: At least two flips per agent turn (live off, waiter armed; then the reverse), merged within 250 ms. Estimated 10 to 60 processes per minute with 15 to 20 agents.
- Kosten je Lauf: In Vitals: posix_spawn, three temporary files, a blocked utility thread and a JSON decode, estimated a few ms. Outside Vitals: one Python start, estimated 50 to 100 ms of CPU, which does not count in the Vitals process.
- Risiko für die Korrektheit: The roster that web chats see (working or waiting) would be up to 5 s old. Mail delivery, held-mail notices, alarms and Waiting for you do not use this step.
- Seit: 2537954, 2026-11-29 and 53f6cc7, 2026-12-05; more triggers since 9f5437b, 2026-12-20

Fix:

Limit the roster step to once per 5 s with a trailing run: keep `rosterDue: ContinuousClock.Instant`; if it is not reached, leave .roster in `dirty` and arm one Task that marks it again at `rosterDue`. Handle .checklists, .mailBridge and .rules immediately as today. Alternatively take reachability from MailDatabaseReader's row, which already holds unexpired, live and waiter, and start no process.

Anmerkung der Gegenprüfung: A 5 s limit shows web chats a working/waiting state up to 5 s old as current. The process-free alternative does not work with the present types: MailDatabaseReader's rows are [[String]] without aliases, title/folder and agent-mail's own reachability rule, so that logic would have to be rebuilt in Swift.

## 51. The hosted link re-queries the agent-mail database up to about 4 times per second for as long as agents write to it

- Stelle: `Sources/vitals/HostedAgentsLink.swift:104`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: Every commit to ~/.local/state/agent-mail/mail.sqlite-wal by any agent-mail hook or waiter (write and extend events), windows closed included. The heartbeat reads the same rows again every 15 s through a second connection.
- Häufigkeit: At most 1 / (250 ms + query time), so just under 4 Hz while commits keep arriving. Commit rate estimated at several per second with 15 to 20 agents (CHANGELOG 2026-12-07: five idle waiters caused about 3.4 spawns/s at two per change).
- Kosten je Lauf: On the main thread one wakeup per WAL write, then a path check, 3 stat and 3 fstat. On a utility thread BEGIN, two pragmas and four queries: peers with a subquery per row, outbound rows of `mail`, unsynced notices, all cancellations. The mail query grows with the size of the mail table unless agent-mail indexes `state`; the Vitals code does not show an index. Estimated 1 to 3 ms per run.
- Risiko für die Korrektheit: Held-mail and dead-letter notices become Human: lines on the checklists through this watch, so Waiting for you depends on it. With the fix above a notice arrives after 250 ms in quiet times and at most about 1 s during a burst. Do not raise the limit further for bridge rows.
- Seit: de9be4c, 2026-12-04 and a18bab6, 2026-12-07 (before 2026-12-10); wider peers query since 9f5437b, 2026-12-20

Fix:

Keep the first reaction fast and slow down the repeats: remember `lastRead` and sleep `lastRead.duration(to: .now) > .seconds(1) ? .milliseconds(250) : .seconds(1)` with `tolerance: .milliseconds(200)`. For the relay observer 1 s is enough, since the heartbeat catches anything missed after 15 s. In the agent-mail repository check that `mail(state)` and `mail(recipient, state)` are indexed.

Anmerkung der Gegenprüfung: With 1 s spacing a held-mail or dead-letter notice, and so its Human: line in Waiting for you, comes up to about 0.75 s later during a burst; that breaks the rule that Waiting for you is never late. The heartbeat is no fallback for notices, it compares outbound rows only (HostedAgentsLink.swift:604-619). Keep the bridge queries (notices, outbound, cancellations) at 250 ms and slow only the peers query. The spacing must be a parameter of this instance, because the inbox observer uses the same class.

## 52. One checklist write causes six full folder reads by two watchers with all windows closed, eight with the Checklists window

- Stelle: `Sources/VitalsKernel/ChecklistStore.swift:221`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any checklist write. The staging file `.pending` is created inside the watched folder, so each write raises one event at its creation and one at the rename.
- Häufigkeit: Per write: 2 events x (1 read in MenuBar + 2 in the hosted link), plus 2 x 1 in the open window. Writes estimated at a few per minute, more in batches.
- Kosten je Lauf: Each read lists the folder and does open, fstat and close for about 120 files, estimated 2 to 4 ms; unchanged files are not decoded again. Together about 10 to 25 ms per write. In addition ChecklistHumanEventDispatcher reads and decodes its cursor file on the main thread per reload and writes it with an fsync on the main thread per changed revision.
- Risiko für die Korrektheit: Nothing gets later: the rename event remains and is the one that shows the final content. Do not add a delay to MenuBar.checklistsChanged, because it feeds YOU n and the banner. The cursor save must stay ordered (one task at a time), otherwise a restart could repeat a wake line.
- Seit: staging and watchers: 1c2622e, 2026-11-27 and 2537954, 2026-11-29; second read d4c356f, 2026-12-04 (all before 2026-12-10); dispatcher file work: 3e4fac1, 2026-12-20

Fix:

Create the staging file beside the folder (`Vitals/.checklists.pending`, same volume, opened through the parent directory) and rename it in: one event per write instead of two, still atomic. In HostedAgentsLink drop the second read: `let refreshed = needsOutboundDrain ? ((try? await loadChecklists()) ?? lists) : lists`; a write by the bridge raises its own event anyway. Keep the dispatcher's state in memory after the first load and save it in a detached utility task.

Anmerkung der Gegenprüfung: A fixed staging name in the parent folder collides when two stores share a parent (tests, VITALS_CHECKLIST_DIR), because the lock is per folder; derive the staging name from the folder's name. The parent folder is also not checked for mode 0700 as the list folder is. Dropping the second hosted read is safe, because handleChecklistEvents writes only the link store.

## 53. Every call from a web chat starts two extra Python processes to drain queues the database watch already covers

- Stelle: `Sources/vitals/HostedAgentsLink.swift:595`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: Any hosted call that has been answered, also mail_wait, mail_read and checklist_update.
- Häufigkeit: Once per call. A chat that waits for a reply repeats mail_wait with at most 25 s each, so about 3 processes per 25 s per waiting chat (the wait itself plus two).
- Kosten je Lauf: `agent-mail _notices-pop` and `agent-mail _outbound-list --blobs` (a third process if the second fails), estimated 50 to 100 ms of Python CPU each outside the Vitals process and a few ms inside.
- Risiko für die Korrektheit: For the other calls a queued row or a held-mail notice is found by the database watch within about 250 ms instead of at once. Notices have no heartbeat fallback (the heartbeat compares outbound rows only), so keep the mark for sends and replies.
- Seit: d4c356f or 874e979, 2026-12-04 (before 2026-12-10)

Fix:

Mark only after calls that can queue something: `if operation.name == .mailSend || operation.name == .mailReply { mark(.mailBridge) }`.

Anmerkung der Gegenprüfung: It relies on the database watch reacting in about 250 ms. Together with the 1 s spacing proposed in hosted-checklist-5 the fallback becomes up to 1 s for notices, so do not combine both without keeping the bridge queries fast.

## 54. System window rewrites hidden submenu items for every member process of the top groups on every tick, and looks up fonts per row

- Stelle: `Sources/vitals/ProcessMenu.swift:101`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: system.record(snapshot) -> processes.update(display) after each sample while the System window is open
- Häufigkeit: Every 2 s; a full rebuild when the window opens, when the network switch changes and after a signal is sent
- Kosten je Lauf: For each member process of the 12 groups: three attributed strings and an NSMenuItem title and attributedTitle change although the submenu is closed. Plus Derive.groups over all processes on main. Estimated hundreds of rows and 10-30 ms per tick; grows with browser tabs and with each agent's child processes.
- Risiko für die Korrektheit: None for alarms or Waiting for you; member values are fresh when the submenu opens.
- Seit: at or before 46fd194 2026-12-10; no commit to ProcessMenu.swift or SparklineView.swift since

Fix:

Fill a group's submenu in NSMenuDelegate.menuNeedsUpdate and update members only while that submenu is open. Use static fonts in SparklineView and set toolTip only when it changed. Compute the groups in the detached sampling task.

Anmerkung der Gegenprüfung: Groups are computed from the smoothed processes, and history and smoother are mutable main-actor state in record(), so 'compute the groups in the detached task' needs these moved along. Lazy filling must also cover the nested 'Show N more members' menu, and checkMembers (MenuInteractionChecks.swift:400-415) reads those items without opening the menu.

## 55. Purgeable disk space is queried continuously although nothing displays it while the System window is closed

- Stelle: `Sources/VitalsKernel/Sampler.swift:93`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: every sample of the refresh loop when the cache is older than 30 s or free space moved by 64 MiB or more
- Häufigkeit: At least every 30 s; up to every 5 s (closed) or 2 s (menu or System window open) while agents build or write a lot
- Kosten je Lauf: One URL.resourceValues query for volumeAvailableCapacityForImportantUsage, off the main thread. The cost and how much of it lands in a system service instead of Vitals are not known from the code.
- Risiko für die Korrektheit: The low-disk alarm itself uses statfs free space and is not delayed. Only its text needs the one-off fetch.
- Seit: fetch rule de9be4c 2026-12-04; unused with the window closed since df7a3ba 2026-12-11

Fix:

Pass `needsPurgeable: Bool` (System window visible, or menu just opened) through SystemObservation.capture and skip the query otherwise; fetch once when the .diskLow alarm triggers, for its text. The existing counter purgeableDiskFetches can prove the effect in the selftest.

Anmerkung der Gegenprüfung: The alarm delivers with the sample already taken (MenuBar.swift:293), so the one-off fetch needs a second capture off the main thread; send the banner without waiting for it, or its delivery gets later. Without a value purgeable is 0, so SystemWindow.fill() would first show the disk line without '+ purgeable' until the forced sample at opening arrives. menuWillOpen also forces the query (:239) although the menu shows no disk line; that can go too. The command line must keep fetching by default.

## 56. agy usage --json is started every 5 minutes with every window closed

- Stelle: `Sources/vitals/ClaudeMonitor.swift:113`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: 60 s poll task in ClaudeMonitor.start, limited by GeminiUsageClient.pollInterval; forced at :107 and :134
- Häufigkeit: Every 300 s (GeminiUsageClient.swift:10 `pollInterval: TimeInterval = 300`), not gated by visibility
- Kosten je Lauf: One child process that the source comment puts at about 1-2 s run time, then one onChange with the models of F1. The CPU is in the child.
- Risiko für die Korrektheit: This feeds the quota alerts (GeminiUsageAlerts), so a longer interval can delay a quota alert by up to 10 more minutes. Because alarms must not be delayed, keep 300 s near a threshold or leave it as it is.
- Seit: f463e47 2026-12-23

Fix:

Use 900 s while nothing is visible and the last quota is far from an alert threshold, 300 s otherwise.

Anmerkung der Gegenprüfung: Nothing refreshes the Gemini quota when the menu or the Agents window opens (refreshSessions does not call it), so with 900 s the bars shown at opening could be 15 minutes old. A longer interval needs a fetch at opening when the value is older than 300 s. It also delays quota alerts, as the finding says; leaving it as it is would be the safe choice.

## 57. Checklist folder watch does a main-thread load, plan and fsynced save per checklist revision change

- Stelle: `Sources/vitals/MenuBar.swift:202`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: directory event on the checklist folder, from any agent's checklist write
- Häufigkeit: Per write; one write makes several directory events, and the dirty flag folds those that arrive during a running pass, so typically 2 passes per write (estimated)
- Kosten je Lauf: Each pass lists the folder and stats every list (116 lists on 2026-12-10 according to a source comment), decoding only changed ones, off main. Then the human-event dispatcher loads, plans and, if something changed, saves its cursor file with fsync on the main actor.
- Risiko für die Korrektheit: Waiting for you depends on this reload, so its timing must stay immediate. An asynchronous save needs ordering, otherwise a crash between dispatch and save could repeat an event.
- Seit: dispatcher 3e4fac1 2026-12-20; the watch itself before 2026-12-10

Fix:

Keep the cursor state in memory and write it in a detached task. Do not add a delay to the reload.

Anmerkung der Gegenprüfung: The detached save must be a single ordered chain that is awaited before quit; otherwise an older state can overwrite a newer one or a restart repeats a wake line.

## 58. Base loop with everything closed: full process enumeration and per-process history on the main thread every 5 s

- Stelle: `Sources/vitals/MenuBar.swift:174`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: refresh loop
- Häufigkeit: Every 5 s, tolerance 1 s
- Kosten je Lauf: proc_listpids plus proc_pidinfo(PROC_PIDTASKALLINFO) per pid, Derive.snapshot with a sort, PowerSampler.context off main; then CPU history and smoother for every process and the ClaudeMonitor.processes setter on main. Grows with the number of processes.
- Risiko für die Korrektheit: Alarms, the awake state and the battery floor depend on this loop, so keep the 5 s interval.
- Seit: before 2026-12-10

Fix:

No change needed for the rise. Optional: run history and smoother in the detached task.

Anmerkung der Gegenprüfung: Moving history and smoother off main makes them shared state, because SystemWindow reads the history for its sparklines on main. The gain is small.

## 59. Placement window keeps its 4 Hz loop, ping, idle upload thread and audio engine running after the 300 s auto-stop

- Stelle: `Sources/vitals/PlacementPanel.swift:107`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: Placement window left open longer than autoStopSeconds
- Häufigkeit: 4 Hz tick and ping, 10 Hz idle poll of the upload thread (PlacementProbe.swift:114-116, Thread.sleep 0.1 s)
- Kosten je Lauf: Label and trend redraw per tick, one ping, and an AVAudioEngine that renders silence
- Risiko für die Korrektheit: None outside this window.
- Seit: before 2026-12-10

Fix:

At auto-stop also call tone.stop() and stop the probe, and end the tick loop until the user starts again.

Anmerkung der Gegenprüfung: The ping while stopped is shown on purpose ('Ping N ms · Move the hotspot and start again.', :268-274), so stopping probe and tick loop removes a feature. toggleUpload() returns when probe is nil (:157), so Start must create a new probe and loop, and the '... MB uploaded' figure would restart at 0. Only tone.stop() at auto-stop is free of side effects, since set() starts the engine again.

## 60. Working agy chats are ordered by last transcript step, so their rows swap places at nearly every scan and defeat reuse by position

- Stelle: `Sources/VitalsCore/GeminiSessionParser.swift:238`
- Status: bewiesen aus dem Code, gegengeprüft, stimmt teilweise
- Auslöser: Each scan with two or more working agy chats
- Häufigkeit: At each scan in which another working agy chat wrote last; with several busy agy chats nearly every scan (estimated)
- Kosten je Lauf: In List mode each swapped position fails the rowID comparison, so both menu items are removed and inserted with new cards. In the Agents window SwiftUI moves the cards. The merged model also differs although nothing visible but the order changed. In Columns mode it costs nothing extra today (UI-1 rebuilds anyway), but it would defeat a position-based fix of UI-1.
- Risiko für die Korrektheit: Working agy chats would be listed newest process first, like Claude sessions, instead of most recent step first. No status gets later.
- Seit: 5e9f486 2026-12-04 (before 2026-12-10)

Fix:

Within rank 0 (working) use a stable key: `if lRank == 0 { return (left.processStartedAt ?? .distantPast, left.id) > (right.processStartedAt ?? .distantPast, right.id) }`, and keep lastActiveAt for the idle ranks. Reuse cards by rowID in any case (UI-1).

Anmerkung der Gegenprüfung: The proposed key compiles (processStartedAt is Date?), and chats of the shared server fall back to the id. It changes the visible order from latest step to newest process. Reuse by rowID (drawing-1, drawing-6) removes most of the cost without changing the order.

Was nicht stimmt: The sort is as quoted: within rank 0 the newest lastActiveAt comes first (GeminiSessionParser.swift:233-240), and merge and displayedRows keep that order. The comparison by position at ClaudeSectionView.swift:636 then fails for swapped rows. 'active_when: always' is wrong.

## 61. Transcripts window: each onChange builds the complete submenu tree for every transcript and subagent file again

- Stelle: `Sources/vitals/TranscriptsMenu.swift:70`
- Status: bewiesen aus dem Code, gegengeprüft und bestätigt
- Auslöser: claude.onChange while the Transcripts window is open
- Häufigkeit: With only this window open: rare, because isVisible does not count it, so there are no scans (telemetry every 60 s, roster and question changes). Together with the menu, Agents or Messages window: once per scan, estimated 2 to 3/s today, 0.2/s after the 5 s limit.
- Kosten je Lauf: Per file: one NSMenuItem, one NSMenu with 2 items (5 with a full transcript), attributed titles and up to two fileExists calls, main thread. Per agent one submenu, all paths deduped again, and a joined tooltip. 20 agents with 10 subagents each = 200+ files, about 800 menu objects. Grows with the number of subagents an entity ever had. Estimated 5 to 50 ms, not measured.
- Risiko für die Korrektheit: AgentTranscriptGroup contains modifiedAt and subagent status, so an equality check still rebuilds while agents write; compare only path, label, exists and status. The list stays as current as now.
- Seit: full rebuild in update(): 89e662d 2026-12-04; called per onChange for the window: 46fd194 2026-12-10

Fix:

Keep the last groups and return when equal: `let key = entries.map { ($0.label, $0.group) }` stored as an Equatable array; `guard key != shown else { return true }`. Better: give each agent's submenu a delegate and fill it in menuNeedsUpdate, so only the submenu that is opened is built.

Anmerkung der Gegenprüfung: The key 'path, label, exists and status' is too small. The rows also show knownTitle of earlier files, fullPath with its own existence on disk (checked at 141, 166 and 236, not in the group), the subagent depth and the order, which follows modifiedAt. Compare the ordered list of these shown values plus the agent's label.

## 62. Card, header and launcher updates write every property without comparing, so unchanged labels, symbols and buttons are redrawn

- Stelle: `Sources/vitals/ClaudeSectionView.swift:1270`
- Status: bewiesen aus dem Code, gegengeprüft, stimmt teilweise
- Auslöser: updateClaudeView (header and cards) and updateLauncher (12 buttons)
- Häufigkeit: Header: 0.5/s tick plus one per onChange. Launcher: one per onChange, not per tick (only on a changed pressure or awake state).
- Kosten je Lauf: Header: 10 PillButton.setContent/isActive/accentTone writes that create an SF Symbol image and several colours each, usage bars and layout. Card: about 10 label writes, a new NSImage and NSTextAttachment for the cache gauge, a new chevron image, layout with 5 to 7 text measurements; expanded cards measure each detail line twice. Launcher: setNeedsDisplay on 12 buttons, each drawing an SF Symbol with palette configuration, a badge and a caption. Estimated 1 to 5 ms per run in total, not measured. This matters mainly once UI-1 reuses cards.
- Risiko für die Korrektheit: The entry's closure must still be stored even if nothing is redrawn. Increase Contrast must be part of the compared value. No delays.
- Seit: launcher: 46fd194 2026-12-10; header and cards: 5f60f98 2026-12-23

Fix:

PillButton.setContent: `guard symbol != savedSymbol || title != savedTitle || showingSuccess else { return }`; didSet with `if isActive != oldValue`. LauncherButton.entry didSet: redraw only if `entry.face != oldValue.face || entry.caption != oldValue.caption || entry.status != oldValue.status`. AgentCardView.update: build an Equatable display value (same struct as in UI-2) and `guard display != shown else { return }`. Move card fonts to `private static let`. Drop the second measuring loop and measure only the added meta line.

Anmerkung der Gegenprüfung: `guard display != shown` in AgentCardView.update must come after row, burn and log path are stored, since Copy, Exit and Reveal use them, and the armed/exiting state must be part of the compared value, otherwise 'Exit?' stays after its 5 s. For the launcher button the guard must also compare name, which feeds the accessibility label. Face and LauncherStatus are Equatable, so the comparison compiles.

Was nicht stimmt: PillButton.setContent, isActive, accentTone and isEnabled have no guard (ClaudeSectionView.swift:1631-1635, 1666-1677), LauncherButton.entry's didSet always sets needsDisplay (LauncherView.swift:152-184) for the 12 slices, and detail lines are measured twice. The number for the header is not right.

## 63. Messages window: each API request of any agent republishes all recipient states, and every warm recipient runs its own one-second countdown

- Stelle: `Sources/vitals/AgentMailPanel.swift:95`
- Status: Verdacht, braucht eine Messung, gegengeprüft und bestätigt
- Auslöser: claude.onChange while the Messages window is open, and SwiftUI's timer text
- Häufigkeit: Republish: once per scan in which any cache value changed, in practice nearly every scan (estimated). Countdown: 1/s per warm Claude recipient that is realized in the list.
- Kosten je Lauf: One invalidation of the whole AgentMailBrowser including the recipient List and the TextEditor; `recipients` is filtered at least twice per body. The countdown redraws one text per warm recipient per second, 10 to 20 per second in total if SwiftUI does not merge them. Costs suspected, not measured.
- Risiko für die Korrektheit: The cache time would be shown in minutes instead of seconds. A pending question must stay in the compared value so that View question appears at once.
- Seit: 99b9659 2026-11-28 (states and countdown); activity eb2c032 2026-12-04

Fix:

Send the panel only what a row shows: `struct RecipientStatus: Equatable { turn, pendingQuestion, isHosted, cacheExpiresAt (whole minute), estimatedLastRequest (whole minute) }`. Replace the per-row countdown by one `TimelineView(.everyMinute)` around the list with text like `Cache 38m`. Call both setters only while the panel is visible (UI-4).

Anmerkung der Gegenprüfung: activity is published too and changes with each request, so quantizing only the statuses is not enough; reduce it to what the All-agents filter needs. Round cacheExpiresAt down to the minute, otherwise an expired cache shows as warm. Gating the setters has the selection problem named at always-on-1 and needs one push when Messages opens.

## 64. Observers and panels: what a check can already replace, and what is missing

- Stelle: `Sources/vitals/SessionRegistryObserver.swift:128`
- Status: bewiesen aus dem Code, nicht gegengeprüft
- Auslöser: Writing the rate check and the window matrix
- Häufigkeit: Not applicable
- Kosten je Lauf: Not applicable
- Risiko für die Korrektheit: None, seams and counters only.
- Seit: Before 2026-12-10, except AgentsPanel.open: 5f60f98, 2026-12-23

Fix:

1. The protocol SessionFileWatching from GATE-4.
2. In MailDatabaseReader: `static let reads = OSAllocatedUnfairLock(initialState: 0)`, incremented after the cached-version return (AgentMailObservation.swift:148). checkBridgeObservation then also requires that N lease heartbeats within one coalescing time cost at most N/burst + 1 reads.
3. AgentsPanel.open(activating:) from GATE-3.
4. A pure rule for visibility, so that covered is tested without a window server:

struct SurfaceState: Equatable { var open: Bool; var occluded: Bool }
static func needsScan(menuOpen: Bool, mail: SurfaceState, agents: SurfaceState) -> Bool {
    menuOpen || (mail.open && !mail.occluded) || (agents.open && !agents.occluded)
}

MenuBar fills it from isVisible and occlusionState.contains(.visible).
