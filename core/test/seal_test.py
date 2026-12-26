#!/usr/bin/env python3
"""Pulls one stick out of the core and shows that the build falls over. Sealed.

    seal_test.py [CLANG++]

Works on a copy. For every sealed file it changes one byte and expects both guards of the seal to
refuse: the compiler (core/rule/seal.cpp) and core/seal.py. The unchanged copy has to pass both.
"""
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

compiler = sys.argv[1] if len(sys.argv) > 1 else 'clang++'
core = pathlib.Path(__file__).resolve().parents[1]
failures = 0


def compiles(copy):
    """True, or the compiler's message."""
    source = copy / 'rule/seal.cpp'
    probe = subprocess.run([compiler, '-std=c++20', '-x', 'c++', '-E', '-'], input='#if !defined(__has_embed)\n#error\n#endif\n',
                           capture_output=True, text=True)
    if probe.returncode != 0:   # a compiler from before #embed: the bytes put in by hand, as build.sh does
        source = copy / 'rule/expanded.cpp'
        source.write_text(subprocess.run([sys.executable, '-I', str(copy / 'seal.py'), '--expanded'],
                                         capture_output=True, text=True, check=True).stdout)
    run = subprocess.run([compiler, '-std=c++20', '-fsyntax-only', '-I', str(copy / 'rule/include'), '-I', str(copy / 'rule'), str(source)],
                         capture_output=True, text=True)
    if source.name == 'expanded.cpp':
        source.unlink()
    return True if run.returncode == 0 else run.stderr


def script(copy):
    run = subprocess.run([sys.executable, '-I', str(copy / 'seal.py')], capture_output=True, text=True)
    return True if run.returncode == 0 else run.stderr


def expect(ok, text):
    global failures
    if not ok:
        failures += 1
        print('FAIL  ' + text)


with tempfile.TemporaryDirectory() as folder:
    copy = pathlib.Path(folder) / 'core'
    shutil.copytree(core, copy, ignore=shutil.ignore_patterns('__pycache__', '.DS_Store'))
    for check in (compiles, script):
        answer = check(copy)
        expect(answer is True, f'the untouched core does not pass {check.__name__}: {answer}')
    files = re.findall(r'^#embed "([^"]+)"', (copy / 'rule/seal.cpp').read_text(), re.M)
    for name in files:
        file = (copy / 'rule' / name).resolve()
        before = file.read_bytes()
        file.write_bytes(before + b'\n')
        for check in (compiles, script):
            answer = check(copy)
            expect(answer is not True and 'CORE IS SEALED' in answer and 'adapters/README.md' in answer,
                   f'a changed {file.relative_to(copy.resolve())} passes {check.__name__}')
        file.write_bytes(before)
    for name in ('.DS_Store', '._main.c', 'main.c~', '.main.c.swp'):
        (copy / 'guard' / name).write_text('left behind\n')
    expect(script(copy) is True, 'what the Finder or an editor left behind stops the build')
    (copy / 'guard/faster.c').write_text('int x;\n')
    expect(script(copy) is not True, 'a new file in core/ passes')
    (copy / 'guard/faster.c').unlink()
    (copy / 'guard/main.c').rename(copy.parent / 'main.c')
    (copy / 'guard/main.c').symlink_to(copy.parent / 'main.c')
    expect(script(copy) is not True, 'a link in core/ passes')

if failures:
    sys.exit(1)
print(f'PASS  seal: one changed byte in any of the {len(files)} sealed files stops the build and names the adapter way')
