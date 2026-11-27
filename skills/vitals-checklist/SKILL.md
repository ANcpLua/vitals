---
name: vitals-checklist
description: Start or resume a shared Vitals checklist for multi-step work. Keep its progress current and act on edits the user makes in the menu while the work is running.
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
line for each outcome the user can verify. Give collaborators the same list ID
and the item IDs they own. Use this list as the task plan throughout the session.

```sh
vitals checklist add "$list_id" "Run the release build"
vitals checklist check "$list_id" "$item_id"
```

Keep a cursor at the last revision whose human edits you have considered. Before
starting the next item and before finishing, read
`vitals checklist changes "$list_id" "$revision" --human`. During a long-running
step, start `vitals checklist watch "$list_id" "$revision" --human` alongside it.
The watch sleeps until there is steering to read and exits after delivering it.
Rearm it from the returned revision after acting on the changes. End a pending
watch when leaving the task.

Accept a human check as completed work. An uncheck brings the item back into
scope. A new line is an instruction for the agents on this list. Reread
`show` and coordinate that work before continuing. If `historyPruned` is
true, reconcile with the full current list and take its revision as the new
cursor. Advancing the cursor from an unrelated write can skip a human edit.

Check each outcome as it is achieved. With all items complete and steering
accounted for, run `vitals checklist finish "$list_id"`. Use
`vitals checklist reopen "$list_id"` when that finished piece of work resumes.
