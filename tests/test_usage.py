import datetime as dt
from pathlib import Path
import tempfile
import unittest
from shared.policy import closed, effective, target_for_host
from shared.usage import UsageStore, active_targets
from shared import usage


def rules():
    return dict(enabled=True, start='19:00', end='20:00', days=list(range(7)), apps=['game'],
                domains=['youtube.com'], schedules={}, scheduleEnabled=False, limitMinutes=1)


class UsageTests(unittest.TestCase):
    def test_multiple_profiles_only_one_foreground(self):
        r = rules()
        r['domains'] += ['other.test', '*']
        a = dict(updated=100, browser='chrome', tabStatus='denied')
        older = dict(updated=98, browser='chrome', focused=True, audioSupported=True,
                     tabs=[dict(host='youtube.com',active=True,audible=False)])
        newer = dict(updated=100, browser='chrome', focused=True, audioSupported=True,
                     tabs=[dict(host='other.test',active=True,audible=False)])
        for pulses in ([newer,older],[older,newer]):
            self.assertEqual(usage.activity_reasons(r,a,pulses,100),{'domain:other.test':'tab'})
        older['tabs'][0]['audible'] = True
        self.assertEqual(usage.activity_reasons(r,a,[newer,older],100),
                         {'domain:other.test':'tab','domain:youtube.com':'audio'})
        newer['tabs']=[]
        self.assertEqual(usage.activity_reasons(r,a,[older,newer],100),{'domain:youtube.com':'audio'})

    def test_unconfirmed_audio_cannot_spend(self):
        p = dict(updated=10,browser='chrome',focused=False,tabs=[dict(host='youtube.com',audible=True)])
        self.assertEqual(usage.activity_reasons(rules(),{},[p],10),{})

    def test_no_hidden_spending_while_limit_is_off(self):
        r = rules()
        r['domains'].append('other.test')
        key='domain:youtube.com'
        r['schedules'][key]=dict(limitMinutes=0,scheduleEnabled=False)
        a = dict(updated=100,browser='chrome',tabStatus='ok',tabUpdated=100,tabTarget=key)
        with tempfile.TemporaryDirectory() as folder:
            store=UsageStore(Path(folder)/'usage.sqlite3')
            self.addCleanup(store.close)
            now=dt.datetime(2026,12,25,12)
            for i in range(75):
                store.sample(r, [key], now+dt.timedelta(seconds=i), i)
            self.assertEqual(store.snapshot(now)['seconds'],{})
            self.assertEqual(usage.activity_reasons(r,a,[],100),{})
            r['schedules'][key]['limitMinutes']=1
            store.sample(r,[key],now+dt.timedelta(seconds=75),75)
            self.assertEqual(store.snapshot(now)['seconds'],{})
            store.sample(r,[key],now+dt.timedelta(seconds=76),76)
            self.assertEqual(store.snapshot(now)['seconds'],{key:1})

    def test_focus_audio_and_duplicates(self):
        r = rules()
        key = 'domain:youtube.com'
        a = dict(updated=100, app='game', visible=False, browser='chrome')
        p = dict(updated=100, browser='chrome', focused=True, audioSupported=True,
                 tabs=[dict(host='youtube.com', active=True, audible=False)])
        self.assertEqual(active_targets(r, a, [p], 100), set())
        p['tabs'][0]['audible'] = True
        self.assertEqual(usage.activity_reasons(r, a, [p, p], 100), {key: 'audio'})
        a.update(visible=True, tabStatus='ok', tabUpdated=100, tabTarget=key)
        self.assertEqual(usage.activity_reasons(r, a, [p, p], 100), {'app:game':'app', key:'tab'})
        a.update(tabTarget=None, app='other')
        p['audioSupported'] = False
        self.assertEqual(usage.activity_reasons(r, a, [p], 100), {})
        a.update(tabTarget=key, locked=True)
        self.assertEqual(usage.activity_reasons(r, a, [p], 100), {})

    def test_stale_or_denied_native(self):
        r = rules()
        key = 'domain:youtube.com'
        a = dict(updated=100, visible=True, browser='yandex', tabUpdated=100, tabTarget=key, tabStatus='ok')
        p = dict(updated=100, browser='chrome', focused=True, tabs=[dict(host='youtube.com', active=True)])
        self.assertEqual(usage.activity_reasons(r, a, [], 100), {key:'tab'})
        for bad in [dict(tabUpdated=96), dict(tabUpdated=101), dict(tabStatus='denied'),
                    dict(tabTarget='domain:other.test'), dict(browser=None), dict(visible=False)]:
            self.assertEqual(usage.activity_reasons(r, dict(a, **bad), [p], 100), {})
        p['browser'] = 'yandex'
        self.assertEqual(usage.activity_reasons(r, dict(a, tabStatus='denied'), [p], 100), {key:'tab'})
        self.assertEqual(usage.activity_reasons(r, dict(a, tabStatus='inactive'), [p], 100), {})
        self.assertEqual(usage.activity_reasons(r, dict(a, tabTarget=None), [p], 100), {})
        self.assertEqual(usage.activity_reasons(r, dict(a, tabStatus='denied'), [dict(p,updated=96)],100), {})

    def test_sleep_without_monotonic_gap(self):
        with tempfile.TemporaryDirectory() as folder:
            store = UsageStore(Path(folder)/'usage.sqlite3')
            self.addCleanup(store.close)
            now = dt.datetime(2026, 12, 25, 12)
            store.sample(rules(), ['app:game'], now, 10)
            store.sample(rules(), [], now + dt.timedelta(hours=1), 11)
            self.assertEqual(store.snapshot(now)['seconds'], {})

    def test_combined_and_independent_policy(self):
        r = rules(); now = dt.datetime(2026, 11, 10, 12)
        self.assertFalse(closed(r, 'app:game', now, 59))
        self.assertTrue(closed(r, 'app:game', now, 60))
        r['scheduleEnabled'] = True
        self.assertTrue(closed(r, 'app:game', now, 0))
        self.assertFalse(closed(r, 'app:game', now.replace(hour=19), 0))
        r['pauseUntil'] = now.timestamp() + 900
        self.assertFalse(closed(r, 'app:game', now, 60))
        r['schedules']['app:game'] = dict(start='01:00', end='02:00', days=[], scheduleEnabled=False, limitMinutes=0)
        self.assertFalse(closed(r, 'app:game', now.replace(hour=22), 600))

    def test_duplicate_audio_and_foreground_and_expiry(self):
        r = rules(); now = 1000
        app = dict(updated=now, app='game', browser=None, locked=False)
        pulse = dict(updated=now, browser='chrome', focused=False, audioSupported=True,
                     tabs=[dict(host='youtube.com', active=False, audible=True)] * 2)
        self.assertEqual(active_targets(r, app, [pulse], now), {'app:game', 'domain:youtube.com'})
        self.assertEqual(active_targets(r, app, [pulse], now + 10), set())
        r['schedules']['domain:youtube.com'] = dict(start='00:00', end='23:59', days=[], backgroundAudio=False)
        self.assertEqual(active_targets(r, app, [pulse], now), {'app:game'})

    def test_persistence_midnight_sleep_and_disabled(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / 'usage.sqlite3'
            store = UsageStore(file)
            r = rules(); start = dt.datetime(2026, 11, 10, 23, 59, 59)
            store.sample(r, {'app:game'}, start, 10)
            store.sample(r, {'app:game'}, start + dt.timedelta(seconds=2), 12)
            self.assertEqual(store.snapshot(start)['seconds']['app:game'], 1)
            self.assertEqual(store.snapshot(start + dt.timedelta(seconds=2))['seconds']['app:game'], 1)
            store.sample(r, {'app:game'}, start + dt.timedelta(hours=1), 3610)
            self.assertEqual(store.snapshot(start + dt.timedelta(hours=1))['seconds']['app:game'], 1)
            r['enabled'] = False
            store.sample(r, {'app:game'}, start + dt.timedelta(hours=1, seconds=1), 3611)
            self.assertEqual(store.snapshot(start + dt.timedelta(hours=1))['seconds']['app:game'], 1)
            store.close()
            again = UsageStore(file)
            self.assertEqual(again.snapshot(start + dt.timedelta(hours=1))['seconds']['app:game'], 1)
            again.close()

    def test_longest_domain_and_inherited_values(self):
        r = rules(); r['domains'] = ['*', 'example.com', 'video.example.com']
        self.assertEqual(target_for_host(r, 'a.video.example.com'), 'domain:video.example.com')
        self.assertEqual(target_for_host(r, 'other.test'), 'domain:*')
        self.assertEqual(effective(r, 'app:game')['limitMinutes'], 1)
        r['schedules']['app:game'] = dict(start='23:00', end='01:00', days=[1], limitMinutes=0)
        self.assertEqual(effective(r, 'app:game')['limitMinutes'], 0)
