#!/usr/bin/env python3
"""Runs adapters the way Vitals does and says what they cost.

    adapters/check.py [--host VITALS-HOST] [--seconds N] FOLDER...

FOLDER is one adapter, or a folder of adapters. Without --host it takes the one in the installed
Vitals. Ends with 1 when an adapter gives no answer or one that Vitals cannot show.
"""
import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import threading
import time

SHARE = 0.004          # of one core, for all adapters together (core/rule/include/vitals_core.h)
STATES = ('fine', 'look', 'broken', 'off')


def agents_problem(answer):
    """The rows of the agent list: a subagent never looks like a main agent (README.md)."""
    if answer.get('readable') is False:
        return 'has rows although the list could not be read' if answer.get('agents') else None
    if not isinstance(answer.get('agents'), list):
        return 'has no "agents"'
    for row in answer['agents']:
        kind, address, role = row.get('kind'), row.get('address'), row.get('role')
        named = [n for n in (address, row.get('parent')) if n is not None]
        if not all(isinstance(n, str) and re.fullmatch(r'@\S+', n) for n in named):
            return 'has an address that does not begin with @'
        if kind == 'subagent':
            if address is not None or role is not None or row.get('parent') is None:
                return 'has a subagent that is not shown under its main agent'
        elif kind != 'main':
            return 'has a row that is neither "main" nor "subagent"'
        elif address is None and (role is not None or not isinstance(row.get('pid'), int)):
            return 'has a main agent with neither address nor pid'
        elif role not in (None, 'orchestrator', 'worker'):
            return 'has a role that is neither "orchestrator" nor "worker"'
    return None


def problem(line, name=''):
    """Why Vitals cannot show this answer, or None."""
    if line.startswith('!'):
        return {'!late': 'took more than 5 seconds', '!costly': 'used more than 1 second of CPU time',
                '!memory': 'used too much memory'}.get(line, 'ended or failed')
    try:
        answer = json.loads(line)
    except ValueError:
        return f'is not JSON: {line[:60]}'
    if not isinstance(answer, dict) or not isinstance(answer.get('text'), str):
        return 'has no "text"'
    if answer.get('state', 'fine') not in STATES:
        return f'has a "state" that is none of {", ".join(STATES)}'
    if not all(isinstance(row, dict) and isinstance(row.get('text'), str) for row in answer.get('rows', [])):
        return 'has "rows" that are not objects with a "text"'
    return agents_problem(answer) if name == 'agents' else None


def ask(host, adapter, seconds, enough):
    """What it answers within `seconds`, at most about `enough` lines, and the CPU time of all that."""
    with tempfile.TemporaryDirectory() as folder:
        # Asked every second here, so that there is something to measure.
        place = pathlib.Path(folder) / adapter.name
        place.mkdir()
        (place / 'run').symlink_to((adapter / 'run').resolve())
        (place / 'every').write_text('1\n')
        process = subprocess.Popen([host, folder], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        lines, done = [], threading.Event()

        def read():
            for line in process.stdout:
                lines.append(line.rstrip('\n').split('\t', 1)[1])
                if len(lines) >= enough:
                    done.set()

        reader = threading.Thread(target=read)
        reader.start()
        done.wait(seconds)
        process.stdin.close()
        _, _, used = os.wait4(process.pid, 0)
        process.returncode = 0
        reader.join()
    return lines, used.ru_utime + used.ru_stime


def try_out(host, adapter, seconds, say):
    name = adapter.name
    every = adapter / 'every'
    wished = int(every.read_text()) if every.is_file() and every.read_text().strip().isdigit() else 60
    # Once until the first answer, once for longer: the difference is what an answer costs later on.
    runs = [None, None]
    threads = [threading.Thread(target=lambda k=k, n=n: runs.__setitem__(k, ask(host, adapter, seconds, n))) for k, n in ((0, 1), (1, 1000))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    (_, first), (answers, total) = runs
    good = [a for a in answers if problem(a, name) is None]
    if not good:
        say(f'FAIL  {name}: ' + (f'its answer {problem(answers[0], name)}' if answers else 'no answer'))
        return False
    cost = max(total - first, 0) / (len(good) - 1) if len(good) > 1 else total
    share = cost / wished
    text = f'ok    {name}: about {1000 * cost:.1f} ms CPU time per answer, every {wished} s'
    if share > SHARE:
        text += f'. That would be {100 * share:.1f} % of a core, so Vitals asks only about every {cost / SHARE:.0f} s'
    say(text)
    return True


def main():
    installed = pathlib.Path.home() / 'Applications/Vitals.app/Contents/MacOS/vitals-host'
    parser = argparse.ArgumentParser()
    parser.add_argument('--host', default=str(installed))
    parser.add_argument('--seconds', type=float, default=5)
    parser.add_argument('folder', nargs='+', type=pathlib.Path)
    options = parser.parse_args()
    adapters = []
    for folder in options.folder:
        adapters += [folder] if (folder / 'run').is_file() else sorted(p for p in folder.iterdir() if (p / 'run').is_file())
    results = {}

    def one(adapter):
        said = []
        ok = False
        if not re.fullmatch(r'[a-z0-9-]{1,63}', adapter.name):
            said.append(f'FAIL  {adapter.name}: a name is made of a to z, 0 to 9 and -')
        elif not os.access(adapter / 'run', os.X_OK):
            said.append(f'FAIL  {adapter.name}: chmod +x {adapter}/run')
        else:
            ok = try_out(options.host, adapter.resolve(), options.seconds, said.append)
        results[adapter] = ok, said

    threads = [threading.Thread(target=one, args=(a,)) for a in adapters]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    for adapter in adapters:
        print('\n'.join(results.get(adapter, (False, [f'FAIL  {adapter.name}']))[1]))
    return 0 if all(results.get(a, (False,))[0] for a in adapters) else 1


if __name__ == '__main__':
    sys.exit(main())
