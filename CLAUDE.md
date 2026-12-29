# Working on Vitals

Vitals is a native macOS menu-bar app and CLI. For product behavior, start with the
[README](README.md). This checkout is public, so use synthetic fixtures and keep personal
registry entries, clipboard contents, transcripts and checklist data on the Mac.

| Task | Start here |
| --- | --- |
| Name a button, window or term, choose its look or where a file goes | [Architecture and catalog](docs/architecture.yml), the only source for names: change it there first, or `scripts/test_catalog.py` stops the build |
| Start or resume multi-step work | [Progress checklist skill](skills/vitals-checklist/SKILL.md) |
| Find or register a credential | [Credential registry skill](skills/vitals-keys/SKILL.md) |
| Install on a new Mac, restore a registry or configure provider checks | [Setup and recovery](docs/agent-setup.md) |
| Change shell tools, agent settings, skill discovery or machine deployment | `~/.local/share/chezmoi/home/.chezmoitemplates/mac.md` in the dotfiles source, which renders `~/.claude/CLAUDE.md` and `~/.gemini/GEMINI.md` |

## The core is sealed

Vitals may cost 5 % of one CPU core and 500 MB, for all of it, whatever anybody builds into it
([Definition of Done](docs/definition-of-done.md)). `core/` holds that limit and is sealed: a changed
byte there stops the build with "THE VITALS CORE IS SEALED". Do not edit `core/`, and do not write a new
seal. Undo the change with `git restore --source=origin/main --staged --worktree -- core/`. A new feature
is an adapter, a folder with two small files: [adapters/README.md](adapters/README.md).

## Code

[Package.swift](Package.swift) defines the modules and dependencies. Keep decisions in
`VitalsCore` so they can be tested with sample data. `VitalsKernel` owns macOS readers
and persistence. Claude session/transcript and MCP behavior have their own modules.
The app target wires these into the AppKit menu, panels and CLI. Start at
[MenuBar.swift](Sources/vitals/MenuBar.swift) for menu composition or
[main.swift](Sources/vitals/main.swift) for command routing.

