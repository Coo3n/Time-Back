"""Exercise the actual Windows bridge with isolated files and no OS calls."""
from datetime import datetime, timedelta
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch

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

    def test_category_only_lock_and_quota(self):
        self.assertIn('error', self.api.call('lock'))
        self.ok('addSeries')
        self.ok('saveTarget', key=KEY, window=WINDOW)
        self.ok('lock')
        rules = read(self.rules)
        for action in ['addSeries', 'saveTarget', 'resetTarget', 'removeTarget']:
            reply = self.api.call(action, dict(key=KEY, window=dict(WINDOW, limitMinutes=60)))
            self.assertIn('закреплены', reply['error'])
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

    def test_locked_legacy_rule_cannot_add_series(self):
        self.ok('addSite', value='example.org')
        self.ok('lock')
        self.assertIn('закреплены', self.api.call('addSeries')['error'])
        self.assertFalse(read(self.rules)['series'])
