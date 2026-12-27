import json
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest.mock import patch
from shared.worker import UsageRuntime


class ActivityRuntime(unittest.TestCase):
    def test_proxy_forgets_yesterdays_quota_before_first_tick(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(UsageRuntime, 'ensure_proxy'), \
                patch('shared.worker.datetime') as clock:
            runtime = UsageRuntime(Path(folder) / 'rules.json')
            self.addCleanup(runtime.store.close)
            runtime.rules.update(enabled=True, domains=['example.test'], start='23:00',
                                 end='01:30', days=[0], limitMinutes=5)
            runtime.snapshot = dict(date='2026-12-21', seconds={'domain:example.test': 300})
            clock.now.return_value = datetime(2026, 12, 21, 23, 59, 59)
            self.assertTrue(runtime.blocks('example.test'))
            self.assertEqual(runtime.block_notice('example.test')['reason'], 'limit')
            clock.now.return_value = datetime(2026, 12, 22)
            self.assertFalse(runtime.blocks('example.test'))
            clock.now.return_value = datetime(2026, 12, 22, 1, 30)
            self.assertTrue(runtime.blocks('example.test'))
            self.assertEqual(runtime.block_notice('example.test')['reason'], 'schedule')

    def test_safari_selected_tab_without_extension(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(UsageRuntime, 'ensure_proxy'), \
                patch('shared.worker.datetime') as clock, patch('shared.worker.time.monotonic') as elapsed:
            file = Path(directory)/'native-rules.json'
            file.write_text(json.dumps(dict(enabled=True, domains=['youtube.com'], apps=[],
                start='00:00', end='23:59', days=[0], scheduleEnabled=False, limitMinutes=15)))
            runtime = UsageRuntime(file)
            self.addCleanup(runtime.store.close)
            key = 'domain:youtube.com'
            def tick(i, **change):
                now = datetime(2026, 12, 25, 12, 0, i)
                clock.now.return_value = now
                elapsed.return_value = i
                data = dict(browser='safari', updated=now.timestamp(), visible=True, locked=False,
                            tabTarget=key, tabStatus='ok', tabUpdated=now.timestamp(), tabAccess={'safari':'ok'})
                return runtime.tick(dict(data, **change))
            self.assertEqual(tick(0)['reasons'], {key:'tab'})
            self.assertEqual(tick(1, tabTarget=None)['seconds'], {key:1})
            self.assertEqual(tick(2, tabTarget=None)['reasons'], {})
            self.assertEqual(tick(3)['reasons'], {key:'tab'})
            self.assertEqual(tick(4, visible=False)['reasons'], {})
            self.assertEqual(tick(5, locked=True)['seconds'], {key:2})
            self.assertEqual(tick(6, browser=None)['reasons'], {})
            denied = tick(7, tabStatus='denied', tabAccess={'safari':'denied'})
            self.assertEqual(denied['tabAccess'], {'safari':'denied'})
            self.assertEqual(denied['audioBrowsers'], [])
            self.assertEqual(denied['seconds'], {key:2})
            self.assertEqual(tick(8)['reasons'], {key:'tab'})
            self.assertEqual(tick(9)['seconds'], {key:3})

    def test_worker_reasons_and_time(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(UsageRuntime, 'ensure_proxy'), \
                patch('shared.worker.datetime') as clock, patch('shared.worker.time.monotonic') as elapsed:
            folder = Path(directory)
            key = 'domain:youtube.com'
            rule = dict(enabled=True, domains=['youtube.com'], apps=[], start='00:00', end='23:59',
                        days=list(range(7)), scheduleEnabled=False, limitMinutes=1)
            file = folder/'native-rules.json'
            file.write_text(json.dumps(rule))
            runtime = UsageRuntime(file)
            self.addCleanup(runtime.store.close)
            (folder/'browsers').mkdir()
            start = datetime(2026, 12, 25, 13)
            def tick(i, **kwargs):
                now = start + timedelta(seconds=i)
                clock.now.return_value = now
                elapsed.return_value = i
                a = dict(updated=now.timestamp(), tabUpdated=now.timestamp(), browser='chrome',
                         tabStatus='ok', tabTarget=key, visible=True, tabAccess={'chrome':'ok','safari':'denied'})
                return runtime.tick(dict(a, **kwargs))
            for name in ['a', 'b']:
                (folder/'browsers'/f'{name}.json').write_text(json.dumps(dict(
                    updated=start.timestamp(), browser='chrome', audioSupported=True,
                    tabs=[dict(host='youtube.com', audible=True, active=True)], focused=True)))
            self.assertEqual(tick(0)['reasons'], {key:'tab'})
            snap = tick(1, visible=False)
            self.assertEqual(snap['reasons'], {key:'audio'})
            self.assertEqual(snap['seconds'], {key:1})
            self.assertEqual(snap['audioBrowsers'], ['chrome'])
            self.assertEqual(snap['tabAccess']['safari'], 'denied')
            self.assertEqual(tick(4, tabTarget=None)['active'], [])
            self.assertEqual(tick(5, tabTarget=None)['seconds'], {key:1})
            runtime.store.db.execute('UPDATE usage SET seconds=59')
            tick(6)
            self.assertEqual(tick(7)['reasons'], {})
            self.assertEqual(tick(8)['seconds'], {key:60})
            self.assertEqual(tick(9)['audioBrowsers'], [])
            rule.update(scheduleEnabled=True, days=[])
            file.write_text(json.dumps(rule))
            self.assertEqual(tick(10)['active'], [])
            rule.update(pauseUntil=start.timestamp()+900)
            file.write_text(json.dumps(rule))
            self.assertEqual(tick(11)['reasons'], {key:'tab'})
            self.assertEqual(tick(12)['seconds'], {key:61})
