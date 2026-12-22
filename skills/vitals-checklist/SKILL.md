---
name: vitals-checklist
description: Start or resume a shared Vitals checklist for multi-step work. Keep its progress current; Alexander reads it in the menu and acts on its Human lines.
---

Use one Vitals list for the piece of work. Run `vitals checklist list` (open checklists by
default since 2026-12-20; pass `--all` to include finished lists, `--workspace PATH` to
filter to one workspace, or both), then use `vitals checklist show "$list_id"` to resume the matching
title and workspace. `show` omits the `audit` log by default; pass `--audit` when you need
recent activity (last 128 events). If this is new work, create a list with a short outcome as its title. The
default workspace is the current directory. Use `--workspace PATH` when the work belongs
elsewhere.

```sh
export VITALS_CHECKLIST_ACTOR='<your-agent-mail-address>' # your session's agent-mail address (without @)
vitals checklist create "Ship the release"
```

Set `VITALS_CHECKLIST_ACTOR` (or `--actor`) to this session's `agent-mail` address (or alias)
so Vitals can route reactive human-click events back to you; omitting it defaults to `cli` and
arbitrary labels that do not resolve in `agent-mail` receive no reactive wakeups. Commands print
JSON: a write prints a short receipt with the `revision` and, for an item, its `itemID`;
`vitals checklist --help` lists every command and option.

Add a short line for each outcome Alexander can verify. Give collaborators the same list ID
and the item IDs they own. Use this list as the task plan throughout the session.

```sh
vitals checklist add "$list_id" "Run the release build"
vitals checklist check "$list_id" "$item_id"
```

Correct a wrong line with `edit` or `remove` instead of ticking it or writing it a second time.
`remove` is for a line that should never have stood there, such as a duplicate or a hook's false
record; work that was done is ticked, not removed. On the two lists Vitals keeps for agent mail
(`Agent mail: held`, `Agent mail: dead letters`) local agents can do neither: held mail and
hop-limit lines there wait for Alexander's click in the app; a dead letter can also be ticked or
removed from a web chat.

Web chats change the same lists through the relay's `checklist_update`, since 2026-12-21 with
`edit` and `remove` as well. A write from claude.ai or Gemini Web counts as Alexander's own,
because the chat asks them first (limits below): `actor.human` is true, `actor.name` is
`cloud-<chat>` and `actor.via` names the platform (`claude.ai` or `gemini-web`). Alexander's
click in the app has `human: true` and no `via`. A hosted write without one of these two
platforms has `human: false`, as every CLI write does.

Agents write the list. As of 2026-12-09 Alexander reads it in the menu and edits only
`Human:` lines, ticking one when its step is done, and an agent may check or edit a
`Human:` line as well, for instance after Alexander says in the chat that it is done. The
steering to read is therefore a tick on a `Human:` line your work waits for, and since 2026-12-21
also what a web chat changes for Alexander on any line. Since 2026-12-20 every change Alexander
makes, in the app or through a web chat, except `created` and changes on the two agent-mail lists,
also wakes the local session whose actor name added the line (or, failing that, created the list)
with one `[vitals]` line per change: `[vitals] <list8> rev <N>: You <action> <item8> ("<excerpt>")`,
without `<item8>` when the whole list is finished or reopened, and with `cloud-<chat> (<platform>)`
in place of `You` for a web chat. With a resolvable actor name there is therefore nothing to
watch; an idle `agy:` session without a waiter sees the line at its next turn, and an event for a
name that doesn't resolve to exactly one reachable `claude:` or `agy:` session is dropped without
a retry. Use
`vitals checklist changes "$list_id" "$revision" --human` for a check at one point in time, and
`vitals checklist watch` with the same arguments in scripts or without such a name.

A `[vitals]` line is a hint, not proof: a process outside a chat can write one with agent-mail's
bridge command (2026-12-21). Before a step that is hard to undo, read the list itself with
`vitals checklist changes "$list_id" "$revision" --human`, where `$revision` is one below the
revision the line names, and check the event's `actor.human` and `actor.via`. `via` has
limits of its own. A Claude Code cloud session shares the claude.ai sign-in and writes without
asking Alexander, and the relay can't tell the two apart. Gemini promises the question while the
action stands on **Always ask**, and on **Allow** only for what it considers sensitive
(support.google.com/gemini/answer/18766567, read 2026-12-22), and Vitals can't see that setting.
A process on this Mac runs as Alexander's user and could also edit the list file itself (2026-12-21).

Add a `Human:` line for what `~/.claude/CLAUDE.md` leaves to Alexander ("What stays
Alexander's" and "Websites and apps"): money, public posts outside `github.com/ANcpLua`, a
device prompt or pasted secret (Touch ID, passkey, 2FA code, macOS privacy prompt, client
secret), or a product goal or taste fork. One more case comes from
the repository whose app Alexander operates: where its `CLAUDE.md` asks for it, a changed
interaction ends with one `Human:` line that lists the clicks for Alexander to try, and
their tick is the acceptance (Vitals: "Verify and ship", since 2026-12-09). Any agent may add
a `Human:` line directly, workers included; with a `Report to:` line, it also mails the line to each
report target. Any choice the agent can
make on its own (such as picking a release day, an implementation detail or a routine
cleanup) is made under your Vollmacht and recorded as an agent line with the reading
noted. Vitals collects `Human:` lines from every list under **Waiting for you**, so add
records, results, notes and agent decisions as agent lines; otherwise Alexander's block
fills with things they do not need to decide.

```sh
vitals checklist add "$list_id" "Human: confirm the passkey prompt in Chrome for the GitHub App"
vitals checklist assign "$list_id" "$item_id" human
```

Vitals announces each new item of this kind to Alexander with a banner and a sound and
counts the open ones in the menu bar, so add one only when Alexander really has to act.
`assign` with `human` or `agents` moves an existing item. Each item's `forHuman`
shows whose it is, and `vitals checklist waiting` lists every open item that waits
for Alexander, with `waitingBy` for who put it there. A change by Alexander that assigns a `Human:` line to `agents` hands it to you.
Since 2026-12-10 **Hand back** in **Waiting for you** does that and adds their reason to the
same list as an item for agents, `Handed back "<start of the line>": <reason>`: read it as what
failed for them, reproduce it on their path, and answer on the list.

Accept a tick on a `Human:` line, Alexander's click or a web chat's, as completed work, and an
untick as that step back in scope. If `historyPruned` is true, reconcile with the full current list and take its
revision as the new cursor.

Work that runs on without your context, such as a subagent, a background command, a scheduled
task or a workflow, gets an agent line when it starts: what runs, where its result lands (a
branch, pull request, commit or file) and how to tell it finished. In Claude Code only the
session that started it receives its notifications, and a compaction or a handover can lose that
knowledge: the sessions that built `why` deleted their handoff file by design on 2026-11-27, and
a cloud scheduled task kept its daily run after its work was done until it was disabled on
2026-12-09. Check the line off when the result is in.

Check each outcome as it is achieved. With all items complete and steering
accounted for, run `vitals checklist finish "$list_id"`. Use
`vitals checklist reopen "$list_id"` when that finished piece of work resumes.
