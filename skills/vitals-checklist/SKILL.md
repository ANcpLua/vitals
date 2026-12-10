---
name: vitals-checklist
description: Start or resume a shared Vitals checklist for multi-step work. Keep its progress current; Alexander reads it in the menu and acts on its Human lines.
---

Use one Vitals list for the piece of work. Run `vitals checklist list`, then use
`vitals checklist show "$list_id"` to resume the matching title and workspace.
If this is new work, create a list with a short outcome as its title. The
default workspace is the current directory. Use `--workspace PATH` when the
work belongs elsewhere.

```sh
export VITALS_CHECKLIST_ACTOR='release-agent'
vitals checklist create "Ship the release"
```

Choose a descriptive actor for this session and keep using it on writes. Commands
return JSON. Take the list `id` and initial `revision` from the result. Add a short
line for each outcome Alexander can verify. Give collaborators the same list ID
and the item IDs they own. Use this list as the task plan throughout the session.

```sh
vitals checklist add "$list_id" "Run the release build"
vitals checklist check "$list_id" "$item_id"
```

Agents write the list. As of 2026-12-09 Alexander reads it in the menu and edits only
`Human:` lines, ticking one when its step is done, and an agent may check or edit a
`Human:` line as well, for instance after Alexander says in the chat that it is done. The
steering to read is therefore a tick on a `Human:` line your work waits for. While such a
line is open, read `vitals checklist changes "$list_id" "$revision" --human` before the step
that needs it, or start `vitals checklist watch "$list_id" "$revision" --human` alongside a
long-running step: the watch sleeps until there is a change to read and exits after
delivering it. Keep the revision you last read as your cursor. With no open `Human:` line
there is nothing to watch for, so end a pending watch then and when leaving the task.

Add a `Human:` line only for what "What stays Alexander's" in `~/.claude/CLAUDE.md`
reserves: money, messages or public posts outside `github.com/ANcpLua` in Alexander's own
voice, `~/Desktop`, a device prompt or pasted secret (Touch ID, passkey, 2FA code, macOS
privacy prompt, client secret), or a product goal or taste fork. One more case comes from
the repository whose app Alexander operates: where its `CLAUDE.md` asks for it, a changed
interaction ends with one `Human:` line that lists the clicks for Alexander to try, tagged
`Rule: CLAUDE.md:<line>` with the line of that rule, and their tick is the acceptance (Vitals:
"Verify and ship", since 2026-12-09). Any choice the agent can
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
for Alexander. A change by Alexander that assigns a `Human:` line to `agents` hands it to you.
Since 2026-12-10 **Hand back** in **Waiting for you** does that and adds their reason to the
same list as an item for agents, `Handed back "<start of the line>": <reason>`: read it as what
failed for them, reproduce it on their path, and answer on the list.

Accept a tick on a `Human:` line as completed work, and an untick as that step back in
scope. If `historyPruned` is true, reconcile with the full current list and take its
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
