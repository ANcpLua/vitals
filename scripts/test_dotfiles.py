"""Exercise the dotfiles CLI with synthetic chezmoi, Homebrew and Git state."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


CHEZMOI = """#!/bin/sh
case "$1" in
    source-path) printf '%s\\n' "$TEST_CHEZMOI_SOURCE" ;;
    verify) exit "${TEST_VERIFY_EXIT:-0}" ;;
    *) exit 64 ;;
esac
"""

BREW = """#!/bin/sh
[ "$1" = bundle ] && [ "$2" = check ] || exit 64
shift 2
while [ "$#" -gt 0 ]; do
    case "$1" in
        --no-upgrade) no_upgrade=1 ;;
        --file) shift; file="$1" ;;
        --file=*) file="${1#--file=}" ;;
        *) exit 64 ;;
    esac
    shift
done
[ "$no_upgrade" = 1 ] && [ "$file" = "$TEST_BREWFILE" ] && [ -f "$file" ] || exit 65
exit "${TEST_BUNDLE_EXIT:-0}"
"""


class DotfilesTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.checkout = self.root / 'source checkout'
        self.remote = self.root / 'upstream.git'
        source = self.checkout / 'home'
        source.mkdir(parents=True)
        (source / 'dot_example').write_text('synthetic example\n')
        brewfile = self.checkout / 'Brewfile'
        brewfile.write_text('brew "example"\n')

        home = self.root / 'user'
        home.mkdir()
        bin_dir = self.root / 'bin'
        bin_dir.mkdir()
        for name, contents in [('chezmoi', CHEZMOI), ('brew', BREW)]:
            stub = bin_dir / name
            stub.write_text(contents)
            stub.chmod(0o755)
        self.env = {
            'HOME': str(home),
            'PATH': os.pathsep.join([str(bin_dir), os.defpath]),
            'GIT_CONFIG_NOSYSTEM': '1',
            'GIT_AUTHOR_NAME': 'Dotfiles Test',
            'GIT_AUTHOR_EMAIL': 'dotfiles@example.invalid',
            'GIT_COMMITTER_NAME': 'Dotfiles Test',
            'GIT_COMMITTER_EMAIL': 'dotfiles@example.invalid',
            'TEST_CHEZMOI_SOURCE': str(source),
            'TEST_BREWFILE': str(brewfile),
        }
        self.git('init', '--bare', self.remote)
        self.git('init', '-b', 'work')
        self.git('add', 'Brewfile', 'home')
        self.git('commit', '-m', 'Initial state')
        self.git('remote', 'add', 'origin', self.remote)
        self.git('push', '-u', 'origin', 'work:refs/heads/deployed')

    def git(self, *args, cwd=None):
        return subprocess.run(['/usr/bin/git', *map(str, args)], cwd=cwd or self.checkout,
                              env=self.env, capture_output=True, text=True, check=True,
                              timeout=15).stdout.strip()

    def invoke(self, *args):
        return subprocess.run([EXECUTABLE, 'dotfiles', *args], cwd=self.root, env=self.env,
                              capture_output=True, text=True, timeout=40)

    def assert_status(self, code=0, *, files='In sync', brew='Dependencies installed',
                      source='Clean and pushed'):
        result = self.invoke()
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        for label, expected in [('Deployed files', files), ('Brewfile', brew),
                                ('Source checkout', source)]:
            with self.subTest(label=label, expected=expected):
                self.assertRegex(result.stdout, rf'(?im)^{label}:[ \t]*[^\n]*(?:{expected})')

    def test_clean_pushed_checkout_and_installed_dependencies(self):
        self.assert_status()

    def test_git_hook_environment_from_another_checkout(self):
        other = self.root / 'hook checkout'
        self.git('init', other)
        self.env['GIT_DIR'] = str(other / '.git')
        self.env['GIT_WORK_TREE'] = str(other)
        self.assert_status()

    def test_check_failures_report_independently(self):
        self.env['TEST_VERIFY_EXIT'] = '7'
        self.assert_status(1, files=r'failed.*\b7\b')
        del self.env['TEST_VERIFY_EXIT']
        self.env['TEST_BUNDLE_EXIT'] = '9'
        self.assert_status(1, brew=r'failed.*\b9\b')

    def test_uncommitted_changes_in_checkout_root(self):
        (self.checkout / 'untracked file').write_text('pending\n')
        self.assert_status(1, source='uncommitted changes')

    def test_local_commit_then_push_without_updating_tracking_ref(self):
        tracked = self.git('rev-parse', '@{upstream}')
        self.git('commit', '--allow-empty', '-m', 'Local change')
        self.assert_status(1, source=r'\bahead\b')
        # Pushing to the URL updates the server without updating origin/deployed.
        self.git('push', self.remote, 'HEAD:refs/heads/deployed')
        self.assertEqual(self.git('rev-parse', '@{upstream}'), tracked)
        self.assert_status()

    def test_remote_change_before_and_after_fetch(self):
        peer = self.root / 'peer'
        self.git('clone', '--branch', 'deployed', self.remote, peer)
        self.git('commit', '--allow-empty', '-m', 'Published by peer', cwd=peer)
        self.git('push', 'origin', 'deployed', cwd=peer)
        tracked = self.git('rev-parse', '@{upstream}')
        self.assertEqual(tracked, self.git('rev-parse', 'HEAD'))
        self.assert_status(1, source=r'remote differs|\bbehind\b')
        self.assertEqual(self.git('rev-parse', '@{upstream}'), tracked)
        self.git('fetch', 'origin')
        self.assert_status(1, source=r'\bbehind\b')

    def test_deleted_remote_branch_with_stale_tracking_ref(self):
        self.git('update-ref', '-d', 'refs/heads/deployed', cwd=self.remote)
        self.assertEqual(self.git('rev-parse', '@{upstream}'), self.git('rev-parse', 'HEAD'))
        self.assert_status(1, source='upstream.*missing')

    def test_partial_clone_check_leaves_remote_commit_on_server(self):
        partial = self.root / 'partial checkout'
        self.git('config', 'uploadpack.allowFilter', 'true', cwd=self.remote)
        self.git('clone', '--filter=blob:none', '--branch', 'deployed', self.remote.as_uri(), partial)
        self.assertEqual(self.git('config', 'remote.origin.promisor', cwd=partial), 'true')
        self.env['TEST_CHEZMOI_SOURCE'] = str(partial / 'home')
        self.env['TEST_BREWFILE'] = str(partial / 'Brewfile')
        self.git('commit', '--allow-empty', '-m', 'New remote commit')
        self.git('push', 'origin', 'HEAD:refs/heads/deployed')
        published = self.git('rev-parse', 'HEAD')
        # Listing existing objects avoids asking the promisor remote for the new commit.
        inventory = ('cat-file', '--batch-all-objects', '--batch-check=%(objectname)')
        self.assertNotIn(published, self.git(*inventory, cwd=partial).splitlines())
        self.assert_status(1, source=r'remote differs|\bbehind\b')
        self.assertNotIn(published, self.git(*inventory, cwd=partial).splitlines())

    def test_no_configured_upstream(self):
        self.git('branch', '--unset-upstream')
        self.assert_status(1, source='no upstream')

    def test_unreachable_upstream(self):
        self.git('remote', 'set-url', 'origin', self.root / 'missing.git')
        self.assert_status(1, source='cannot reach upstream')

    def test_extra_argument(self):
        result = self.invoke('unexpected')
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: python3 scripts/test_dotfiles.py PATH_TO_VITALS')
    EXECUTABLE = Path(sys.argv.pop()).resolve(strict=True)
    unittest.main()
