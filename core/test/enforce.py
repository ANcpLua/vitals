#!/usr/bin/env python3
"""Runs the real guard and the real adapter host against processes that misbehave. Sealed.

    enforce.py GUARD HOST SPIN [--seconds N]

Nothing here is simulated: the guard has to find the processes, pause and end them. CPU time is
read from the system by this script (`ps`, wait4), not from the guard's own numbers. How late things
come is measured beside a process that nobody holds: what that one is late by, the Mac is busy with.
"""
import atexit
import json
import os
import pathlib
import re
import shutil
import signal
import stat
import statistics
import subprocess
import sys
import tempfile
import threading
import time

guard, host, spin = (os.path.abspath(a) for a in sys.argv[1:4])
if sys.platform == 'linux' and 'VITALS_REAPED' not in os.environ:
    # macOS takes away at once what has lost its parent and ends. The first process of a container may take its time.
    os.environ['VITALS_REAPED'] = 'yes'
    os.execv(spin, [spin, 'reaps', sys.executable, *sys.argv])
seconds = int(sys.argv[sys.argv.index('--seconds') + 1]) if '--seconds' in sys.argv else 40
here = threading.local()        # whether a check of this thread's scene has failed
place = pathlib.Path(tempfile.mkdtemp())
running = []        # whatever has to be gone when this ends, however it ends


def check(ok, text):
    print(('ok    ' if ok else 'FAIL  ' if alone else 'again ') + text, flush=True)
    if not ok:
        here.wrong = here.failed = True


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


def session_of(leader):
    """Every process in the session of `leader`, also one that has lost its parent."""
    found = []
    for pid in table():
        try:
            if os.getsid(pid) == leader:
                found.append(pid)
        except (ProcessLookupError, PermissionError):
            pass
    return found


def descendants(root, rows):
    found, queue = [], [root]
    while queue:
        pid = queue.pop()
        found.append(pid)
        queue += [p for p, row in rows.items() if row[0] == pid]
    return [p for p in found if p in rows]


def hiccup():
    """How late a process came at worst that writes the time four times a second and is not held."""
    ticks = [float(x) for x in (place / 'control').read_text().split()]
    return max((b - a for a, b in zip(ticks, ticks[1:])), default=0.25) - 0.25


def usually_late():
    """The same for half of the times: next to nothing, but up to 0.1 s where macOS throttles all of this."""
    ticks = [float(x) for x in (place / 'control').read_text().split()]
    return statistics.median([b - a for a, b in zip(ticks, ticks[1:])] or [0.25]) - 0.25


class Scene:
    """A fake menu bar that starts `commands`, or is `itself`, watched by the real guard.

    It is not called Vitals.app: the guard that is installed on this Mac must not count it as Vitals."""

    def __init__(self, *commands, itself=None, only_watch=False):
        self.dir = pathlib.Path(tempfile.mkdtemp(dir=place))
        self.program = self.dir / 'Fake.app/Contents/MacOS/fake'
        self.program.parent.mkdir(parents=True)
        shutil.copy(spin, self.program)
        shutil.copy(host, self.program.parent / 'vitals-host')
        self.state = self.dir / 'state'
        self.log = open(self.dir / 'log', 'w+')
        self.guard = subprocess.Popen([guard, '--any-parent', '--program', str(self.program), '--state', str(self.state),
                                       *(['--only-watch'] if only_watch else [])],
                                      stderr=self.log)
        running.append(self)
        time.sleep(0.5)
        self.app = subprocess.Popen([str(self.program), 'bar', *(itself or ['host', *(c.replace('SCENE', str(self.dir)) for c in commands)])],
                                    start_new_session=True)
        self.started = time.monotonic()
        self.most = {}
        self.commands = []

    def used(self):
        """CPU seconds of everything the fake menu bar started, ended processes included."""
        rows = table()
        for pid in descendants(self.app.pid, rows):
            self.most[pid] = max(self.most.get(pid, 0.0), rows[pid][1])
        return sum(self.most.values())

    def command(self, *arguments):
        """Starts the same program once more, as somebody does who uses it in a shell."""
        started = subprocess.Popen([str(self.program), *arguments], start_new_session=True)
        self.commands.append(started)
        return started

    def booked(self):
        """CPU seconds that the guard has charged, as it says when it ends. The file it writes for the app would be old:
        that one is only renewed when something changes."""
        self.guard.send_signal(signal.SIGTERM)
        self.guard.wait(10)
        return float(re.search(r'([\d.]+) s CPU in the last ten minutes', self.words())[1])

    def words(self):
        self.log.flush()
        return (self.dir / 'log').read_text()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        """Ends all of it. Returns the CPU seconds of the menu bar and of everything it waited for."""
        if self not in running:
            return 0.0
        running.remove(self)
        if getattr(here, 'failed', False):
            print('      its guard said: ' + self.words()[-1200:].replace('\n', '\n      '), flush=True)
            here.failed = False
        self.guard.send_signal(signal.SIGTERM)
        try:
            self.guard.wait(10)
        except subprocess.TimeoutExpired:
            self.guard.kill()
            check(False, 'the guard did not end')
        rest = {pid for pid in (*descendants(self.app.pid, table()), *session_of(self.app.pid)) if pid != self.app.pid}
        for pid in (*rest, -self.app.pid, *(-c.pid for c in self.commands)):
            try:
                os.kill(pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
        for started in self.commands:
            started.wait()
        if self.app.returncode is not None:
            return 0.0
        _, self.app.returncode, use = os.wait4(self.app.pid, 0)
        return use.ru_utime + use.ru_stime


def run_for(scene, duration):
    end = time.monotonic() + duration
    while time.monotonic() < end:
        scene.used()
        time.sleep(0.25)
    return scene.used(), time.monotonic() - scene.started


# What the rule allows windows in t seconds: their purse, their rate and what the adapters leave of
# theirs. And what a guard overlooks that the Mac lets run late.
def allowed(t, cores):
    return 3.0 + (0.008 + 0.006) * t + cores * (0.1 + hiccup()) + 0.3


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
        states, end = set(), time.monotonic() + seconds
        while time.monotonic() < end and 'windows pause' not in scene.words():
            time.sleep(0.2)
        end = time.monotonic() + 3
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
               'exec SCENE/Fake.app/Contents/MacOS/vitals-host SCENE/adapters <>SCENE/in >SCENE/out') as scene:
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
                time.sleep(0.05)
            slowest = max(slowest, time.monotonic() - at)
            time.sleep(1.7)
        alarms = out.read_text().count('waiting-for-you\talarm')
        check('windows pause' in scene.words(), 'beside a wild window: the wild one was held')
        check(slowest <= 3.0 + hiccup(), f'beside a wild window: {changes} changes of the mail list, each out within {slowest:.2f} s')
        check(alarms >= 0.8 * seconds / (1 + hiccup()), f'beside a wild window: the alarm answered {alarms} times in {time.monotonic() - begin:.0f} s')
        ticks = [float(x) for x in (scene.dir / 'ticks').read_text().split()]
        gap = max(b - a for a, b in zip(ticks, ticks[1:]))
        check(gap <= 3.5 + hiccup(), f'beside a wild window: a cheap window never stood still for more than {gap:.1f} s')
        state = table()[scene.app.pid][2]
        check('T' not in state, f'beside a wild window: the menu bar was not paused ({state})')
        rows, idle_adapters = table(), []
        for pid in descendants(scene.app.pid, rows):
            if 'adapters' in command(pid) and 'vitals-host' not in command(pid):
                idle_adapters.append(rows[pid][2])
        check(len(idle_adapters) == 2 and sum('T' in s for s in idle_adapters) >= 1, f'adapters stand still between questions ({idle_adapters})')


