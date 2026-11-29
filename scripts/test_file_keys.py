"""Exercise native key entry and agent discovery with a disposable Foundation home."""
from concurrent.futures import ThreadPoolExecutor
import errno
import json
import os
from pathlib import Path
import pty
import select
import signal
import stat
import subprocess
import sys
import tempfile
import termios
import time
import unittest


class FileKeys(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.fixture = Path(temp.name).resolve()
        self.directory = self.fixture / '.config/vitals'
        self.registry = self.directory / 'keys.json'
        self.backup = self.directory / 'keys.last-good.json'
        self.env = {'PATH': os.defpath, 'CFFIXED_USER_HOME': str(self.fixture)}
        # Confirm isolation before the first write, including when testing an installed bundle.
        probe = self.invoke()
        self.assertEqual(probe.returncode, 0)
        self.assertTrue(probe.stdout.startswith(b'register  none'))
        self.assertEqual(Path(probe.stdout.decode().strip().rsplit(' for ', 1)[-1]).resolve(), self.registry)
        self.assertFalse(self.registry.exists())

    def invoke(self, *args, data=b''):
        return subprocess.run([EXECUTABLE, 'keys', *args], input=data, cwd=self.fixture,
                              env=self.env, capture_output=True, timeout=15)

    def enter(self, name, keystrokes):
        pid, master = pty.fork()
        if pid == 0:
            os.chdir(self.fixture)
            original = termios.tcgetattr(0)
            # Keep a slave descriptor open to observe the tty after cancellation.
            signal.signal(signal.SIGINT, signal.SIG_IGN)
            result = subprocess.run([EXECUTABLE, 'keys', 'set', name], env=self.env)
            if termios.tcgetattr(0) != original:
                os._exit(125)
            os._exit(result.returncode if result.returncode >= 0 else 128 - result.returncode)
        output, started = bytearray(), False
        pending = memoryview(keystrokes)
        os.set_blocking(master, False)
        deadline = time.monotonic() + 10
        try:
            while True:
                left = deadline - time.monotonic()
                if left <= 0:
                    self.fail('Timed out in the terminal key prompt')
                readable, writable, _ = select.select([master], [master] if started and pending else [], [], left)
                if writable:
                    try:
                        written = os.write(master, pending[:1024])
                        pending = pending[written:]
                    except BlockingIOError:
                        pass
                if not readable:
                    continue
                try:
                    block = os.read(master, 4096)
                except BlockingIOError:
                    continue
                except OSError as error:
                    if error.errno == errno.EIO:
                        break
                    raise
                if not block:
                    break
                output.extend(block)
                if b'Key: ' in output:
                    started = True
            _, status = os.waitpid(pid, 0)
            pid = None
            self.assertTrue(started)
            self.assertFalse(pending)
            code = os.waitstatus_to_exitcode(status)
            self.assertNotEqual(code, 125, 'terminal settings were not restored')
            return code, bytes(output)
        finally:
            os.close(master)
            if pid is not None:
                try:
                    os.killpg(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                os.waitpid(pid, 0)

    def test_prompt_rotation_and_fresh_agent_lookup(self):
        name, first, rotated = 'anthropic-agents-token', b'fixture-initial', b'fixture-rotated'
        code, transcript = self.enter(name, first + b'\n')
        self.assertEqual(code, 0, transcript)
        self.assertNotIn(first, transcript)
        token = self.directory / name
        def agent_lookup():
            lookup = self.invoke('path', name)
            self.assertEqual(lookup.returncode, 0, lookup.stderr)
            path = Path(lookup.stdout.decode().rstrip('\n'))
            self.assertTrue(path.is_absolute())
            self.assertEqual(path.resolve(), token)
            return path.read_bytes()
        self.assertEqual(agent_lookup(), first)
        metadata = self.registry.read_bytes()
        entry, = json.loads(metadata)['keys']
        self.assertEqual(entry['path'], '~/.config/vitals/' + name)
        self.assertIn('ANTHROPIC_API_KEY', entry['note'])
        self.assertNotIn(first, metadata)
        self.assertEqual(metadata, self.backup.read_bytes())
        for path in (token, self.registry, self.backup):
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        inode = token.stat().st_ino
        self.assertEqual(self.invoke('set', name, data=first+b'\r\n').returncode, 0)
        self.assertEqual(token.stat().st_ino, inode)
        with token.open('rb') as earlier_client:
            update = self.invoke('set', name, data=rotated)
            self.assertEqual(update.returncode, 0, update.stderr)
            self.assertNotIn(rotated, update.stdout + update.stderr)
            self.assertEqual(earlier_client.read(), first)
        self.assertEqual(agent_lookup(), rotated)
        for keys in (b'\n', b'\x03'):
            self.assertNotEqual(self.enter(name, keys)[0], 0)
        for bad in (b'', b'\n', b'one\ntwo', b'part\x00other', b'x'*16385):
            self.assertNotEqual(self.invoke('set', name, data=bad).returncode, 0)
        misuse = self.invoke('set', name, 'fixture-never-echo-an-argument')
        self.assertNotEqual(misuse.returncode, 0)
        self.assertNotIn(b'fixture-never-echo-an-argument', misuse.stdout + misuse.stderr)
        self.assertEqual(agent_lookup(), rotated)
        self.assertEqual(self.registry.read_bytes(), metadata)

    def test_existing_display_name_new_registration_and_retry(self):
        self.directory.mkdir(parents=True, mode=0o700)
        original = {'$schema': 'fixture-schema', 'futureField': {'retain': True}, 'keys': [
            {'name': 'Old display name', 'kind': 'file', 'path': '~/.config/vitals/./service-token',
             'note': 'Preserve the scope', 'url': 'https://example.com', 'futureField': [1, 2]},
            {'name': 'unrelated', 'kind': 'env', 'variable': 'EXAMPLE_TOKEN'}
        ]}
        self.registry.write_text(json.dumps(original))
        self.registry.chmod(0o600)
        self.assertEqual(self.invoke('set', 'service-token', data=b'fixture-service').returncode, 0)
        self.assertEqual(json.loads(self.registry.read_bytes()), original)
        self.assertEqual(Path(self.invoke('path', 'service-token').stdout.decode().strip()).resolve(), self.directory / 'service-token')
        # A committed file with a lost registration can be adopted on a replay.
        manual = self.directory / 'other-token'
        manual.write_bytes(b'fixture-original\n')
        manual.chmod(0o600)
        self.assertNotEqual(self.invoke('set', manual.name, data=b'fixture-different').returncode, 0)
        self.assertEqual(manual.read_bytes(), b'fixture-original\n')
        self.assertNotEqual(self.invoke('path', manual.name).returncode, 0)
        result = self.invoke('set', manual.name, '--variable', 'OTHER_TOKEN', data=manual.read_bytes())
        self.assertEqual(result.returncode, 0, result.stderr)
        after = json.loads(self.registry.read_bytes())
        new = after['keys'].pop()
        self.assertEqual(after, original)
        self.assertEqual(new, {'name':manual.name, 'kind':'file', 'path':'~/.config/vitals/'+manual.name,
                               'note':'Use as OTHER_TOKEN for the calling process.'})
        self.assertEqual(manual.read_bytes(), b'fixture-original')
        self.assertEqual(self.backup.read_bytes(), self.registry.read_bytes())
        self.assertNotEqual(self.invoke('set', 'unrelated', data=b'fixture-conflict').returncode, 0)
        self.assertFalse((self.directory / 'unrelated').exists())
        empty = self.directory / 'empty-token'
        empty.touch(mode=0o600)
        self.assertEqual(self.invoke('set', empty.name, data=b'fixture-new').returncode, 0)
        self.assertEqual(empty.read_bytes(), b'fixture-new')

    def test_long_paste_and_absolute_legacy_path(self):
        name, pasted = 'LONG_TOKEN', b'fixture-' * 256
        code, transcript = self.enter(name, pasted + b'\n')
        self.assertEqual(code, 0, transcript)
        self.assertNotIn(b'fixture-', transcript)
        key = self.directory / name
        self.assertEqual(key.read_bytes(), pasted)
        old = {'keys': [{'name':'Custom display', 'kind':'file', 'path':str(key.resolve()), 'note':'Keep the note'}]}
        self.registry.write_text(json.dumps(old))
        lookup = self.invoke('path', name)
        self.assertEqual(lookup.returncode, 0, lookup.stderr)
        if (self.directory / name.lower()).exists():
            self.assertEqual(self.invoke('set', name.lower(), data=pasted).returncode, 0)
            self.assertEqual(json.loads(self.registry.read_bytes()), old)
        code, transcript = self.enter(name, b'overflow-' * 2200 + b'\n')
        self.assertNotEqual(code, 0)
        self.assertNotIn(b'overflow-', transcript)
        self.assertEqual(key.read_bytes(), pasted)

    def test_private_files_and_registry_recovery(self):
        self.assertEqual(self.invoke('set', 'safe-token', data=b'fixture-safe').returncode, 0)
        value = self.directory / 'safe-token'
        for arg in ('../outside', 'keys.json', '.vitals-key-set.pending'):
            self.assertNotEqual(self.invoke('set', arg, data=b'fixture-invalid').returncode, 0)
        value.chmod(0o644)
        self.assertNotEqual(self.invoke('path', value.name).returncode, 0)
        self.assertNotEqual(self.invoke('set', value.name, data=b'change').returncode, 0)
        value.chmod(0o600)
        link = self.directory / 'linked-token'
        link.symlink_to(value)
        self.assertNotEqual(self.invoke('set', link.name, data=b'fixture-symlink').returncode, 0)
        saved = self.backup.read_bytes()
        self.registry.unlink()
        self.assertNotEqual(self.invoke('set', 'another-token', data=b'new').returncode, 0)
        self.assertFalse(self.registry.exists())
        self.registry.write_text('broken')
        self.registry.chmod(0o600)
        self.assertNotEqual(self.invoke('set', value.name, data=b'new').returncode, 0)
        self.assertEqual(value.read_bytes(), b'fixture-safe')
        self.assertEqual(self.backup.read_bytes(), saved)

    def test_concurrent_first_set_and_cleanup(self):
        with ThreadPoolExecutor(max_workers=6) as pool:
            names = ['same-token', 'another-token', 'same-token'] * 2
            results = list(pool.map(lambda n: self.invoke('set', n, data=b'fixture-concurrent'), names))
        self.assertTrue(all(r.returncode==0 for r in results), [r.stderr for r in results])
        self.assertEqual(sorted(e['name'] for e in json.loads(self.registry.read_bytes())['keys']), ['another-token','same-token'])
        pending = self.directory / '.vitals-key-set.pending'
        pending.write_bytes(b'fixture-interrupted-write')
        pending.chmod(0o600)
        unrelated = self.directory / 'user-file'
        unrelated.write_bytes(b'keep')
        self.assertEqual(self.invoke('set', 'same-token', data=b'fixture-concurrent').returncode, 0)
        self.assertFalse(pending.exists())
        self.assertEqual(unrelated.read_bytes(), b'keep')
        self.assertEqual(self.backup.read_bytes(), self.registry.read_bytes())


if __name__ == '__main__':
    EXECUTABLE = str(Path(sys.argv.pop(1)).resolve())
    unittest.main()
