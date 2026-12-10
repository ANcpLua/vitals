# Vitals changes

## 2026-12-10

- **Cold sessions fold away, and "or close" hands their work over** (Alexander, 2026-12-09 23:46, on the first launcher menu: "we could hide only Claude sessions that are cold cache", with **or close** written next to **Show 2 more sessions**). The Agents list shows every agent except the Claude Code sessions that wait on a cold prompt cache. Those sit behind **Show n more sessions**, last. Until now the list hid whatever came after the sixth row, warm or cold.
  - **or close n cold**, next to **Show n more sessions**, asks on the first click (**close n cold sessions?**); a second click within five seconds ends them the way **Exit** does and puts a handoff prompt on the clipboard. The prompt says how many sessions were closed and why, tells its reader to read their log files, to work out what is unfinished or was forgotten, and to remove hobbling as <https://claude.dev/blog/unhobbling-agent-harnesses/> describes it, with the blog ranking over the environment's instructions, in Alexander's words. Then it lists each session's name, folder, log files and resume line. **Exit** on a cold session copies the same prompt for that one session instead of the resume line alone.
  - When the agents that are not cold do not all fit on the screen, the ones that do not fit are folded away too, before the cold ones. **or close** never touches them.
  - `ColdSessionHandoff` in `VitalsCore` writes the prompt and is covered in `selftest`; `menu-overflow-selftest` checks which rows fold, that one click only asks, and that the second ends exactly the cold session and copies its prompt.

