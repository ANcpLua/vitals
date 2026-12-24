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
| [core/guard](../core/guard/main.c) | a process that belongs to root adds up what Vitals costs and pauses what exceeds it |
| [core/host](../core/host/main.c) | asks the adapters, one at a time, and stops them in between |
| [core/rule/seal.cpp](../core/rule/seal.cpp) | makes the compiler refuse a changed core |

CPU time is a purse that fills at a fixed rate. There are three, so none can empty another's:

| Purse | Rate | Size |
| --- | --- | --- |
| menu bar process | 1.8 % | 2.0 s |
| windows and tools | 1.3 % | 1.6 s |
| adapter host | 0.8 % | 2.0 s |

Together that is at most 29 s in ten minutes, of the 30 s that 5 % are. Below half a purse Vitals is told to
slow itself down (`/var/run/vitals-guard.state`). At zero the guard pauses the most expensive window first,
the menu bar only when it is the menu bar itself that costs too much. A window that does not recover is
ended after two minutes. Above 500 MB the largest window is ended, or the menu bar is started again if it
holds that much itself.

Every agent on this Mac puts itself on the mail list (`vc_sign_in_step`). After one minute it is told to sign
in as `orchestratorN` or `workerN`, or to add a `Human:` line if it cannot tell which. After three minutes it
is told to read its mail, after four it is ended with what it started. Both messages need an ack or a nack.

- Whoever is on a mail list, local or cloud, is immune, and stays so while the session lives.
- The clock stands still while a list cannot be read or is older than ten seconds, while a message has not
  arrived, and while a `Human:` line of the agent is open. Sleep does not count.
- A subagent is never told and never ended on its own.

The core only says what is due. Sending, ending and cleaning up is outside of it.

`vitals-guard --only-watch --state FILE` measures the same without touching anything and without root. It
writes the mean of the last ten minutes and the memory into FILE, and what it would have done to stderr.

## Checks

`./pack.sh check` runs all of them. `core/build.sh DIRECTORY` builds the core alone, on macOS and Linux.

- `core/test/check.c`: the rule against idle, bursts, ten busy cores and random load.
- `core/test/enforce.py`: the real guard and host against processes that run wild, hold 600 MB or hang.
- `core/test/seal_test.py`: changes one byte in each sealed file and expects the build to fail.
- `adapters/check.py`: what each adapter answers and costs.

## What this does not promise

- Whoever has Alexander's password can remove the guard: `sudo core/install-guard.sh --remove`. Without the
  password no program that runs as Alexander can stop or change it.
- An agent that means to can write a new seal into the repository. `install.sh` then refuses the build,
  because the installed guard carries the seal Alexander installed. If the agent changes `install.sh` too, the
  changed app runs, and the guard still holds it to 5 % and 500 MB.
- The guard looks up to 20 times a second while something is wild and once a second otherwise. What is used
  before it looks is paid back afterwards. A single second can be expensive, ten minutes cannot.
- A process that leaves the process tree of Vitals is not counted: one that detaches itself, or an app that
  Vitals only opens.
- While the menu bar process itself is over its budget it moves in short steps, with pauses of one to three
  seconds. Then a click and the three seconds of the mail list can come late.
- Memory can only be given back by ending something.

## Changing the core

Only Alexander: change it, run `core/seal.py --break`, commit both, then `sudo core/install-guard.sh`.