def command(pid):
    return subprocess.run(['ps', '-o', 'command=', '-p', str(pid)], capture_output=True, text=True).stdout


def states_of(scene, duration):
    """Every state in which the menu bar was seen, looked at twenty times a second."""
    states, end = set(), time.monotonic() + duration
    while time.monotonic() < end:
        states.add(table().get(scene.app.pid, (0, 0, 'gone'))[2][:1])
        time.sleep(0.05)
    return states


def busy_menu_bar():
    # The menu bar uses its purse up many times over. It has the windows and the keyboard, so it is told to slow down
    # and never stands still, not for one look.
    with Scene(itself=['burn', '1']) as scene:
        states = states_of(scene, min(seconds, 40))
        check('T' not in states and 'menu bar pause' not in scene.words(), f'a busy menu bar is never held ({sorted(states)})')
        check(scene.app.poll() is None and json.loads(scene.state.read_text())['menuBar'] == 'slow', 'it lives on and is told to slow down')


def emergency():
    # A menu bar that runs wild has used 60 s in ten minutes. It is ended with everything it started, and not held before.
    with Scene(itself=['burn', '4']) as scene:
        end, states = time.monotonic() + 60 + 4 * hiccup(), set()
        while time.monotonic() < end and scene.app.poll() is None:
            states.add(table().get(scene.app.pid, (0, 0, 'gone'))[2][:1])
            time.sleep(0.05)
        check(scene.app.poll() is not None and 'restarted the menu bar' in scene.words() and 'T' not in states,
              f'a menu bar that runs wild is ended after {time.monotonic() - scene.started:.0f} s and never held ({sorted(states)})')


def new_helpers():
    # The menu bar starts one short helper after the other. Each has a new number, and most are gone
    # before the guard sees them, so this counts what the system says that all of them used.
    with Scene(itself=['children']) as scene:
        time.sleep(seconds)
        t = time.monotonic() - scene.started
        check('menu bar pause' not in scene.words(), 'a menu bar with ever new helpers is not held')
        booked, used = scene.booked(), scene.close()
        check(used >= 2.0 and booked >= 0.7 * used - 0.5, f'and their time is found: {used:.1f} s CPU in {t:.0f} s, booked {booked:.1f} s')


def memory():
    with Scene(f'exec "{spin}" hold 600', f'exec "{spin}" load 1') as scene:
        time.sleep(8)
        rows = table()
        check(len(descendants(scene.app.pid, rows)) == 2, 'a guest over 500 MB is ended, the menu bar and the other guest live on')
        check(re.search(r'ended guest \d+: .* [56]\d\d MB', scene.words()) is not None, 'the guard says whom it ended and why')


