#!/usr/bin/env python3
"""Runs the real guard and the real adapter host against processes that misbehave. Sealed.

    enforce.py GUARD HOST SPIN [--seconds N]

Nothing here is simulated: the guard has to find the processes, pause and end them. CPU time is
read from the system by this script (`ps`, wait4), not from the guard's own numbers.
"""
import json
import os
import pathlib
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time

guard, host, spin = (os.path.abspath(a) for a in sys.argv[1:4])
seconds = int(sys.argv[sys.argv.index('--seconds') + 1]) if '--seconds' in sys.argv else 40
failures = []


def check(ok, text):
    print(('ok    ' if ok else 'FAIL  ') + text, flush=True)
    if not ok:
        failures.append(text)


def table():
    """pid -> (parent, CPU seconds, state)"""
    rows = {}
    if sys.platform == 'linux':   # ps rounds to whole seconds there
        for entry in os.listdir('/proc'):
            if entry.isdigit():
                try:
                    fields = open(f'/proc/{entry}/stat').read().rpartition(')')[2].split()
                except OSError:
                    continue
                rows[int(entry)] = (int(fields[1]), (int(fields[11]) + int(fields[12])) / os.sysconf('SC_CLK_TCK'), fields[0])
        return rows
    out = subprocess.run(['ps', '-axo', 'pid=,ppid=,time=,state='], capture_output=True, text=True).stdout
    for line in out.splitlines():
        pid, parent, used, state = line.split()[:4]
        days, _, clock = used.rpartition('-')
        total = 0.0
        for part in clock.split(':'):
            total = total * 60 + float(part)
        rows[int(pid)] = (int(parent), total + 86400 * int(days or 0), state)
    return rows


def descendants(root, rows):
    found, queue = [], [root]
    while queue:
        pid = queue.pop()
        found.append(pid)
        queue += [p for p, row in rows.items() if row[0] == pid]
    return [p for p in found if p in rows]


