---
type: spec
status: superseded
date: "2026-11-30"
---

# Waiting for you

**Taken out on 2026-12-26.** Alexander no longer needed one place for all items that wait for them. The view and
**YOU n** in the menu bar are gone. `Human:` lines, `vitals checklist waiting`, the banner and **Hand back** stay, and the
banner opens the item's own list. What follows describes the state before.

**Built, and in use since 2026-11-30** (`74d6c14`, `bbc89ef`). Three things came after this spec: the
count is a menu bar button of its own (`330ebf2`, 2026-12-09), **Hand back** returns an item to the
agents with a reason (`6c97e95`, 2026-12-10), and under each item stands when it was added, by whom and
when it last changed (2026-12-23). File names and line numbers below are those of 2026-11-30.

## Goal

Keep today's behaviour. This spec records how Vitals handles checklist items that wait for
Alexander as of 2026-11-30, and Alexander set no goal beyond it (Q1, Alexander, 2026-11-30, relayed by the
chat `cloud-opus-docreq-r8k3`).

Requested by Alexander on 2026-11-30, relayed by the hosted chat `cloud-opus-docreq-r8k3`: describe
what Vitals does today with evidence from the repository, and leave goals and next steps open. The
request also serves as the live test of one checklist item: a document request from a claude.ai
chat reaches a freshly started Claude Code session and comes back with an artifact link.

## Out of scope

- Agent sessions that wait for input (`waitingFor` in `Sources/VitalsClaude/ClaudeSessions.swift`).
  That is a session status in the Claude section of the menu, not a checklist item.
- Questions and polls (**Questions** in the menu), which answer an agent's question in its own chat.
- Alexander's mailbox (**Message agents…**). Mail to `@human` does not create checklist items.
- Anything Vitals does not do today. Changes wait for the goals (Q1).

## Today

Read at commit `087ba01` on 2026-11-30. CLI results were measured the same day with the installed
`vitals` against a scratch store (`VITALS_CHECKLIST_DIR`), so no real checklist was touched.

- **Data.** Each checklist item carries `forHuman` (`Sources/VitalsCore/Checklist.swift:19-20`). An
  item waits for Alexander while `forHuman` is true and the item is not done
  (`Checklist.swift:145-146`). A list saved before the field existed derives it from the item text
  when read (`Checklist.swift:48-49`).
- **Text convention.** Without an explicit flag, the text decides (`Checklist.swift:154-160`). It
  matches `Human:`, `Human (…):` and `Human, …:` with the colon at most 40 characters after the
  comma, the same with `Mensch`, case-insensitive (`Checklist.swift:22-37`). Measured:
  `Human: choose the release day`, `Human (optional): read the notes` and
  `Mensch, morgen: unterschreiben` wait for Alexander; `Humane review of the copy` and
  `Human, after the build and the release notes are done: sign` (comma form longer than 40
  characters) do not.
- **CLI.** `vitals checklist add ID TEXT --for-human` sets the flag regardless of the text.
  `vitals checklist assign ID ITEM human|agents` moves an existing item, and `vitals checklist
  waiting` lists every open item of that kind across lists (`Sources/vitals/ChecklistCommand.swift:11-13`,
  `:26-27`, `:60-69`). `vitals checklist list` reports `waitingForHuman` per list
  (`Checklist.swift:87`, `:98`). Assigning an item to the side it is already on records nothing; the
  revision stayed at 9 when measured (`Checklist.swift:169`). Each real assignment is recorded as
  `assigned to human` or `assigned to agents` in the list's activity (`Checklist.swift:171`).
- **Hosted chats.** Through the relay, `checklist_update` takes `add`, `check`, `uncheck`,
  `assign_human` and `assign_agents` (`Sources/vitals/HostedAgentsProtocol.swift:46-50`). A hosted
  `add` has no flag, so the text convention decides, and the chat writes as a non-human actor named
  `cloud-<chat>` (`HostedAgentsProtocol.swift:110-121`). Since 2026-12-21 it also takes `edit` and
  `remove`, and a chat on claude.ai or Gemini Web writes as a human actor with its platform in
  `via` (`README.md`, "Hosted agents").
- **Window.** The checklist window shows a **Waiting for you** entry at the top of its sidebar
  while items wait, with their count as badge (`Sources/vitals/ChecklistPanel.swift:426-431`). Its
  view groups the open items by list under the heading "N open items in M checklists"
  (`ChecklistPanel.swift:698-706`). An item ticked there stays visible until the selection changes
  (`ChecklistPanel.swift:312-317`). Inside a list Alexander's items are grouped under **For you**
  and the rest under **For agents** (`ChecklistPanel.swift:622-628`). Right-click offers
  **Assign to me** or **Hand to agents** (`ChecklistPanel.swift:664-665`).
- **Menu bar and menu.** While items wait, the menu bar title ends in `YOU N`
  (`Sources/vitals/DashboardView.swift:10-12`) and the menu entry reads
  `Progress checklists… · N for you`. A click on the count opens the **Waiting for you** view; a
  click anywhere else opens the menu (`Sources/vitals/MenuBar.swift:64-75`).
- **Banner.** On every change to the checklist folder Vitals compares the open items with the ones
  it already knew and announces those an agent put in front of Alexander: added, assigned to
  Alexander or unchecked by a non-human actor, and since 2026-12-21 also by a web chat. What
  Alexander did themselves in the window stays quiet
  (`Checklist.swift:236-259`, `MenuBar.swift:146-158`). The known set is saved in user defaults under
  `ChecklistWaitingKnown`, so items added while Vitals was not running are announced at its next
  start (`MenuBar.swift:27-28`, `:149`). One item gives the title "Waiting for you" and the text
  "item · list" (since 2026-12-21 "item · who put it there · list", where the activity still tells); several give "N new items wait for you" (`Checklist.swift:261-265`). The bell in
  the checklist window chooses no notification, a silent banner, or a banner with a system sound,
  `Glass` by default (`Sources/vitals/WaitingAlert.swift:6-35`).
