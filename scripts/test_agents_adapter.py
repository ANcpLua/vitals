#!/usr/bin/env python3
"""The agent list (adapters/agents) on an invented mail database and invented sessions."""
import json
import os
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import time

root = pathlib.Path(__file__).resolve().parents[1]
program = pathlib.Path(sys.argv[1]).resolve() / 'agents/run'     # sys.argv[1]: where adapters/build.sh wrote
sys.path.insert(0, str(root / 'adapters'))
sys.dont_write_bytecode = True
from check import problem  # noqa: E402

LEADER, WORKER, CHILD = 'aaaaaaaa-0000', 'bbbbbbbb-0000', 'cccccccc-0000'


def fail(text):
    sys.exit('FAIL  the agent list: ' + text)


with tempfile.TemporaryDirectory() as folder:
    home = pathlib.Path(folder)
    state, sessions, agy = home / '.local/state/agent-mail', home / '.claude/sessions', home / '.gemini/antigravity-cli'
    for place in (state, sessions, agy):
        place.mkdir(parents=True)
    environment = {'HOME': folder, 'PATH': '/usr/bin:/bin'}
    adapter = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=environment)

    def ask():
        adapter.stdin.write('now\n')
        adapter.stdin.flush()
        line = adapter.stdout.readline().rstrip('\n')
        if problem(line, 'agents'):
            fail(f'the answer {problem(line, "agents")}: {line}')
        return json.loads(line)

    def rows():
        return {a.get('address') or a.get('parent') or a['pid']: a for a in ask()['agents']}

    if ask()['readable'] is not False:
        fail('a missing database is not an empty list')
    database = sqlite3.connect(state / 'mail.sqlite')
    database.execute('PRAGMA journal_mode=WAL')
    if ask()['readable'] is not False:
        fail('a database without the table is not an empty list')
    database.execute("""CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL,
                        address TEXT DEFAULT '', oneshot INTEGER DEFAULT 0, signed_out REAL DEFAULT 0)""")
    later = time.time() + 600

    def register(ident, name, until=later, active=1, address='', oneshot=0, signed_out=0):
        with database:
            database.execute('REPLACE INTO peers VALUES(?,?,?,?,?,?,?,?,?)',
                             (ident, name, name, '/example', active, until, address, oneshot, signed_out))

    summaries = sqlite3.connect(agy / 'conversation_summaries.db')
    with summaries:
        summaries.execute('CREATE TABLE conversation_summaries(conversation_id TEXT, parent_conversation_id TEXT)')
        summaries.executemany('INSERT INTO conversation_summaries VALUES(?,?)', [(LEADER, ''), (CHILD, LEADER)])

    register('human:local', 'human')
    register('agy:' + LEADER, 'neon-example-1', address='orchestrator1')
    register('agy:' + CHILD, 'neon-example-2', address='worker9')
    register('claude:' + WORKER, 'claude-example-1', address='worker2', until=time.time() - 60, active=0)
    register('cloud:example', 'cloud-example')
    register('claude:gone', 'claude-gone', signed_out=time.time())
    register('claude:once', 'claude-once', oneshot=1)
    register('claude:lapsed', 'claude-lapsed', until=time.time() - 60)

    def session(pid, ident, **more):
        (sessions / f'{pid}.json').write_text(json.dumps({'pid': pid, 'sessionId': ident, 'kind': 'interactive', **more}))

    idle = subprocess.Popen(['sleep', '60'])
    spare = subprocess.Popen(['sleep', '60'])
    session(os.getpid(), WORKER)
    session(idle.pid, 'dddddddd-0000')
    session(spare.pid, 'eeeeeeee-0000', spare=True)
    session(2 ** 22 - 3, 'ffffffff-0000')       # a process that is long gone

    found = rows()
    if set(found) != {'@orchestrator1', '@worker2', '@cloud-example', idle.pid}:
        fail(f'wrong rows: {sorted(map(str, found))}')
    agents = ask()['agents']
    child = [a for a in agents if a['kind'] == 'subagent']
    if len(child) != 1 or child[0]['parent'] != '@orchestrator1' or 'address' in child[0] or 'role' in child[0]:
        fail(f'a subagent looks like a main agent: {child}')
    leader = next(a for a in agents if a.get('address') == '@orchestrator1')
    worker = found['@worker2']
    if leader['role'] != 'orchestrator' or not leader['working'] or worker['role'] != 'worker' or worker['working'] or worker['pid'] != os.getpid():
        fail(f'wrong roles or states: {leader}, {worker}')
    if 'role' in found['@cloud-example'] or 'address' in found[idle.pid]:
        fail('a role or an address that nobody gave')

    # Each change is in the very next answer: signing in, a new name, a lapsed lease, an ended process.
    register('claude:dddddddd-0000', 'claude-new', address='worker3')
    if '@worker3' not in rows() or idle.pid in rows():
        fail('an agent that signed in still has only the button')
    (state / 'orchestrator.json').write_text('{"address": "@cloud-example"}')
    register('cloud:example', 'cloud-example', until=time.time() + 0.3)
    if rows()['@cloud-example'].get('role') != 'orchestrator':
        fail('@orchestrator is not known')
    time.sleep(0.4)
    if '@cloud-example' in rows():
        fail('a lapsed lease stays')
    idle.kill()
    idle.wait()
    register('claude:dddddddd-0000', 'claude-new', until=time.time() - 1, address='worker3')
    if '@worker3' in rows():
        fail('an ended process stays')
    spare.kill()
    spare.wait()

    for _ in range(300):
        ask()
    for k in range(100):
        register('claude:' + WORKER, 'claude-example-1', address=f'worker{k}')
        ask()
    adapter.stdin.close()
    _, _, used = os.wait4(adapter.pid, 0)
    adapter.returncode = 0
    cost = 1000 * (used.ru_utime + used.ru_stime) / 400
    if cost > 5:
        fail(f'an answer costs {cost:.1f} ms of CPU time, more than the 5 that three seconds need')
    print(f'ok    the agent list: main agents, subagents, sign-ins and lapses; {cost:.2f} ms CPU time per answer')