def gone(pids, within=3.0):
    """Whether these processes have ended, or end within some seconds."""
    end = time.monotonic() + within + hiccup()
    while True:
        rows = table()
        left = [p for p in pids if p in rows and 'Z' not in rows[p][2]]
        if not left or time.monotonic() > end:
            return not left
        time.sleep(0.1)


def whole_window():
    # Together they hold too much. The larger one is ended, and the worker it started with it.
    with Scene(f'"{spin}" hold 220 & echo $! $$ >SCENE/pids; exec "{spin}" hold 330') as scene:
        end = time.monotonic() + 8 + hiccup()
        while time.monotonic() < end and 'ended guest' not in scene.words():
            time.sleep(0.1)
        started = [int(pid) for pid in (scene.dir / 'pids').read_text().split()]
        check('ended guest' in scene.words() and len(started) == 2 and gone(started), 'a guest is ended with everything it started')


def let_go_on():
    # Somebody outside of Vitals tells a held window to go on, again and again.
    with Scene(f'exec "{spin}" burn 1') as scene:
        time.sleep(0.5)
        used, guests = scene.used(), [p for p in descendants(scene.app.pid, table()) if p != scene.app.pid]
        turn = 0
        while time.monotonic() - scene.started < seconds:
            turn += 1
            for pid in guests:
                try:
                    os.kill(pid, signal.SIGCONT)
                except ProcessLookupError:
                    pass
            if turn % 50 == 0:
                used = scene.used()
            time.sleep(0.01)
        t = time.monotonic() - scene.started
        check('went on although it was held' in scene.words() and used <= allowed(t, 1) + 1.0,
              f'a held window that is told to go on is ended: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 1) + 1.0:.1f}')


def crowd():
    # So many processes that looking after each would itself cost too much, and the busy ones come last.
    with Scene(f'exec "{spin}" crowd 140 2') as scene:
        used, t = run_for(scene, seconds)
        rows = table()
        left = len([p for p in descendants(scene.app.pid, rows) if 'Z' not in rows[p][2]])
        guard_used = table()[scene.guard.pid][1]
        check(40 <= left <= 50, f'of 142 processes of a window {left} are left')
        check(used <= allowed(t, 2) + 1.0, f'a window with 142 processes: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 2) + 1.0:.1f}')
        print(f'      looking after them cost the guard {guard_used:.2f} s')


def crowd_beside_a_large_window():
    # Together they hold too much. What is one too many is ended, and then nothing else has to go.
    with Scene(f'exec "{spin}" hold 150', f'sleep 3; for i in $(seq 100); do "{spin}" hold 5 & done; wait') as scene:
        time.sleep(3 + 5 + hiccup())
        left = [p for p in descendants(scene.app.pid, table()) if p != scene.app.pid and command(p).strip().endswith('hold 150')]
        check('more than 48 processes' in scene.words() and 'guest' not in scene.words() and len(left) == 1,
              'a large window is not ended for the memory of a crowd beside it')


def careless():
    # Ended helpers that nobody waited for stay for ever. They hide nothing, and cost others nothing.
    with Scene(f'exec "{spin}" litter 700 900 SCENE/used', f'exec "{spin}" load 1') as scene:
        time.sleep(seconds)
        used, t = written(scene.dir / 'used')[0], time.monotonic() - scene.started
        rows = table()
        left = [p for p in descendants(scene.app.pid, rows) if p != scene.app.pid and 'Z' not in rows[p][2]]
        check('leaves its ended helpers behind' in scene.words() and used <= allowed(t, 1),
              f'a window that leaves 700 ended helpers behind is ended: they used {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 1):.1f}')
        check(len(left) == 1 and scene.app.poll() is None, 'and the menu bar and the other window live on')


def outlives_its_parent():
    # When a program ends after its parent, its time is in nobody's. bash starts them like that.
    body = f'x=$(cat <("{spin}" work 90 "$notes") <("{spin}" work 90 "$notes") | tail -1)'
    with Scene(f'notes=SCENE/used exec bash -c \'while :; do {body}; done\'') as scene:
        time.sleep(seconds)
        (used, _, count), t = written(scene.dir / 'used'), time.monotonic() - scene.started
        check('windows pause' in scene.words() and count > 5 and used <= allowed(t, 2) + 4.0,
              f'programs that end after their parent are held as well: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 2) + 4.0:.1f}')
    (folder, adapter), notes = folder_of_adapters(), pathlib.Path(tempfile.mkdtemp(dir=place)) / 'used'
    adapter('outlives', 1, f'#!/bin/bash\nnotes="{notes}"\nwhile read -r _; do {body}; echo fine; done\n')
    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    time.sleep(seconds)
    app.communicate()
    (used, _, count), limit = written(notes), 1.3 * (2.4 + 0.008 * seconds) + hiccup()
    check(count > 5 and used <= limit, f'and those of an adapter are paid for: {used:.1f} s CPU in {seconds} s, allowed {limit:.1f}')