- **Finishing.** `finish` refuses while any item is open, including items that wait for Alexander
  (`Checklist.swift:183-186`). Measured: "Check the remaining items before finishing this
  checklist.", exit status 1.

## Behaviour

Agents mark a step that needs Alexander by starting its text with `Human:`, or with `--for-human`.
Alexander sees the count in the menu bar, gets one banner per new item, and works through the items
in **Waiting for you** without opening each list. A tick there is saved in the item's own list.

```sh
$ vitals checklist add "$list" "Human: choose the release day"
$ vitals checklist waiting
[{"item":"42a1ba0c-edf8-4f9d-aaee-c983e1c736af","list":"2ce893ae-967b-45e0-8123-7e3697c10745","text":"Human: choose the release day","title":"Ship the release","workspace":"/tmp/release"}]
```

The output above is from a synthetic list measured on 2026-11-30; the IDs differ on every run.

Agents use the CLI or, from claude.ai or Gemini Web, the relay's `checklist_update`. They can add items, assign
them to Alexander and back, and check or uncheck them. A list with an item still waiting for
Alexander cannot be finished. Alexander's own edits from the window, and since 2026-12-21 those of a
web chat, are recorded with a human actor, so an agent reads them with `vitals checklist changes ID REVISION --human`.

## Acceptance criteria

Each criterion states current behaviour. None asks for a change.

### A1

When an agent adds `Human: choose the release day` to one list and `Sign the form` with
`--for-human` to another, then both appear in `vitals checklist waiting`, the window's **Waiting for
you** view collects exactly these two items, the menu bar shows `YOU 2` and the menu entry
`Progress checklists… · 2 for you`.

**Proof:** `vitals checklist-menu-selftest` prints `PASS  checklist selection follows new lists,
preserves drafts, collects the person's items and returns after a restart` (passed 2026-11-30;
`ChecklistPanel.forYouSelftest`, `Sources/vitals/ChecklistPanel.swift:110-140`).

### A2

When an item's text starts with `Humane`, or uses the comma form with the colon more than 40
characters after the comma, then the item stays with the agents. The `Human` and `Mensch` forms
listed under Today wait for Alexander, and an explicit `--for-human` or its absence overrides the
text.

**Proof:** `.build/debug/selftest` (after `swift build --product selftest`) prints `ok    checklist
text: Human and Mensch forms wait for the person, Humane and a long comma form do not` (passed
2026-11-30; `runChecklistTextChecks` in `Sources/selftest/ChecklistChecks.swift`). Its table pins
each form, the 40-character limit on both sides, and `add` with and without the flag. It failed as
expected when one expectation was reversed on purpose.

### A3

When an agent, or since 2026-12-21 a web chat, adds, assigns or unchecks an item for Alexander, then
Vitals shows one banner for it. When Alexander does the same in the window, or the item was already waiting, there is no banner. Items added while
Vitals was not running are announced once it starts.

**Proof:** `.build/debug/selftest` (after `swift build --product selftest`) prints `ok    checklist
watch: announces what an agent puts in front of the person, once, also after a restart` (passed
2026-11-30; `Sources/selftest/ChecklistChecks.swift`).

### A4

When an item is assigned to the side it already belongs to, then the list's revision and activity
stay unchanged. When `assign` gets a target other than `human` or `agents`, the command fails with
"Assign an item to human or agents."

**Proof:** scratch-store run of 2026-11-30: the revision stayed at 9 after a repeated
`assign … human`, and `assign … sometimes` printed the error above.

### A5

When a hosted chat calls `checklist_update` with `assign_human` and then `assign_agents`, then the
item's `forHuman` follows, and the activity records `assigned to human`.

**Proof:** `vitals hosted-agents-selftest` (`Sources/vitals/HostedAgentsChecks.swift:81-91`). Not run
for this spec; `./pack.sh check` runs it on CI for every pushed revision.

### A6

When any item of a list waits for Alexander, then `vitals checklist finish` fails with "Check the
remaining items before finishing this checklist." and exit status 1.

**Proof:** scratch-store run of 2026-11-30.

### A7

When `YOU N` shows in the menu bar and Alexander clicks the count, then the **Waiting for you**
view opens; a click on the readings left of it opens the menu.

**Proof:** manual, by decision (Q3): Alexander's next click on the count of the installed app
shows it, and a broken click shows itself there.

## Open questions

None open. All four were answered on 2026-11-30 by Alexander, relayed by the chat
`cloud-opus-docreq-r8k3`; they stay here so their IDs keep their meaning.

- **Q1** What should **Waiting for you** achieve beyond today's behaviour? Answered: nothing
  beyond it. The spec records today's behaviour and served as the test that a claude.ai chat can
  reach a local session and get an artifact back.
- **Q2** Should this spec move to `agreed` as a record of today's behaviour, with A1 to A7 as its
  criteria, or wait until goals exist? Answered: `agreed` now, with A1 to A7.
- **Q3** Should a self-test pin the text convention (A2) and the click on the count (A7)? Answered:
  a self-test for A2, which now exists and is A2's proof; A7 stays manual.
- **Q4** Should an item that waits for Alexander block `finish` differently from an agent's open
  item? Answered: no. `finish` keeps blocking every open item alike (A6); `vitals checklist
  waiting` and the window already show what waits for Alexander.