class Scene:
    """A fake menu bar that starts `commands`, watched by the real guard."""

    def __init__(self, *commands, only_watch=False):
        self.dir = pathlib.Path(tempfile.mkdtemp())
        self.program = self.dir / 'Vitals.app/Contents/MacOS/vitals'
        self.program.parent.mkdir(parents=True)
        shutil.copy(spin, self.program)
        shutil.copy(host, self.program.parent / 'vitals-host')
        self.state = self.dir / 'state'
        self.log = open(self.dir / 'log', 'w+')
        self.guard = subprocess.Popen([guard, '--any-parent', '--program', str(self.program), '--state', str(self.state),
                                       *(['--only-watch'] if only_watch else [])],
                                      stderr=self.log)
        time.sleep(0.5)
        self.app = subprocess.Popen([str(self.program), 'host', *(c.replace('SCENE', str(self.dir)) for c in commands)],
                                    start_new_session=True)
        self.started = time.monotonic()
        self.most = {}

    def used(self):
        """CPU seconds of everything the fake menu bar started, ended processes included."""
        rows = table()
        for pid in descendants(self.app.pid, rows):
            self.most[pid] = max(self.most.get(pid, 0.0), rows[pid][1])
        return sum(self.most.values())

    def words(self):
        self.log.flush()
        return (self.dir / 'log').read_text()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.guard.send_signal(signal.SIGTERM)
        try:
            self.guard.wait(10)
        except subprocess.TimeoutExpired:
            self.guard.kill()
            failures.append('the guard did not end')
        try:
            os.killpg(self.app.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        self.app.wait()
        shutil.rmtree(self.dir, ignore_errors=True)


def run_for(scene, duration):
    end = time.monotonic() + duration
    while time.monotonic() < end:
        scene.used()
        time.sleep(0.25)
    return scene.used(), time.monotonic() - scene.started


# What the rule allows a guest in t seconds: its purse, its rate, and what one check overlooks.
def allowed(t, cores):
    return 1.6 + (0.013 + 0.008) * t + cores * 1.0 + 0.5


def loops(name, threads):
    with Scene(f'exec "{spin}" burn {threads}') as scene:
        used, t = run_for(scene, seconds)
        check(used <= allowed(t, threads), f'{name}: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, threads):.1f}, unguarded {threads * t:.0f}')
        state = table()[scene.app.pid][2]
        check('T' not in state, f'{name}: the menu bar itself was not paused ({state})')
        check(scene.state.exists() and json.loads(scene.state.read_text())['windows'] in ('pause', 'slow'),
              f'{name}: the app can read that its windows are held')
        guest = [p for p in descendants(scene.app.pid, table()) if p != scene.app.pid]
        scene.guard.send_signal(signal.SIGTERM)
        scene.guard.wait(10)
        time.sleep(0.3)
        rows = table()
        check(guest and all('T' not in rows[p][2] for p in guest if p in rows), f'{name}: a guard that ends lets everything go on')


def short_processes():
    with Scene(f'exec "{spin}" children') as scene:
        time.sleep(seconds)
        check('windows pause' in scene.words(), 'many short processes add up and are held as well')


def only_watching():
    with Scene(f'exec "{spin}" burn 1', only_watch=True) as scene:
        states, end = set(), time.monotonic() + 8
        while time.monotonic() < end:
            rows = table()
            states |= {rows[p][2] for p in descendants(scene.app.pid, rows)}
            time.sleep(0.05)
        check('windows pause' in scene.words() and not any('T' in s for s in states),
              f'a guard that only watches says what it would do and touches nothing ({sorted(states)})')
        check(json.loads(scene.state.read_text())['cpuPercent10m'] >= 0, 'and writes what it measured')


def cheap_window():
    with Scene(f'exec "{spin}" load 1') as scene:
        used, t = run_for(scene, seconds)
        check('pause' not in scene.words() and used > 0.1, f'a cheap window is left alone ({100 * used / t:.1f} %)')


def beside_a_wild_window():
    # A wild window, a cheap window, and the adapter host with an alarm and the agent list. The mail
    # list changes every few seconds; the change has to come out within three.
    with Scene(f'exec "{spin}" burn 4', f'exec "{spin}" ticks SCENE/ticks',
               'while [ ! -d SCENE/adapters/agents ]; do sleep 0.1; done; mkfifo SCENE/in; '
               'exec SCENE/Vitals.app/Contents/MacOS/vitals-host SCENE/adapters <>SCENE/in >SCENE/out') as scene:
        mail = scene.dir / 'mail'
        mail.write_text('0\n')
        staging = scene.dir / 'staging'
        for name, every, body in (('waiting-for-you', 1, 'echo alarm'), ('agents', 60, f'read -r list <"{mail}"; echo "$list"')):
            place = staging / name
            place.mkdir(parents=True)
            (place / 'every').write_text(f'{every}\n')
            (place / 'run').write_text(f'#!/bin/sh\nwhile read -r _; do {body}; done\n')
            (place / 'run').chmod(0o755)
        (staging / 'agents/watch').write_text(f'{mail}\n')
        staging.rename(scene.dir / 'adapters')
        out, slowest, changes = scene.dir / 'out', 0.0, 0
        time.sleep(2)
        begin = time.monotonic()
        while time.monotonic() - begin < seconds:
            changes += 1
            at = time.monotonic()
            mail.write_text(f'list {changes}\n')
            while f'agents\tlist {changes}\n' not in out.read_text() and time.monotonic() - at < 10:
                scene.used()
                time.sleep(0.05)
            slowest = max(slowest, time.monotonic() - at)
            time.sleep(1.7)
        alarms = out.read_text().count('waiting-for-you\talarm')
        check('windows pause' in scene.words(), 'beside a wild window: the wild one was held')
        check(slowest <= 3.0, f'beside a wild window: {changes} changes of the mail list, each out within {slowest:.2f} s')
        check(alarms >= 0.8 * seconds, f'beside a wild window: the alarm answered {alarms} times in {time.monotonic() - begin:.0f} s')
        ticks = [float(x) for x in (scene.dir / 'ticks').read_text().split()]
        gap = max(b - a for a, b in zip(ticks, ticks[1:]))
        check(gap <= 3.5, f'beside a wild window: a cheap window never stood still for more than {gap:.1f} s')
        state = table()[scene.app.pid][2]
        check('T' not in state, f'beside a wild window: the menu bar was not paused ({state})')
        rows, idle_adapters = table(), []
        for pid in descendants(scene.app.pid, rows):
            if 'adapters' in command(pid) and 'vitals-host' not in command(pid):
                idle_adapters.append(rows[pid][2])
        check(len(idle_adapters) == 2 and sum('T' in s for s in idle_adapters) >= 1, f'adapters stand still between questions ({idle_adapters})')


def command(pid):
    return subprocess.run(['ps', '-o', 'command=', '-p', str(pid)], capture_output=True, text=True).stdout


def wild_menu_bar():
    # The menu bar itself runs wild: it is held as well, never ended, and moves every few seconds.
    with Scene('') as scene:
        scene.app.kill()
        scene.app.wait()
        scene.app = subprocess.Popen([str(scene.program), 'burn', '1'], start_new_session=True)
        scene.started, scene.most = time.monotonic(), {}
        used, t = run_for(scene, seconds)
        check(used <= 2.0 + 0.04 * t + 1.5, f'a wild menu bar: {used:.1f} s CPU in {t:.0f} s, allowed {2.0 + 0.04 * t + 1.5:.1f}')
        check(scene.app.poll() is None, 'a wild menu bar is never ended for CPU time')


def memory():
    with Scene(f'exec "{spin}" hold 600', f'exec "{spin}" load 1') as scene:
        time.sleep(8)
        rows = table()
        check(len(descendants(scene.app.pid, rows)) == 2, 'a guest over 500 MB is ended, the menu bar and the other guest live on')
        check(re.search(r'ended guest \d+: .* [56]\d\d MB', scene.words()) is not None, 'the guard says whom it ended and why')


def adapters():
    # The adapter host: a good adapter, an alarm, and four bad ones share one directory.
    folder = pathlib.Path(tempfile.mkdtemp())


    def adapter(name, every, body):
        place = folder / name
        place.mkdir()
        (place / 'every').write_text(f'{every}\n')
        (place / 'run').write_text(body)
        (place / 'run').chmod(0o755)


    answering = '#!/bin/sh\nwhile read -r _; do echo "{0}"; done\n'
    adapter('waiting-for-you', 1, answering.format('alarm'))
    adapter('good', 2, answering.format('fine'))
    adapter('once', 2, '#!/bin/sh\necho "one answer, then gone"\n')
    adapter('silent', 1, '#!/bin/sh\nexec sleep 1000\n')
    adapter('crash', 1, '#!/bin/sh\nexit 1\n')
    adapter('greedy', 1, f'#!/bin/sh\nwhile read -r _; do "{spin}" burn 1 & w=$!; sleep 0.6; kill $w; echo "costly"; done\n')
    adapter('works-on-in-secret', 1, f'#!/bin/sh\n"{spin}" burn 1 &\nwhile read -r _; do echo "innocent"; done\n')
    adapter('works-on-elsewhere', 5, f'#!/bin/sh\n"{spin}" away &\nwhile read -r _; do echo "innocent"; done\n')

    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    os.set_blocking(app.stdout.fileno(), False)
    answers, most, owner, begin = [], {}, {}, time.monotonic()
    while time.monotonic() - begin < seconds:
        try:
            for line in iter(app.stdout.readline, ''):
                answers.append((time.monotonic() - begin, *line.rstrip('\n').split('\t', 1)))
        except (BlockingIOError, TypeError):
            pass
        rows = table()
        for pid in descendants(app.pid, rows):
            most[pid] = max(most.get(pid, 0.0), rows[pid][1])
            if pid not in owner:
                try:
                    owner[pid] = pathlib.Path(command(os.getpgid(pid)).split(str(folder))[-1]).parent.name or 'the host'
                except ProcessLookupError:
                    owner[pid] = 'gone'
        time.sleep(0.1)
    children = [p for p in descendants(app.pid, table()) if p != app.pid]
    app.stdin.close()
    app.wait(10)
    time.sleep(0.5)
    rows = table()
    total = sum(most.values())
    said = {}
    for at, who, what in answers:
        said.setdefault(who, []).append((at, what))
    print('      ' + ', '.join(f'{who} {len(lines)}' for who, lines in sorted(said.items())))
    spent = {}
    for pid, used in most.items():
        spent[owner[pid]] = spent.get(owner[pid], 0.0) + used
    print('      CPU: ' + ', '.join(f'{who} {used:.2f} s' for who, used in sorted(spent.items(), key=lambda x: -x[1])))
    alarms = [at for at, what in said.get('waiting-for-you', []) if not what.startswith('!')]
    gap = max((b - a for a, b in zip(alarms, alarms[1:])), default=99)
    check(len(alarms) >= seconds * 0.6 and gap <= 2.5, f'the alarm answered {len(alarms)} times in {seconds} s, longest gap {gap:.1f} s')
    check(len(said.get('good', [])) >= 2 and len(said.get('once', [])) >= 2, 'good adapters answer beside bad ones, also those that exit after one line')
    check(('!late' in [w for _, w in said.get('silent', [])]), 'a silent adapter is reported')
    crashes = len(said.get('crash', []))
    check(1 <= crashes <= 2, f'a crashing adapter is reported and then asked once a minute ({crashes} reports)')
    check(total <= 1.4 + 0.007 * seconds + 1.5, f'all eight adapters together used {total:.1f} s CPU in {seconds} s')
    check(not [p for p in children if p in rows and 'Z' not in rows[p][2]], 'no adapter outlives the app')
    shutil.rmtree(folder)


scenes = [threading.Thread(target=run, args=args) for run, args in (
    (loops, ('one endless loop', 1)), (loops, ('four endless loops', 4)),
    (short_processes, ()), (only_watching, ()), (cheap_window, ()), (beside_a_wild_window, ()), (wild_menu_bar, ()), (memory, ()), (adapters, ()))]


def guarded(run):
    def inner():
        try:
            run()
        except Exception as error:   # a scene that breaks has proven nothing
            failures.append(repr(error))
            print(f'FAIL  {error!r}', flush=True)
    return inner


for scene in scenes:
    scene.run = guarded(scene.run)
    scene.start()
for scene in scenes:
    scene.join()

if failures:
    print(f'FAIL  {len(failures)} of the enforcement checks')
    sys.exit(1)
print('PASS  enforcement: held from outside, alarms on time, the agent list within 3 s, menu bar never paused by a guest')