def by_the_clock():
    # Short programs without a parent, started four times a second. Looks at even times can miss every one of them.
    with Scene(f'notes=SCENE/used exec bash -c \'while :; do ("{spin}" work 90 "$notes" &); sleep .25; done\'') as scene:
        time.sleep(seconds)
        (used, _, count), t = written(scene.dir / 'used'), time.monotonic() - scene.started
        check(count > 5 and used <= allowed(t, 1) + 2.5,
              f'short programs without a parent are found: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 1) + 2.5:.1f}')


def lost_their_parent():
    # A window's shell ends at once and leaves work behind, which nobody has seen below the menu bar.
    with Scene(f'"{spin}" crowd 0 1 SCENE/used &', f'"{spin}" away & echo $! >SCENE/away') as scene:
        time.sleep(seconds)
        (used, _, _), t = written(scene.dir / 'used'), time.monotonic() - scene.started
        away = int((scene.dir / 'away').read_text())
        state = table().get(away, (0, 0, 'gone'))[2]
        for pid in {away, *(int(line.split()[0]) for line in (scene.dir / 'used').read_text().splitlines())}:
            for victim in descendants(pid, table()):
                os.kill(victim, signal.SIGKILL)
        check('windows pause' in scene.words() and used <= allowed(t, 1) + 1.0,
              f'work that has lost its parent is held as well: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 1) + 1.0:.1f}')
        check('R' in state, f'and one that has gone into a session of its own is left alone ({state})')


def forgetful():
    # What a child had used that nobody waited for is no credit for others.
    notes = pathlib.Path(tempfile.mkdtemp(dir=place)) / 'used'
    with Scene(itself=['forgetful', str(notes)]) as scene:
        time.sleep(seconds)
        used, booked = written(notes)[0], scene.booked()
        check(0.8 * used - 0.5 <= booked <= used + 0.5, f'an ended child that nobody waited for is charged once: {used:.1f} s CPU, booked {booked:.1f} s')


def two_minutes():
    # The windows get nothing left for two minutes. If a window is to blame it is ended. If it is one helper of the
    # menu bar after the other, the cheap window beside them stays.
    begun = pathlib.Path(tempfile.mkdtemp(dir=place)) / 'begun'
    helper = f'if [ -e "{begun}" ]; then exec "{spin}" work 40 /dev/null; fi; touch "{begun}"; exec "{spin}" work 2500 /dev/null'
    with Scene(f'"{spin}" burn 1; true') as wild, Scene(itself=['helpers', '1000', helper, f'exec "{spin}" load 1']) as honest:
        time.sleep(2)
        begin, guests = time.monotonic(), [p for p in descendants(wild.app.pid, table()) if p != wild.app.pid]
        # The two minutes begin when it only spends what it gets. What it used beyond its purse before the guard came
        # by is paid back first, at 8 ms a second.
        while 'ended guest' not in wild.words() and time.monotonic() - begin < 146 + hiccup() / 0.006:
            time.sleep(0.5)
        took = time.monotonic() - begin
        check(len(guests) == 2 and took > 100 and gone(guests), f'a window that spends all it gets for two minutes is ended with everything it started (after {took:.0f} s)')
        time.sleep(max(0.0, 146 - took))
        left = [p for p in descendants(honest.app.pid, table()) if re.search(r'spin"? load 1$', command(p).strip()) and 'helpers' not in command(p)]
        check(len(left) == 1, 'a cheap one is not ended for helpers of the menu bar')


def left_behind():
    # The menu bar ends, and a wild window of it stays. Nobody shows it any more, and it is held all the same.
    with Scene(f'"{spin}" burn 1; true') as scene:
        time.sleep(1)
        guests = [p for p in descendants(scene.app.pid, table()) if p != scene.app.pid]
        scene.app.kill()
        scene.app.wait()
        time.sleep(seconds)
        rows, t = table(), time.monotonic() - scene.started
        used = sum(rows[p][1] for p in guests if p in rows)
        for pid in guests:
            if pid in rows:
                os.kill(pid, signal.SIGKILL)
        check(len(guests) == 2 and used <= allowed(t, 1), f'what a menu bar leaves behind is held as before: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 1):.1f}')


def lost_work(what, itself, ends=False):
    # What a window leaves behind when it ends is held, also when nobody has waited for the window, and also when it
    # was left behind itself by a menu bar that has ended.
    with Scene(itself=[*itself, f'exec "{spin}" load 1']) as scene:
        if ends:
            time.sleep(1.5)
            scene.app.kill()
            scene.app.wait()
        time.sleep(seconds)
        rows, t = table(), time.monotonic() - scene.started
        used = sum(rows[pid][1] for pid in session_of(scene.app.pid) if pid in rows and command(pid).strip().endswith('burn 1'))
        check(0 < used <= allowed(t, 1) and 'menu bar pause' not in scene.words(),
              f'work {what} is held, and the menu bar is not paused for it: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 1):.1f}')


def cheap_and_unusual():
    # Sixty helpers at a time that are all waited for, and a small program without a parent every two seconds. Neither
    # is a reason to end anybody, and the second one no reason for the guard to look often all the time.
    with Scene(f'exec "{spin}" collects 60', f'while :; do (sh -c \'"{spin}" work 10 /dev/null; sleep 1\' &); sleep 1.8; done') as scene:
        time.sleep(seconds)
        cost, t = table()[scene.guard.pid][1], time.monotonic() - scene.started
        check('guest' not in scene.words(), 'a window that waits for its sixty helpers a little later is left alone')
        check(cost <= 0.1 + 0.01 * t, f'small programs without a parent cost the guard {cost:.2f} s in {t:.0f} s, allowed {0.1 + 0.01 * t:.2f}')


