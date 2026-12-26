"""Probe: does the guard charge an ended child twice when its parent waits late? Usage as enforce.py, plus the path of enforce.py in ENFORCE."""
import os, random, sys
source = open(os.environ['ENFORCE']).read()
cut = source.index('def charged_once')
exec(compile(source[:cut], 'enforce', 'exec'))
control = subprocess.Popen([spin, 'ticks', str(place / 'control')])
alone = True

def one(kind):
    with Scene(itself=['tools', '700']) as scene:
        app, end, times = scene.app.pid, time.monotonic() + (75 if kind == 'long' else 25), 0
        while time.monotonic() < end:
            if kind in ('plain', 'long', 'rest'): time.sleep(0.2); continue
            rows = table()
            tools = [p for p, r in rows.items() if r[0] == app]
            if not tools: time.sleep(0.02); continue
            tool = tools[0]
            who = tool if kind == 'tool' else app
            if kind == 'tool' and not [p for p, r in rows.items() if r[0] == tool]: time.sleep(0.02); continue
            try: os.kill(who, signal.SIGSTOP)
            except ProcessLookupError: continue
            time.sleep(4 if kind != 'quick' else random.uniform(0.05, 1.5))   # its child ends meanwhile, and the guard looks
            try: os.kill(who, signal.SIGCONT)
            except ProcessLookupError: continue
            times += 1
            time.sleep(1.0 if kind != 'quick' else random.uniform(0.05, 1.0))
        if kind == 'rest':      # nothing is under way when the figures are taken
            os.kill(app, signal.SIGSTOP)
            time.sleep(3)
        rows = table()
        own = rows[scene.guard.pid][1]
        booked = scene.booked()
        rows = table()
        parts = [round(rows[p][1], 2) for p in descendants(app, rows) if p != app]
        waited = scene.close()
        words = [l for l in scene.words().splitlines() if l.startswith('T ')]
        print(f'{kind} app {app}\n' + '\n'.join(kind + ' ' + l for l in words[:90] + words[-6:]), flush=True)
        used = sum(parts) + waited
        print(f'{kind:6} stopped {times} times: used {used:.2f}, guard itself {own:.2f}, booked {booked:.2f}, too much {booked - used - own:+.2f}, waited for {waited:.2f}, still there {parts}', flush=True)

import concurrent.futures
kinds = ['rest', 'tool']
with concurrent.futures.ThreadPoolExecutor(int(os.environ.get('AT_ONCE', '3'))) as pool: list(pool.map(one, kinds))
control.kill()
