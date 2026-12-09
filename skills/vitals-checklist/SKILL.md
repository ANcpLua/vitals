---
name: vitals-checklist
description: Start or resume a shared Vitals checklist for multi-step work. Keep its progress current and act on edits Alexander makes in the menu while the work is running.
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

Keep a cursor at the last revision whose edits by Alexander you have considered. Before
starting the next item and before finishing, read
`vitals checklist changes "$list_id" "$revision" --human`. During a long-running
step, start `vitals checklist watch "$list_id" "$revision" --human` alongside it.
The watch sleeps until there is steering to read and exits after delivering it.
Rearm it from the returned revision after acting on the changes. End a pending
watch when leaving the task.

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
for Alexander. In a change made only by Alexander, `assigned to agents` hands you that item and
`assigned to human` means Alexander took it over.

Accept Alexander's check as completed work. An uncheck brings the item back into
scope. A new line is an instruction for the agents on this list. Reread
`show` and coordinate that work before continuing. If `historyPruned` is
true, reconcile with the full current list and take its revision as the new
cursor. Advancing the cursor from an unrelated write can skip an edit by Alexander.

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
