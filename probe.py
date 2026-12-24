"""Runs chosen scenes of enforce.py: probe.py CORE-BUILD SCENES SECONDS"""
import pathlib
import sys
src = pathlib.Path('core/test/enforce.py').read_text()
built, names, seconds = sys.argv[1:4]
sys.argv = ['enforce.py', *(f'{built}/{n}' for n in ('vitals-guard', 'vitals-host', 'spin')), '--seconds', seconds]
a, b = src.index('scenes = [threading.Thread('), src.index('def guarded(')
MORE = '''
def z1(): lost_work('of a window that nobody waited for', ('unwaited', f'"{spin}" burn 1 & sleep 3'))
def z2(): lost_work('that lost its parent after the menu bar ended', ('host', f'sleep 4; sh -c \\'"{spin}" burn 1 & sleep 3\\'; sleep 170'), True)
def z3(): lost_work('that nobody saw before the menu bar ended', ('host', f'sleep 4; ("{spin}" burn 1 &); sleep 170'), True)
def own1(): helpers_of_their_own('work without a parent', f'(set -m; "{spin}" burn 1 &)')
def own2(): helpers_of_their_own('work below a lost shell', f'( (set -m; "{spin}" burn 1 & wait) & )')
def own_group(pause, ms=40):
    def scene():
        folder, adapter = folder_of_adapters()
        adapter('one', 1, f'#!/bin/bash\\nwhile read -r _; do ( (set -m; "{spin}" work {ms} /dev/null & wait) & ); {pause} echo fine; done\\n')
        app = subprocess.Popen([host, str(folder)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
        begin, said, most = time.monotonic(), [], 0
        def listen():
            for line in app.stdout: said.append((round(time.monotonic() - begin, 2), line.strip()[4:]))
        threading.Thread(target=listen, daemon=True).start()
        while time.monotonic() - begin < seconds:
            time.sleep(.2); most = max(most, len(session_of(app.pid)))
        app.communicate()
        print(f'      own group, {pause!r}, {ms} ms: {len(said)} lines, not fine: {[x for x in said if x[1] != "fine"]}, at most {most} processes', flush=True)
    return scene

def seldom(ms, pause):
    def scene():
        with Scene(f'notes=SCENE/used exec bash -c \\'while :; do ("{spin}" work {ms} "$notes" &); sleep {pause}; done\\'') as s:
            for k in range(3):
                time.sleep(25)
                (used, _, count), t = written(s.dir / 'used'), time.monotonic() - s.started
                print(f'      {ms} ms each {pause} s: {used:.1f} s in {t:.0f} s, {count} programs, guard {table()[s.guard.pid][1]:.2f} s', flush=True)
    return scene

'''
src = src[:a] + MORE + 'scenes=[threading.Thread(target=g) for g in (' + names + ',)]\n\n' + src[b:]
exec(compile(src, 'enforce.py', 'exec'))
