from datetime import datetime, timedelta
import unittest
from unittest.mock import patch

from windows.agent import enforce
from windows.closing_warning import WarningStages, countdowns
from windows.core import SERIES_KEY, defaults


class WindowsWarnings(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 29, 0, 0)
        self.rules = dict(defaults(), enabled=True, start='18:00', end='00:30',
                          days=[0], domains=['example.org'], series=True)
        self.usage = dict(seconds={}, active=[])
        self.key = 'domain:example.org'

    def test_schedule_with_no_tab_data_and_full_minute(self):
        stages = WarningStages()
        for elapsed in range(-1, 1801):
            remaining = countdowns(self.rules, self.usage, self.now + timedelta(seconds=elapsed))
            visible = stages.update(remaining, elapsed)
            left = 1800 - elapsed
            expected = 0 < left <= 60 or any(0 <= stage - left < 10 for stage in (1800, 900, 300))
            self.assertEqual(visible, [('Сайты и сериалы', left)] if expected else [], left)

    def test_overlapping_windows_and_pause(self):
        self.rules.update(extraSlots=[dict(start='00:15', end='01:00', days=[1])])
        self.assertEqual(countdowns(self.rules, self.usage, self.now), {})
        self.rules.update(scheduleMode='block', start='23:45', end='01:00')
        self.assertEqual(countdowns(self.rules, self.usage, self.now), {})
        self.rules['pauseUntil'] = self.now.timestamp() + 900
        self.assertEqual(countdowns(self.rules, self.usage, self.now)[self.key], 900)
        self.rules['enabled'] = False
        self.assertEqual(countdowns(self.rules, self.usage, self.now), {})

    @patch('windows.agent.check_apps')
    def test_only_running_apps_warn_and_only_blocked_apps_close(self, check):
        game, idle, closed = (rf'C:\Games\{name}.exe' for name in ('Game', 'Other', 'Closed'))
        self.rules['apps'] = [game, idle, closed]
        self.rules['schedules']['app:' + closed] = dict(start='08:00', end='09:00', days=[0])
        check.return_value = (['Closed.exe'], {game})
        waiting, left = enforce(self.rules, self.usage, self.now)
        check.assert_called_once_with([closed], [game, idle])
        self.assertEqual(waiting, ['Closed.exe'])
        self.assertEqual(left, {self.key: 1800, SERIES_KEY: 1800, 'app:' + game: 1800})
        self.assertEqual(WarningStages().update(left, 0), [('Сайты и приложения', 1800)])

    def test_individual_quota_and_midnight_reset(self):
        self.rules['schedules'][self.key] = dict(scheduleEnabled=False, limitMinutes=15)
        self.usage['seconds'][self.key] = 840.1
        self.assertNotIn(self.key, countdowns(self.rules, self.usage, self.now))
        self.usage['active'] = [self.key]
        self.assertEqual(countdowns(self.rules, self.usage, self.now)[self.key], 60)
        before_midnight = self.now - timedelta(seconds=30)
        self.assertEqual(countdowns(self.rules, self.usage, before_midnight)[self.key], 930)
        self.usage['seconds'][self.key] = 900
        self.assertNotIn(self.key, countdowns(self.rules, self.usage, self.now))

    def test_timer_survives_another_preview_until_disabled(self):
        stages = WarningStages()
        stages.update({self.key: 60}, 0)
        self.assertEqual(stages.update({self.key: 32, SERIES_KEY: 900}, 28),
                         [('example.org', 32), ('Сериалы', 900)])
        self.assertEqual(stages.update({self.key: 22, SERIES_KEY: 890}, 38), [('example.org', 22)])
        self.assertEqual(stages.update({}, 39), [])
