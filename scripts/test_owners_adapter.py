#!/usr/bin/env python3
"""The owners (adapters/owners) on invented lists."""
import json
import os
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import time

root = pathlib.Path(__file__).resolve().parents[1]
program = pathlib.Path(sys.argv[1]).resolve() / 'owners/run'     # sys.argv[1]: where adapters/build.sh wrote
sys.path.insert(0, str(root / 'adapters'))
sys.dont_write_bytecode = True
from check import problem  # noqa: E402

with tempfile.TemporaryDirectory() as home:
    lists = pathlib.Path(home) / 'Library/Application Support/Vitals/checklists'
    lists.mkdir(parents=True)
    adapter = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env={'HOME': home, 'PATH': '/usr/bin:/bin'})

    def write(name, title, *lines):
        (lists / name).write_text(json.dumps({'title': title, 'items': [{'text': line, 'done': True} for line in lines]}, ensure_ascii=False), encoding='utf-8')

    def expect(text, state, badge=None, rows=None):
        adapter.stdin.write('now\n')
        adapter.stdin.flush()
        line = adapter.stdout.readline().rstrip('\n')
        answer = json.loads(line)
        got = (problem(line, 'owners'), answer['text'], answer['state'], answer.get('badge'), rows and [(r['text'], r['detail']) for r in answer['rows']])
        assert got == (None, text, state, badge, rows), f'the owners say {got}'

    expect('No checklist is titled Owner', 'off')
    write('a.json', 'Owner of the snow shovels', 'Shovel · Owner: @nobody since 1.1.')
    expect('No checklist is titled Owner', 'off')
    write('b.json', 'Owner', 'Legende: one line for each product, „Owner: @name seit TT.MM.“ or none')
    expect('The list Owner has no product yet', 'fine')
    write('b.json', 'Owner', 'Legend · Owner: @name since 1.1.', 'Shovels (example/snow, tools) · Owner: @worker-7 (once @worker-3) seit 26.12. (bis 07:01 @old) · Gilt: sharp · Offen: a new "handle"',
          'Salt · two signs: Owner: Alexander (@human) since 1.1. (thread) and @cloud-2 since 2.1.')
    expect('2 products, each with an owner', 'fine', None, [('Shovels: @worker-7', 'since 26.12. · Open: a new "handle"'), ('Salt: Alexander and @cloud-2', 'since 1.1. and 2.1.')])
    write('b.json', 'Owner', 'Shovels · Owner: @worker-7 since 26.12.', 'Salt · hat noch keinen Owner, zuletzt @cloud-2 bis 3.1. · Offen: who buys it?')
    expect('1 of 2 products without an owner', 'look', 1, [('Salt: no owner', 'Open: who buys it?'), ('Shovels: @worker-7', 'since 26.12.')])
    (lists / 'b.json').write_text('{"title": "Owner", "items": [', encoding='utf-8')
    expect('The list Owner cannot be read', 'broken')
    os.replace(lists / 'a.json', lists / 'b.json')
    write('c.json', 'Owner', 'Salt · Owner: @cloud-2 since 2.1.')
    expect('1 product, with an owner', 'fine', None, [('Salt: @cloud-2', 'since 2.1.')])

    # Who was last heard when, from an invented mail database. Until now there was none, and nobody was called quiet.
    state = pathlib.Path(home) / '.local/state/agent-mail'
    state.mkdir(parents=True)
    now = time.time()
    database = sqlite3.connect(state / 'mail.sqlite')
    database.executescript("""CREATE TABLE peers(id TEXT, name TEXT, address TEXT DEFAULT '', hosted_address TEXT DEFAULT '', until REAL, last_call REAL DEFAULT 0, signed_out REAL DEFAULT 0);
                              CREATE TABLE names(n INTEGER, id TEXT, role TEXT DEFAULT ''); CREATE TABLE aliases(id TEXT, kind TEXT, address TEXT)""")
    database.executemany('INSERT INTO peers VALUES(?,?,?,?,?,?,?)', [
        ('cloud:a', 'cloud-a', '', 'cloud-2', now + 9e5, now - 5 * 86400, 0), ('cloud:b', 'cloud-b', '', 'cloud-3', now + 9e5, now - 86400, 0),
        ('claude:c', 'claude-c', 'Shoveler', '', now + 600, 0, 0), ('claude:d', 'claude-d', '', '', now + 600, 0, now - 3 * 86400)])
    database.executemany('INSERT INTO names VALUES(?,?,?)', [(7, 'claude:c', 'Orchestrator'), (8, 'claude:d', 'Worker')])
    database.execute("INSERT INTO aliases VALUES('claude:c', 'name', 'digger')")
    database.commit()
    day = lambda ago: '{0.tm_mday}.{0.tm_mon}.'.format(time.localtime(now - ago * 86400))
    write('c.json', 'Owner', 'Salt · Owner: @cloud-2 since 2.1.', 'Sand · Owner: @cloud-b since 2.1.', 'Ice · Owner: @localWorker-07 since 2.1.', 'Snow · Owner: @localWorker-08 since 2.1.',
          'Shovels · Owner: @digger since 2.1.', 'Boots · Owner: @long-gone since 2.1.', 'Hats · Owner: Alexander since 2.1.')
    def seven(ice):
        expect('7 products, each with an owner, 3 quiet for days', 'fine', None, [
            ('Salt: @cloud-2', f'since 2.1. · last heard {day(5)}'), ('Sand: @cloud-b', 'since 2.1.'), (f'Ice: {ice}', 'since 2.1.'), ('Snow: @localWorker-08', f'since 2.1. · last heard {day(3)}'),
            ('Shovels: @digger', 'since 2.1.'), ('Boots: @long-gone', 'since 2.1. · not on the mail list'), ('Hats: Alexander', 'since 2.1.')])
    seven('@localWorker-07')
    # agent-mail says since 2026-12-31 which name a person gave: a sign with the number shows it.
    for column in ('names ADD held INTEGER DEFAULT 1', 'peers ADD label TEXT', 'peers ADD cleared_at REAL DEFAULT 0', 'peers ADD chosen INTEGER DEFAULT 0'):
        database.execute(f'ALTER TABLE {column}')
    seven('@localWorker-07')
    database.execute("UPDATE peers SET chosen=1 WHERE id='claude:c'")
    database.commit()
    seven('@Shoveler')
    # A name goes on to the next chat. Whoever has it now counts, in whatever order the two stand, and then the one heard last.
    database.executemany('INSERT INTO peers(id, name, address, until, signed_out) VALUES(?,?,?,?,?)', [
        ('claude:e', 'claude-e', 'Skater', now + 600, 0), ('claude:f', 'claude-f', 'skater', now - 4 * 86400, 0),
        ('claude:g', 'claude-g', 'Sledger', now + 600, now - 3 * 86400), ('claude:h', 'claude-h', 'sledger', now + 600, now - 5 * 86400)])
    database.commit()
    write('c.json', 'Owner', 'Skates · Owner: @skater since 2.1.', 'Sledges · Owner: @sledger since 2.1.', 'Ice · hat noch keinen Owner')
    expect('1 of 3 products without an owner, 1 quiet for days', 'look', 1, [
        ('Ice: no owner', ''), ('Skates: @skater', 'since 2.1.'), ('Sledges: @sledger', f'since 2.1. · last heard {day(3)}')])
    adapter.stdin.close()
    adapter.wait(5)
print('ok    the owners: found by title, read in German and English, a product without one counts, who is quiet is named, and a number is the name a person gave')