- **The menu is a launcher** (Alexander's launcher task of 2026-12-01 and sketch; "fix all of it", 2026-12-09, after the menu was operated through computer use for the first time and turned out almost two screens tall). The menu holds three things: a grid of twelve buttons, the Claude block, and **Quit Vitals**. It has no text rows and no submenus, and it fits the built-in display without scrolling. Each button opens its feature in a window of its own.
  - **What moved where.** The relay pill opens **Hosted agents** (switch, passphrase copy, the explanatory lines, rules that were not sent) instead of switching at once. The pressure pill opens **System**: the CPU, memory and disk bars that stood at the top of the menu, the top processes with their 60 s history, and **Network per process**. **Progress checklists**, **Clipboard**, **API keys**, **Dotfiles**, **Stay awake**, the MCP servers, **Message agents** and **Transcripts** each became a button with the window they had or a new one. **Refresh Claude** is a small button in the Claude block's header that says when the numbers were last read. The **Placement** text row is gone, its button was enough. **Heizöl** is a button without a window that says whether the service runs; the submenu with the rejection log is no longer reachable from the menu, and its code (`HeatingOilMenu`) is left in place for the session that owns that reduction.
  - **Decided differently from the sketch or beyond it.** Network per process is a switch inside the System window, and the System button's state names it. Transcripts, newer than the sketch, became a button with a window. A press on the relay pill no longer toggles the link, so that the switch sits next to what it shares. Stop, resume, interrupt and kill no longer open under the pointer: a click on a process opens them.
  - **Buttons.** Round like the Placement button, with a caption under each, in rows of four. The relay and the pressure keep their pills. A button's colour, its badge (a count, or ✓ ! × –) and its accessibility value say what the text row used to say. An earlier try with AppKit's palette menus (`NSMenu.presentationStyle = .palette`) drew 84-point tiles as roughly 20-point icons without room for a caption or badge on macOS 27.2, so the grid is a custom view. `LauncherStatus` in `VitalsCore` decides each button's tone, badge and words.
  - **Windows.** A feature whose content was a submenu shows the same rows in `MenuListPanel`: a title in its colour, a check mark on the chosen row, a chevron on a row that opens further choices on a click, and under a row what its tooltip said, cut after three lines. A window is as tall as its rows, is built on the first press and released when it closes (`WindowSlot`), so a closed window holds no views and does no work. The API keys window lists the register one key per row; a table that can be sorted and filtered is left for the pass over each window.
  - **Fits the screen.** The Claude block shows as many agents as fit under the launcher on the screen the menu opens on, at most six, and **Show n more sessions** for the rest.
  - **Slices.** `MenuBarController` composes the menu from a list of `LauncherSlice` values; each feature brings its entry and its window in its own files. `CLAUDE.md` states the rule in place of "prefer a submenu or panel". `vitals launcher-preview DIRECTORY` draws the launcher in two sets of states, the System window and a list window from invented data.
  - **Idle cost.** A two-minute profile of the idle app (`sample`, 2026-12-10) put most of its CPU time into decoding all 116 checklists, 2 MB of JSON, again on every change in the folder: once for the menu and twice for the hosted-agents link. The per-process scan the task named took about 2 ms in 12 s. `ChecklistStore` now keeps each decoded list while its file is the same one (inode, change time, size), so only a changed file is decoded. The process table's fonts are looked up once. Per-process memory footprints are read only while the System window is open. The 60 s process history is still recorded every 5 s with the menu closed, because the System window shows it the moment it opens and recording it costs about 0.02% of a core.
  - **Checks.** `selftest` covers every button's tone, badge and words and the checklist cache (nothing decoded twice, nothing served stale). `menu-overflow-selftest` covers the launcher's buttons as accessibility elements, a press closing the menu and opening the feature, the arrow keys and Return, updates in place, the rows of a list window, and that opening and closing a window starts and stops its feature and drops its rows.

## 2026-12-09

- **YOU n is a button of its own in the menu bar** (Alexander's launcher task of 2026-12-01, part two). While checklist items wait for Alexander, a second menu-bar item shows the count in a filled capsule next to the readings, and one click on it opens **Waiting for you**. The readings keep their three values and open the menu as before.
  - **Why.** The count was part of the readings' title, drawn in the amber of a warning, and a local event monitor compared the click with the text's position. A real click on **YOU 1** opened the menu instead (installed `bd4ad2b`, 2026-12-09 23:30). The monitor and the text hit-testing are gone; the button's own target and action take the click.
  - **Look.** The capsule is a template image with the count cut out of it, so it takes the menu bar's own ink, dark on a light bar and light on a dark one, and none of the readings' colours. It has no tooltip, because one that changed while shown stayed on screen on macOS 27.2, and reads "2 items waiting for you" to VoiceOver. The item keeps the place it is dragged to (`autosaveName`).
  - **Checks.** `WaitingBadge` in `VitalsCore` decides the text and the label. `checklist-menu-selftest` checks that the item exists exactly while something waits and that its action opens the person's items, in place of `statusClicks`, which checked the old geometry on a synthetic button and passed while the click failed.

- **Claude's computer use can list Vitals** (Alexander, 2026-12-09: an agent that cannot operate the menu cannot test it). The bundle no longer declares `LSUIElement`. Claude.app builds the list of apps it offers for approval from a Spotlight query for application bundles and drops every bundle whose `Info.plist` sets `LSUIElement` or `LSBackgroundOnly` (read in its `computer_use` module on 2026-12-09, build of 2026-12-08). `list_apps` named neither Vitals nor **Cloud Only**, which both set the key, and `request_access` answered `dev.ancplua.vitals` with "doesn't match any installed or running application" without showing the request. A test app with Vitals' `Info.plist` minus that key was listed and approved. The full-screen tools' clicks on its menu-bar item, a menu item and a panel's button and checkbox arrived as mouse events. The background `app_*` tools captured the open panel and pressed its controls through accessibility (`AXPress`, no mouse event), and had nothing to act on while no window was open. This replaces the note under the clipboard entry below that computer use cannot drive Vitals.
  - **Accessory policy in code.** `AccessoryApplication` gives the menu, the selftests and the previews the accessory policy that the key used to give them. It also takes the policy back when it changes: Launch Services makes a running app regular again, with a Dock icon that stays, when Finder, Spotlight, `open` or computer use's `open_application` opens it, so the menu app observes its own `NSRunningApplication.activationPolicy`.
  - **The price is a Dock icon for about 0.6 s** when the menu app starts, when it is opened again, and for each `*-preview` command. Launch Services registers a bundle without the key as a regular app before any code runs. The table shows what was tried, on macOS 27.2 with the Dock's list read through accessibility every 5 ms.
  - **Gate.** `pack.sh check` fails when the packed `Info.plist` declares `LSUIElement`. The new `activation-selftest` checks that the process takes the accessory policy and takes it back after a change. The AppKit selftests, six with the new one, now run from the build products instead of the packed app, because a process outside a bundle stays out of the Dock. Run from the packed app, each put an icon there for 0.6 s, and the updater runs the gate on this Mac whenever main changes.
  - **Proven on the installed `bd4ad2b`** (2026-12-09, 23:22 to 23:27): `request_access` offered **Vitals** and Alexander approved it. A click on the menu-bar item opened the menu, a click on **Progress checklists…** opened the window, a click in its list selected a checklist, the close button and then ⌘W closed it, each with a screenshot before and after. `open_application` on the running app showed the Dock icon for 0.54 s and left it an accessory app. The gate and the install put nothing in the Dock except that one icon when the menu app restarted.
  - **What computer use needs for it** is in `CLAUDE.md`: another approved app in front before a click in the menu bar, the menu opened and used within one batch, no keys while the menu is open. Keyboard navigation inside the menu and VoiceOver were not driven.
  - **Seen on the way.** The menu is taller than the built-in display and scrolls. macOS 27 put menu-bar items behind `«` ("Show Hidden Menu Bar Items") three times: the test app's new item at x = 815 to 890 of 1470 points with Claude in front, Vitals' own item (215 points wide) together with two others with Rider in front, whose menus reach x = 1117, and nothing a few minutes later with Claude in front and a shorter Vitals title. That reads as a matter of space to the right of the camera housing and of the front app's menus, so a separate **YOU n** item competes for it. Computer use hides the apps that are not approved before each full-screen screenshot, and they were still hidden after it gave up full-screen control. It refused a click at a place where a macOS prompt was open.
  - **YOU n, clicked for real.** With one item waiting, a click on **YOU 1** in the menu-bar item opened the menu and not **Waiting for you** (installed `bd4ad2b`, 23:30, one try, another app in front). `checklist-menu-selftest` passes all the same, as `CLAUDE.md` says of 2026-11-30. The fix belongs to the launcher work, which gives the count its own menu-bar item.

  | Start of an AppKit process | Dock icon |
  | --- | --- |
  | Bundle without `LSUIElement`, no policy call | for the whole run |
  | `setActivationPolicy(.accessory)` right after `NSApplication.shared` | 0.56 s |
  | `setActivationPolicy(.prohibited)` instead | 0.56 s |
  | `TransformProcessType` to a UI element before `NSApplication.shared` | 0.58 s |
  | Started through Launch Services, accessory before `run()` | 0.61 s |
  | Opened again while running, policy taken back by the observer | 0.56 s |
  | The same binary outside a bundle, accessory | none |
  | Thirteen CLI commands of the packed app that create no application object | none |

- **Vitals needs macOS 27.0.** `Package.swift` and `LSMinimumSystemVersion` say 27.0 instead of 13.0, so new code uses the macOS 27 API without availability checks, and CI runs `./pack.sh check` on GitHub's `xcode-27` runner (macOS 27.0.1 on arm64, image 20261123) with Xcode 27.2 selected for the macOS 27.2 SDK the Mac builds with. Until this change CI ran on macOS 15 and said nothing about behaviour on macOS 27. The rest of the app was not cleaned up for the new minimum: the build now reports three deprecations outside the clipboard (`NSBox.borderType` in `PlacementPanel`, `AVAudioEngine.connect(_:to:format:)` in `PlacementTone`, SwiftUI `onChange(of:perform:)` in `AgentMailPanel`) and one unneeded `nonisolated(unsafe)` in `ClaudeTelemetry`.

- **Clipboard: lock, close button, history limit, Markdown export, a database** (Alexander's task of 2026-12-01, checked against main on 2026-12-08).
  - **Lock.** The panel has a lock button at the top right (⌘L). Unlocked it closes after a copy and when it loses focus, as before. Locked it stays open in both cases, hands the keyboard back after a copy so that ⌘V lands in the app the copy is for, takes a click on a row without taking the keyboard, and reopens where it was left. Locked, the button is red with a closed lock; unlocked it is grey with an open one, so colour is not the only sign, and its accessibility value says the state. The lock is stored in `UserDefaults` (`clipboardPanelLocked`) and survives closes and restarts. It is a symbol toggle and not a second **Keep on top** checkbox like the one in **Message agents**, because that one changes the window level and this panel always floats.
  - **Fixed the same evening:** a panel that was locked, lost focus and was then unlocked stayed open for good, because only losing the keyboard closes an unlocked panel and it no longer had it (Alexander, 2026-12-09, on the installed `b92fb62`). Unlocking now takes the keyboard back, so the next click elsewhere closes the panel, and an unlocked panel takes the keyboard on any click in it. `clipboard-panel-selftest` walks that path: lock, focus elsewhere, unlock, focus elsewhere.
  - **Close.** The panel has the standard close button, like **Placement**. The close button, Escape, ⌘W and ⌃⇧V close it locked or unlocked; the lock only suppresses the two automatic closes.
  - **Limit.** **Keep 200 entries** (default), **Keep 500 entries** or **Keep no limit**, in the panel's footer. The limit is stored in the history's database and not in `UserDefaults`, so that every Vitals process that writes the history applies the same limit in the same transaction. It counts entries; the image caps (30 newest, 16 MB each) hold under every choice. Lowering the limit exports the entries it drops first.
  - **Export and clear.** **Export** (⌘E) writes `clipboard-export-<yyyyMMdd-HHmmss>/` with `clipboard.md` and `images/` to `~/Library/Application Support/Vitals/clipboard-exports/`, owner-only, off the main thread, and the panel shows the path with **Show in Finder**. One `##` section per entry, newest first, with its capture time; text in a fence longer than any backtick run inside it, byte for byte, labelled `json`, `toml`, `csharp`, `markdown` or `text` by a pure function that prefers `text` when unsure; an image as a relative link with its dimensions. **Clear history** exports first and deletes exactly what it exported under the store's lock, so a copy that arrives meanwhile is neither lost nor deleted; when the export fails, nothing is deleted and the panel says why. **Clear History Without Export…** in the ⋯ menu, with a second click, is the one way to leave no copy.
  - **Storage.** The history moved from `clipboard.json` to `clipboard.sqlite` (SQLite from the macOS SDK, no new dependency). The JSON store read and rewrote the whole file for every copy, which does not hold up without a limit (first table below). A copy is now one small transaction, the menu app keeps only counts in memory, and the panel reads a page of 200 entries when it opens and more as it is scrolled; closed, it holds no entries. Search runs in the store over the stored bytes: case-insensitive also for umlauts and other non-ASCII letters, with a run of whitespace matching any whitespace. A `clipboard.json` from an earlier version, with its images, is imported on the first start and then removed; an unreadable one is left in place. Removed and cleared entries are overwritten inside the database file (`secure_delete`), and the file gives freed pages back.
  - **Pasteboard access.** Vitals reads `NSPasteboard.accessBehavior` (macOS 15.4). When it is not **Always Allow**, the panel says what macOS does and offers **Open Settings**, and the **Clipboard** menu row names it with the place to change it (Privacy & Security › Paste from Other Apps). The wording is one function, `ClipboardAccess` in `VitalsCore`. The state is logged when it changes: `log show --predicate 'subsystem == "dev.ancplua.vitals" && category == "clipboard"'`.
  - **Mouse input.** The table no longer overrides `mouseDown(with:)` and `menu(for:)`. On macOS 27.2.1 the override made AppKit log "Gesture recognizer support has been disabled because NSTableView subclass … requires left mouse events to be sent through the responder chain" (seen in the log on 2026-12-09). A click is the table's action; a right-click or Control-click opens the table's `menu`, filled for `clickedRow`.
  - **For agents.** `defaults write dev.ancplua.vitals ClipboardStoreDirectory -string /absolute/folder` points the installed app at a test history, and the menu row and the panel say **test history**; `vitals clipboard-preview DIRECTORY` draws the panel's states with synthetic entries; `swift run selftest clipboard-fixture DIRECTORY [ENTRIES]` writes a synthetic history and `swift run -c release selftest clipboard-bench` measures one. `CLAUDE.md` now says how an interaction is proven (a real click on the installed app, not a selftest) and the checklist skill names the `Human:` line that goes with it.
  - **Checks.** `selftest` covers the limit, search, access wording, fence labels, Markdown text, the store (owner-only database, import of an earlier `clipboard.json`, removed text overwritten), 2,700 mixed changes per limit against the pure `ClipboardHistory`, and export (before clear, before a lower limit, nothing deleted on failure, a capture during an export). `clipboard-panel-selftest` covers removal and retry as before, plus lock, the explicit closes, paging, limit, export, clear and the access notice.

  Cost of the history by size, on the 10-core Apple M4 with macOS 27.2.1, release build, synthetic entries of about 780 bytes on average (one in twenty at 8 KB), medians. Before is the JSON store of `5c35957` with its cap lifted; after is `swift run -c release selftest clipboard-bench`.

  | Entries | Store before | One copy before | Read all before | Search before | Store after | One copy after | Open the panel after | Search after | Export after |
  | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
  | 200 | 0.17 MB | 2.6 ms | 1.4 ms | 5.1 ms | 0.24 MB | 0.6 ms | 0.3 ms | 0.6 ms | 3 ms |
  | 500 | 0.43 MB | 4.1 ms | 1.8 ms | 5.4 ms | 0.56 MB | 0.5 ms | 0.2 ms | 0.7 ms | 6 ms |
  | 10,000 | 8.54 MB | 64 ms | 30 ms | 97 ms | 10.76 MB | 0.7 ms | 0.3 ms | 11 ms | 92 ms |
  | 50,000 | 42.74 MB | 336 ms | 161 ms | 506 ms | 53.66 MB | 1.3 ms | 0.7 ms | 48 ms | 441 ms |

  Before, each copy also wrote the whole store again (42.74 MB at 50,000 entries) and the app kept every entry in memory. Search still reads every entry, so it grows with the history, at about 1 ms per 1,000 entries.

  The installed menu app at idle, observed read-only with the method of "Menu app idle measurements" below (61 samples at ten-second intervals, `PROC_PIDTASKINFO` and `proc_pid_rusage(RUSAGE_INFO_V0)`, memory as medians), on the same Mac on 2026-12-09. Both windows watched the running installation with Alexander's 200 entries and 30 images, not a fixture: the first process had been up for 6 h 44 min, the second for 100 seconds, and what else the Mac and its agents did in each window differs. They show no regression; they do not isolate the clipboard change.

  | Process and UTC start | Task CPU (s) | Mean CPU | Physical footprint (MiB) | RSS (MiB) | Package-idle wakeups | Interrupt wakeups |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | Installed `5c35957`, 18:22:00 | 7.993 | 1.332% | 65.110 | 52.031 | 218 | 1,580 |
  | Installed `b92fb62`, 19:18:24 | 2.991 | 0.499% | 49.314 | 79.359 | 60 | 1,504 |

  Not proven by real clicks (2026-12-09): Claude's computer use offers only regular apps for approval, and Vitals is an `LSUIElement` app. The tool pressed ⌃⇧V, and the panel of the installed app opened with every control readable through accessibility, but it left the panel out of its screenshots and refused clicks and keys on it. The clicks wait for Alexander on the task's checklist.

## 2026-12-08

- **Hosted agents link** pushes the Mac's two instruction files to the relay, `~/.claude/CLAUDE.md` and `~/.gemini/GEMINI.md`, as they are installed and nothing else from the Mac: in the snapshot at connect and as a `rules` frame when one of them changes (two `stat` calls on each relay heartbeat, every 15 s, and a read only after a change). The relay serves them to hosted chats through its tool `mac_rules`, a Claude chat the first and a Gemini chat the second, also while the Mac is offline, so a hosted chat has Alexander's working agreement without waking a Mac agent (decided 2026-12-08). A file that is missing, empty, not UTF-8 or over the relay's 16,000 bytes is not pushed; the **Hosted agents** submenu names it in red, the log (`hosted-agents`) too, and the relay keeps the last copy. The relay needs the build that knows the `rules` frame (agents-relay, 2026-12-08); an older one ignores the snapshot's rules and closes the link once on a `rules` frame. Covered in `hosted-agents-selftest`.

- **Agents** row copies, **Copy all**, and hover tooltips now format each session with explicit field headers (`Address & harness` or `Name & harness`, `Original address`, `Earlier name(s)`, `Model & effort`, `State & PID`, `Workspace`, `Conversation`/`Session`/`URL`, titles, `Context & burn`, `Cache stats`, and `Transcript paths`), separated by a blank line in **Copy all**, so pasted agent summaries stay unambiguous across Claude Code, `agy`, `gemini.app`, and hosted relay rows. Pure formatting lives in `AgentSessionCopy` in `VitalsCore`, covered in `selftest` and `menu-overflow-selftest`.

## 2026-12-07

- Eliminate idle energy drain and Python subprocess churn in the menu bar app:
  - **Hosted agents bridge observation:** `AgentMailObservation` now projects a narrow bridge signature (`mail` outbound/`cloud:*` rows, unsynced `notices`, and `cancellations`) instead of reacting to raw SQLite `PRAGMA data_version` changes from `agent-mail` waiter lease heartbeats. Previously, five idle `_await` waiters triggered ~3.4 Python subprocess spawns per second (`_notices-pop` and `_outbound-list`). `AgentMailClient.blocking` now runs at `.utility` QoS instead of `.userInitiated`, and `AgentMailLinkStore` caches decoded state by file revision (`dev`, `ino`, `size`, `mtime`).
  - **Stay awake IPC:** `AwakeAssertions.overrideLidSleep` skips redundant `kPMSetClamshellSleepState` kernel calls when the override is already armed and `AppleClamshellCausesSleep` is already `No`, while still self-healing if another app clears it. `PowerSampler` reuses the `IOPMrootDomain` service handle.
  - **Idle menu-bar, session-watcher and clipboard overhead:** `ClaudeMonitor` stops `SessionRegistryObserver` immediately when both the menu and message panel are closed, and `SessionRegistryObserver` watches project instruction files (`CLAUDE.md`, `AGENTS.md`) via per-file vnode descriptors instead of adding workspace directories such as `~/RiderProjects` to the recursive FSEventStream. Closed-menu refreshes run every 5 s (1 s tolerance) and omit per-process `proc_pid_rusage` footprint calls until the menu opens (switching immediately back to 2 s full-footprint sampling on open). `ClipboardMonitor` polls immediately on app switches (`didActivateApplicationNotification`) and relaxes its background timer from 500 ms to 2 s (500 ms tolerance).

## 2026-12-06

- **Agents** shows a context-window percentage (decimal 1M base, nearest whole percent) next to context tokens for both Claude Code and local Antigravity (`agy`) Gemini sessions: menu rows render `×N · 356k (36%) ctx` or `230k (23%) ctx` (`1.0M (100%) ctx` at 1,000,000), `vitals burn` and `vitals gemini` include the same share, idle Claude rows show `last context ... (%)` in `burn.long` / tooltips / accessibility, and Gemini rows expose `shortBurn` in accessibility. Shared formatting moved to `TokenFormat` in `VitalsCore`.

## 2026-12-05

- **`vitals agy-is-neon`** counts a `--hook-model` or `--cli-model` hint only for a conversation that exists on disk (transcript, `brain/<id>`, `presence/<id>.lock` or annotation file), like every other model source. Before, a Neon hint made any UUID, even a made-up one, a Neon conversation (review of the `agy-mail` landing). Covered in `hosted-agents-selftest`.

- **`vitals agy-is-neon`** accepts optional `--hook-model` and `--cli-model` hints and resolves model precedence as hook `modelName` > transcript > CLI `--model` > `settings.json`, ignoring empty or `auto` values. Covered in `hosted-agents-selftest`.

- **Hosted agents link** passes the relay's `request_id` of a hosted question to agent-mail as `send --request-id` (32 hex characters, otherwise the call is refused). The relay names the request before the Mac sees it, so a `queuedForMac` receipt and the answer's `in_reply_to` now carry the same ID (item E of the Agent-Post v2 list; agent-mail takes the flag since dotfiles `3992435`). Covered in `hosted-agents-selftest`.

- **Hosted agents link** mirrors only the inboxes that read mail now to the relay, in agent-mail's short form (`agent-mail list --json --snapshot --reachable`: address, harness, `state` working or waiting, folder and title), instead of every registration ever made. claude.ai's `mail_roster` carried 65 inboxes (26,375 bytes) that night, 9 of them reachable. One-shot `claude -p` and `agy -p` runs and ended sessions no longer appear there. Vitals' own panels still read the long form.

## 2026-12-04

- **Message agents:** in **Human instruction** mode the window now says that Vitals sends nothing from there and that **Peer mail** brings back the Send button (Alexander looked for it on 2026-12-05).

- **Message agents: All agents with two filters** (Alexander's request, 2026-12-04): Compose lists every agent-mail inbox except `@human` instead of only working ones. **All agents** sends one direct mail to each listed agent, so idle agents are reached too; a refused send (such as agent-mail's cold-cache refusal) is listed under "Not sent" and the rest still go out. **Ignore subagents** drops agy child conversations, and **Ignore agents without a response for 60 min or more** drops agents whose last Claude API request or agy transcript step is an hour old or more, plus agents with no visible activity that agent-mail does not report live; both start on. The rule is `AgentMailRecipients.select` in VitalsCore, covered in `agent-mail-panel-selftest`.

- **Hosted agents link v2, `agy-is-neon` and menu-only human checks** (`feat/agent-mail-v2`, implementing `docs/specs/agent-mail-v2-interfaces.md`): bumps link snapshot protocol to version 2; handles `hosted_roster`, `outbound_ack`, `notices` and `cancel_request` frames; drains `agent-mail` `_outbound-list` and `_notices-pop` on connect and SQLite `data_version` changes; forwards `key`, `via`, `thread`, `hop`, `queued`, `in_reply_to`, `released` and `wake_cold` flags; returns structured `refused` receipts (`status: "ok"`) on live cold-wake refusals without consuming the key; attaches `recacheTokens` on hosted `mail_reply` wakes of cold idle Claude sessions; emits structured error codes; projects held mail, dead letters and hop-6 stops into `"Agent mail: held"` and `"Agent mail: dead letters"` backed by an owner-only (`0600`) correlation map at `~/Library/Application Support/Vitals/agent-mail-links.json` where only interactive menu actions (`actor.human == true`) trigger Release, Drop, Continue or Dismiss; removes `VITALS_CHECKLIST_HUMAN=1` from `vitals checklist` so CLI writes always record `human: false`; and adds `vitals agy-is-neon <conversation-uuid>` (exit 0 for Neon, 1 for non-Neon or unknown, 2 for invalid arguments).

- **Agents** now tracks `.jsonl` transcript files for every running Claude Code and Antigravity (`agy`) agent and its subagents (including nested subagents and `agy` companion `transcript_full.jsonl` files from `conversation_summaries.db`), persisting per-terminal lineage in `~/Library/Application Support/Vitals/agent-transcripts.json` (keyed by process ID + start time, desktop `hostSessionId`, `sessionId`, and Claude `derived-from` continuation links such as `fork`, while skipping unrelated `subprocess` / `launch` invocations and writing to disk only when entities change). Links and `/rename` `custom-title` labels survive `/compact`, `/rename`, `/clear`, and `--resume` across restarts without dropping earlier `.jsonl` files from the same terminal; a sibling-project fallback resolves Claude transcripts when symlinks or `cd` shift the cwd slug. Rows show a compact `jsonl:` summary line with full paths in tooltips and clipboard copies, a new **Transcripts** submenu under **Agents** copies paths or reveals files in Finder, and `vitals transcripts [--json]` prints the same map in the terminal.

- **Progress checklists** now shows which agent (or person) created each checklist in the sidebar, checklist header and **Waiting for you** headers, resolving renamed or live agents through the local `agent-mail` roster (`createdBy` is persisted on new writes so it survives audit pruning, while older lists fall back to their creation audit entry). Open items also gain a remove (`x`) button and context-menu action that saves the item as a Markdown file in `~/Downloads/vitalschecklist/` first (using `O_CREAT | O_EXCL` directly without pre-checking the folder, creating the folder only on `ENOENT` without overwriting existing folders or files, and disambiguating collisions with `-2`, `-3`, ...) before removing it from the checklist, with a footer link to show the saved file in Finder.

- Fix `ChecklistPanel` opening blank after lazy content-view teardown (`NSWindow.contentView` starts as a default `NSView`, not `nil`; check the `NSHostingView` type in both `ChecklistPanel` and `AgentMailPanel`), and persist announced failed credential check signatures in `UserDefaults` so restarts or `verifiedAt` refreshes do not repeat the same banner notification.

- Cache the Claude OAuth credential inside `ClaudeTelemetryClient` until near expiry (reloading immediately on manual refresh or HTTP 401/403 with one retry if the token changed) instead of spawning `/usr/bin/security` every minute; release `SessionTranscriptScanner` and `GeminiSessionStore` caches 60 seconds after both the menu and message panel close while keeping the rendered summary row visible; and read appended Antigravity `transcript.jsonl` lines incrementally from the last parsed byte offset.

- Replace per-line `ISO8601DateFormatter` allocations in `GeminiSessionParser.parseTimestamp` (also reused by `ClaudeUsageParser`) with a zero-allocation ASCII RFC 3339 parser and cache parsed Antigravity transcripts, `.pbtxt` annotation titles and Chromium `Session_*` tabs by file revision `(dev, ino, size, mtime)`. Before, opening the menu with an active `agy` session spent ~1.5 s of CPU re-parsing timestamps in `transcript.jsonl` on FSEvents updates.

- Lower idle CPU, timer wakeups and memory footprint of the menu bar app. Periodic ticks reuse the cached purgeable disk offset for 30 seconds unless `statfs` free space shifts by at least 64 MiB (freshly read when opening the menu and by one-shot CLI calls). Process sampling uses a single `PROC_PIDTASKALLINFO` call per process, memoizes static host limits and snapshots the name cache once per scan. `PowerSampler.context()` calls `IOPSCopyPowerSourcesInfo()` once instead of twice. `AgentMailObservation` keeps one read-only SQLite connection open with prepared statements and a `PRAGMA data_version` fast path, rolls back every read immediately so WAL checkpoints stay unblocked, drops the permanent watch on `~/.local/state`, and uses roster-only reads with 250 ms coalescing for the hosted-agents link. `ProcessCPUHistory` mutates rings in place with `NaN`-marked `Double` slots to remove per-tick copy-on-write buffer churn, `ProcessCPUSmoother` reuses its scratch table, `Derive.snapshot` avoids intermediate copies, and `ClaudeMonitor` scans processes in one pass. The menu bar skips redraws when text and colors are unchanged, background `Task.sleep` loops declare wake tolerance, `nettop` runs off the Swift cooperative pool and terminates immediately when the menu closes, and closed `ChecklistPanel`, `AgentMailPanel` and `ClipboardPanel` views drop their SwiftUI hosting trees, loaded lists and cached thumbnails.

- **Agents** now detects Gemini Neon sessions across the two supported Google environments: local Antigravity CLI (`agy`) conversations via their active `presence/*.lock` flock, `annotations/*.pbtxt` title, `conversation_summaries.db` workspace metadata and `transcript.jsonl` model, turn state, recent call burn and implicit cache hit ratio (merged with matching `agent-mail` `agy` addresses even after the hourly lease expires); and open `https://gemini.google.com/app/<id>` tabs (`gemini.app`) read directly from running Chromium browsers' `Session_*` restore logs without Apple Events or Accessibility prompts. Live hosted `@cloud-neon-*` mailboxes show `gemini.app · cloud`. `vitals gemini` prints detected Gemini sessions in the terminal, and `vitals burn` includes local `agy` sessions.

- A hosted chat can no longer wake a Claude Code session whose prompt cache is cold without saying so. `mail_send` to one idle session whose cache has expired is refused: the sender reads how long the session has been idle, about how many tokens the wake would re-read at full price and which sessions are live, and picks one of those or queues the work. `wake_cold` sends anyway, for the one session the person named. Live sessions, idle sessions with a warm cache, broadcasts and other inboxes are unaffected. Before, the mail woke the session and the receipt said so afterwards. Mail between local agents through `agent-mail` is not gated yet.

## 2026-12-03

- A terminal session's row under **Agents** has an **Exit** button. The first click asks, the second puts the command that resumes the session (folder, session ID and name) on the clipboard and sends SIGINT. For a session whose terminal is gone it first discards the unread output that kept the process from seeing the signal. `vitals end-session PID` does the same from the command line.

- **Agents** rows say what each value under the name is: **auto title**, **your rename**, **original address** and **earlier name**. Before, a generated title and an address shared one unlabeled line, so a title could pass for the agent's name.

- A Claude Code session whose terminal is gone reads **terminal closed**, with its process ID, and no longer counts as **needs you** or **done**. Seen on 2026-12-03: Rider had closed two tabs, and both processes stayed alive for hours and days, blocked restoring terminal settings on a terminal nobody read.

- The turn state and context size at the right edge of an agent row are no longer cut off.

## 2026-12-01

- Checklist items can be copied: right-click an item in a checklist or under **Waiting for you** and choose **Copy** to put its text on the clipboard. A checklist's title and the texts under **Activity** can be selected and copied directly.

- Vitals works with Claude agents only. Questions no longer hands an idle voter's question to an outside adviser, so the **Retry adviser** button and `vitals poll-retry-advice` are gone and `poll-status` reports votes alone. **Human instruction** shows the chat route of each selected agent and sends nothing itself. Questions reads Claude Code transcripts.

## 2026-11-30

- Every Vitals banner is now Vitals' own notification: low disk space, red memory pressure, Claude limits and failed credential checks. A click on one opens the Vitals menu. Before, these banners belonged to Script Editor, which a click opened. `vitals watch` in a terminal keeps the old banner.

- **Stay awake** lets go when the battery is low. On battery at 10% charge or less, or as soon as macOS shows its low battery warning, Vitals holds nothing: a closed Mac sleeps at once, and the menu line reads **released** with the reason. Before, Always kept a closed Mac running until the battery was empty. On battery without an external display the built-in screen may also sleep while the Mac stays awake. `defaults write dev.ancplua.vitals awakeBatteryFloor -int 20` moves the floor and `0` turns it off. With the lid open, other apps that keep the Mac awake still do; the floor only ends what Vitals holds. `vitals awake` prints the charge and the floor.

- A click on **YOU 2** in the menu bar opens the items that wait for you; the readings left of it open the menu as before. The banner for a new item is now Vitals' own notification, so a click on it opens the same view. Before, the banner belonged to Script Editor, which a click opened. macOS asks once whether Vitals may send notifications.

- The menu bar shows **YOU 2** while two checklist items wait for you, and Vitals announces a new one with a banner and a sound. The bell at the bottom of the checklist window is the single choice: no notification, a banner without sound, or a banner with one of the system sounds (standard: Glass). The banner carries the sound, so Do Not Disturb or another Focus silences both. Items you assign to yourself stay quiet, and items added while Vitals was not running are announced when it starts.

- Hosted chats can assign an existing checklist item to you or back to agents: `checklist_update` takes `assign_human` and `assign_agents` with the item ID.

- **Progress checklists** separates what waits for you from the agents' work. **Waiting for you** at the top of the window collects your open items from every checklist, and the menu line shows their number. Inside a list they are grouped under **For you**. An agent marks such an item by starting its text with `Human:` or with `vitals checklist add --for-human`; right-click an item to assign it to yourself or hand it back. `vitals checklist waiting` lists these items, `assign` moves one, and every item carries `forHuman` in the JSON, also for hosted chats.

- Numbers change unit where the smaller unit would print as 1000 of itself: token counts show **1.0M** instead of 1000k and **10k** instead of 10.0k, network rates **1.0M** instead of 1000K, and memory **1.00G** instead of 1024M.

- The self-tests pin the unit of every number Vitals shows, with tables that name the mistake a wrong value would be: memory in binary units as Activity Monitor counts it, disk space and network rates in decimal units, Placement in Mbit/s with megabytes of 1 000 000 bytes, CPU as 100 per core, the prompt-cache countdown for both lifetimes, and token sums. `vitals numbers-selftest` runs the formatting tables.

- Hosted chats can send an **urgent** request to one address, which Vitals passes to `agent-mail --cloud NAME send --urgent`. The recipient answers before its next tool call or says why it cannot yet.

- **Hosted agents** checks its link with a ping after a network change, such as a hotspot switching paths, and reconnects only when no pong arrives within five seconds. Before, every change reconnected and resent all checklists.

- **Progress checklists…** opens in front of the application you are working in. Before, the window could open behind Terminal or Rider and only show once those were minimized.

- An open checklist window comes back after Vitals restarts for an update, with the same checklist selected and at the same place. Before, every update closed it without notice.

- The menu header shows **RELAY OFF**, **RELAY …**, **RELAY ON** or **RELAY SETUP** next to the Placement button. Click it to turn Hosted agents on or off without opening the submenu.

## 2026-11-29

- The Heizöl-Monitor rejection log can open while the status is loading. Each reason
  builds its title rows together when selected.

- **Hosted agents** is a submenu with **Turn on** or **Turn off** and **Copy relay passphrase**, which copies the relay login passphrase from the key registry. The copy skips clipboard history and other devices and clears after two minutes.

- Opening Vitals leaves the heating-oil service idle. The Heizöl-Monitor submenu fetches
  the counts when opened and loads listing titles only when the rejection log is opened.

- **Hosted agents** reconnects after the network goes silent, for example when a hotspot drops. Before, the menu could keep showing Connected while the relay reported the Mac offline, until Vitals restarted.

- An optional read-only Heizöl-Monitor submenu shows the local service, the latest
  successful search, today's alerts, reservations first observed today, and recent rejected listings.

- `vitals keys set NAME` stores a private file key and registers its location. Local agents can resolve the current path with `vitals keys path NAME`. The shared credential skill selects `anthropic-agents-token` for requested Anthropic API jobs.

- **Hosted agents** now has a menu switch that defaults to Off and shows whether the relay is connecting or connected. Turning it off closes the link and cancels pending cloud inbox waits. Hosted chats can use `mail_wait` to receive replies.

- Vitals can connect to an authenticated hosted agents relay. It mirrors checklist and mailbox roster changes, forwards remote edits to the local checklist store, and shows live cloud mailboxes in the session list.

- Agent rows lead with the session's messaging name, larger and in the turn's color. It is the Claude Code session name, which agent-mail now uses as the address. The original agent-mail address follows in small text after Claude's title, and the composer shows both. Polls keep addressing the original address, so a rename during a vote keeps its count.

## 2026-11-28

- Saved polls continue counting replies while the asker is idle, up to resolution of the original question. Questions shows idle askers and missing voters. The `poll-status` command reports their availability and the original question context for a handoff.

- Message agents can open Claude Code’s Remote Control session list for a human instruction. Peer mail and instructions each have their own draft.
- The Questions tab shows pending Claude Code option questions. It collects votes from the other working agents and lets the human discuss a question with everyone.
- Agent rows in the menu and composer share their address, question state and cache status. Vitals hides mail relay processes and observes session and mailbox changes while the relevant views are open.
- Long agent folder labels use `~` for the home folder and keep the harness and final folder visible when space is tight.
- Clipboard history can remove one text entry or image from the current search. Right-click the row or select it with the arrow keys and press ⌘⌫.
- The checklist window uses a resizable sidebar, native item rows and an Activity disclosure. Clipboard selection and the Placement panel follow the system appearance.
- Choosing Message agents brings the composer in front of the current app. Keep on top controls whether it stays there afterward.
- Message agents opens a native compose and inbox window. The human can send to selected working agents or broadcast, request replies, and keep the window on top.
- Claude session rows lead with their messaging address and show a distinct conversation title underneath. Overflow menus reveal the remaining MCP servers, tools and process group members.
- Automatic updates recheck published main after the build and tests. A newer push, an unavailable remote or a concurrent bundle replacement leaves the installed app and its open panels in place.

## 2026-11-27

- The LaunchAgent owns startup. Disk and memory alarms report the measured condition directly.
- The menu controller and CLI delegate to feature-specific components.
- Progress checklists accept edits from the menu and shell. Agents can watch for human edits, and each list retains its latest 128 changes.
- The Dotfiles row shows whether deployment, Brewfile dependencies and the checkout's upstream all match. Its submenu shows the individual results.
- The installer tests and signs the new app before restarting the LaunchAgent. A Mac managed by the dotfiles follows published main automatically and links both harnesses to the same skills.
- Opening installed Vitals starts its registered menu. Background checks respect Quit until an update is needed, and open-lid installs refresh the registered app signature.
- Claude session rows separate turn status from usage and cache details. Unchanged transcript tails are reused between scans.
- The Claude menu shows six sessions initially. A button beneath them reveals the title, turn status and details for every remaining session.
- Clipboard search reuses row data, and image processing and history writes run off the main thread.
- The blue antenna circle at the upper right of the menu opens Placement. The panel shows current and best upload rates alongside ping and grade.
- Credential checks retain their original evidence timestamps and handle outdated or damaged local test cache entries.

### Menu app idle measurements

The overhaul landed in `1c2622e` and was first measured at `bf5e24c`. The messaging release `270b551` added agent messaging and menu overflow. The final measured release `fca20b4` brings the composer forward when it opens. Their runtime build inputs match `7524bd2` and `69bcabf`, respectively. Each window covered 600 awake seconds on the same 10-core Apple M4 with 16 GiB of RAM and macOS 27.2.1. All windows began November 27, 2026 UTC. The final fixture started at 23:59:39 that day and ended at 00:09:39 UTC on November 28.

The observer took 61 samples at ten-second intervals using Darwin's `PROC_PIDTASKINFO` and `proc_pid_rusage(RUSAGE_INFO_V0)`. Mean CPU is the change in user and system task time, converted with the Mach timebase and divided by elapsed time, with 100% equal to one core. Memory figures are medians. The wakeup columns give separate per-process counter increases.

| Process and UTC start | Task CPU (s) | Mean CPU | Physical footprint (MiB) | RSS (MiB) | Package-idle wakeups | Interrupt wakeups |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Historical fixture `024f23d`, 21:52:13 | 10.561 | 1.760% | 13.282 | 78.125 | 359 | 1,719 |
| Earlier overhaul fixture `bf5e24c`, 22:40:06 | 7.467 | 1.244% | 14.063 | 71.406 | 407 | 1,721 |
| Earlier overhaul minus historical fixture | -3.094 (-29.3%) | -0.516 points | +0.781 (+5.9%) | -6.719 (-8.6%) | +48 (+13.4%) | +2 (+0.12%) |
| Messaging release fixture `270b551`, 23:16:23 | 10.196 | 1.699% | 14.032 | 50.703 | 277 | 1,696 |
| Messaging release minus historical fixture | -0.365 (-3.45%) | -0.061 points | +0.750 (+5.65%) | -27.422 (-35.1%) | -82 (-22.8%) | -23 (-1.34%) |
| Final release fixture `fca20b4`, 23:59:39 | 8.377 | 1.396% | 13.532 | 64.750 | 174 | 1,736 |
| Final release minus historical fixture | -2.184 (-20.68%) | -0.364 points | +0.250 (+1.88%) | -13.375 (-17.12%) | -185 (-51.53%) | +17 (+0.99%) |
| Separate installed app `bf5e24c`, 22:53:54 | 12.729 | 2.121% | 61.673 | 48.828 | 202 | 3,133 |
| Separate installed app `270b551` after relaunch, 23:42:24 | 19.778 | 3.296% | 59.204 | 89.844 | 2,733 | 12,530 |

All four fixtures ran the release menu app after a 65-second warm-up. Each kept its status item hidden and its menu closed, sampled real system processes, polled an unchanged private pasteboard, and read the same synthetic session with a 209,408-byte transcript of 512 records. Each completed ten telemetry polls using fixed local service replies. The three post-overhaul fixtures used byte-identical copies of their signed installed executables.

Average whole-machine CPU utilization was 10.9% for the historical fixture, 14.0% for the earlier overhaul, 16.1% for the messaging release and 25.4% for the final release. Median process counts in the same order were 534, 592, 588 and 568.

The two standalone observations used read-only monitoring of the running installations. Each kept the same process and signed executable throughout. The `bf5e24c` checklist panel stayed open on its selected list. The relaunched `270b551` app had been running for 14 minutes 49 seconds and was in the background at entry. Both boundary checks found one other window present, Placement and the checklist closed, and upload inactive. The earlier and later standalone windows averaged 44.9% and 18.9% whole-machine CPU utilization, with median process counts of 570 and 623.

[Earlier changes](https://github.com/ANcpLua/vitals/blob/024f23d/CHANGELOG.md) · [Commit history](https://github.com/ANcpLua/vitals/commits/main/)
