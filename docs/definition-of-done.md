# Definition of Done

Set by Alexander on 2026-12-24. It holds for every change to Vitals, whoever makes it.

| | Limit | Goal |
| --- | --- | --- |
| CPU, all of Vitals with everything it starts, mean over ten minutes | 5 % of one core | under 1 % |
| Memory, all of Vitals with everything it starts | 500 MB | under 100 MB |

- The core cannot be changed from inside. A change to it does not build, says so at once and names the
  other way. The installed Vitals keeps running.
- Vitals is extended with adapters only ([adapters/README.md](../adapters/README.md)). An adapter cannot make
  Vitals slower. It is the same way for a beginner and an expert.
- A click on the menu bar and the alarms are on time, also while something else is held back.
- A change to the mail list is on screen within three seconds, with no button to refresh.
- UI and UX stay as they are, except for details, until their own step.

## How it is held

| Part | What it does |
| --- | --- |
| [core/rule](../core/rule/include/vitals_core.h) | decides, in pure functions: no clock, no file, no process |
| [core/guard](../core/guard/main.c) | a process that belongs to root adds up what Vitals costs, pauses helpers that exceed it, tells the menu bar to slow down and ends it in an emergency |
| [core/host](../core/host/main.c) | asks the adapters, one at a time, and stops them in between |
| [core/rule/seal.cpp](../core/rule/seal.cpp) | makes the compiler refuse a changed core |

CPU time is a purse that fills at a fixed rate up to a fixed size, and running empties it. There are three, so
none can empty another's:

| Purse | Rate | Size |
| --- | --- | --- |
| adapter host with its adapters | 0.8 % | 2.4 s |
| windows and tools | 0.6 % | 3.0 s |
| menu bar process | 1.6 % | 5.2 s |

Together that is at most 10.6 s + 3 % of 600 s = 28.6 s in any ten minutes, of the 30 s that 5 % are. What one
group does not need flows on to the next, from the adapters to the windows to the menu bar, and an empty menu bar
also gets what the windows hold above half their purse. The rest is for what one look overlooks, and the guard looks again before all cores together could use up what is left of the 30 s. In
`core/test/check.c` the worst ten minutes come to 4.88 % as long as the menu bar keeps to its purse.

The sizes are there for use. On 2026-12-28 some seconds of scrolling and a menu that opened cost 6.9 s within a
minute, at 2.1 % over ten minutes. With the 4 s that the menu bar had until then, the guard would have paused it.

1. Below half a purse Vitals is told to slow itself down and to show it (`/var/run/vitals-guard.state`).
2. **The menu bar is never paused (since 2026-12-29).** It has the menu and every window. That night the guard held it
   while it had the keyboard, and Alexander could not type in any app. When its purse is empty it is told to slow
   down, and it goes on. What the guard pauses are the helpers without a window that it starts, the most expensive first.
   In an emergency, when all of Vitals has used 60 s in ten minutes (10 %), the menu bar is ended with everything it
   started. launchd starts it again, and it is ended again until the ten minutes hold less, so Vitals can be away for up
   to ten minutes. A program that has ended gives the keyboard back. So 5 % stays the limit that Vitals has to
   keep, busy use can pass it for some minutes, and a program that runs wild comes to 13 % at most.
3. A window that spends all it gets for two minutes is ended with everything it started. So is one that works on
   although it is held, because somebody lets it go on. What a menu bar leaves behind when it ends is measured and
   held as before, until it ends too. No window is ended for what helpers of the menu bar have used.
4. Above 500 MB the largest process beside the menu bar is ended with everything below it. If the menu bar holds
   that much itself, it is started again.
5. A program that has ended is counted with what it used, also when nobody waits for it. One that has lost its
   parent, as with `work &` in a script or `cat <(work)` in bash, is counted for as long as it lives. When such a
   one ends, the guard looks 50 times a second for two seconds, because nobody knows what it used at last. When they
   turn out to be cheap it waits ten seconds before it does so again. Whatever
   leaves its ended programs behind without waiting for them is ended when there are more than 100 of them, an
   adapter at 64.
6. Windows and tools have at most 48 processes together, one adapter 32. What comes on top is ended. Commands of
   Vitals that go on after their shell has ended, as `vitals checklist watch` does, count among the 48, and at most
   24 of them stay.
7. The guard counts its own CPU time too: with the windows while it looks often because of them, otherwise with the
   menu bar.

The limit is CPU time. On a hot Mac the same work runs on the efficiency cores and takes up to six times as much
of it, so Vitals throttles earlier there, and the limit stays.

Every agent on this Mac puts itself on the mail list (`vc_sign_in_step`). After one minute it is told to sign
in as orchestrator or worker (`localOrchestrator-N`, `localWorker-N`), or to add a `Human:` line if it cannot tell
which. After three minutes it is told to read its mail, after four it is ended with what it started. Both
messages need an ack or a nack.

- **Protected before every other rule (`vc_touch_of`):** a Neon session (agy), and any whose kind is not known, gets
  nothing by itself: no message, no waking, no compacting, no end. Only a click of Alexander's for that one session
  reaches it, or a message they send to all agents (`vc_may_touch`). This is about what Vitals does by itself or on
  a click. Mail that somebody writes to an address, such as a worker's report to `@orchestrator`, is delivered as
  before, whoever has that name.