def commands_that_wait():
    # Commands that have lost their shell and wait for something pile up.
    with Scene(itself=['burn', '1']) as scene:
        for _ in range(40):
            scene.command('hold', '1')
        time.sleep(min(seconds, 40))
        left = sum(c.poll() is None for c in scene.commands)
        check(scene.app.poll() is None, 'a busy menu bar beside 40 commands that wait lives on')
        check(left == 24, f'of 40 commands that wait {left} are left')


def charged_once():
    # What a tool used while it was seen was charged to the windows. It is not charged to the menu bar once more
    # when the tool ends together with the child it waited for. Nor is what a command had used before it came
    # to Vitals charged to anybody.
    with Scene(itself=['tools', '700']) as scene:
        time.sleep(seconds)
        booked, rows = scene.booked(), table()
        used = sum(rows[p][1] for p in descendants(scene.app.pid, rows) if p != scene.app.pid) + scene.close()
        check(1.0 < booked <= used + 0.5, f'a tool that ends together with its child is charged once: {used:.1f} s CPU, booked {booked:.1f} s')
    with Scene(f'exec "{spin}" load 1') as scene:
        scene.commands.append(subprocess.Popen([spin, 'becomes', str(scene.program)], start_new_session=True))
        time.sleep(12 + 10 + 2 + hiccup())
        run = subprocess.run(['ps', '-o', 'command=', '-p', str(scene.commands[0].pid)], capture_output=True, text=True).stdout
        check(str(scene.program) in run and not re.search('(slow|pause)', scene.words()), 'what a command used before it came to Vitals is not charged')


def batches():
    # Never more than 31 at a time, but all of them new in each look: those that have ended do not count.
    with Scene(f'exec "{spin}" batches 30') as scene:
        time.sleep(seconds)
        check('ended' not in scene.words(), 'many short helpers, 30 at a time, are left alone')


def nobody_waits():
    # Helpers that end and that nobody waits for are in no other process's time.
    with Scene(f'while sleep 0.1; do echo; done | "{spin}" forgets 2 SCENE/used >/dev/null') as scene:
        time.sleep(seconds)
        used, t = written(scene.dir / 'used')[0], time.monotonic() - scene.started
        check('windows pause' in scene.words() and 2.0 <= used <= allowed(t, 2) + 1.0,
              f'helpers that nobody waits for are held as well: {used:.1f} s CPU in {t:.0f} s, allowed {allowed(t, 2) + 1.0:.1f}')


def used_as_a_command():
    # A command of the same program that has lost its shell looks like a second menu bar. Neither is
    # held. The guard sees it first while it is still the program that starts it, as launchd's.
    with Scene(f'exec "{spin}" load 1') as scene:
        time.sleep(1.5)
        wild = subprocess.Popen(['/bin/sh', '-c', f'sleep 1.2; exec "{scene.program}" burn 1'], start_new_session=True)
        scene.commands.append(wild)
        states, end = set(), time.monotonic() + seconds
        while time.monotonic() < end:
            states.add(table()[scene.app.pid][2])
            time.sleep(0.1)
        check(scene.app.poll() is None and not any('T' in s for s in states), f'the menu bar is not held for a command that runs wild ({sorted(states)})')


def written(path):
    """What `spin` wrote down of itself: CPU seconds of all processes, the most of one, and their number. The time that
    passed says nothing: on the efficiency cores of a busy Mac 0.1 s of CPU time took 2 s (2026-12-26)."""
    lives = {}
    for line in path.read_text().splitlines() if path.exists() else ():
        pid, used, _ = line.split()
        lives[pid] = float(used)
    return sum(lives.values()), max(lives.values(), default=99.0), len(lives)


def folder_of_adapters():
    """A new folder, and a function that puts an adapter into it."""
    folder = pathlib.Path(tempfile.mkdtemp(dir=place))

    def adapter(name, every, body):
        (folder / name).mkdir()
        (folder / name / 'every').write_text(f'{every}\n')
        (folder / name / 'run').write_text(body)
        (folder / name / 'run').chmod(0o755)
    return folder, adapter


def out_of_sight():
    # What an adapter starts is charged to it also when nobody waits for it, and when its parent has ended.
    (folder, adapter), notes = folder_of_adapters(), pathlib.Path(tempfile.mkdtemp(dir=place))
    adapter('forgets', 1, f'#!/bin/sh\nexec "{spin}" forgets 4 "{notes}/forgets"\n')
    adapter('leaves-work', 1, f'#!/bin/sh\n"{spin}" crowd 0 1 "{notes}/leaves-work" &\n')
    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    time.sleep(seconds)
    app.communicate()
    (forgotten, _, count), (left, most, _) = written(notes / 'forgets'), written(notes / 'leaves-work')
    limit = 2.4 + 0.008 * seconds + hiccup()
    check(count >= 4 and forgotten + left <= limit,
          f'{count} helpers that nobody waited for used {forgotten:.1f} s CPU in {seconds} s and one without a parent {left:.1f} s, allowed {limit:.1f} together')
    check(left > 0 and most <= 1.1 + hiccup(), f'an adapter that leaves its work to another process is ended with it (after {most:.1f} s of CPU time at most)')


