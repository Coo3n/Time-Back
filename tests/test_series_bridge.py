"""Browser category contract, isolated from live rules and usage history."""
from datetime import datetime
import json
import unittest
from unittest.mock import patch

from shared.usage import activity_reasons
from browser.host import policy_reply, report_attempt, sanitize_pulse


class SeriesBridgeTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 21, 12, 0)
        self.rules = dict(enabled=True, series=True, domains=[], start='17:00', end='19:00',
                          days=list(range(7)), scheduleEnabled=True, limitMinutes=15)
        self.usage = dict(date='2026-12-21', seconds={}, updated=self.now.timestamp())

    def reply(self):
        return policy_reply(self.rules, self.usage, self.now)

    def test_schedule_limit_pause_and_removal(self):
        self.assertEqual(self.reply()['targets'], [])
        self.assertEqual(self.reply()['series']['notice'],
                         dict(reason='schedule', at=int(self.now.replace(hour=17).timestamp())))
        self.rules['schedules'] = {'category:series': dict(scheduleEnabled=False, limitMinutes=3)}
        self.usage['seconds']['category:series'] = 179
        self.assertFalse(self.reply()['series']['blocked'])
        self.usage['seconds']['category:series'] = 180
        self.assertEqual(self.reply()['series']['notice']['reason'], 'limit')
        self.rules['pauseUntil'] = self.now.timestamp()+100
        self.assertFalse(self.reply()['series']['blocked'])
        del self.rules['pauseUntil']
        self.usage['date'] = '2026-12-20'
        self.assertEqual(self.reply()['series']['used'], 0)
        self.rules.pop('series')
        self.assertIsNone(self.reply()['series'])

    def test_only_active_focused_supported_tab(self):
        now = self.now.timestamp()
        msg = dict(focused=True, seriesSupported=True, seriesActive=True,
                   url='https://private.test/watch', title='unknown series',
                   tabs=[dict(host='private.test', active=True)])
        for browser in ['chrome', 'edge', 'yandex']:
            msg['browser'] = browser
            pulse = sanitize_pulse(msg, self.rules, now)
            self.assertTrue(pulse['seriesSupported'])
            self.assertTrue(pulse['seriesActive'])
            self.assertEqual(pulse['tabs'], [])
            self.assertNotRegex(json.dumps(pulse), 'private|unknown|url|title')
        for change in [dict(focused=False), dict(seriesSupported=1), dict(seriesActive=1),
                       dict(browser='safari'), dict(observedAt=now-4)]:
            self.assertNotIn('seriesActive', sanitize_pulse({**msg, **change}, self.rules, now))
        self.assertNotIn('seriesSupported', sanitize_pulse(dict(msg, seriesSupported=False), self.rules, now))
        for change in [dict(enabled=False), dict(series=False)]:
            self.assertNotIn('seriesActive', sanitize_pulse(msg, {**self.rules, **change}, now))

    @patch('browser.host.record_site_attempt')
    def test_series_attempt_requires_current_block(self, record):
        now = self.now.timestamp()
        msg = dict(browser='chrome', focused=True, siteAttempt=now, seriesSupported=True)
        for enabled in (False, True):
            self.rules['enabled'] = enabled
            policy = self.reply()
            report_attempt(None, msg, sanitize_pulse(msg, self.rules, now), policy['targets'],
                           policy['healthy'], now, policy['series'])
            self.assertEqual(record.call_count, int(enabled))

    def test_media_is_opt_in_and_counted_only_once_across_sources(self):
        stamp = self.now.timestamp()
        for name in ('movies', 'shorts'):
            key = 'category:' + name
            self.assertIsNone(self.reply()[name])
            msg = dict(browser='chrome', focused=True, url='private', title='private',
                       **{name + 'Supported': True, name + 'Active': True})
            self.assertNotIn(name + 'Active', sanitize_pulse(msg, self.rules, stamp))
            self.rules[name] = True
            self.rules['schedules'] = {key: dict(scheduleEnabled=False, limitMinutes=1)}
            pulse = sanitize_pulse(msg, self.rules, stamp)
            self.assertNotIn('private', json.dumps(pulse))
            activity = dict(browser='chrome', updated=stamp, tabStatus='ok', tabUpdated=stamp)
            self.assertEqual(activity_reasons(self.rules, activity, [pulse], stamp), {key: 'tab'})
            activity[name + 'Active'] = True
            self.assertEqual(activity_reasons(self.rules, activity, [pulse], stamp), {key: 'tab'})
            self.assertEqual(activity_reasons(self.rules, activity, [], stamp), {key: 'tab'})
            self.assertFalse(self.reply()[name]['blocked'])
            self.usage['seconds'][key] = 60
            self.assertTrue(self.reply()[name]['blocked'])
            self.assertEqual(self.reply()['targets'], [])
            self.assertEqual(self.reply()['series']['used'], 0)
            self.rules.pop(name)

    def test_conflicting_detectors_bill_only_one_category_and_domain(self):
        stamp = self.now.timestamp()
        self.rules.update(movies=True, domains=['example.org'])
        tab = dict(browser='chrome', updated=stamp, tabStatus='ok', tabUpdated=stamp,
                   tabTarget='domain:example.org', moviesActive=True)
        pulse = dict(browser='chrome', focused=True, updated=stamp, seriesActive=True)
        self.assertEqual(activity_reasons(self.rules, tab, [pulse], stamp),
                         {'category:series': 'tab', 'domain:example.org': 'tab'})
        pulse['updated'] -= 5
        self.assertEqual(activity_reasons(self.rules, tab, [pulse], stamp),
                         {'category:movies': 'tab', 'domain:example.org': 'tab'})
