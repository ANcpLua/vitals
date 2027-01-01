---
name: vitals-checklist
description: >-
  Use when starting, resuming, updating or finishing multi-step work tracked on
  a shared Vitals checklist on this Mac: vitals checklist create, list, show,
  add, ask, board, draft, check, edit, remove, assign, waiting, changes, watch,
  finish or reopen,
  setting VITALS_CHECKLIST_ACTOR, recording background jobs or subagents, adding
  or handling Human: lines under I have time, reading [vitals] wakeup lines, or
  reacting to Hand back notes from Alexander or a web chat. For finding or
  storing API keys and credentials use vitals-keys; for direct session-to-session
  messages use agent-messaging.
---

# Vitals checklists

Use one Vitals list as the task plan for a piece of multi-step work. Commands print JSON:
a write returns a short receipt with `revision` and, for an item, its `itemID`. Read shapes:
`list` returns a top-level JSON array of summaries (`id`, `title`, `workspace`, `revision`,
`finishedAt`, counts); `show` returns a checklist object whose `items[]` carry `id`, `text`,
`done` (not `completed`) and `forHuman`; `waiting` returns an array of open human items (with
`waitingBy`); `changes` and `watch` return `{revision, historyPruned, events[]}` (not
`changes`). Run `vitals checklist --help` for the full command and option list.

## Start or resume a list

1. Run `vitals checklist list` (open checklists by default since 2026-12-20; pass `--all`
   to include finished lists, `--workspace PATH` to filter to one workspace, or both). It
   prints the 20 lists changed last, and `show` about 30,000 bytes with the open items first
   (since 2026-12-27). A line on stderr says what is left out; `--unlimited` prints all, for an
   orchestrator that needs it.
2. Resume a matching title and workspace with `vitals checklist show "$list_id"`. `show`
   omits the `audit` log by default; pass `--audit` when you need recent activity (last
   128 events) or what an item said before it was reworded: each item's `wordings`
   (`number`, `text`, `date`, `actor`, since 2026-12-26) outlast those 128 events. The
   list is empty until the item is reworded and then holds its first wording and its
   newest 31, the current text last. `date` and `actor` are left out on a wording where
   nobody knows them, and an item from before 2026-12-26 has no `wordings` until it is
   reworded.
3. For new work, create a list with a short outcome as its title. The default workspace
   is the current directory; pass `--workspace PATH` when the work belongs elsewhere.

```sh
export VITALS_CHECKLIST_ACTOR='<your-agent-mail-address>' # your session's agent-mail address (without @)
vitals checklist create "Ship the release"
```

Set `VITALS_CHECKLIST_ACTOR` (or `--actor`) to this session's `agent-mail` address (or
alias) so Vitals can route reactive human-click events back to you. Omitting it defaults
to `cli`, and arbitrary labels that do not resolve in `agent-mail` receive no reactive
wakeups.

## Add, update, and finish items

Add a short line for each outcome Alexander can verify, and give collaborators the same
list ID and the item IDs they own:

```sh
vitals checklist add "$list_id" "Run the release build"
vitals checklist check "$list_id" "$item_id"
```