def missed_stop():
    # A stop can miss a process that is just being started. Here somebody lets it go on, which looks the same.
    (folder, adapter), notes = folder_of_adapters(), pathlib.Path(tempfile.mkdtemp(dir=place)) / 'used'
    adapter('leaves-work', 600, f'#!/bin/sh\nwhile read -r _; do rm -f "{notes}"; ("{spin}" crowd 0 1 "{notes}" &); while [ ! -s "{notes}" ]; do sleep 0.02; done; echo "innocent"; done\n')
    begin = time.monotonic()
    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    first, woken = app.stdout.readline(), 0.0
    time.sleep(0.2)
    helper = int(notes.read_text().split()[0])
    # The first look excuses it and stops it once more. On a slow Mac that comes later than the 0.2 s.
    while time.monotonic() - begin < 20 and helper in (rows := table()):
        if rows[helper][2][0] == 'T':
            os.kill(helper, signal.SIGCONT)
            woken = time.monotonic() - begin
        time.sleep(0.05)
    said = first + app.communicate()[0]
    # The second look comes after three times what had passed at the first one.
    (_, most, _), limit = written(notes), 0.5 + 3 * woken + hiccup()
    check('!costly' in said and most <= limit, f'a helper without a parent that goes on after the answer is ended (after {most:.1f} s of CPU time, allowed {limit:.1f})')


def honest_adapters():
    # Each of these does something unusual that costs little, and none of them is to be ended for it.
    unusual = (('keeps a helper', f'#!/bin/sh\nsleep 500 >/dev/null &\nwhile read -r _; do "{spin}" answers 30; done\n'),
               ('leaves one behind', '#!/bin/sh\nsleep 500 &\necho "fine"\n'),
               ('does not wait for forty', f'#!/bin/sh\nexec "{spin}" litter 40\n'),
               ('has work done in a group of its own', f'#!/bin/bash\nwhile read -r _; do ( (set -m; "{spin}" work 40 /dev/null & wait) & ); echo fine; done\n'))
    apps = []
    for name, body in unusual:
        folder, adapter = folder_of_adapters()
        adapter('one', 1, body)
        apps.append(subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True))
    time.sleep(seconds)
    for (name, _), app in zip(unusual, apps):
        said = app.communicate()[0].splitlines()
        check(len(said) >= 5 and set(said) == {'one\tfine'}, f'an adapter that {name} is left alone ({len(said)} answers, {sorted({x[4:] for x in said})})')


def helpers_of_their_own(what, body):
    # An adapter leaves endless work behind that has a group of its own. The host is not paused for that, so the alarm
    # beside it stays on time.
    with Scene('while [ ! -d SCENE/adapters ]; do sleep 0.1; done; mkfifo SCENE/in; '
               'exec SCENE/Fake.app/Contents/MacOS/vitals-host SCENE/adapters <>SCENE/in >SCENE/out') as scene:
        folder, adapter = folder_of_adapters()
        adapter('waiting-for-you', 1, '#!/bin/bash\nwhile read -r _; do echo "$(date +%s)"; done\n')
        adapter('leaves', 1, f'#!/bin/bash\nwhile read -r _; do {body}; echo fine; done\n')
        folder.rename(scene.dir / 'adapters')
        time.sleep(seconds)
        out = (scene.dir / 'out').read_text()
        alarms = [int(line.split('\t')[1]) for line in out.splitlines() if line.startswith('waiting-for-you\t1')]
        late = max((b - a for a, b in zip(alarms, [*alarms[1:], int(time.time())])), default=seconds)
        check(late <= 3 + hiccup(), f'an alarm is on time beside an adapter that leaves {what}: {len(alarms)} in {seconds} s, never more than {late} s apart')


def lets_the_host_go_on():
    # An adapter tells the host again and again that a pause is over. It gets no more time for its answer by that.
    folder, adapter = folder_of_adapters()
    adapter('sly', 1, f'#!/bin/sh\nexec "{spin}" nags\n')
    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    begin = time.monotonic()
    threading.Timer(30, app.kill).start()
    first, came = app.stdout.readline(), time.monotonic() - begin
    app.communicate()
    check(first == 'sly\t!late\n' and came <= 6.0 + 2 * hiccup(), f'one that never answers and says that the host was paused is ended after {came:.1f} s')


