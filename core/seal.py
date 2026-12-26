#!/usr/bin/env python3
"""Checks the seal of the core without a compiler, and says what to do when it is broken. Sealed.

    core/seal.py            exit 0 when core/ is as sealed, 1 with the way out when it is not
    core/seal.py --break    writes a new seal. Alexander's step, see docs/definition-of-done.md.
    core/seal.py --expanded prints rule/seal.cpp with the bytes in place, for compilers without #embed
"""
import fnmatch
import pathlib
import re
import sys

CORE = pathlib.Path(__file__).resolve().parent
SEAL = CORE / 'rule/SEAL.h'
# What the Finder, a copy to another disk and editors leave behind. No build reads any of it.
LITTER = ('.DS_Store', '._*', '*~', '.*.sw?')

MESSAGE = """
THE VITALS CORE IS SEALED.

{reason}

The core decides what Vitals may cost: at most 5 % of one CPU core and 500 MB, for all of it. It
stays as it is, so that no feature can make Vitals slow. This build stops here. The version that
is installed on the Mac keeps running.

  1. Undo the change:   git restore --source=origin/main --staged --worktree -- core/
                        and move any new file out of core/
  2. Add your feature:  adapters/README.md  (a folder with two small files, in any language)

Do not edit core/rule/SEAL.h. Only Alexander breaks the seal.
"""


def sealed_files():
    listed = re.findall(r'^#embed "([^"]+)"', (CORE / 'rule/seal.cpp').read_text(), re.M)
    return [(CORE / 'rule' / name).resolve() for name in listed]


def digest(files):
    total, mask = 14695981039346656037, (1 << 64) - 1
    for file in files:
        data = file.read_bytes()
        for byte in data:
            total = ((total ^ byte) * 1099511628211) & mask
        total = ((total ^ len(data)) * 1099511628211) & mask
    return total


def broken():
    """Why the seal does not hold, or None."""
    files = sealed_files()
    missing = [f for f in files if not f.is_file()]
    if missing:
        return 'Missing: ' + ', '.join(str(f.relative_to(CORE.parent)) for f in missing)
    here = [f for f in sorted(CORE.rglob('*')) if '__pycache__' not in f.parts
            and not any(fnmatch.fnmatch(f.name, name) for name in LITTER)]
    links = [f for f in here if f.is_symlink()]
    if links:   # what it points to could be another file between this check and the build
        return 'Links in core/: ' + ', '.join(str(f.relative_to(CORE.parent)) for f in links)
    known = set(files) | {SEAL}
    extra = [f for f in here if f.is_file() and f not in known]
    if extra:
        return 'New files in core/: ' + ', '.join(str(f.relative_to(CORE.parent)) for f in extra)
    if f'{digest(files):#x}ull' not in SEAL.read_text():
        return 'A file in core/ is not the one that was sealed (git diff core/ shows which).'
    return None


def expanded():
    def bytes_of(match):
        return ','.join(str(b) for b in (CORE / 'rule' / match[1]).read_bytes())
    return re.sub(r'^#embed "([^"]+)"', bytes_of, (CORE / 'rule/seal.cpp').read_text(), flags=re.M)


def main():
    if sys.argv[1:] == ['--expanded']:
        print(expanded())
        return 0
    if sys.argv[1:] == ['--break']:
        text = SEAL.read_text()
        SEAL.write_text(re.sub(r'^#define VITALS_SEAL .*$', f'#define VITALS_SEAL {digest(sealed_files()):#x}ull', text, flags=re.M))
        print(f'New seal: {digest(sealed_files()):016x}. The installed guard keeps the old one until core/install-guard.sh runs.')
        return 0
    reason = broken()
    if reason:
        print(MESSAGE.format(reason=reason), file=sys.stderr)
        return 1
    print(f'PASS  seal: core/ is unchanged ({digest(sealed_files()):016x})')
    return 0


if __name__ == '__main__':
    sys.exit(main())