- **Editing vs. removing:** correct a wrong line with `edit` or `remove` instead of
  ticking it or writing a second copy. Use `remove` only for lines that should never have
  stood there (such as a duplicate or a hook's false record); tick completed work instead
  of removing it.
- **Agent-mail lists:** on `Agent mail: held` and `Agent mail: dead letters`, local
  agents can neither edit nor remove items. Held mail and hop-limit lines wait for
  Alexander's click in the app; a dead letter can also be ticked or removed from a web
  chat.
- **Background work:** work that runs on without your context (a subagent, background
  command, scheduled task, or workflow) gets an agent line when it starts stating what
  runs, where its result lands (branch, pull request, commit, or file), and how to tell
  it finished. In Claude Code only the starting session gets notifications, and
  compaction or handover can lose that state (the sessions that built `why` deleted their
  handoff file on 2026-11-27, and a cloud scheduled task kept running daily until
  disabled on 2026-12-09). Check the line off once the result is in.
- **Finishing:** check each outcome as it is achieved. When all items are complete and
  steering is accounted for, run `vitals checklist finish "$list_id"`; use
  `vitals checklist reopen "$list_id"` if that work resumes.

## Human lines and I have time

Add a `Human:` line only for steps `~/.claude/CLAUDE.md` leaves to Alexander ("What stays
Alexander's" and "Websites and apps"):

- Money, or public posts outside `github.com/ANcpLua`.
- A device prompt or pasted secret (Touch ID, passkey, 2FA code, macOS privacy prompt,
  client secret).
- A product goal or taste fork.
- Repository-requested interaction sign-off: where a repo's `CLAUDE.md` asks for it, a
  changed interaction ends with one `Human:` line listing the clicks for Alexander to
  try, and their tick is the acceptance (Vitals: "Verify and ship", since 2026-12-09).

Any agent may add a `Human:` line directly, workers included; with a `Report to:` line,
also mail the line to each report target. Choices an agent can make on its own (release
day, implementation detail, routine cleanup) stay under your Vollmacht and go on agent
lines with the reading noted. Vitals gathers every `Human:` line under **I have
time**, adds it to the number of its colour in Alexander's menu bar (**For you**, since 2027-01-01), and announces each
new one with a banner, which rings for red alone, so keep records, results, notes, and agent decisions on agent lines.

```sh
vitals checklist add "$list_id" "Human: confirm the passkey prompt in Chrome for the GitHub App"
vitals checklist assign "$list_id" "$item_id" human
```

Alexander reads a short form of the line and not your text (since 2026-12-27). A line helps
them when no agent can settle it, and when they see at a glance what to do:

```sh
vitals checklist add "$list_id" "Human: Say which garden gets the shed. 1. Open both drawings. 2. Tell me the one you like." \
  --why "The wood is ordered for one of them" --minutes 5 --light red --blocks "$waiting_item"
```

- **Words.** They see `--short`, or else the first sentence, then steps written as
  `1. ... 2. ...` one at a time. Commit, pull request and `Rule:` go to the end or into
  brackets, where they are left out. `**Name**` in a step is bold. The receipt's `words` is what they read; when it has
  `hints`, reword the line with `edit`. `vitals checklist title ID SHORT` does it for a list.
- **Colour.** Green is the standard. Yellow says **Ready**: everything is prepared and only
  Alexander is missing. Red means that named work stands still: `--blocks` takes at least one open item ID from any list, and red falls back to
  yellow once they are done. Red rings on the Mac. Anybody may correct a colour with
  `vitals checklist ask "$list_id" "$item_id" --light yellow`, also on a line of another agent.
- **While you reword or split a line**, run `vitals checklist draft "$list_id" "$item_id" "splitting it"`
  first. It is grey for them then, keeps the last text and does not count. Your `edit` ends
  it, so does `ready`, and it ends by itself after 10 minutes.
- `vitals checklist board` prints what they see, in their order.
- `assign` with `human` or `agents` moves an existing item. Each item's `forHuman` shows
  whose it is, and `vitals checklist waiting` lists open items waiting on Alexander (with
  `waitingBy`), but no dead letters, which stand only on the list **Agent mail: dead
  letters** (since 2027-01-01).
- Agents may also check a `Human:` line (for example, once Alexander confirms in chat that
  it is done). Its text is reworded by the agent that wrote it, because Alexander may be in
  the middle of it. The CLI takes an edit from any agent, except while another one's `draft`
  holds, so it won't stop you: write to the author (`addedBy` in `show --audit`) instead.
  Setting the colour, and the case below, are open to everybody.
- **"I have time now and need your help with this item":** Alexander pressed **Do it with
  me** on a `Human:` line (since 2026-12-26). Stop what can wait and lead them through it
  in your own chat: what it is about in plain words, then one step at a time. Tick
  the line yourself once they say in their own words that it is done, and don't ask them
  to. Mostly they do a part of it: `add` that part as a line and `check` it, then `edit`
  the `Human:` line down to what is left. An edit sends no new banner.
- **Ticks and Hand back:** accept a tick on a `Human:` line (from the app or a web chat)
  as completed work, and an untick as back in scope. Assigning a `Human:` line back to
  `agents` hands it to you; since 2026-12-10 **Hand back** on the line does
  that and adds Alexander's reason to the list as an agent item,
  `Handed back "<start of the line>": <reason>` — read it as what failed for them,
  reproduce it on their path, and answer on the list.
- **Removed lines:** a line Alexander removed in the window is closed and needs no
  reason: they take off what should not stay on a list, a proposal that drifted included.
  Go on without that step, and neither ask why nor add the line again; where the work
  can't go on without it, say so once in your report. Since 2026-12-26 such a removal
  moves the line with every wording it kept to Alexander's folder
  (`~/Downloads/vitalschecklist`, one subfolder per line), which is theirs to read. Its
  events in `changes` and the `[vitals]` line then carry no text
  (`[vitals] <list8> rev <N>: You removed <item8>`), so tell the line by its `itemID`.
  Your own `remove` and a web chat's keep the text in the activity, as before.
- If `historyPruned` is true, reconcile against the full current list and take its
  revision as the new cursor.

## Web-chat edits and reactive `[vitals]` wakeups

Web chats edit the same lists via the relay's `checklist_update` (since 2026-12-21 with
`edit` and `remove` too). Writes from claude.ai or Gemini Web count as Alexander's own
(`actor.human` is `true`, `actor.name` is `cloud-<chat>`, and `actor.via` is `claude.ai`
or `gemini-web`). Alexander's click in the app has `human: true` and no `via`; any other
hosted write or CLI write has `human: false`.

As of 2026-12-09 Alexander edits only `Human:` lines in the menu, while since 2026-12-21
a web chat can change any line on their behalf. Since 2026-12-20 every change Alexander
makes (except `created` and edits on the two agent-mail lists) is also told to the
session whose actor name added the line (falling back to the list creator), since
2026-12-26 a hosted chat included, with one line per change:

`[vitals] <list8> rev <N>: You <action> <item8> ("<excerpt>")`

`<item8>` is omitted when the whole list is finished or reopened, `("<excerpt>")` is
omitted for events of a line Alexander removed in the window (Removed lines, above), and
`cloud-<chat> (<platform>)` replaces `You` for web-chat edits. With a resolvable actor
name you do not need a watch loop. What the line does depends on the chat: one in a turn reads it at its next step, an
idle one with a waiter is woken, and one that nothing wakes (`(parked)` in `agent-mail
list`: an idle `agy:` session without a waiter, a session of Claude.app unless
agent-mail's switch gives it one) sees it on its next turn. A hosted chat gets it through
the relay with the list's whole ID: a Claude Code cloud session whose ID agent-mail knows
is woken, a web chat reads it at its next turn, and there the line is a hint that
`checklist_changes` proves. Events for names agent-mail can't reach are dropped without
retry. Vitals shows under the clicked line which of these it was. So a chat that no click
wakes does not write the five-minute line of Vitals' `CLAUDE.md` itself: it hands it to a
session that is woken. Use `vitals checklist changes "$list_id" "$revision" --human` for a
point-in-time check, or `vitals checklist watch` with the same arguments in scripts or
without a resolvable actor name.

**Verification limits:** a `[vitals]` line is a hint, not proof — a local process can
emit one via agent-mail's bridge command (2026-12-21). Before a hard-to-undo step, read
`vitals checklist changes "$list_id" "$revision" --human` (using one revision below the
line's revision) and inspect `actor.human` and `actor.via`. Keep three limits in mind:

- A Claude Code cloud session shares the claude.ai sign-in and writes without asking
  Alexander, and the relay cannot tell the two apart.
- Gemini promises to ask while the action stands on **Always ask**, and on **Allow** only
  for what it considers sensitive (support.google.com/gemini/answer/18766567, read
  2026-12-22); Vitals cannot read that setting.
- Any local process running as Alexander's macOS user could also edit the list file
  directly (2026-12-21).