def first_answer():
    # How much an adapter needs is not known the first time, so an expensive one is ended and gets more room. It
    # has to answer soon all the same, not after half a minute. What the first try used beyond its 0.1 s is saved for
    # at 4 ms a second, so the host has to look in time, also at one that begins a little later than it was asked. The
    # best of three: here it is about how the host looks, not about a moment in which this machine was late.
    tries = []
    for _ in range(3):
        (folder, adapter), notes = folder_of_adapters(), pathlib.Path(tempfile.mkdtemp(dir=place)) / 'used'
        adapter('cheap', 1, '#!/bin/sh\nwhile read -r _; do echo "fine"; done\n')
        adapter('costly', 60, f'#!/bin/sh\nwhile read -r _; do sleep 0.05; "{spin}" work 1000 "{notes}" & w=$!; sleep 0.3; kill $w; echo "costly"; done\n')
        app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
        threading.Timer(30, app.kill).start()
        tries.append((app, notes, time.monotonic(), []))

    def answer(app, _, begin, came):
        came.append(next((time.monotonic() - begin for line in app.stdout if line == 'costly\tcostly\n'), 30.0))
        app.communicate()
    readers = [threading.Thread(target=answer, args=each) for each in tries]
    for reader in readers:
        reader.start()
    for reader in readers:
        reader.join()
    came = min(each[3][0] for each in tries)
    first = []
    for _, notes, _, _ in tries:
        lines = [line.split() for line in notes.read_text().splitlines()]
        first.append(max(float(used) for pid, used, _ in lines if pid == lines[0][0]))
    used, room = min(first), 0.14 + 2 * usually_late()
    limit = 5.0 + 2 * hiccup() + max(0.0, used - 0.13) * 2 / 0.004
    check(used <= room and came <= limit,
          f'an expensive adapter is ended after {used:.2f} s of CPU time, allowed {room:.2f}, and has its first answer after {came:.1f} s, allowed {limit:.1f}')


def starts_anew():
    # A program that exits after each line is started again for each question. That is no reason to ask it less
    # often. Beside many others it is, because a start costs more than going on.
    folder, adapter = folder_of_adapters()
    adapter('good', 2, '#!/bin/sh\nwhile read -r _; do echo "fine"; done\n')
    adapter('once', 2, '#!/bin/sh\necho "one answer, then gone"\n')
    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    time.sleep(seconds)
    said = app.communicate()[0].splitlines()
    good, once = said.count('good\tfine'), said.count('once\tone answer, then gone')
    check(good >= 5 and once >= 0.8 * good and good + once == len(said), f'one that exits after each line answers as often as one that stays ({once} and {good} times)')


def many_processes():
    # Alone, because beside eleven others it may have to wait for its turn, on a slow Mac longer than this takes.
    (folder, adapter), notes = folder_of_adapters(), pathlib.Path(tempfile.mkdtemp(dir=place))
    adapter('crowd', 2, f'#!/bin/sh\n"{spin}" crowd 60 4 "{notes}/crowd" &\nwhile read -r _; do sleep 0.3; echo "innocent"; done\n')
    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    threading.Timer(seconds, app.kill).start()
    said = next((line for line in app.stdout if '!costly' in line), '')
    app.communicate()
    used, _, busy = written(notes / 'crowd')
    check(said == 'crowd\t!costly\n' and used <= 1.1 + hiccup(), f'one that starts many processes is ended (its {busy} busy ones used {used:.1f} s)')


def adapters():
    # The adapter host: a good adapter, an alarm, and bad ones share one directory.
    (folder, adapter), notes = folder_of_adapters(), pathlib.Path(tempfile.mkdtemp(dir=place))
    answering = '#!/bin/sh\nwhile read -r _; do echo "{0}"; done\n'
    adapter('waiting-for-you', 1, answering.format('alarm'))
    adapter('good', 2, answering.format('fine'))
    adapter('once', 2, '#!/bin/sh\necho "one answer, then gone"\n')
    adapter('silent', 1, '#!/bin/sh\nexec sleep 1000\n')
    adapter('crash', 1, '#!/bin/sh\nexit 1\n')
    adapter('greedy', 1, f'#!/bin/sh\nwhile read -r _; do "{spin}" burn 1 & w=$!; sleep 0.6; kill $w; echo "costly"; done\n')
    adapter('works-on-in-secret', 1, f'#!/bin/sh\n"{spin}" burn 1 &\nwhile read -r _; do echo "innocent"; done\n')
    adapter('works-on-elsewhere', 5, f'#!/bin/sh\n"{spin}" away &\nwhile read -r _; do echo "innocent"; done\n')

    adapter('crowd', 2, f'#!/bin/sh\n"{spin}" crowd 60 4 "{notes}/crowd" &\nwhile read -r _; do sleep 0.3; echo "innocent"; done\n')
    adapter('leaves', 1, f'#!/bin/sh\nexec "{spin}" leaves "{notes}/leaves"\n')
    adapter('misspelt', 1, '#!/usr/bin/pyhton3\n')
    adapter('session', 2, f'#!/bin/sh\nexec "{spin}" session\n')

    app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    answers, most, owner, begin = [], {}, {}, time.monotonic()

    def read():     # beside the rest, so that an answer has the time at which it came
        for line in app.stdout:
            answers.append((time.monotonic() - begin, *line.rstrip('\n').split('\t', 1)))

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    while time.monotonic() - begin < seconds:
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
    reader.join(5)
    time.sleep(0.5)
    rows = table()
    crowd_used, _, _ = written(notes / 'crowd')
    total = sum(used for pid, used in most.items() if owner[pid] != 'crowd') + crowd_used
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
    check(len(alarms) >= seconds * 0.6 / (1 + hiccup()) and gap <= 2.5 + hiccup(), f'the alarm answered {len(alarms)} times in {seconds} s, longest gap {gap:.1f} s')
    good, once, session = ([w for _, w in said.get(who, []) if not w.startswith('!')] for who in ('good', 'once', 'session'))
    check(len(good) >= 2, f'a good adapter answers beside bad ones ({len(good)} times)')
    check(len(once) >= 3 and len(once) == len(said['once']), f'and one that exits after each line ({len(once)} times)')
    check(len(session) >= 0.7 * len(good) and len(session) == len(said['session']),
          f'one that answers out of a session of its own is stopped and goes on like the others ({len(session)} times)')
    _, most_of_one, lives = written(notes / 'leaves')
    check(most_of_one <= 1.1 + hiccup(), f'one that leaves its process group and never answers is ended ({lives} times, after {most_of_one:.1f} s of CPU time at most)')
    check(1 <= len(said.get('misspelt', [])) <= 2, 'one that cannot be started is reported and then tried once a minute')
    check(('!late' in [w for _, w in said.get('silent', [])]), 'a silent adapter is reported')
    crashes = len(said.get('crash', []))
    check(1 <= crashes <= 2, f'a crashing adapter is reported and then asked once a minute ({crashes} reports)')
    limit = 2.4 + 0.008 * seconds + hiccup()
    check(total <= limit, f'all twelve adapters together used {total:.1f} s CPU in {seconds} s, allowed {limit:.1f}')
    check(not [p for p in children if p in rows and 'Z' not in rows[p][2]], 'no adapter outlives the app')

