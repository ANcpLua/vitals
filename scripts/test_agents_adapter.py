#!/usr/bin/env python3
"""The agent list (adapters/agents) on an invented mail database and invented sessions."""
import json
import os
import pathlib
import re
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
                        address TEXT DEFAULT '', oneshot INTEGER DEFAULT 0, signed_out REAL DEFAULT 0,
                        last_call REAL DEFAULT 0, ref TEXT DEFAULT '')""")
    later = time.time() + 600

    def register(ident, name, until=later, active=1, address='', oneshot=0, signed_out=0, silent=0, ref=''):
        with database:
            database.execute('REPLACE INTO peers VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                             (ident, name, name, '/example', active, until, address, oneshot, signed_out,
                              time.time() - silent, ref))

    summaries = sqlite3.connect(agy / 'conversation_summaries.db')
    summaries.execute('PRAGMA journal_mode=WAL')
    with summaries:
        summaries.execute('CREATE TABLE conversation_summaries(conversation_id TEXT, parent_conversation_id TEXT)')
        summaries.executemany('INSERT INTO conversation_summaries VALUES(?,?)', [(LEADER, ''), (CHILD, LEADER)])

    register('human:local', 'human')
    register('agy:' + LEADER, 'neon-example-1', address='orchestrator-0')
    register('agy:' + CHILD, 'neon-example-2', address='worker9')
    register('claude:' + WORKER, 'claude-example-1', address='worker-2', until=time.time() - 60, active=0)
    # A hosted chat keeps its inbox for a week. It is listed for two hours and working for ten minutes.
    week = time.time() + 7 * 86400
    register('cloud:example', 'cloud-example', until=week)
    register('cloud:quiet', 'cloud-quiet', until=week, silent=1200)
    register('cloud:over', 'cloud-over', until=week, silent=7300)
    register('claude:gone', 'claude-gone', signed_out=time.time())
    register('claude:once', 'claude-once', oneshot=1)
    register('claude:lapsed', 'claude-lapsed', until=time.time() - 60)

    def session(pid, ident, file=None, age=0, **more):
        (sessions / f'{file or pid}.json').write_text(json.dumps(
            {'pid': pid, 'sessionId': ident, 'kind': 'interactive', 'updatedAt': int(1000 * (time.time() - age)), **more}))

    def started(pid):
        return subprocess.check_output(['ps', '-o', 'lstart=', '-p', str(pid)], text=True, env={**environment, 'TZ': 'UTC', 'LC_ALL': 'C'}).strip()

    idle, spare, old, other = [subprocess.Popen(['sleep', '60']) for _ in range(4)]
    session(os.getpid(), WORKER)
    session(idle.pid, 'dddddddd-0000')
    session(spare.pid, 'eeeeeeee-0000', spare=True)
    session(2 ** 22 - 3, 'ffffffff-0000')       # a process that is long gone
    # Silent for days: the same process, or another one that was given the number of one that crashed.
    session(old.pid, '99999999-0000', age=3 * 86400, procStart=started(old.pid))
    session(other.pid, '88888888-0000', age=3 * 86400, procStart='Tue Nov 10 02:38:36 2026')

    found = rows()
    if set(found) != {'@orchestrator-0', '@worker-2', '@cloud-example', '@cloud-quiet', idle.pid, old.pid}:
        fail(f'wrong rows: {sorted(map(str, found))}')
    agents = ask()['agents']
    child = [a for a in agents if a['kind'] == 'subagent']
    if len(child) != 1 or child[0]['parent'] != '@orchestrator-0' or 'address' in child[0] or 'role' in child[0]:
        fail(f'a subagent looks like a main agent: {child}')
    leader = next(a for a in agents if a.get('address') == '@orchestrator-0')
    worker = found['@worker-2']
    if leader['role'] != 'orchestrator' or not leader['working'] or worker['role'] != 'worker' or worker['working'] or worker['pid'] != os.getpid():
        fail(f'wrong roles or states: {leader}, {worker}')
    if not found['@cloud-example']['working'] or found['@cloud-quiet']['working']:
        fail('a hosted chat works for ten minutes after its last call')
    if 'role' in found['@cloud-example'] or 'address' in found[idle.pid]:
        fail('a role or an address that nobody gave')

    # Each change is in the very next answer: signing in, a new name, a lapsed lease, an ended process.
    register('claude:dddddddd-0000', 'claude-new', address='worker-3')
    if '@worker-3' not in rows() or idle.pid in rows():
        fail('an agent that signed in still has only the button')
    register('agy:lapsing', 'neon-lapsing', until=time.time() + 2)
    if '@neon-lapsing' not in rows():
        fail('a new inbox is not listed')
    time.sleep(2.1)
    if '@neon-lapsing' in rows():
        fail('a lapsed lease stays')

    # A chat that was renamed while it is idle has its new name only in the session file.
    for name, address in (('worker-4', '@worker-4'), ('  Build & Test_2 ', '@Build-Test_2'), ('all', '@claude-new'),
                          ('claude-x-0123456789', '@claude-new'), ('Cloud-9', '@claude-new'), ('x' * 80, '@' + 'x' * 64),
                          ('w\u00f6rker', '@worker-3'), ('', '@worker-3')):
        session(idle.pid, 'dddddddd-0000', name=name)
        if address not in rows():
            fail(f'the chat {name!r} is not {address}: {sorted(map(str, rows()))}')
    # A session that was resumed can leave the record of its first process behind.
    session(idle.pid, 'dddddddd-0000', name='worker-5')
    session(old.pid, 'dddddddd-0000', file='1', age=60, name='worker-3')
    if rows().get('@worker-5', {}).get('pid') != idle.pid or '@worker-3' in rows():
        fail('the older record of a resumed session won')
    # The first process writes again.
    session(old.pid, 'dddddddd-0000', file='1', age=-60, name='worker-5')
    if rows()['@worker-5']['pid'] != old.pid:
        fail('of two processes of one session the one that wrote last is not shown')
    (sessions / '1.json').unlink()

    # Who `@orchestrator` is can be written as an address, as the original name and with a ref.
    register('claude:dddddddd-0000', 'claude-new', address='worker-5', ref='abcdef123456')
    register('agy:twin', 'neon-twin', address='worker-5')
    for said, leads in (('@cloud-example', '@cloud-example'), ('@claude-new', '@worker-5'), ('@worker-5 [abcdef]', '@worker-5'),
                        ('@cloud-example [0123ab]', '@cloud-example')):
        (state / 'orchestrator.json').write_text(json.dumps({'address': said}))
        chosen = [a for a in ask()['agents'] if a.get('role') == 'orchestrator' and a['address'] != '@orchestrator-0']
        if [a['address'] for a in chosen] != [leads] or (leads == '@worker-5' and chosen[0].get('pid') != idle.pid):
            fail(f'@orchestrator is {said}, and it shows {chosen}')
    (state / 'orchestrator.json').unlink()
    if any(a.get('role') == 'orchestrator' and a['address'] != '@orchestrator-0' for a in ask()['agents']):
        fail('@orchestrator stays after it was cleared')

    # agent-mail gives each chat a number and calls it by its role; what it was called before is kept with its names.
    with database:
        database.execute("CREATE TABLE names(n INTEGER, id TEXT, role TEXT DEFAULT '', boss TEXT DEFAULT '', since REAL, held INTEGER DEFAULT 1)")
        database.executemany('INSERT INTO names(n,id,role,since,held) VALUES(?,?,?,?,?)', [
            (7, 'claude:dddddddd-0000', 'Worker', 2, 1), (6, 'agy:' + LEADER, 'Chief', 1, 1),
            (5, 'agy:' + LEADER, 'Worker', 0, 0), (8, 'agy:twin', 'Worker', 1, 1), (0, 'agy:twin', '', 3, 1),
            (9, 'agy:twin/child', 'Worker', 1, 1)])
    register('agy:twin', 'neon-twin', address='Cordinator')
    found = rows()
    if {'@localWorker-07', '@localOrchestrator-06', '@Cordinator'} - set(found) or '@worker-5' in found:
        fail(f'the numbered names are not shown: {sorted(map(str, found))}')
    roles = {a.get('address'): a.get('role') for a in ask()['agents'] if a['kind'] == 'main'}
    if [roles[a] for a in ('@localWorker-07', '@localOrchestrator-06', '@Cordinator')] != ['worker', 'orchestrator', None]:
        fail(f'a wrong role: {found}')
    if [a['parent'] for a in ask()['agents'] if a['kind'] == 'subagent'] != ['@localOrchestrator-06']:
        fail('a subagent does not stand below the numbered name')
    with database:
        database.execute("UPDATE names SET role='Orchestrator' WHERE n=7")
    if rows().get('@localOrchestrator-07', {}).get('role') != 'orchestrator':
        fail('a new role is not in the next answer')
    # The number is the chat, whatever role stands before it.
    with database:
        database.execute("UPDATE names SET role='Worker'")
    for said, leads in (('@localOrchestrator-07', '@localWorker-07'), ('@worker-5', '@localWorker-07'), ('local-06', '@localWorker-06'),
                        ('@localOrchestrator-06', '@localWorker-06')):
        (state / 'orchestrator.json').write_text(json.dumps({'address': said}))
        roles = {a['address']: a.get('role') for a in ask()['agents'] if 'address' in a}
        if [a for a in ('@localWorker-06', '@localWorker-07') if roles[a] == 'orchestrator'] != [leads]:
            fail(f'@orchestrator is {said}, and the roles are {roles}')
    (state / 'orchestrator.json').unlink()
    # Row 0 names a session: the chat that no rule touches keeps its place under a new name, and has a number
    # again once agent-mail no longer holds that row for it.
    register('agy:twin', 'neon-twin', address='renamed')
    if '@renamed' not in rows() or '@localWorker-08' in rows():
        fail(f'the chat that no rule touches got a number with its new name: {sorted(map(str, rows()))}')
    with database:
        database.execute('UPDATE names SET held=0 WHERE n=0')
    if '@localWorker-08' not in rows():
        fail('a chat that gave up the place that no rule touches has no number')
    # The name a person gave stands in the number's place, as long as it reaches this chat alone. agy gives none itself.
    with database:
        database.execute('CREATE TABLE aliases(id TEXT, kind TEXT, address TEXT)')
        for column in ('chosen', 'cleared_at'):
            database.execute(f'ALTER TABLE peers ADD COLUMN {column} INTEGER NOT NULL DEFAULT 0')
    called = lambda: tuple(next(a['address'] for a in ask()['agents'] if a.get('session') == s) for s in ('dddddddd-0000', 'twin'))
    dino, neo = "WHERE id='claude:dddddddd-0000'", "WHERE id='agy:twin'"
    for change, shown in (
            (f"UPDATE peers SET address='automatic-title' {dino}", ('@localWorker-07', '@renamed')),
            (f"UPDATE peers SET address='dino', chosen=1 {dino}", ('@dino', '@renamed')),
            (f"UPDATE peers SET address='Dino' {neo}", ('@localWorker-07', '@localWorker-08')),
            (f"UPDATE peers SET cleared_at=1 {neo}", ('@dino', '@localWorker-08')),
            (f"UPDATE peers SET address='Neo', cleared_at=0 {neo}", ('@dino', '@Neo')),
            ("INSERT INTO aliases VALUES('agy:twin', 'name', 'DINO')", ('@localWorker-07', '@Neo')),
            ("UPDATE aliases SET kind='ref'", ('@dino', '@Neo')),
            (f"UPDATE peers SET label='dino' {neo}", ('@localWorker-07', '@Neo')),
            (f"UPDATE peers SET address='local-99' {dino}", ('@localWorker-07', '@Neo')),
            (f"UPDATE peers SET address='claude-new' {dino}", ('@localWorker-07', '@Neo')),
            (f"UPDATE peers SET address='Cordinator' {dino}", ('@localWorker-07', '@Neo')),
            (f"UPDATE peers SET address='dino-2' {dino}", ('@dino-2', '@Neo'))):
        with database:
            database.execute(change)
        if called() != shown:
            fail(f'after {change} the chats are {called()} and not {shown}')
    if rows()['@dino-2']['role'] != 'worker':
        fail('a chat that a person named has lost its role')
    for said in ('@dino-2', '@localOrchestrator-07'):
        (state / 'orchestrator.json').write_text(json.dumps({'address': said}))
        if rows()['@dino-2']['role'] != 'orchestrator':
            fail(f'@orchestrator is {said}, and the chat with that name or number is not shown as it')
    (state / 'orchestrator.json').unlink()
    with database:
        for column in ('chosen', 'cleared_at'):
            database.execute(f'ALTER TABLE peers DROP COLUMN {column}')
    if called() != ('@localWorker-07', '@localWorker-08'):
        fail(f'without the column an agent-mail from before 2026-12-31 has, the chats are {called()}')
    # Three programs that share no code have this rule.
    rules = [re.search(r"\(id LIKE 'agy:%' OR chosen\).*?lower\(aliases\.address\)\)+", re.sub(r'[\s"\\]+', ' ', (root / place).read_text()))[0].rstrip(')')
             for place in ('adapters/agents/run.c', 'adapters/owners/run', 'Sources/VitalsKernel/MailQueueStore.swift')]
    if len(set(rules)) != 1:
        fail('the rule for the name a person gave is not the same in:\n' + '\n'.join(rules))
    with database:
        database.execute('DROP TABLE names')
        # The relay numbers the hosted chats.
        database.execute("ALTER TABLE peers ADD COLUMN hosted_address TEXT NOT NULL DEFAULT ''")
        database.execute("UPDATE peers SET hosted_address='cloud-07' WHERE id='cloud:quiet'")
    if '@cloud-07' not in rows() or '@cloud-quiet' in rows() or '@cloud-example' not in rows():
        fail(f'a hosted chat does not go by its number: {sorted(map(str, rows()))}')
    with database:
        database.execute('ALTER TABLE peers DROP COLUMN hosted_address')
    # It stops working ten minutes after its last call, also when nobody writes to the database then.
    register('cloud:example', 'cloud-example', until=week, silent=598)
    if not rows()['@cloud-example']['working']:
        fail('a hosted chat rests before its ten minutes are over')
    time.sleep(2.1)
    if rows()['@cloud-example']['working']:
        fail('a hosted chat works on after its ten minutes')

    # agy's own database: a child that only appears there later, no agy that has it open (then its -wal and -shm
    # files are gone), one that cannot be read, and an agy that starts again.
    register('agy:LATER', 'neon-later')
    if '@neon-later' not in rows():
        fail('an agy chat is not listed')
    with summaries:
        summaries.execute('INSERT INTO conversation_summaries VALUES(?,?)', ('later', LEADER))
    if '@neon-later' in rows():
        fail('a subagent stays a main agent until the mail list changes')
    summaries.close()
    copy = sqlite3.connect(home / 'copy.db')
    copy.execute('PRAGMA journal_mode=WAL')
    with copy:
        copy.execute('CREATE TABLE conversation_summaries(conversation_id TEXT, parent_conversation_id TEXT)')
        copy.executemany('INSERT INTO conversation_summaries VALUES(?,?)', [(CHILD, LEADER), ('later', LEADER)])
    copy.close()
    for rest in ('-wal', '-shm'):
        (agy / f'conversation_summaries.db{rest}').unlink(missing_ok=True)
        if (home / f'copy.db{rest}').exists():
            fail('the copy has a -wal or -shm file, so this proves nothing')
    (home / 'copy.db').rename(agy / 'conversation_summaries.db')
    register('agy:unrelated', 'neon-unrelated')
    if '@neon-later' in rows() or '@neon-unrelated' not in rows():
        fail('a subagent turns into a main agent when agy has closed its database')
    kept = (agy / 'conversation_summaries.db').read_bytes()
    (agy / 'conversation_summaries.db').write_bytes(b'not a database' * 100)
    register('agy:' + CHILD, 'neon-example-2', address='worker-8')
    if '@worker-8' in rows() or '@neon-later' in rows():
        fail('a subagent turns into a main agent while the database of agy cannot be read')
    (agy / 'conversation_summaries.db').write_bytes(kept)
    if '@worker-8' in rows() or '@neon-later' in rows():
        fail('a subagent looks like a main agent')
    summaries = sqlite3.connect(agy / 'conversation_summaries.db')
    with summaries:
        summaries.execute('INSERT INTO conversation_summaries VALUES(?,?)', ('unrelated', LEADER))
    if '@neon-unrelated' in rows():
        fail('a subagent of an agy that started again looks like a main agent')

    idle.kill()
    idle.wait()
    register('claude:dddddddd-0000', 'claude-new', until=time.time() - 1, address='worker-5')
    if any(a.get('pid') == idle.pid for a in ask()['agents']):
        fail('an ended process stays')
    for process in (spare, old, other):
        process.kill()
        process.wait()

    for _ in range(300):
        ask()
    for k in range(100):
        register('claude:' + WORKER, 'claude-example-1', address=f'worker-{k}')
        ask()
    adapter.stdin.close()
    _, _, used = os.wait4(adapter.pid, 0)
    adapter.returncode = 0
    cost = 1000 * (used.ru_utime + used.ru_stime) / 400
    # An efficiency core takes up to six times as long, so on the Mac the figure is only told.
    if cost > 5 and os.environ.get('CI'):
        fail(f'an answer costs {cost:.1f} ms of CPU time, more than the 5 that three seconds need')
    print(f'ok    the agent list: main agents, subagents, sign-ins and lapses; {cost:.2f} ms CPU time per answer')
