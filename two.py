import os, sys, concurrent.futures
other = os.environ['OTHER']
source = open(os.environ['ENFORCE']).read()
exec(compile(source[:source.index('def two_minutes')], 'enforce', 'exec'))
control = subprocess.Popen([spin, 'ticks', str(place / 'control')])
alone, guards, lock = True, {'before': guard, 'after': other}, threading.Lock()
def one(job):
    global guard
    kind, stall = job
    with lock:
        guard = guards[kind]
        scene = Scene(f'"{spin}" burn 1; true')
    with scene:
        begin, stopped = time.monotonic(), False
        while 'ended guest' not in scene.words() and time.monotonic() - begin < 300:
            if stall and not stopped and time.monotonic() - begin > 40:
                stopped = True
                os.kill(scene.guard.pid, signal.SIGSTOP); time.sleep(stall); os.kill(scene.guard.pid, signal.SIGCONT)
            time.sleep(0.5)
        took = time.monotonic() - begin
        trace = ' | '.join(l[6:] for l in scene.words().splitlines() if l.startswith('TRACE'))
        print(f'RESULT {kind:6} guard stopped for {stall} s: ended after {took:.0f} s, worst hiccup {hiccup():.2f} s :: {trace}', flush=True)
jobs = [(k, s) for s in (0, 0, 0, 3, 3, 3) for k in ('before', 'after')] * int(os.environ.get('TIMES', '3'))
with concurrent.futures.ThreadPoolExecutor(12) as pool: list(pool.map(one, jobs))
control.kill()