scenes = (
    (loops, ('one endless loop', 1)), (loops, ('four endless loops', 4)),
    (short_processes, ()), (only_watching, ()), (cheap_window, ()), (beside_a_wild_window, ()), (busy_menu_bar, ()), (emergency, ()), (new_helpers, ()), (memory, ()), (adapters, ()), (many_processes, ()),
    (whole_window, ()), (let_go_on, ()), (crowd, ()), (left_behind, ()), (cheap_and_unusual, ()),
    (lost_work, ('of a window that nobody waited for', ('unwaited', f'"{spin}" burn 1 & sleep 3'))),
    (lost_work, ('that lost its parent after the menu bar ended', ('host', f'sleep 4; sh -c \'"{spin}" burn 1 & sleep 3\'; sleep 170'), True)),
    (lost_work, ('that nobody saw before the menu bar ended', ('host', f'sleep 4; ("{spin}" burn 1 &); sleep 170'), True)), (used_as_a_command, ()),
    (commands_that_wait, ()), (charged_once, ()), (batches, ()), (nobody_waits, ()), (out_of_sight, ()), (by_the_clock, ()), (starts_anew, ()), (first_answer, ()),
    (crowd_beside_a_large_window, ()), (careless, ()), (outlives_its_parent, ()), (lost_their_parent, ()), (forgetful, ()), (two_minutes, ()),
    (missed_stop, ()), (honest_adapters, ()), (helpers_of_their_own, ('work without a parent', f'(set -m; "{spin}" burn 1 &)')),
    (helpers_of_their_own, ('work below a lost shell', f'( (set -m; "{spin}" burn 1 & wait) & )')), (lets_the_host_go_on, ()))


def right(run, arguments):
    """Runs one scene, and says whether all it checked was so."""
    here.wrong = False
    try:
        run(*arguments)
    except Exception as error:   # a scene that breaks has proven nothing
        check(False, repr(error))
    return not here.wrong


# Each scene needs three or four seconds of CPU time before the guard has anything to do, so on a small
# machine they take turns, and on the Mac, which runs an update on its few efficiency cores, as well.
at_once = threading.Semaphore(min(12, 2 * (os.cpu_count() or 1) + 2))


def tidy():
    for scene in list(running):
        scene.close()
    control.kill()
    control.wait()
    shutil.rmtree(place, ignore_errors=True)


def leave(number, _):
    sys.exit(128 + number)      # so that `tidy` runs


def beside_the_others(scene):
    with at_once:
        if not right(*scene):
            wrong.append(scene)


control, alone, wrong = subprocess.Popen([spin, 'ticks', str(place / 'control')]), False, []
atexit.register(tidy)
for number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
    signal.signal(number, leave)
threads = [threading.Thread(target=beside_the_others, args=(scene,), daemon=True) for scene in scenes]
for thread in threads:
    thread.start()
for thread in threads:
    thread.join()

# The core has to hold what it holds on any day. A scene that failed beside eleven others gets a second try by itself:
# what was only the crowd on this machine is right then, and a fault of the core is there again.
if 0 < len(wrong) <= 4:
    print(f'      {len(wrong)} of {len(scenes)} scenes once more, one after the other', flush=True)
    control.kill()
    control.wait()
    (place / 'control').unlink()
    control, alone = subprocess.Popen([spin, 'ticks', str(place / 'control')]), True
    time.sleep(1)
    wrong = [scene for scene in wrong if not right(*scene)]
if wrong:
    print(f'FAIL  {len(wrong)} of the {len(scenes)} enforcement scenes')
    sys.exit(1)
print('PASS  enforcement: held from outside, alarms on time, the agent list within 3 s, menu bar never held')
