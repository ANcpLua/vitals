"""Nothing that can have the keyboard is ever held (SIGSTOP).

A held program keeps the keyboard, and then nobody can type in any app: Alexander's Mac on
2026-12-29. Only the sealed core may hold something, a helper or an adapter without a window, and
core/test/enforce.py sees that the menu bar never is. Everything else here cannot send the signal.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
HOLDS = re.compile(r'\bSIGSTOP\b|-(?:s\s+)?(?:SIG)?STOP\b')
TEXT = {'.swift', '.c', '.h', '.cpp', '.py', '.sh', '.ts', '.rs', ''}
# The selftest holds a child of its own, a `sleep`, to see that Resume lets it go on, and the probe an invented Vitals
# in CI, to see that the Notruf ends it.
MAY = {'Sources/selftest/main.swift', 'notruf/probe.sh', 'scripts/test_nothing_is_held.py'}


def code():
    for folder in ('Sources', 'adapters', 'scripts', 'sketch-mouse', 'examples', 'notruf'):
        for path in sorted((ROOT / folder).rglob('*')):
            if path.is_file() and path.suffix in TEXT and path.relative_to(ROOT).as_posix() not in MAY:
                yield path
    yield from (ROOT / name for name in ('install.sh', 'pack.sh'))


def held(text):
    return [line.strip() for line in text.splitlines() if HOLDS.search(line)]


class NothingIsHeld(unittest.TestCase):
    def test_the_search_finds_the_signal(self):
        for line in ('kill(pid, SIGSTOP)', 'kill -STOP 12', 'kill -s STOP 12', 'os.kill(pid, signal.SIGSTOP)'):
            self.assertTrue(held(line), line)
        for line in ('SIGCONT', 'watch.stop()', 'full stop', 'SSTOP'):
            self.assertFalse(held(line), line)

    def test_no_code_outside_the_core_can_hold_a_program(self):
        files = list(code())
        self.assertGreater(len(files), 100, 'the search looks in the wrong place')
        found = [f'{path.relative_to(ROOT)}: {line}' for path in files for line in held(path.read_text(errors='replace'))]
        self.assertFalse(found, 'A held program with the keyboard keeps it, and nobody can type. Slow it down or end it.')


if __name__ == '__main__':
    unittest.main()
