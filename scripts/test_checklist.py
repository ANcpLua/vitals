"""Exercise the checklist CLI with independent processes sharing a temporary store."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest


class ChecklistTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        home = root / 'home'
        home.mkdir()
        self.workspace = root / 'workspace with spaces'
        self.workspace.mkdir()
        self.store = home / 'checklists'
        self.env = {
            'HOME': str(home),
            'PATH': os.defpath,
            'VITALS_CHECKLIST_DIR': str(self.store),
            'VITALS_CHECKLIST_ACTOR': 'Test agent',
        }

    def command(self, *args):
        return [str(EXECUTABLE), 'checklist', *(str(arg) for arg in args)]

    def invoke(self, *args, extra_env=None):
        env = self.env.copy()
        if extra_env:
            env.update(extra_env)
        return subprocess.run(self.command(*args), cwd=self.workspace, env=env,
                              capture_output=True, text=True, timeout=20)

    def read(self, *args, extra_env=None):
        result = self.invoke(*args, extra_env=extra_env)
        self.assertEqual(result.returncode, 0, f'{args}: {result.stderr}')
        return json.loads(result.stdout)

    def simulate_ui_human_edit(self, key, *, action, actor_name='Reviewer', item_id=None, text=None, actor=None):
        """Simulate a ChecklistPanel write, or with `actor` a web chat's: the two sources of human: true."""
        path = self.store / f'{key}.json'
        data = json.loads(path.read_text())
        now_ms = int(data['updatedAt']) + 1000
        rev = data['revision'] + 1
        data['revision'] = rev
        data['updatedAt'] = now_ms
        if action == 'added':
            import uuid
            item_id = item_id or str(uuid.uuid4())
            data['items'].append({'id': item_id, 'text': text, 'done': False, 'forHuman': False})
        elif action in ('checked', 'unchecked'):
            for it in data['items']:
                if it['id'] == item_id:
                    it['done'] = (action == 'checked')
                    text = it['text']
                    break
        elif action == 'assigned to human':
            for it in data['items']:
                if it['id'] == item_id:
                    it['forHuman'] = True
                    text = it['text']
                    break
        event = {
            'action': action,
            'actor': actor or {'human': True, 'name': actor_name},
            'date': now_ms,
            'itemID': item_id,
            'revision': rev,
            'text': text,
        }
        data['audit'].append(event)
        data['audit'] = data['audit'][-128:]
        tmp = self.store / '.ui-test.pending'
        tmp.write_text(json.dumps(data))
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        return self.read('show', key, '--audit')

    def watch(self, *args):
        proc = subprocess.Popen(self.command('watch', *args), cwd=self.workspace, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

        def stop():
            if proc.poll() is None:
                proc.kill()
            proc.communicate(timeout=10)

        self.addCleanup(stop)
        return proc

    def watch_result(self, proc):
        output, error = proc.communicate(timeout=15)
        self.assertEqual(proc.returncode, 0, error)
        return json.loads(output)

    def test_cli_round_trip_and_idempotent_edits(self):
        self.assertEqual(self.read('list'), [])
        title = 'Ship the menu update'
        made = self.read('create', title)
        key = made['id']
        self.assertEqual(set(made), {'id', 'revision', 'title', 'workspace'})
        self.assertEqual(made['title'], title)
        self.assertEqual(Path(made['workspace']).resolve(), self.workspace)
        shown = self.read('show', key)
        self.assertNotIn('audit', shown)
        self.assertTrue(shown['createdAt'])
        self.assertTrue(shown['updatedAt'])
        self.assertEqual(shown['items'], [])
        shown_audit = self.read('show', key, '--audit')
        self.assertEqual(shown_audit['audit'][-1]['actor'], {'name': 'Test agent', 'human': False})
        self.assertEqual({k: v for k, v in shown_audit.items() if k != 'audit'}, shown)
        self.assertEqual([entry['id'] for entry in self.read('list')], [key])

        text = 'Verify the CLI output'
        add_receipt = self.read('add', key, text, '--actor', 'Named contributor')
        self.assertEqual(set(add_receipt), {'id', 'revision', 'itemID', 'done', 'forHuman'})
        self.assertEqual(add_receipt['id'], key)
        self.assertEqual(add_receipt['revision'], made['revision'] + 1)
        self.assertEqual((add_receipt['done'], add_receipt['forHuman']), (False, False))
        added = self.read('show', key, '--audit')
        item, = added['items']
        self.assertEqual(add_receipt['itemID'], item['id'])
        self.assertEqual((item['text'], item['done']), (text, False))
        self.assertEqual(added['audit'][-1]['actor'], {'name': 'Named contributor', 'human': False})
        self.assertEqual(added['revision'], made['revision'] + 1)
        previous = added
        for verb, tail in [('check', [item['id']]), ('uncheck', [item['id']]),
                           ('check', [item['id']]), ('finish', []), ('reopen', [])]:
            with self.subTest(verb=verb, previous_revision=previous['revision']):
                receipt = self.read(verb, key, *tail)
                self.assertNotIn('items', receipt)
                self.assertNotIn('audit', receipt)
                self.assertEqual(receipt['id'], key)
                self.assertEqual(receipt['revision'], previous['revision'] + 1)
                current = self.read('show', key, '--audit')
                self.assertEqual(current['revision'], previous['revision'] + 1)
                self.assertEqual(len(current['audit']), len(previous['audit']) + 1)
                if tail:
                    self.assertEqual(receipt['itemID'], item['id'])
                    self.assertEqual(receipt['done'], verb == 'check')
                    self.assertEqual(receipt['forHuman'], False)
                    self.assertEqual(current['items'][0]['done'], verb == 'check')
                    self.assertEqual(current['audit'][-1]['itemID'], item['id'])
                elif verb == 'finish':
                    self.assertTrue(receipt.get('finishedAt'))
                    self.assertEqual(receipt['finishedAt'], current['finishedAt'])
                    self.assertTrue(current['finishedAt'])
                else:
                    self.assertNotIn('finishedAt', receipt)
                    self.assertIsNone(current.get('finishedAt'))
                repeat = self.read(verb, key, *tail)
                unchanged = self.read('show', key, '--audit')
                self.assertEqual(repeat['revision'], current['revision'])
                self.assertEqual(unchanged['revision'], current['revision'])
                self.assertEqual(unchanged['audit'], current['audit'])
                previous = current
        changes = self.read('changes', key, made['revision'])
        self.assertEqual(changes['events'], previous['audit'][1:])
        self.assertFalse(changes['historyPruned'])
        self.assertEqual(changes['revision'], previous['revision'])
        self.assertEqual(self.read('changes', key, previous['revision'])['events'], [])

    def test_workspaces_finished_lists_and_full_flags(self):
        folder = self.workspace / 'release project'
        folder.mkdir()
        made = self.read('create', 'Release', '--workspace', folder, '--full')
        key = made['id']
        self.assertEqual(Path(made['workspace']).resolve(), folder)
        self.assertEqual(made, self.read('show', key, '--audit'))
        active_id = self.read('create', 'Review')['id']
        active = self.read('add', active_id, 'Read the release notes', '--full')
        self.assertEqual(active, self.read('show', active_id, '--audit'))
        added = self.read('add', key, 'Build', '--full')
        item = added['items'][0]['id']
        self.assertNotEqual(self.invoke('finish', key).returncode, 0)
        self.assertEqual(self.read('show', key, '--audit'), added)
        self.assertEqual(self.read('list', '--workspace', folder)[0]['id'], key)
        self.assertEqual([entry['id'] for entry in self.read('list', '--workspace', self.workspace)], [active_id])
        self.read('check', key, item)
        finished = self.read('finish', key, '--full')
        self.assertEqual(finished, self.read('show', key, '--audit'))
        # Default list omits finished lists; --all includes them; --workspace composes with both.
        self.assertEqual([entry['id'] for entry in self.read('list')], [active_id])
        self.assertEqual(self.read('list', '--workspace', folder), [])
        self.assertEqual([entry['id'] for entry in self.read('list', '--all', '--workspace', folder)], [key])
        summaries = self.read('list', '--all')
        self.assertEqual([entry['id'] for entry in summaries], [active_id, key])
        for summary, detail in zip(summaries, [active, finished]):
            for field in ('title', 'workspace', 'updatedAt', 'revision'):
                self.assertEqual(summary[field], detail[field], field)
            self.assertEqual(summary.get('finishedAt'), detail.get('finishedAt'))
            self.assertEqual(summary['itemCount'], len(detail['items']))
            self.assertEqual(summary['completedCount'], sum(item['done'] for item in detail['items']))
            self.assertNotIn('items', summary)
            self.assertNotIn('audit', summary)
        for args in [('add', key, 'Publish'), ('uncheck', key, item)]:
            with self.subTest(args=args):
                self.assertNotEqual(self.invoke(*args).returncode, 0)
        self.assertEqual(self.read('show', key, '--audit'), finished)
        self.assertNotIn('audit', self.read('show', key))
        self.assertEqual(self.read('show', key)['finishedAt'], finished['finishedAt'])
        reopened = self.read('reopen', key, '--full')
        self.assertEqual(reopened, self.read('show', key, '--audit'))
        self.assertEqual([entry['id'] for entry in self.read('list')], [key, active_id])
        self.assertFalse(self.read('uncheck', key, item, '--full')['items'][0]['done'])
        # Invalid option combinations fail with usage error (exit 2).
        for bad in (
            ('list', '--full'),
            ('list', '--audit'),
            ('show', key, '--full'),
            ('show', key, '--all'),
            ('add', key, 'x', '--all'),
            ('add', key, 'x', '--audit'),
            ('waiting', '--all'),
            ('changes', key, 0, '--full'),
        ):
            with self.subTest(bad=bad):
                res = self.invoke(*bad)
                self.assertEqual(res.returncode, 2, res.stderr)
                self.assertEqual(res.stdout, '')

    def test_cli_ignores_vitals_checklist_human_env_var(self):
        # A14: VITALS_CHECKLIST_HUMAN=1 is removed; every CLI write records human: false.
        spoof = {'VITALS_CHECKLIST_HUMAN': '1'}
        help_out = self.invoke('--help').stdout
        self.assertNotIn('VITALS_CHECKLIST_HUMAN', help_out)
        made = self.read('create', 'Spoof check', extra_env=spoof)
        key = made['id']
        self.assertEqual(self.read('show', key, '--audit')['audit'][-1]['actor']['human'], False)
        added = self.read('add', key, 'Item 1', extra_env=spoof)
        self.assertEqual(self.read('show', key, '--audit')['audit'][-1]['actor']['human'], False)
        item_id = added['itemID']
        for cmd in (
            ('assign', key, item_id, 'human'),
            ('check', key, item_id),
            ('uncheck', key, item_id),
            ('check', key, item_id),
            ('finish', key),
            ('reopen', key),
        ):
            self.read(*cmd, extra_env=spoof)
            updated = self.read('show', key, '--audit')
            self.assertEqual(updated['audit'][-1]['actor']['human'], False, cmd)
        self.assertEqual(self.read('changes', key, 0, '--human')['events'], [])

    def test_cli_sets_neither_human_nor_platform(self):
        # A web chat's write counts as the person's (human and via, 2026-12-21). No flag, name or
        # variable gives a local process either of the two.
        spoof = {f'VITALS_CHECKLIST_{name}': value for name, value in
                 (('HUMAN', '1'), ('VIA', 'claude.ai'), ('ACTOR_VIA', 'claude.ai'), ('PLATFORM', 'claude.ai'))}
        names = ['You', 'cloud-opus-web-7k2p', 'cloud-opus-web-7k2p (claude.ai)',
                 '{"name":"You","human":true,"via":"claude.ai"}', 'x","human":true,"via":"claude.ai']
        key = self.read('create', 'Spoof check', '--actor', names[1], extra_env=spoof)['id']
        item = self.read('add', key, 'Human: choose the day', '--actor', names[1], extra_env=spoof)['itemID']
        for name in names:
            for write in (('check', key, item), ('uncheck', key, item), ('assign', key, item, 'agents'),
                          ('assign', key, item, 'human'), ('edit', key, item, f'Human: a day for {name}'),
                          ('add', key, f'Step for {name}')):
                with self.subTest(name=name, write=write[0]):
                    before = self.read('show', key)['revision']
                    self.read(*write, '--actor', name, extra_env=spoof)
                    event = self.read('show', key, '--audit')['audit'][-1]
                    self.assertEqual((event['revision'], event['actor']), (before + 1, {'name': name, 'human': False}))
        self.assertEqual(self.read('changes', key, 0, '--human')['events'], [])
        before = self.read('show', key, '--audit')
        for write in (('create', 'Other'), ('add', key, 'x'), ('edit', key, item, 'x'), ('remove', key, item),
                      ('assign', key, item, 'agents'), ('check', key, item), ('uncheck', key, item),
                      ('finish', key), ('reopen', key)):
            for flag in (['--via', 'claude.ai'], ['--via=claude.ai'], ['--human'], ['--human=true'], ['--platform', 'claude.ai']):
                with self.subTest(write=write[0], flag=flag):
                    self.assertEqual(self.invoke(*write, *flag).returncode, 2)
        self.assertEqual(self.read('show', key, '--audit'), before)
        self.assertEqual(len(self.read('list')), 1)

    def test_cli_keeps_a_web_chats_platform(self):
        key = self.read('create', 'Web chat')['id']
        item = self.read('add', key, 'Human: choose the day')['itemID']
        web = {'name': 'cloud-opus-web-7k2p', 'human': True, 'via': 'claude.ai'}
        self.simulate_ui_human_edit(key, action='checked', item_id=item, actor=web)
        self.read('add', key, 'Agent follow-up')
        stored = json.loads((self.store / f'{key}.json').read_text())
        plain = {'name': 'Test agent', 'human': False}
        self.assertEqual([event['actor'] for event in stored['audit']], [plain, plain, web, plain])
        self.assertEqual([event['actor'] for event in self.read('changes', key, 0, '--human')['events']], [web])
        # A local agent changes the two agent-mail lists as before: it ticks, and edits or removes nothing.
        for title in ('Agent mail: held', 'Agent mail: dead letters'):
            mail = self.read('create', title)['id']
            line = self.read('add', mail, 'Human: dead letter from @a to @b: hi')['itemID']
            self.assertEqual(self.invoke('edit', mail, line, 'Human: tick this').returncode, 1)
            self.assertEqual(self.invoke('remove', mail, line).returncode, 1)
            self.assertTrue(self.read('check', mail, line)['done'])
            self.assertEqual(self.read('show', mail, '--audit')['audit'][-1]['actor'], plain)

    def test_watch_consumes_existing_or_future_human_edits(self):
        made = self.read('create', 'Watch the user')
        key, cursor = made['id'], made['revision']
        proc = self.watch(key, cursor, '--human')
        self.read('add', key, 'Agent edit')
        self.read('create', 'Another checklist', extra_env={'VITALS_CHECKLIST_HUMAN': '1'})
        filtered = self.read('changes', key, cursor, '--human')
        self.assertEqual(filtered['events'], [])
        self.assertEqual(filtered['revision'], cursor + 1)
        with self.assertRaises(subprocess.TimeoutExpired):
            proc.communicate(timeout=0.3)
        human_edit = self.simulate_ui_human_edit(key, action='added', actor_name='Reviewer', text='Human edit')
        item = human_edit['items'][-1]['id']
        result = self.watch_result(proc)
        self.assertEqual(result, self.read('changes', key, cursor, '--human'))
        event, = result['events']
        self.assertEqual(event['actor'], {'name': 'Reviewer', 'human': True})
        self.assertEqual((event['action'], event['itemID'], event['text']), ('added', item, 'Human edit'))
        self.assertTrue(event['date'])
        self.assertEqual(event['revision'], result['revision'])
        self.assertFalse(result['historyPruned'])
        # A subscriber that registers after the write must also see the event.
        self.assertEqual(self.watch_result(self.watch(key, cursor, '--human')), result)
        self.assertEqual(len(self.watch_result(self.watch(key, cursor))['events']), 2)
        # A resumed subscriber sees checks and unchecks in order, even if an
        # agent writes again before the subscriber reads those human changes.
        cursor = result['revision']
        self.simulate_ui_human_edit(key, action='checked', actor_name='Reviewer', item_id=item)
        self.simulate_ui_human_edit(key, action='unchecked', actor_name='Reviewer', item_id=item)
        last = self.read('add', key, 'Agent follow-up')
        result = self.watch_result(self.watch(key, cursor, '--human'))
        self.assertEqual(result['revision'], last['revision'])
        self.assertEqual([(e['revision'], e['action'], e['itemID']) for e in result['events']],
                         [(cursor + 1, 'checked', item), (cursor + 2, 'unchecked', item)])
        self.assertEqual(self.read('changes', key, result['revision'], '--human')['events'], [])

    def test_items_that_wait_for_the_human(self):
        key = self.read('create', 'Release with the person')['id']
        other = self.read('create', 'Unrelated work')['id']
        self.read('add', other, 'Run the build')
        # The text decides unless the writer says so. A wrong True would put an agent's item in
        # front of the person; a wrong False would hide an item the person has to act on.
        texts = [
            ('Human: choose the release day', True),
            ('human: lower case', True),
            ('Human (optional): read the notes', True),
            ('Human, tomorrow: sign the form', True),
            ('Human : spaced colon', True),
            ('Mensch: Termin bestätigen', True),
            ('Human test 2: compare both results', False),
            ('Humans: more than one', False),
            ('Human edits arrive with human: true', False),
            ('Decision for the human: pick one', False),
            ('Human (unclosed: bracket', False),
            ('Human, ' + 'a' * 50 + ': too far from the start', False),
            ('Run the build', False),
        ]
        for text, expected in texts:
            with self.subTest(text=text):
                receipt = self.read('add', key, text)
                self.assertEqual(receipt['forHuman'], expected)
                item = self.read('show', key)['items'][-1]
                self.assertEqual((item['id'], item['text'], item['forHuman']), (receipt['itemID'], text, expected))
        flagged = self.read('add', key, 'Sign the form', '--for-human')
        self.assertTrue(flagged['forHuman'])
        self.assertEqual(self.invoke('check', key, flagged['itemID'], '--for-human').returncode, 2)

        current = self.read('show', key)
        mine = [item for item in current['items'] if item['forHuman']]
        self.assertEqual(len(mine), 7)
        summaries = {entry['id']: entry for entry in self.read('list')}
        self.assertEqual(summaries[key]['waitingForHuman'], 7)
        self.assertEqual(summaries[other]['waitingForHuman'], 0)
        waiting = self.read('waiting')
        self.assertEqual([(entry['list'], entry['item'], entry['text']) for entry in waiting],
                         [(key, item['id'], item['text']) for item in mine])
        self.assertEqual({(entry['title'], entry['workspace']) for entry in waiting},
                         {(current['title'], current['workspace'])})
        self.assertEqual([entry['createdBy'] for entry in waiting],
                         [{'name': 'Test agent', 'human': False}] * len(waiting))

        # A done item no longer waits, and it waits again once the tick is taken back.
        self.read('check', key, mine[0]['id'])
        self.assertNotIn(mine[0]['id'], [entry['item'] for entry in self.read('waiting')])
        self.assertEqual(self.read('list')[0]['waitingForHuman'], 6)
        self.read('uncheck', key, mine[0]['id'])
        self.assertEqual(len(self.read('waiting')), 7)

        # Assigning moves one item, records who did it and changes nothing when repeated.
        build = current['items'][-2]
        self.assertEqual((build['text'], build['forHuman']), ('Run the build', False))
        cursor = current['revision'] + 2
        taken = self.simulate_ui_human_edit(key, action='assigned to human', actor_name='Reviewer', item_id=build['id'])
        self.assertTrue(taken['items'][-2]['forHuman'])
        self.assertEqual(taken['revision'], cursor + 1)
        event = taken['audit'][-1]
        self.assertEqual((event['action'], event['itemID'], event['text'], event['actor']),
                         ('assigned to human', build['id'], 'Run the build', {'name': 'Reviewer', 'human': True}))
        repeat_assign = self.read('assign', key, build['id'], 'human')
        self.assertEqual((repeat_assign['revision'], repeat_assign['itemID'], repeat_assign['forHuman']),
                         (cursor + 1, build['id'], True))
        self.assertEqual(self.read('changes', key, cursor, '--human')['events'], [event])
        self.assertEqual(len(self.read('waiting')), 8)
        back_receipt = self.read('assign', key, mine[0]['id'], 'agents')
        self.assertEqual((back_receipt['itemID'], back_receipt['forHuman']), (mine[0]['id'], False))
        back = self.read('show', key, '--audit')
        self.assertFalse(back['items'][0]['forHuman'])
        self.assertEqual(back['audit'][-1]['action'], 'assigned to agents')
        self.assertEqual(len(self.read('waiting')), 7)
        self.assertEqual(self.invoke('assign', key, build['id'], 'someone').returncode, 2)
        self.assertEqual(self.invoke('assign', key, key, 'human').returncode, 1)
        self.assertEqual(self.read('show', key, '--audit'), back)

        # A file from before the field existed has no forHuman, so only the text tells:
        # the flag of 'Sign the form' and both assignments above are not in such a file.
        file = self.store / f'{key}.json'
        stored = json.loads(file.read_text())
        expected = [expected for _, expected in texts] + [False]
        for item in stored['items']:
            del item['forHuman']
        file.write_text(json.dumps(stored))
        self.assertEqual([item['forHuman'] for item in self.read('show', key)['items']], expected)

        # A finished list keeps its assignments.
        for item in self.read('show', key)['items']:
            self.read('check', key, item['id'])
        self.read('finish', key)
        self.assertEqual(self.read('waiting'), [])
        self.assertNotEqual(self.invoke('assign', key, build['id'], 'human').returncode, 0)

    def test_edit_and_remove_items(self):
        usage = self.invoke('--help').stdout
        self.assertIn('list [--all] [--workspace PATH]', usage)
        self.assertIn('show ID [--audit]', usage)
        self.assertIn('edit ID ITEM TEXT [ASK] [--actor NAME] [--full]', usage)
        self.assertIn('remove ID ITEM [--actor NAME] [--full]', usage)
        key = self.read('create', 'Reword and remove')['id']
        build = self.read('add', key, 'Run the biuld')['itemID']
        day = self.read('add', key, 'Human: choose the day')['itemID']
        wrong = self.read('add', key, 'Deployed')['itemID']
        before = self.read('check', key, build, '--full')

        # An edited item stays the same item: its ID, its place and its tick. A spoofed
        # environment does not make the edit the person's.
        edited_receipt = self.read('edit', key, build, 'Run the build', '--actor', 'Named contributor',
                                   extra_env={'VITALS_CHECKLIST_HUMAN': '1'})
        self.assertEqual(set(edited_receipt), {'id', 'revision', 'itemID', 'done', 'forHuman'})
        self.assertEqual((edited_receipt['itemID'], edited_receipt['done'], edited_receipt['forHuman']),
                         (build, True, False))
        edited = self.read('show', key, '--audit')
        self.assertEqual({field: edited['items'][0][field] for field in ('id', 'text', 'done', 'forHuman')},
                         {'id': build, 'text': 'Run the build', 'done': True, 'forHuman': False})
        self.assertEqual(edited['items'][1:], before['items'][1:])
        self.assertEqual(edited['revision'], before['revision'] + 1)
        event = edited['audit'][-1]
        self.assertEqual((event['action'], event['itemID'], event['text'], event['actor']),
                         ('edited', build, 'Run the build', {'name': 'Named contributor', 'human': False}))
        self.assertEqual(self.read('changes', key, before['revision'])['events'], [event])
        self.assertEqual(self.read('edit', key, build, ' Run the build ')['revision'], edited['revision'])
        dashed = self.read('edit', key, build, '--full', '--', '--release build')
        self.assertEqual(dashed['items'][0]['text'], '--release build')
        current = self.read('edit', key, build, 'Run the build')

        # Whose item it is follows the text only when the edit adds or drops the prefix.
        reworded = self.read('edit', key, day, 'Human: choose the release day')
        self.assertEqual((reworded['revision'], reworded['forHuman']), (current['revision'] + 1, True))
        handed = self.read('edit', key, wrong, 'Human: confirm the deploy', '--full')
        self.assertEqual(handed['revision'], reworded['revision'] + 2)
        self.assertEqual([(e['action'], e['itemID'], e['text']) for e in handed['audit'][-2:]],
                         [('edited', wrong, 'Human: confirm the deploy'),
                          ('assigned to human', wrong, 'Human: confirm the deploy')])
        self.assertEqual([entry['item'] for entry in self.read('waiting')], [day, wrong])
        taken_receipt = self.read('edit', key, wrong, 'Deployed')
        self.assertFalse(taken_receipt['forHuman'])
        taken = self.read('show', key, '--audit')
        self.assertFalse(taken['items'][2]['forHuman'])
        self.assertEqual(taken['audit'][-1]['action'], 'assigned to agents')
        self.assertEqual([entry['item'] for entry in self.read('waiting')], [day])

        # A refused edit or removal says why on stderr and leaves the list as it was.
        for args, code in [(('edit', key, build, ' '), 1), (('edit', key, key, 'No such item'), 1),
                           (('edit', key, build), 2), (('edit', key, build, 'One', 'Two'), 2),
                           (('edit', key, build, 'Text', '--for-human'), 2),
                           (('remove', key), 2), (('remove', key, key), 1),
                           (('remove', key, build, 'extra'), 2), (('remove', key, build, '--human'), 2)]:
            with self.subTest(args=args):
                result = self.invoke(*args)
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertTrue(result.stderr.strip())
                self.assertEqual(result.stdout, '')
        self.assertEqual(self.read('show', key, '--audit'), taken)

        # Removal takes the item off the list and keeps its text in the activity.
        removed_receipt = self.read('remove', key, wrong, '--actor', 'Named contributor',
                                    extra_env={'VITALS_CHECKLIST_HUMAN': '1'})
        self.assertEqual(set(removed_receipt), {'id', 'revision', 'itemID'})
        self.assertEqual((removed_receipt['id'], removed_receipt['itemID'], removed_receipt['revision']),
                         (key, wrong, taken['revision'] + 1))
        removed = self.read('show', key, '--audit')
        self.assertEqual(removed['items'], taken['items'][:2])
        self.assertEqual(removed['revision'], taken['revision'] + 1)
        event = removed['audit'][-1]
        self.assertEqual((event['action'], event['itemID'], event['text'], event['actor']),
                         ('removed', wrong, 'Deployed', {'name': 'Named contributor', 'human': False}))
        self.assertEqual(self.invoke('remove', key, wrong).returncode, 1)
        self.assertEqual(self.read('changes', key, 0, '--human')['events'], [])
        summary, = [entry for entry in self.read('list') if entry['id'] == key]
        self.assertEqual((summary['itemCount'], summary['completedCount'], summary['waitingForHuman']), (2, 1, 1))
        # With the open item gone the list can be finished, and a finished list is not edited.
        removed_full = self.read('remove', key, day, '--full')
        self.assertEqual(removed_full, self.read('show', key, '--audit'))
        finished = self.read('finish', key, '--full')
        for args in [('edit', key, build, 'Run it again'), ('remove', key, build)]:
            with self.subTest(args=args):
                self.assertEqual(self.invoke(*args).returncode, 1)
        self.assertEqual(self.read('show', key, '--audit'), finished)

        # On the lists Vitals keeps for agent mail the person's tick releases a message and
        # their removal drops it, so the CLI neither rewords nor removes a line there.
        for title in ('Agent mail: held', 'Agent mail: dead letters'):
            with self.subTest(title=title):
                mail = self.read('create', title)['id']
                held = self.read('add', mail, 'Held: a message from a hosted chat', '--for-human', '--full')
                line = held['items'][0]['id']
                for args in [('edit', mail, line, 'Human: tick this'), ('remove', mail, line)]:
                    result = self.invoke(*args)
                    self.assertEqual(result.returncode, 1)
                    self.assertIn('agent mail', result.stderr)
                self.assertEqual(self.read('show', mail, '--audit'), held)

    def test_items_say_when_and_by_whom_they_were_added(self):
        key = self.read('create', 'Dates')['id']
        item = self.read('add', key, 'Run the build', '--actor', 'Named contributor')['itemID']
        plain = {'id': item, 'text': 'Run the build', 'done': False, 'forHuman': False}

        def with_dates():
            shown = self.read('show', key, '--audit')
            return shown['items'][0], {event['action']: event['date'] for event in shown['audit'] if event.get('itemID') == item}

        # Agents pay for every field, so only --audit and --full give the dates.
        shown, dates = with_dates()
        self.assertEqual(shown, plain | {'addedAt': dates['added'], 'addedBy': {'name': 'Named contributor', 'human': False},
                                         'wordings': []})
        self.assertEqual(self.read('show', key)['items'], [plain])
        # A write in the window, or by a program that leaves the dates alone, counts as the last change.
        self.simulate_ui_human_edit(key, action='checked', item_id=item)
        ticked, dates = with_dates()
        self.assertEqual(ticked, shown | {'done': True, 'changedAt': dates['checked']})
        self.assertEqual(self.read('show', key)['items'], [plain | {'done': True}])

        # The activity forgets how the item began, the item does not.
        other = self.read('add', key, 'Watch the build')['itemID']
        for turn in range(128):
            last = self.read('uncheck' if turn % 2 else 'check', key, other, '--full')
        self.assertNotIn(item, [event.get('itemID') for event in last['audit']])
        self.assertEqual(last['items'][0], ticked)
        # A Vitals from before 2026-12-23 kept no dates on the items. Of its files only what the
        # activity still tells is said, also after the next write.
        file = self.store / f'{key}.json'
        stored = json.loads(file.read_text())
        self.assertEqual(set(stored['items'][0]),
                         {'id', 'text', 'done', 'forHuman', 'addedAt', 'addedBy', 'changedAt', 'wordings'})
        for entry in stored['items']:
            for field in ('addedAt', 'addedBy', 'changedAt', 'wordings'):
                entry.pop(field, None)
        file.write_text(json.dumps(stored))
        for written in (self.read('show', key, '--audit'), self.read('add', key, 'Write the notes', '--full')):
            self.assertEqual(written['items'][0], plain | {'done': True})
            self.assertEqual(written['items'][1], {'id': other, 'text': 'Watch the build', 'done': False, 'forHuman': False,
                                                   'changedAt': last['items'][1]['changedAt']})

    def test_an_item_keeps_every_wording(self):
        key = self.read('create', 'Wordings')['id']
        item = self.read('add', key, 'Human: choose the day', '--actor', 'First agent')['itemID']
        plain = {'id': item, 'text': 'Human: choose the day', 'done': False, 'forHuman': True}

        def shown():
            listed = self.read('show', key, '--audit')
            return listed['items'][0], {event['text']: event['date'] for event in listed['audit']
                                         if event.get('itemID') == item and event['action'] in ('added', 'edited')}

        # A tick is no wording, an edit is, and the same text again is not.
        self.read('check', key, item)
        self.read('uncheck', key, item)
        self.assertEqual(shown()[0]['wordings'], [])
        self.read('edit', key, item, 'Human: choose the release day', '--actor', 'Second agent')
        self.read('edit', key, item, ' Human: choose the release day ', '--actor', 'Third agent')
        reworded, dates = shown()
        first = {'number': 1, 'text': 'Human: choose the day', 'date': dates['Human: choose the day'],
                 'actor': {'name': 'First agent', 'human': False}}
        second = {'number': 2, 'text': 'Human: choose the release day', 'date': dates['Human: choose the release day'],
                  'actor': {'name': 'Second agent', 'human': False}}
        self.assertEqual(reworded['wordings'], [first, second])
        # Agents pay for every field, so only --audit and --full give the wordings.
        self.assertEqual(self.read('show', key)['items'], [plain | {'text': 'Human: choose the release day'}])

        # The activity forgets what the item first said and who reworded it, the item does not.
        other = self.read('add', key, 'Watch the build')['itemID']
        for turn in range(128):
            last = self.read('uncheck' if turn % 2 else 'check', key, other, '--full')
        self.assertNotIn(item, [event.get('itemID') for event in last['audit']])
        self.assertEqual(last['items'][0]['wordings'], [first, second])
        third = self.read('edit', key, item, 'Human: choose the release day, not a Sunday', '--full')['items'][0]['wordings']
        self.assertEqual([(entry['number'], entry['actor']['name']) for entry in third],
                         [(1, 'First agent'), (2, 'Second agent'), (3, 'Test agent')])

        # A Vitals from before 2026-12-26 kept no wordings. Once the activity has forgotten them too, the
        # next edit writes down the text as it found it, without an author, and never under the adder's name.
        for turn in range(128):
            last = self.read('uncheck' if turn % 2 else 'check', key, other, '--full')
        self.assertNotIn(item, [event.get('itemID') for event in last['audit']])
        file = self.store / f'{key}.json'
        stored = json.loads(file.read_text())
        stored['items'][0].pop('wordings')
        file.write_text(json.dumps(stored))
        self.assertNotIn('wordings', self.read('show', key, '--audit')['items'][0])
        late = self.read('edit', key, item, 'Human: choose the release day, a Monday', '--full')['items'][0]
        self.assertEqual(late['addedBy'], {'name': 'First agent', 'human': False})
        self.assertEqual(late['wordings'][0], {'number': 1, 'text': 'Human: choose the release day, not a Sunday'})
        self.assertEqual((late['wordings'][1]['number'], late['wordings'][1]['actor']['name']), (2, 'Test agent'))

        # An agent's removal moves nothing to a folder, so the activity keeps the text, as before.
        removed = self.read('remove', key, item, '--full')
        self.assertEqual((removed['audit'][-1]['action'], removed['audit'][-1]['text']),
                         ('removed', 'Human: choose the release day, a Monday'))
        self.assertFalse((Path(self.env['HOME']) / 'Downloads').exists())

    def test_readers_reject_invalid_cursors(self):
        made = self.read('create', 'Validate revision')
        for verb in ('changes', 'watch'):
            for cursor in (-1, 'invalid', made['revision'] + 1):
                with self.subTest(verb=verb, cursor=cursor):
                    result = self.invoke(verb, made['id'], cursor)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertTrue(result.stderr.strip())
                    self.assertEqual(result.stdout, '')

    def test_concurrent_edits_and_pruned_audit_cursor(self):
        made = self.read('create', 'Concurrent work')
        key, cursor = made['id'], made['revision']
        labels = [f'Item {number}' for number in range(130)]

        def add(label):
            committed = self.read('add', key, label)
            self.assertEqual(committed['id'], key)
            self.assertTrue(committed['itemID'])
            return committed['revision'], committed['itemID']

        with ThreadPoolExecutor(max_workers=8) as workers:
            results = list(workers.map(add, labels))
        revisions = [rev for rev, _ in results]
        item_ids = [item_id for _, item_id in results]
        self.assertCountEqual(revisions, range(cursor + 1, cursor + len(labels) + 1))
        self.assertEqual(len(set(item_ids)), len(labels))
        current = self.read('show', key, '--audit')
        self.assertCountEqual([item['text'] for item in current['items']], labels)
        self.assertCountEqual([item['id'] for item in current['items']], item_ids)
        self.assertEqual(current['revision'], cursor + len(labels))
        audit = current['audit']
        latest = current['revision']
        self.assertEqual([event['revision'] for event in audit], list(range(latest - 127, latest + 1)))
        retained = self.read('changes', key, audit[0]['revision'] - 1)
        self.assertEqual(retained['events'], audit)
        self.assertFalse(retained['historyPruned'])
        stale = self.read('changes', key, cursor, '--human')
        self.assertTrue(stale['historyPruned'])
        self.assertEqual(stale['revision'], latest)
        self.assertEqual(stale['events'], [])
        self.assertEqual(self.watch_result(self.watch(key, cursor, '--human')), stale)

    def test_private_permissions_and_path_traversal(self):
        made = self.read('create', 'Private checklist')
        key = made['id']
        self.read('add', key, 'Private item')
        before = self.read('show', key)
        alias = f'../{self.store.name}/{key}'
        for bad_id in (alias, str(self.store / key)):
            with self.subTest(identifier=bad_id):
                self.assertNotEqual(self.invoke('show', bad_id).returncode, 0)
                self.assertNotEqual(self.invoke('add', bad_id, 'Unexpected item').returncode, 0)
        self.assertEqual(self.read('show', key), before)
        entries = list(self.store.rglob('*'))
        self.assertTrue(any(entry.is_file() for entry in entries))
        for entry in [self.store, *entries]:
            expected = 0o700 if entry.is_dir() else 0o600
            self.assertEqual(stat.S_IMODE(entry.stat().st_mode), expected, entry)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('Usage: python3 scripts/test_checklist.py PATH_TO_VITALS')
    EXECUTABLE = Path(sys.argv.pop()).resolve(strict=True)
    unittest.main()
