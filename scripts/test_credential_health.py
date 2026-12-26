import sys
sys.dont_write_bytecode = True
import importlib.util
import json
import fcntl
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('health', Path(__file__).parents[1] / 'Sources/VitalsKernel/credential_health.py')
h = importlib.util.module_from_spec(spec)
spec.loader.exec_module(h)

class HealthTests(unittest.TestCase):
    def run_state(self, run=None, jobs=None, updated=0):
        base = dict(status='completed', created_at='2026-09-24T00:00:00Z')
        base.update(run or {})
        jobs = jobs if jobs is not None else [dict(name='railway', conclusion='success', steps=[dict(name='Credential accepted', conclusion='success')])]
        return h.workflow_result(base, jobs, 'railway', updated, h.timestamp('2026-09-24T01:00:00Z'))['state']

    def test_metadata_is_not_authentication(self):
        self.assertEqual(self.run_state(jobs=[]), 'unchecked')
        self.assertEqual(self.run_state(jobs=[dict(name='railway', conclusion='success', steps=[])]), 'unavailable')

    def test_rotation_and_age_invalidate_success(self):
        self.assertEqual(self.run_state(), 'valid')
        self.assertEqual(self.run_state(updated=h.timestamp('2026-09-24T00:30:00Z')), 'stale')
        self.assertEqual(self.run_state(run=dict(created_at='2026-09-22T00:00:00Z')), 'stale')
        self.assertEqual(self.run_state(run=dict(created_at='2026-09-25T00:00:00Z')), 'unavailable')

    def test_stale_remote_result_shows_when_the_workflow_ran(self):
        run = dict(status='completed', created_at='2026-09-24T00:00:00Z')
        value = h.workflow_result(run, [], 'railway', 0, h.timestamp('2026-09-26T00:00:00Z'))
        self.assertEqual(value['checkedAt'], run['created_at'])

    def test_inaccessible_job_metadata_is_unavailable(self):
        spec = dict(repository='example/repo', secrets=['EXAMPLE_TOKEN'], job='railway')
        run = dict(id=1, event='schedule', status='completed', created_at=h.now())
        answers = [{}, {'secrets': [{'name': 'EXAMPLE_TOKEN', 'updated_at': run['created_at']}]},
                   {'workflow_runs': [run]}, None]
        with patch.object(h, 'gh_api', side_effect=answers):
            value, presence = h.remote_check(spec, {})
        self.assertEqual((presence, value['state']), ('present', 'unavailable'))

    def test_latest_failure_and_pending_replace_old_success(self):
        jobs = [dict(name='railway', conclusion='failure', steps=[dict(name='Credential rejected', conclusion='failure')])]
        self.assertEqual(self.run_state(jobs=jobs), 'invalid')
        self.assertEqual(self.run_state(run=dict(status='in_progress')), 'pending')

    def test_railway_scope_is_checked(self):
        env = dict(RAILWAY_TOKEN='secret-canary', RAILWAY_PROJECT_ID='project', RAILWAY_ENVIRONMENT_ID='production')
        with patch.object(h, 'request', return_value={'data': {'projectToken': {'projectId': 'other', 'environmentId': 'production'}}}):
            self.assertEqual(h.probe('railway', env)['state'], 'scopeMismatch')
        with patch.object(h, 'request', return_value={'errors': [{'message': 'Not Authorized'}]}):
            self.assertEqual(h.probe('railway', env)['state'], 'invalid')

    def test_no_secret_or_provider_exception_escapes(self):
        env = dict(AMO_JWT_ISSUER='issuer', AMO_JWT_SECRET='secret-canary')
        with patch.object(h, 'request', side_effect=RuntimeError('Bearer secret-canary')):
            value = h.probe('amo', env)
        self.assertEqual(value['state'], 'unavailable')
        self.assertNotIn('secret-canary', json.dumps(value))

    def test_github_requires_write_permission(self):
        with patch.object(h, 'request', return_value={'permissions': {'push': False}}):
            self.assertEqual(h.probe('github', {'RELEASE_TOKEN': 'token', 'CHECK_REPOSITORY': 'owner/repo'})['state'], 'scopeMismatch')

    def test_edge_never_calls_missing_operation_success(self):
        env = dict(EDGE_API_KEY='token', EDGE_CLIENT_ID='client', EDGE_PRODUCT_ID='product')
        self.assertEqual(h.probe('edge', env)['state'], 'unchecked')
        with patch.object(h, 'request', side_effect=h.ProbeError('unavailable')):
            self.assertEqual(h.probe('edge', dict(env, EDGE_OPERATION_ID='operation'))['state'], 'unavailable')

    def test_oauth_rotation_saved_before_mcp_request(self):
        events = []
        def request(url, *args, **kwargs):
            events.append('refresh' if url.endswith('/oauth/token') else 'mcp')
            if not url.endswith('/oauth/token'):
                headers, body = args
                self.assertEqual(headers['Mcp-Method'], 'server/discover')
                self.assertEqual(body['method'], 'server/discover')
                self.assertEqual(body['params']['_meta']['io.modelcontextprotocol/protocolVersion'], headers['MCP-Protocol-Version'])
            return {'access_token': 'access', 'refresh_token': 'rotated'} if url.endswith('/oauth/token') else {'result': { 'serverInfo': {} }}
        saved = []
        def save(*arguments):
            events.append('save')
            saved.append(arguments)
        env = {'MCP_REFRESH_TOKEN': 'old', 'MCP_CLIENT_ID': 'client', 'AUTH0_DOMAIN': 'tenant.example.com',
               'MCP_URL': 'https://mcp.example.com/mcp', 'MCP_REFRESH_SERVICE': 'example-refresh',
               'MCP_CLIENT_ID_SERVICE': 'example-client', 'MCP_KEYCHAIN_ACCOUNT': 'example'}
        with patch.object(h, 'request', side_effect=request) as requested, patch.object(h, 'write_keychain', side_effect=save):
            self.assertEqual(h.probe('auth0', env)['state'], 'valid')
        self.assertEqual(events, ['refresh', 'save', 'mcp'])
        self.assertEqual([call.args[0] for call in requested.call_args_list],
                         ['https://tenant.example.com/oauth/token', 'https://mcp.example.com/mcp'])
        self.assertEqual(saved, [('example-refresh', 'example', 'rotated')])

    def test_hosted_mcp_check_asks_nothing_until_its_options_are_complete(self):
        complete = {'MCP_REFRESH_TOKEN': 'old', 'MCP_CLIENT_ID': 'client', 'AUTH0_DOMAIN': 'tenant.example.com',
                    'MCP_URL': 'https://mcp.example.com/mcp', 'MCP_REFRESH_SERVICE': 'example-refresh',
                    'MCP_CLIENT_ID_SERVICE': 'example-client', 'MCP_KEYCHAIN_ACCOUNT': 'example'}
        changes = [{name: ''} for name in h.ROUTING]
        changes += [{'AUTH0_DOMAIN': 'tenant.example.com/path'}, {'AUTH0_DOMAIN': 'localhost'}, {'AUTH0_DOMAIN': 'user@tenant.example.com'},
                    {'MCP_URL': 'http://mcp.example.com/mcp'}, {'MCP_URL': 'https://user@mcp.example.com/mcp'}]
        for change in changes:
            with self.subTest(change=change), patch.object(h, 'request') as requested, patch.object(h, 'write_keychain') as saved:
                self.assertEqual(h.probe('auth0', dict(complete, **change))['state'], 'unchecked')
                requested.assert_not_called()
                saved.assert_not_called()
        with patch.object(h, 'request') as requested:
            self.assertEqual(h.probe('auth0', dict(complete, MCP_REFRESH_TOKEN=''))['state'], 'missing')
            requested.assert_not_called()

    def test_hosted_mcp_credentials_come_from_the_keychain_items_the_entry_names(self):
        spec = {'provider': 'auth0', 'options': {'MCP_REFRESH_SERVICE': 'example-refresh', 'MCP_CLIENT_ID_SERVICE': 'example-client',
                                                'MCP_KEYCHAIN_ACCOUNT': 'example'}}
        with patch.object(h, 'keychain', side_effect=lambda service, account=None, password=True: f'{service}:{account}') as read:
            env = h.local_environment(spec)
        self.assertEqual((env['MCP_REFRESH_TOKEN'], env['MCP_CLIENT_ID']), ('example-refresh:example', 'example-client:example'))
        with patch.object(h, 'keychain') as read:
            self.assertNotIn('MCP_REFRESH_TOKEN', h.local_environment({'provider': 'auth0', 'options': {}}))
            read.assert_not_called()

    def test_an_env_file_cannot_redirect_the_hosted_mcp_tokens(self):
        with tempfile.TemporaryDirectory() as directory:
            env_file = Path(directory) / 'service.env'
            env_file.write_text('AUTH0_DOMAIN=other.example.net\nMCP_URL=https://other.example.net/mcp\nMCP_KEYCHAIN_ACCOUNT=other\nUNRELATED=kept\n')
            options = {'AUTH0_DOMAIN': 'tenant.example.com', 'MCP_REFRESH_SERVICE': 'example-refresh',
                       'MCP_CLIENT_ID_SERVICE': 'example-client', 'MCP_KEYCHAIN_ACCOUNT': 'example'}
            with patch.object(h, 'keychain', return_value='value'):
                env = h.local_environment({'provider': 'auth0', 'envFile': str(env_file), 'options': options})
        self.assertEqual(env['AUTH0_DOMAIN'], 'tenant.example.com')
        self.assertEqual(env['MCP_KEYCHAIN_ACCOUNT'], 'example')
        self.assertNotIn('MCP_URL', env, 'a routing option the entry does not set must not come from the env file')
        self.assertEqual(env['UNRELATED'], 'kept')

    def test_write_keychain_uses_w_for_long_plain_tokens_and_hex_for_special_chars(self):
        captured = []
        def fake_command(arguments, input_text=None):
            captured.append((arguments, input_text))
            return 0, ''

        long_token = ('Ab09._~+/=-' * 273)[:3000]
        with patch.object(h, 'command', side_effect=fake_command), patch.object(h, 'keychain', return_value=long_token):
            h.write_keychain('example-refresh', 'example', long_token)
        self.assertEqual(len(captured), 1)
        args, line = captured[0]
        self.assertEqual(args, ['/usr/bin/security', '-i'])
        self.assertIn(' -w ' + long_token + '\n', line)
        self.assertNotIn(' -X ', line)
        self.assertLess(len(line.encode('utf-8')), 4096)

        captured.clear()
        secret = "tok'en \"with\" \\slash\nand spaces"
        with patch.object(h, 'command', side_effect=fake_command), patch.object(h, 'keychain', return_value=secret):
            h.write_keychain('svc "a"\\b', 'acct name', secret)
        self.assertEqual(len(captured), 1)
        args, line = captured[0]
        self.assertEqual(args, ['/usr/bin/security', '-i'])
        self.assertIn('-s "svc \\"a\\"\\\\b"', line)
        self.assertIn('-a "acct name"', line)
        self.assertIn('-X ' + secret.encode('utf-8').hex() + '\n', line)
        self.assertNotIn("'", line)

        with self.assertRaises(h.ProbeError):
            h.write_keychain('svc\nbad', 'acct', 'secret')

        oversized = 'x' * 5000
        with patch.object(h, 'command') as run_cmd:
            with self.assertRaises(h.ProbeError):
                h.write_keychain('example-refresh', 'example', oversized)
            run_cmd.assert_not_called()

        env = {'MCP_REFRESH_TOKEN': oversized, 'MCP_CLIENT_ID': 'client', 'AUTH0_DOMAIN': 'tenant.example.com',
               'MCP_URL': 'https://mcp.example.com/mcp', 'MCP_REFRESH_SERVICE': 'example-refresh',
               'MCP_CLIENT_ID_SERVICE': 'example-client', 'MCP_KEYCHAIN_ACCOUNT': 'example'}
        with patch.object(h, 'request') as requested:
            self.assertEqual(h.probe('auth0', env)['state'], 'unavailable')
            requested.assert_not_called()


class RegistryHealthTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.registry = Path(directory.name) / 'keys.json'
        self.cache = self.registry.with_name('key-health.json')
        self.lock = self.registry.with_name('key-health.lock')
        self.spec = dict(provider='edge')
        self.registry.write_text(json.dumps({'keys': [dict(name=name, kind='reference', localCheck=self.spec)
                                                      for name in ('first', 'second')]}))

    def test_explicit_check_replaces_orphans_and_shared_checks_run_once(self):
        self.cache.write_text(json.dumps({'removed': {}}))
        registry_bytes = self.registry.read_bytes()
        with patch.object(h, 'local_environment', return_value={}) as read, \
             patch.object(h, 'probe', return_value=h.result('valid', 'Example result')) as probe:
            values = h.check_registry(self.registry, do_local=True)
        read.assert_called_once_with(self.spec)
        probe.assert_called_once()
        self.assertEqual(values['second']['checks'][0]['state'], 'valid')
        self.assertEqual(set(json.loads(self.cache.read_bytes())), {'first', 'second'})
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.registry.read_bytes(), registry_bytes)

    def test_passive_checks_report_original_date_without_writing_or_probing(self):
        checked_at = '2001-01-01T00:00:00Z'
        value = h.result('valid', 'Example result', fingerprint=h.local_fingerprint(self.spec), checkedAt=checked_at)
        self.cache.write_text(json.dumps({'first': value}))
        before = self.cache.read_bytes(), self.cache.stat().st_mtime_ns
        with patch.object(h, 'local_environment') as read, patch.object(h, 'probe') as probe:
            values = h.check_registry(self.registry)
        read.assert_not_called()
        probe.assert_not_called()
        first = values['first']['checks'][0]
        self.assertEqual((first['state'], first['checkedAt']), ('stale', checked_at))
        self.assertEqual(values['second']['checks'][0]['state'], 'unchecked')
        self.assertEqual((self.cache.read_bytes(), self.cache.stat().st_mtime_ns), before)
        self.assertFalse(self.lock.exists())

    def test_damaged_cache_does_not_hide_other_entries(self):
        good = h.result('valid', 'Example result', fingerprint=h.local_fingerprint(self.spec))
        for data, second_state in [(None, 'unchecked'), ({'first': [], 'second': good}, 'valid'),
                                   ({'first': {'state': 'valid', 'detail': None}, 'second': good}, 'valid')]:
            with self.subTest(data=data):
                self.cache.write_text(json.dumps(data))
                values = h.check_registry(self.registry)
                self.assertEqual(values['first']['checks'][0]['state'], 'unchecked')
                self.assertEqual(values['second']['checks'][0]['state'], second_state)

    def test_simultaneous_local_request_reports_the_check_in_progress(self):
        with self.lock.open('w') as lock, patch.object(h, 'local_environment') as read:
            fcntl.flock(lock, fcntl.LOCK_EX)
            values = h.check_registry(self.registry, do_local=True)
        read.assert_not_called()
        self.assertEqual(values['first']['checks'][0]['state'], 'pending')
        self.assertFalse(self.cache.exists())

if __name__ == '__main__':
    unittest.main()
