#!/usr/bin/env python3
"""Runs adapters the way Vitals does and says what they cost.

    adapters/check.py [--host VITALS-HOST] [--seconds N] FOLDER...

FOLDER is one adapter, or a folder of adapters. A `run.c` is compiled as the build does it. Without
--host it takes the one in the installed Vitals. Ends with 1 when an adapter gives no answer or one
that Vitals cannot show, and when there is none in FOLDER.
"""
import argparse
import json
import os
import pathlib
import re
import signal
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
        return {'!late': 'took more than 5 seconds', '!costly': 'used more than 1 second of CPU time or started more than 32 programs',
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
    if not re.fullmatch(r'\d{1,6}', str(answer.get('badge', 0))):
        return 'has a "badge" that is not a count'
    return agents_problem(answer) if name == 'agents' else None


def end_group(pid):
    try:
        os.killpg(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):     # macOS says the latter when all of them have ended
        pass


def ask(command, seconds, enough, question=''):
    """What it writes within `seconds`, at most about `enough` lines, and the CPU time of all that."""
    process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True)
    lines, done = [], threading.Event()

    def put():
        try:
            process.stdin.write(question)
            process.stdin.flush()
        except (OSError, ValueError):
            pass

    def read():
        for line in process.stdout:
            lines.append(line.rstrip('\n'))
            if len(lines) >= enough:
                break
            put()
        done.set()

    put()
    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    done.wait(seconds)
    try:
        process.stdin.close()
    except OSError:
        pass
    if question:
        end_group(process.pid)
    _, _, used = os.wait4(process.pid, 0)
    process.returncode = 0
    end_group(process.pid)      # what it left behind may hold its output open
    reader.join(5)
    return lines, used.ru_utime + used.ru_stime


def through_the_host(host, adapter, seconds):
    with tempfile.TemporaryDirectory() as folder:
        place = pathlib.Path(folder) / adapter.name
        place.mkdir()
        (place / 'run').symlink_to((adapter / 'run').resolve())
        (place / 'every').write_text('1\n')
        lines, _ = ask([host, folder], seconds, 3)
        return [line.split('\t', 1)[-1] for line in lines]


def try_out(host, adapter, seconds, say):
    name = adapter.name
    every = adapter / 'every'
    wished = int(every.read_text()) if every.is_file() and every.read_text().strip().isdigit() else 60
    program = [str((adapter / 'run').resolve())]
    # As Vitals asks it, and directly: once for one answer and once for up to fifty, one after the
    # other. The difference is what an answer costs once the program runs.
    jobs = [lambda: through_the_host(host, adapter, seconds), lambda: ask(program, seconds, 1, 'now\n'), lambda: ask(program, seconds, 50, 'now\n')]
    found = [None] * len(jobs)
    refused = []

    def run(k):
        try:
            found[k] = jobs[k]()
        except OSError as error:
            refused.append(error.strerror)

    threads = [threading.Thread(target=run, args=(k,)) for k in range(len(jobs))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    if refused:
        say(f'FAIL  {name}: cannot be started: {refused[0]}. Is the first line of `run` #!/bin/sh, or another program that is there?')
        return False
    answers, (_, first), (many, total) = found
    good = [a for a in answers if problem(a, name) is None]
    if not good:
        say(f'FAIL  {name}: ' + (f'its answer {problem(answers[0], name)}' if answers else 'no answer'))
        return False
    cost = max(total - first, 0) / (len(many) - 1) if len(many) > 1 else first
    share = cost / wished
    about = f'about {1000 * cost:.0f}' if cost >= 0.0015 else 'about 1' if cost >= 0.0005 else 'under 0.5'
    text = f'ok    {name}: {about} ms CPU time per answer, every {wished} s'
    if share > SHARE:
        text += f'. That would be {100 * share:.1f} % of a core, so Vitals asks only about every {cost / SHARE:.0f} s'
    say(text)
    return True


def found_in(folder, built):
    """The adapters in FOLDER as Vitals runs them. What has only a `run.c` is compiled into `built`."""
    def program(place):
        return next((p for p in (place / 'run', place / 'run.c') if p.is_file()), None)

    if not folder.is_dir():
        raise ValueError('is not a folder')
    places = [folder] if program(folder) else sorted(p for p in folder.iterdir() if program(p))
    if not places:
        raise ValueError('has no adapter in it, that is a folder with a program `run` or `run.c`')
    for place in places:
        if program(place).name == 'run':
            yield place
        elif subprocess.run([pathlib.Path(__file__).with_name('build.sh'), built, place.resolve()]).returncode:
            raise ValueError(f'has a {place.name}/run.c that does not compile')
        else:
            yield pathlib.Path(built) / place.resolve().name


def main():
    installed = pathlib.Path.home() / 'Applications/Vitals.app/Contents/MacOS/vitals-host'
    parser = argparse.ArgumentParser()
    parser.add_argument('--host', default=str(installed))
    parser.add_argument('--seconds', type=float, default=5)
    parser.add_argument('folder', nargs='+', type=pathlib.Path)
    options = parser.parse_args()
    if not os.access(options.host, os.X_OK):
        print(f'FAIL  vitals-host is not at {options.host}. Install Vitals, or build it with core/build.sh DIRECTORY and give --host DIRECTORY/vitals-host')
        return 1
    with tempfile.TemporaryDirectory() as built:
        adapters = []
        for folder in options.folder:
            try:
                adapters += found_in(folder, built)
            except ValueError as error:
                print(f'FAIL  {folder} {error}')
                return 1
        return try_all(adapters, options)


def try_all(adapters, options):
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
