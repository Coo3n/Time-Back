from datetime import datetime, timedelta
import unittest
from unittest.mock import patch

from windows.agent import enforce
from windows.closing_warning import WarningStages, countdowns
from windows.core import SERIES_KEY, defaults
from windows.warning_panel import stack_layout


class WindowsWarnings(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 29, 0, 0)
        self.rules = dict(defaults(), enabled=True, start='18:00', end='00:30',
                          days=[0], domains=['example.org'], series=True)
        self.usage = dict(seconds={}, active=[])
        self.key = 'domain:example.org'

    def test_schedule_with_no_tab_data_and_full_minute(self):
        stages = WarningStages()
        for elapsed in range(-3, 1801):
            remaining = countdowns(self.rules, self.usage, self.now + timedelta(seconds=elapsed))
            visible = stages.update(remaining, elapsed)
            left = 1800 - elapsed
            expected = 0 < left <= 60 or any(0 <= stage - left < 10 for stage in (1800, 900, 300))
            self.assertEqual(visible, [('Сайты и сериалы', left)] if expected else [], left)

    def test_movie_and_short_video_timers(self):
        self.rules.update(movies=True, shorts=True, domains=[], series=False)
        self.rules['schedules']['category:shorts'] = dict(start='18:00', end='00:15', days=[0])
        left = countdowns(self.rules, self.usage, self.now + timedelta(minutes=14))
        self.assertEqual(left, {'category:movies': 960, 'category:shorts': 60})
        stages = WarningStages()
        self.assertEqual(stages.update(left, 0), [('Короткие видео', 60)])
        self.assertEqual(stages.update({'category:movies': 5}, 1), [('Фильмы', 5)])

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
        stages = WarningStages()
        self.assertEqual(stages.update({k: 1801 for k in left}, 0), [])
        self.assertEqual(stages.update(left, 1), [('Сайты и приложения', 1800)])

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
        stages.update({self.key: 33, SERIES_KEY: 901}, 27)
        self.assertEqual(stages.update({self.key: 32, SERIES_KEY: 900}, 28),
                         [('example.org', 32), ('Сериалы', 900)])
        self.assertEqual(stages.update({self.key: 22, SERIES_KEY: 890}, 38), [('example.org', 22)])
        self.assertEqual(stages.update({}, 39), [])

    def test_simultaneous_timers_and_all_previews(self):
        stages = WarningStages()
        deadlines = {'app:A': 20, self.key: 20, SERIES_KEY: 40, 'app:B': 60,
                     'domain:C': 300, 'domain:D': 900, 'app:E': 1800}
        for elapsed in range(-1, 61):
            left = {key: t - elapsed for key, t in deadlines.items() if t > elapsed}
            groups = stages.update(left, elapsed)
            timers = [t - elapsed for t in (20, 40, 60) if 0 < t - elapsed <= 60]
            early = [t - elapsed for t in (300, 900, 1800) if 0 <= elapsed < 10]
            self.assertEqual([seconds for _, seconds in groups], timers + early)
            if elapsed == 0:
                self.assertEqual(groups[0][0], 'Сайты и приложения')
            if elapsed == 20:
                self.assertEqual(groups[0][0], 'Сериалы')

    def test_stack_height_and_remaining_groups(self):
        groups = [('Example', left) for left in range(1, 9)]
        for height, count in [(720, 6), (434, 6), (433, 5), (298, 4), (94, 1), (58, 1), (57, 0)]:
            visible, more, inset = stack_layout(groups, height)
            self.assertEqual(visible, groups[:count])
            self.assertEqual(more, len(groups) - count)
            self.assertLessEqual(inset * 2 + count * 68 - 10, height)

    def test_short_windows_only_cross_thresholds_after_opening(self):
        for minutes, expected in [(1, []), (2, []), (3, []), (5, []), (7, [300]),
                                  (15, [300]), (30, [900, 300]), (31, [1800, 900, 300])]:
            with self.subTest(minutes=minutes):
                rules = dict(self.rules, start='00:00', end=f'00:{minutes:02d}', days=[1], series=False)
                stages, previews = WarningStages(), []
                duration = minutes * 60
                samples = {-1, 0, 1, duration - 60, duration - 1, duration}
                for stage in (1800, 900, 300):
                    if stage <= duration:
                        samples.update((duration - stage - 1, duration - stage))
                for elapsed in sorted(samples):
                    remaining = countdowns(rules, self.usage, self.now + timedelta(seconds=elapsed))
                    visible = stages.update(remaining, elapsed)
                    if 0 <= elapsed < duration and duration - elapsed <= 60:
                        self.assertEqual(visible, [('example.org', duration - elapsed)])
                    elif visible:
                        previews.append(visible[0][1])
                self.assertEqual(previews, expected)

    def test_late_start_sleep_and_quota_jumps(self):
        for seconds in (1800, 1750, 900, 800, 300, 180, 120):
            self.assertEqual(WarningStages().update({self.key: seconds}, 0), [])
        for seconds in (60, 42, 1):
            self.assertEqual(WarningStages().update({self.key: seconds}, 0), [('example.org', seconds)])
        stages = WarningStages()
        self.assertEqual(stages.update({self.key: 1801}, 0), [])
        self.assertEqual(stages.update({self.key: 1798}, 3), [('example.org', 1798)])
        self.assertEqual(stages.update({self.key: 901}, 4), [])
        self.assertEqual(stages.update({self.key: 900}, 604), [])  # Wake with stale usage.
        self.assertEqual(stages.update({self.key: 320}, 605), [])
        self.assertEqual(stages.update({self.key: 300}, 606), [])  # Clock jump.
        self.assertEqual(stages.update({self.key: 301}, 607), [])
        self.assertEqual(stages.update({self.key: 300}, 608), [])  # No replay.
        self.assertEqual(stages.update({self.key: 27}, 900), [('example.org', 27)])

    def test_lookahead_and_no_second_preview_for_fluctuating_quota(self):
        for seconds, expected in ((3, None), (2, 1802), (1, 1801)):
            before = self.now - timedelta(seconds=seconds)
            self.assertEqual(countdowns(self.rules, self.usage, before).get(self.key), expected)
        stages = WarningStages()
        self.assertEqual(stages.update({self.key: 301}, 0), [])
        self.assertEqual(stages.update({self.key: 300}, 1), [('example.org', 300)])
        for now in range(2, 11):
            self.assertTrue(stages.update({self.key: 300 + now % 2}, now))
        self.assertEqual(stages.update({self.key: 301}, 11), [])
        self.assertEqual(stages.update({self.key: 300}, 12), [])
        self.assertEqual(stages.update({self.key: 320}, 13), [])  # Extended window.
        self.assertEqual(stages.update({self.key: 301}, 32), [])
        self.assertEqual(stages.update({self.key: 300}, 33), [('example.org', 300)])
