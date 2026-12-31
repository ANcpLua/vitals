#!/usr/bin/env python3
"""The owners (adapters/owners) on invented lists."""
import json
import os
import pathlib
import subprocess
import sys
import tempfile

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
        if got != (None, text, state, badge, rows):
            sys.exit(f'FAIL  the owners:\n  got      {got}\n  expected {(None, text, state, badge, rows)}')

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
    adapter.stdin.close()
    adapter.wait(5)
print('ok    the owners: found by title, read in German and English, and a product without one counts')
