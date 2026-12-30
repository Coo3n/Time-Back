"""Exercise the actual Windows bridge with isolated files and no OS calls."""
from datetime import datetime, timedelta
from pathlib import Path
import os
import runpy
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from browser.host import policy_reply, sanitize_pulse
from shared.usage import UsageStore, active_targets
from windows.core import blocked, defaults, read, save


KEY = 'category:series'
WINDOW = dict(start='18:00', end='19:00', days=[0], scheduleMode='allow',
              scheduleEnabled=True, limitMinutes=1)
MONDAY = datetime(2026, 12, 21, 18)


class WindowsSeries(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        data = Path(folder.name)
        self.rules = data / 'rules.json'
        script = Path(__file__).resolve().parents[1] / 'windows/app.pyw'
        with patch.object(sys, 'path', sys.path.copy()), \
                patch.multiple('windows.platform_win', DATA=data, RULES=self.rules,
                               STATUS=data / 'status.json', boot_id=lambda: 'boot', start_agent=lambda: None), \
                patch('windows.system_proxy.WinInetSettings') as adapter, \
                patch('windows.icons.png_for') as self.icon:
            adapter.return_value.read.return_value = {'flags': 0}
            self.api = runpy.run_path(str(script))['API']()

    def ok(self, action, **payload):
        self.assertEqual(self.api.call(action, payload), {'ok': True})

    def test_legacy_and_invalid_switch(self):
        legacy = dict(defaults(), enabled=True, domains=['example.org'])
        legacy.pop('series')
        save(self.rules, legacy)
        snapshot = self.api.call('state')['rules']
        self.assertFalse(blocked(snapshot, KEY, MONDAY))
        self.assertTrue(blocked(snapshot, 'domain:example.org', MONDAY))
        self.assertIn('error', self.api.call('saveTarget', dict(key=KEY, window=WINDOW)))
        for invalid in [1, 'false', None]:
            with self.assertRaises(ValueError):
                save(self.rules, dict(legacy, series=invalid))
        self.assertEqual(read(self.rules), snapshot)

    def test_add_override_reset_remove(self):
        self.ok('addSite', value='example.org')
        self.ok('toggle', enabled=True)
        self.ok('addSeries')
        self.assertEqual(self.api.call('icon', {'key': KEY}), {})
        self.icon.assert_not_called()
        self.ok('saveTarget', key=KEY, window=WINDOW)
        self.ok('addSeries')
        rules = self.api.call('state')['rules']
        self.assertIs(rules['series'], True)
        self.assertEqual(rules['domains'], ['example.org'])
        self.assertFalse(blocked(rules, KEY, MONDAY))
        self.assertTrue(blocked(rules, KEY, MONDAY.replace(hour=19)))
        self.assertTrue(blocked(rules, KEY, MONDAY + timedelta(days=1)))
        self.assertTrue(blocked(rules, 'domain:example.org', MONDAY))
        self.ok('resetTarget', key=KEY)
        self.assertTrue(blocked(read(self.rules), KEY, MONDAY))
        self.ok('saveTarget', key=KEY, window=WINDOW)
        self.ok('removeTarget', key=KEY)
        rules = read(self.rules)
        self.assertFalse(rules['series'])
        self.assertNotIn(KEY, rules['schedules'])
        self.assertEqual(rules['domains'], ['example.org'])

    def test_multiple_access_windows_shared_budget_and_lock(self):
        self.ok('addSeries')
        second = dict(start='22:00', end='01:30', days=[0, 6])
        window = dict(WINDOW, extraSlots=[second])
        self.ok('saveTarget', key='common', window=window)
        self.ok('toggle', enabled=True)
        r = read(self.rules)
        for day, h, m, expected in [(0, 0, 45, False), (0, 1, 30, True), (0, 18, 30, False),
                                   (0, 19, 0, True), (0, 22, 0, False), (1, 1, 29, False), (1, 1, 30, True)]:
            now = MONDAY.replace(hour=h, minute=m) + timedelta(days=day)
            self.assertEqual(blocked(r, KEY, now), expected)
            self.assertTrue(blocked(r, KEY, now, 60))
        self.ok('saveTarget', key=KEY, window=window)
        self.ok('saveTarget', key='common', window=WINDOW)
        self.assertEqual(read(self.rules)['extraSlots'], [])
        self.assertEqual(read(self.rules)['schedules'][KEY]['extraSlots'], [second])
        self.assertIn('error', self.api.call('saveTarget', dict(key=KEY, window=dict(window, extraSlots=[second]*8))))
        self.ok('lock')
        # Removing an access slot cannot open any new minutes.
        self.ok('saveTarget', key=KEY, window=WINDOW)
        self.assertEqual(read(self.rules)['schedules'][KEY]['extraSlots'], [])
        self.assertEqual(read(self.rules)['pendingChanges'], {})

    def test_category_only_lock_and_quota(self):
        self.assertIn('error', self.api.call('lock'))
        self.ok('addSeries')
        self.ok('saveTarget', key=KEY, window=WINDOW)
        self.ok('lock')
        rules = read(self.rules)
        self.assertIn('error', self.api.call('addSeries'))
        for action, kind in [('saveTarget', 'save'), ('resetTarget', 'reset'), ('removeTarget', 'remove')]:
            self.ok(action, key=KEY, window=dict(WINDOW, limitMinutes=60))
            current = read(self.rules)
            self.assertEqual(current['pendingChanges'][KEY]['kind'], kind)
            self.assertEqual(dict(current, pendingChanges={}), rules)
        self.ok('cancelChange', key=KEY)
        self.assertEqual(read(self.rules), rules)
        store = UsageStore(self.rules.parent / 'usage.sqlite3')
        self.addCleanup(store.close)
        for second in range(62):
            now = MONDAY + timedelta(seconds=second)
            activity = dict(browser='edge', updated=now.timestamp())
            message = dict(browser='edge', focused=True, seriesSupported=True, seriesActive=True)
            pulse = sanitize_pulse(message, rules, now.timestamp())
            active = active_targets(rules, activity, [pulse], now.timestamp())
            store.sample(rules, active, now, second)
            reply = policy_reply(rules, store.snapshot(now), now)
            self.assertEqual(reply['targets'], [])
            self.assertEqual(reply['series']['used'], min(60, second))
            self.assertEqual(reply['series']['blocked'], second >= 60)
        self.assertEqual(store.snapshot(MONDAY + timedelta(days=1))['seconds'], {})

    def test_upgrading_a_legacy_lock_requires_a_separate_action(self):
        self.ok('addSeries')
        self.assertIn('error', self.api.call('persistLock'))
        original = dict(read(self.rules), enabled=True, lockedBoot='boot', lastPauseAt=1500)
        save(self.rules, original)
        self.assertIn('error', self.api.call('lock'))
        self.assertEqual(self.api.call('state')['rules'], original)
        self.ok('persistLock')
        self.assertEqual(read(self.rules), dict(original, persistentLock=True))
        self.assertIn('error', self.api.call('persistLock'))

    def test_locked_draft_is_one_use_and_cannot_touch_old_targets(self):
        self.ok('addSite', value='youtube.com')
        self.ok('lock')
        for value in ('m.youtube.com', 'https://youtu.be/watch', 'googleapis.com'):
            self.assertIn('error', self.api.call('addSite', {'value': value}))
        draft = self.api.call('addSeries')['draft']
        self.assertFalse(read(self.rules)['series'])
        self.assertEqual(draft['keys'], [KEY])
        for bad in [{'domain:youtube.com': WINDOW}, {KEY: dict(WINDOW, scheduleEnabled=False, limitMinutes=0)}]:
            self.assertIn('error', self.api.call('commitAddition', {'id': draft['id'], 'windows': bad}))
        self.ok('commitAddition', id=draft['id'], windows={KEY: WINDOW})
        self.assertEqual(read(self.rules)['schedules'][KEY]['limitMinutes'], 1)
        self.assertIn('error', self.api.call('commitAddition', {'id': draft['id'], 'windows': {}}))
        draft = self.api.call('addMovies')['draft']
        self.ok('emergency')
        self.assertIn('error', self.api.call('commitAddition', {'id': draft['id'], 'windows': {}}))
        self.assertFalse(read(self.rules)['movies'])
        self.assertIn('error', self.api.call('toggle', {'enabled': False}))
        self.assertIn('error', self.api.call('disconnectSites'))
        self.ok('unlock')
        self.assertTrue(self.api.call('state')['locked'])
        self.ok('cancelChange', key='unlock')
        self.assertTrue(read(self.rules)['persistentLock'])

    def test_independent_media_categories(self):
        self.ok('addMovies')
        self.ok('saveTarget', key='category:movies', window=WINDOW)
        self.ok('lock')
        draft = self.api.call('addShorts')['draft']
        self.ok('commitAddition', id=draft['id'], windows={'category:shorts': dict(WINDOW, limitMinutes=2)})
        rules = read(self.rules)
        self.assertFalse(rules['series'])
        self.assertEqual(rules['domains'], [])
        for name in ('movies', 'shorts'):
            key = 'category:' + name
            self.assertEqual(self.api.call('icon', {'key': key}), {})
            message = {'browser': 'edge', 'focused': True, name + 'Supported': True, name + 'Active': True}
            pulse = sanitize_pulse(message, rules, MONDAY.timestamp())
            activity = dict(browser='edge', updated=MONDAY.timestamp())
            self.assertEqual(active_targets(rules, activity, [pulse], MONDAY.timestamp()), {key})
        reply = policy_reply(rules, dict(date='2026-12-21', seconds={'category:movies': 60}), MONDAY)
        self.assertTrue(reply['movies']['blocked'])
        self.assertFalse(reply['shorts']['blocked'])
        self.assertIsNone(reply['series'])

    def test_picker_rejects_time_back_executable_and_aliases_only(self):
        own = self.rules.parent / 'runtime' / 'pythonw.exe'
        own.parent.mkdir()
        own.touch()
        alias = own.parent / 'alias.exe'
        os.link(own, alias)
        external = self.rules.parent / 'pythonw.exe'
        external.touch()
        self.api.window = Mock()
        dialog = self.api.window.create_file_dialog
        with patch.object(sys, 'executable', str(own)), patch.dict(self.api.call.__globals__, webview=Mock()):
            dialog.return_value = [str(own), str(own).upper(), str(own.parent / '..' / 'runtime' / own.name),
                                   str(alias)]
            self.assertIn('Time Back', self.api.call('pickApps')['error'])
            self.assertFalse(read(self.rules)['apps'])
            self.ok('addSeries')
            self.ok('lock')
            dialog.return_value = [str(own), str(external)]
            draft = self.api.call('pickApps')['draft']
            self.assertEqual(draft['keys'], ['app:' + str(external.resolve())])
            self.ok('commitAddition', id=draft['id'], windows={})
            self.assertEqual(read(self.rules)['apps'], [str(external.resolve())])

    def test_locked_site_sets_draft_only_contains_new_domains(self):
        self.ok('addSite', value='twitch.tv')
        self.ok('lock')
        items = self.api.call('catalog', {'kind': 'streams'})['items']
        self.assertNotIn('twitch.tv', [item['id'] for item in items])
        self.assertIn('error', self.api.call('addPreset', dict(kind='streams', ids=['twitch.tv'])))
        self.assertIn('error', self.api.call('addPreset', dict(kind='streams', ids=['kick.com'], always=True)))
        draft = self.api.call('addPreset', dict(kind='streams', ids=['kick.com', 'trovo.live']))['draft']
        self.ok('commitAddition', id=draft['id'], windows={'domain:kick.com': WINDOW})
        rules = read(self.rules)
        self.assertEqual(rules['domains'], ['twitch.tv', 'kick.com', 'trovo.live'])
        self.assertEqual(list(rules['schedules']), ['domain:kick.com'])
        self.assertIn('poki.com', [i['id'] for i in self.api.call('catalog', {'kind': 'gaming'})['items']])