- Whoever is on a mail list, local or cloud, is immune, and stays so while the session lives.
- One that is on no list, idle and with a cold prompt cache is ended without the four minutes, once the lists were
  read a second time, but never within a minute after a message or Alexander's answer reached it. What is not known
  counts as busy and warm.
- One that started somebody who is protected or on a list is not ended, because they would end with it.
- One that Vitals cannot reach is shown as such and never ended.
- The clock stands still while a list cannot be read or is older than ten seconds, while a message has not
  arrived, and while a `Human:` line of the agent is open. Sleep does not count.
- A subagent is never told and never ended on its own.
- An orchestrator may end its own child also when that is on a list (`vc_may_end_child`), but only when the process
  tree shows that it started it. An agent in tmux has no such proof.

The core only says what is due. Sending, ending and cleaning up is outside of it, and nothing in the app of
2026-12-24 asks these rules yet: a Neon session is as safe from a button as that button itself makes it.

`vitals-guard --only-watch --state FILE` measures the same without touching anything and without root. It
writes the mean of the last ten minutes and the memory into FILE, and what it would have done to stderr.

## Measured

On 2026-12-24 `ab8ec6e` without an open window cost 1.7 to 2.6 % of a core and 135 MB, everything it starts
included. About half of that were agent-mail and other tools. That is within the limit and not yet at the goal.
With an open **Agents** window on a hot Mac the scans of the agents alone took 11.3 %, which the guard would have
throttled.

## Checks

CI runs all of them for each push to `main` and for no branch or pull request (since 2026-12-29). On the Mac, `./pack.sh check`
and `./install.sh` leave out:

- `enforce.py` and `seal_test.py`, which run real processes for four minutes, when the core is the installed one,
- the four checks that open windows, two of which take the keyboard for seconds; `VITALS_WINDOW_CHECKS=yes` runs them,
- the example adapters, one of which is slow on purpose.

The automatic update runs no tests itself and waits until CI has passed the commit: the updater is a throttled job on a
Mac without a fan, and somebody may be typing.
`core/build.sh DIRECTORY` builds the core alone, on macOS and Linux. A scene of `enforce.py` that fails beside the
others gets a second try by itself.

- `core/test/check.c`: the rule against idle, bursts, ten busy cores and random load.
- `core/test/enforce.py`: the real guard and host against processes that run wild, hold 600 MB, hang, come by the
  hundred, are let go on by somebody else, are never waited for, or outlive their parent or the menu bar.
- `core/test/seal_test.py`: changes one byte in each sealed file and expects the build to fail.
- `adapters/check.py`: what each adapter answers and costs.

## What this does not promise

- Whoever has Alexander's password can remove the guard: **Remove the guard…** in the window **Guard**, or
  `sudo core/install-guard.sh --remove`. Then `install.sh` also takes a build with a changed core. Without the
  password no program that runs as Alexander can stop or change it.
- An agent that means to can write a new seal into the repository. `install.sh` then refuses the build,
  because the installed guard carries the seal Alexander installed. If the agent changes `install.sh` too, the
  changed app runs, and the guard still holds it to 5 % and 500 MB.
- The guard looks up to 50 times a second while something is wild and once or twice a second otherwise. What is
  used before it looks is paid back afterwards. A single second can be expensive, ten minutes cannot. A second copy
  of Vitals is found within a second.
- What has left Vitals is not counted: an app that Vitals only opens, and a program that has given itself a session
  of its own and lost its parent, as the server of tmux does. An agent that Vitals starts in tmux is one of those.
- What a program uses between the last look at it and its end is not counted when it ends after its parent, as with
  `(work &)` in a script. The guard has to see the first of them by chance, which takes some seconds, and misses up
  to 20 ms of each later one. Scripts that started nothing but such programs of 10, 20, 90 and 200 ms, for 8 to 17 %
  of a core, got 6.9, 4.1, 5.1 and 4.6 s of CPU time in 75 s (macOS 27, 2026-12-24).
- A helper of an adapter that has lost its parent and has a process group of its own, as with `(timeout 60 work &)`, is
  not stopped between two questions and not charged to the adapter. The guard holds it like a window.
- A command of Vitals in a shell that has ended shares its session with other programs of that shell. When something
  below it runs `(work &)` and no look has seen that work before, it is not counted.
- Beside a script that goes on starting programs without a parent, a cheap window can stand still for up to half a
  minute, because nobody can tell which window starts them. The limit holds, and so do the menu bar and the alarms.
- If the guard is killed while it holds a window, and the menu bar ends before launchd has started the guard
  again, that window stays stopped until it is ended by hand or the Mac restarts. Only root can kill the guard.
- Any program that runs as Alexander can let a paused menu bar go on. The guard pauses it again each time it looks,
  but does not end it for that.
- While the menu bar process itself is over its budget it moves in short steps, with pauses of one to four
  seconds, and of up to 25 seconds after something used all cores at once. Then a click and the three seconds of the
  mail list can come late.
- Memory can only be given back by ending something.

## Changing the core

Only Alexander: change it, run `core/seal.py --break`, commit both, then `sudo core/install-guard.sh`.
