# Add something to Vitals

There is one way, for everybody and for every feature: a folder with two small files. You cannot
change what is inside Vitals, and you do not have to think about speed. Vitals does that part.

```text
adapters/disk/run      a program in any language: reads a line, prints a line
adapters/disk/every    how often it would like to be asked, in seconds
```

```sh
#!/bin/sh
while read -r _; do
    df -k / | awk 'NR == 2 { printf "{\"text\": \"%d %% of the disk is used\"}\n", $5 }'
done
```

Try it: `adapters/check.py adapters/disk` says whether Vitals can show the answer and what it costs.
That is all. `./install.sh` puts it into the app, where it gets a button in the menu and a window behind
it, without a line of Swift. `vitals adapters` prints what each adapter says at the moment.

A program that starts slowly is better written in C: `run.c` in place of `run`, and the build compiles it
([agents](agents/run.c) is one). Python needed more than a second for its first start on macOS.

## The answer

One line of JSON. Only `text` is required.

| Field | Meaning |
| --- | --- |
| `text` | the state in words, also what VoiceOver reads |
| `state` | `fine`, `look`, `broken` or `off`: the mark on the button |
| `badge` | a short count on the button |
| `rows` | what the window lists: objects with `text` and, if you like, `detail` |

Two more files name the button: `title`, and `icon` with the name of an SF Symbol. A file `watch`
holds paths, one per line. When one of them changes, Vitals asks at once instead of waiting for
`every`. Prefer that to a short `every`.

## What Vitals does with it

- Between two questions your program stands still. It cannot work in secret, so do not start threads
  or timers: collect and answer when you are asked.
- All adapters together get 0.4 % of one CPU core and 100 MB, each an equal part of it, and what one does
  not need goes to the others. If yours is expensive, it is asked less often. Nobody else notices, and
  Vitals never gets slower. [greedy](../examples/adapters/greedy/run)
  shows it: it burns 0.3 s per answer, wants to be asked every second and is asked about every 75.
- An answer may take 5 seconds and use 1 second of CPU time. A program that suddenly needs much more than
  last time is ended and asked again with more room, so keep nothing in memory that you cannot lose. After
  three failures in a row the adapter is asked once a minute until it answers again.
- It may start other programs, at most 32 at a time. More than that and it is ended.
- `waiting-for-you`, `disk-memory` and `agents` have a share of their own, so the alarms and the agent
  list are on time beside any other adapter. Which names those are is part of the core.

## The agent list

The adapter [agents](agents/run.c) lists who works on this Mac, from agent-mail's database and Claude Code's
session files. `adapters/check.py` refuses a row that breaks this:

| Row | Fields |
| --- | --- |
| a main agent on the mail list | `"kind": "main"`, `"address": "@name"`, and `"role"`: `orchestrator` or `worker`, once agent-mail calls it `localOrchestrator-N` or `localWorker-N`, or it is `@orchestrator`. A chief (`local-N`), the chat Alexander talks to, has none |
| a main agent without an address | `"kind": "main"`, `"pid"`: the window shows only the button that wakes it, or no button if it is protected |
| every main agent | `"names"`: whatever else it is called, such as its chat title, its first name and its aliases, `null` for one that could not be read. For `vc_touch_of` only: the window shows the address and no other name |
| a subagent | `"kind": "subagent"`, `"parent": "@name"`, never an address or a role of its own |

An answer whose list could not be read says `"readable": false` and has no rows. What a row looks like
and what happens to an agent that does not sign in is decided in the core (`vc_row_of`,
`vc_sign_in_step`), and tested there. A change to the mail list is out within three seconds as long as one
answer costs no more than 5 ms, so keep the program running and the database open.

The rule for whatever has a button or sends something (`vc_touch_of`, `vc_may_touch`): nothing is ever done to
`@cordinator`, under any of its names, not even by a click. To a Neon session (agy) only what Alexander does:
a click for that one session, or a message to all agents. "Close N" leaves it out. No row of an adapter changes
that. The core only decides. It has no button itself, so whoever builds one asks it first.

## "THE VITALS CORE IS SEALED"

You changed a file in `core/`. Undo it with
`git restore --source=origin/main --staged --worktree -- core/`, move new files out of there, and write an adapter. The Vitals on
the Mac keeps running the whole time. Why it is so: [definition-of-done.md](../docs/definition-of-done.md).