The menu is a launcher: a grid of buttons, the Claude block and Quit, with no text rows and
no submenus. One sentence stands in the header of **Agents** since 2026-12-29, the one Alexander holds most
important: plain text that nothing opens ([README](README.md#the-most-important-sentence)). `vitals sentence` reads
it, and an agent replaces it only on Alexander's word. A feature is a slice: one launcher entry (`LauncherSlice` with icon, caption,
state and open action), one window, and its own files. `MenuBarController` only composes the
`slices` list, so adding, removing or replacing a feature is that feature's files and one
line there. [PlacementPanel.swift](Sources/vitals/PlacementPanel.swift) is the model: a
button that opens a window, and nothing that runs while the window is closed. What a button
reports is decided in `VitalsCore` (`LauncherStatus`) and tested with sample data; a feature
whose content is a list of rows shows it in a `MenuListPanel` behind a `WindowSlot`, which
holds the window only while it is open. `vitals launcher-preview DIRECTORY` draws the
launcher and both window kinds, and **I have time** and one checklist,
whose window is always light, and **Message agents** with its mail in dark and light, from invented states.

Keep changes to registry fields or provider checks aligned with the
[schema](schema/keys.schema.json), [example](examples/keys.example.json) and setup guide.
External credential workflows check out Vitals at a pinned commit. Preserve published
history so those checkouts keep working.

## Verify and ship

Vitals needs macOS 27.0 (since 2026-12-09), so the code uses its API without availability
checks. The [public CI workflow](.github/workflows/ci.yml) runs `./pack.sh check` on
GitHub's `xcode-27` runner (macOS 27 on arm64) for each pushed revision. The automatic update on the
Mac waits until CI has passed the published commit and repeats none of its tests; the seal and the signature are still checked. For a runtime or installer
change that is not pushed yet, `./pack.sh check` and `./install.sh` run the checks on the Mac, except those that
the [Definition of Done](docs/definition-of-done.md#checks) leaves to CI. The checks that open windows are among them,
because two of them take the keyboard, one for 4.1 seconds on 2026-12-29. When a change to a window cannot wait
for CI, tell Alexander first and set `VITALS_WINDOW_CHECKS=yes`. Exercise the changed surface through the
installed app. For docs-only changes, verify the paths, commands and examples against source.

A selftest proves logic; only a real click or key proves an interaction. A changed click, key, menu choice or control counts as proven once it was done on the app installed by `./install.sh`, on the visible element, by computer use or by hand, with a screenshot before and after, and reached with VoiceOver where the element is new. `performClick`, a direct method call, an injected `NSEvent` or a CI run does not prove it: on 2026-11-30 the **YOU n** click passed `checklist-menu-selftest` on a synthetic button and had never opened anything on the Mac. A harness without computer use hands this step to a Claude Code session on the Mac through agent-mail with a `Report to:` line. End the change with one `Human:` line on its checklist that lists the clicks to try; Alexander accepts by ticking it. If they hand it back, the click failed for them: reproduce it on their path first, then fix it.

Build a feature for an agent first (since 2026-12-26). An agent can operate it and check its result, through the CLI or through accessibility, and has used it on Alexander's path before Alexander is asked to try it. That morning Alexander found the menu cut off at the screen's edge and **YOU n** folded out of the menu bar on the built-in display, where no agent had looked. What an agent cannot check is named as open in the handover, and that feature is not built further until an agent can check it.

Less code is less to maintain. Build what somebody needs now, and guard against a rare case once it has happened (since 2026-12-26).

Before an agent takes the screen for that proof, it adds one line to its checklist and goes on
with other work: `Human: Wir brauchen 5 min Full Control zum E2E-Testen: <window or button>`. The
tick means that the five minutes begin: Alexander is ready and then tells all agents that computer
use has the screen (since 2026-12-26). So have the build installed and the clicks written down
before you add the line, stay within the five minutes, and note on the checklist when the screen
is free again. The tick goes to the chat that wrote the line, and the checklist window says under
the line whether that chat acts on it now. A chat that no tick wakes, which `agent-mail list` shows
as `(parked)` and which a web chat always is, loses those minutes: on 2026-12-26 a session of
Claude.app saw its tick 12.5 minutes late. Such a chat hands the line to a session that is woken
and lets that one write it.

The tick itself wakes a terminal session that waits for mail. It woke neither a cloud chat nor a
Claude.app session on 2026-12-26: the session on the Mac saw the tick 12.5 minutes later, with its
next turn. A cloud chat that takes the screen therefore names its session to agent-mail first (the
`Session:` line of the skill `mac-agents`); the note Alexander sends to all agents after the tick
then woke it within half a minute. Look again once a tick reaches such chats by itself.

Since 2026-12-09 Claude's computer use can do that proof on Vitals (done on the installed
`bd4ad2b`, and on the launcher of `46fd194` on 2026-12-10). The tool offers an app for approval
only when its `Info.plist` has no `LSUIElement`, so the bundle leaves the key out and the code
takes the accessory policy (`AccessoryApplication`; `pack.sh check` refuses the key). Ask for
`Vitals` with `request_access`. What the proofs ran into:

- The menu-bar items and the menu take the full-screen tools, whose clicks arrive as mouse events.
  The tool refuses a click in the menu bar while Claude's own window, the desktop or an app that
  is not approved is in front, and `open_application` did not bring Vitals forward while it had no
  window. Bring another approved app with a window to the front first: a test app's panel, or a
  Finder window (2026-12-26). With Vitals itself in front after `open_application`, one click on
  the readings opened nothing that day, and the click meant for a button landed on the desktop,
  so look at the menu before you click in it. The tool refuses drags in the menu bar, so only
  Alexander can move a menu-bar item.
- When a batch starts, that front app becomes active again and the open Vitals menu closes. Open
  the menu and press its button within one batch; the window that opens then takes clicks, and
  keys after a click in it. Keys were refused while the menu was open. After a click in the menu
  that does not close it, the menu was still open in the next batch, whose first click on the
  readings then closed it. With a Finder window in front the menu also stayed open from one batch
  to the next, where a click on its button opened the window (2026-12-26).
- With the menu open, the buttons' roles, names and states can be read through the accessibility
  API from a shell (`AXExtrasMenuBar` of the app, identifiers `launcher.<id>`). Only the buttons of the
  page that is shown are there: `launcher.page` turns the page and leaves the menu open.
- The background `app_*` tools need an open window and press through accessibility (`AXPress`):
  that shows a control is reachable, not that a click works.
- Full-screen screenshots hide every app that is not approved and leave it hidden, so show those
  apps again when you are done, and do not take the screen while Alexander is working at the Mac.
  The tool refuses Finder's **Show All** (2026-12-26), so tell Alexander which apps stayed hidden.
- A full-screen screenshot shows whatever else is on screen. On 2026-12-26 two of them showed a
  Finder window with the names of private files and the **Progress checklists** window that stood
  open. With other windows on screen, look at the menu bar with `zoom` on its strip. A picture
  of the open menu is a full-screen one and shows those windows too, so give Finder a window on a
  folder made for the proof before it (not tried yet) and say in the report what else the picture
  showed. The menu bar's items change place, and on the built-in display macOS folds some behind
  an arrow, so take an item's place from a zoom made just before the click. `app_list_windows` gives a window's title and place without a picture; it holds the
  app's windows until `app_release`, and another session's proof waited for that release.
- A window that returns after a restart can lie behind the app in front, and so can one that was
  opened earlier. **Progress checklists** returns behind it. **Message agents** does too, unless
  text was begun in it, it had the keyboard and no key went down anywhere on the Mac for 30
  seconds: then it comes to the front with the keyboard in its text. The window says what it did in
  the log, when it opens and when it returns, and again 2 and 8 seconds later, without any text:
  `log show --last 5m --predicate 'subsystem == "dev.ancplua.vitals" AND category == "message-window"'`.
  A window of the selftest writes nothing there (since 2026-12-27); before, the gate that runs ahead
  of an install left lines of its own, so compare a line's process number with `pgrep -x vitals`.
  On 2026-12-27 at 19:50 the installed app, by its process number, wrote there after a restart that
  the window was key and the text had the keyboard; a letter typed then was not tried. At 22:25 another
  session opened the window by its button and by ⌃⇧M and typed a letter without a click, which stood
  in the text. The log has the two openings: `first responder SwiftUIOutlineListView` at the opening,
  which names a list's type and not which list, and `PlatformTextView` with `focus in text true` 2
  seconds later. On 2026-12-26 at 07:22 a click and seven typed characters meant
  for **Message agents** went to a Finder window that covered it. The first character was a space,
  which opens Quick Look there, the letters moved Finder's selection, and a private document of
  Alexander's very likely opened as a preview. Before a proof types, it clicks the window's title
  bar and types one letter, and the date of `~/Library/Application Support/Vitals/last-key` has to
  move, so note that date first; the file is missing before the first key. It is empty: Vitals
  sets its date when a key reaches one of its windows, every two seconds at most, so leave two
  seconds after an earlier key in Vitals. No test text begins with a space.
  Close each window the proof opened right after its step; one that was open before stays open.
- The windows behind **API keys**, **Clipboard**, **Transcripts**, **Messages** and
  **Checklists** show Alexander's own data. Claude Code's auto mode refused the click that opens **API keys** on
  2026-12-10 and, minutes after letting it through once, the one that opens **Transcripts**. Where
  it lets a click through, the window's title read through accessibility is the proof, with no
  screenshot while the window is open; a refused click goes to Alexander on the `Human:` line.
  **Clipboard** is proven on a test history and **Mail queue** on a test queue (both below). A tick
  in the checklist window is recorded as Alexander's. So is a removal with **x** there, which moves the item to
  `~/Downloads/vitalschecklist` and takes its text out of the list's activity (since 2026-12-26), so press it on a
  line of a list made for the proof. Screenshots of the menu show the agents' names and stay out of the repository.
- A feature window opens with no row in keyboard focus. Click its title bar, then Tab reaches the
  first row and Shift-Tab the last. The clipboard panel closes when Vitals stops being active, so
  what a proof does in it belongs in the batch that opened it.
- Alexander's Mac runs with **Keyboard navigation** off, the macOS default and the runner's too,
  and with **Increase contrast** and **Reduce transparency** on (read 2026-12-25). With Keyboard
  navigation off, Tab skips every SwiftUI `Button`: in **Mail queue** it went from the list to
  the mail's text and back. A control that Tab must reach is an AppKit view that says
  `canBecomeKeyView` (`MailQueueKeyButton`, the rows of `MenuListPanel`), and its check walks the
  window's key views. With Increase contrast on, `.quaternary` on a selected row was opaque white
  on the Mac and 20 % white on the runner, so a ground under white text is a colour of its own.
  A look that the runner's pictures show is not yet the look on the Mac.
- **Messages** takes the keyboard while another app stays in front. The tool
  then refuses keys ("Vitals" holds keyboard focus while "Finder" is frontmost). Call
  `open_application` for Vitals and send the keys in the next batch. On 2026-12-26 they were
  refused again two batches later in one run and went through for three batches in another, so
  call it again when a key is refused. Alexander's own keys need no such step. Bring the window
  forward with a click on its title bar before that call: at 04:27 that day, with a Finder window
  lying over **Mail queue**, the batch after `open_application` sent Tab and Space to Finder,
  where Space opened Quick Look.
- The approval for the apps does not last the night. Between two proofs on 2026-12-26 (01:10 and
  04:22) it was gone, `list_granted_applications` was empty, and only Alexander can approve a new
  request. Look at the list before you tell anybody when the screen time begins.
- A background `app_type` in `replace` mode writes over the whole field. On 2026-12-26 it wrote
  over a draft Alexander was typing in **Messages**, so write nothing into a window they are using.
- A macOS prompt on screen is Alexander's to answer, and the tool refuses clicks on it. **Send** as
  **Me** in **Messages** ends at such a prompt for Touch ID or the login password ("Vitals is
  trying to send ... as you"). Left unanswered, the window says **Not sent: you didn't confirm
  it.** and no mail leaves (2026-12-26).
- The tool's `hold_key` holds a key without repeating it: Down, held for 1.5 seconds, moved the
  **Mail queue** list by one row (2026-12-26). What a held key does is Alexander's to try.

For the clipboard panel, prove and show interactions on a test history, because the real one can
hold secrets: `defaults write dev.ancplua.vitals ClipboardStoreDirectory -string /absolute/folder`
and a restart point the installed app at a history in that folder, and the menu row and the panel
say **test history** until `defaults delete dev.ancplua.vitals ClipboardStoreDirectory` and
another restart. `swift run selftest clipboard-fixture /absolute/folder 300` fills such a folder.

For the mail in **Messages**, do the same on a test queue, because the real one is the agents' mail:
`swift run selftest mail-queue-fixture /absolute/folder` writes an invented store in agent-mail's
layout, whose two Claude sessions carry numbers (a count after the folder adds so many unread notes,
for a list longer than its window), and `defaults write dev.ancplua.vitals MailQueueStoreDirectory -string /absolute/folder`
with a restart points the installed app at it. The **Messages** button's state and the window's title say
**test queue** until `defaults delete dev.ancplua.vitals MailQueueStoreDirectory` and another restart.
**For you** shows one invented question meanwhile (since 2026-12-27); the agents to write to stay the real ones.
`vitals mail-queue --unlimited` prints what the window lists, in its order and without mail text, so a proof can
compare the window with it. On an installed build up to `02eac07` call it by the bundle's path
(`~/Applications/Vitals.app/Contents/MacOS/vitals`): through `~/.local/bin/vitals` it read the real
queue while the window showed the test queue.
On a test queue **Remove** runs the deployed `agent-mail` against that folder (`AGENT_MAIL_STATE`),
so the removal there is agent-mail's own; mail to a web chat is refused, because no relay holds it.
The test queue has an archive of five invented mails behind **Show the archive**. The real archive is
mail that no agent reads (agent-mail lists it only for Vitals and Alexander's own terminal), so a proof
opens the archive on the test queue alone.
Each restart closes the Vitals windows Alexander has open, so switch while the screen is yours;
**Progress checklists** and **Message agents** come back, the latter with the text begun in it,
and in front with the keyboard if it had it, text stood in it and no key went down anywhere for 30
seconds. Before
it swaps a running app, `./install.sh` waits until no key has gone to a window of Vitals for 30
seconds, five minutes at most, so an install right after a proof that typed there sits for up to
30 seconds (since 2026-12-26, `vitals typing-pause`). In
the real queue computer use cannot pick one mail without opening others: a row is named by sender,
recipient and place, a search by title in the background tools found no row, and only the rows on
screen are in the tree (2026-12-26). A test there is two clicks for Alexander on the `Human:` line.

Selftests are executables so Command Line Tools suffice. Use `./pack.sh DIRECTORY`
when you need to keep a signed app for inspection. DIRECTORY is a temporary one or one whose
name ends in `.noindex`: Spotlight lists any other copy as a second **Vitals.app** next to the
installed one, so `pack.sh` refuses it (measured on macOS 27.2, 2026-12-10).
Run session, placement or clipboard previews (`vitals clipboard-preview DIRECTORY`) into a
temporary directory. Session previews include local data in `live.png`; the clipboard
preview draws synthetic entries.

Use `vitals burn` for repeated transcript checks. Each `vitals claude` invocation
spends a usage-endpoint request that the menu and Claude Code also need.

Use the [installation procedure](docs/agent-setup.md#install-on-a-new-mac) to restart
with the lid closed and retain the sleep assertion. Record user-visible changes by date
in [CHANGELOG.md](CHANGELOG.md) so the deployed behavior can be traced to its release.
Use short commit subjects and plain text without emoji or em dashes for consistent release
copy. Stage your files by name in a shared checkout, push to `main`, and check the CI
result for that commit.
