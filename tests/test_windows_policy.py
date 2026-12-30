import datetime as dt
import tempfile
from pathlib import Path
import unittest
from windows.core import (blocked, can_append_app, change, commit_rules, defaults, edit_rule,
                          emergency, locked, normalize_boot, pause_available, read, save, sync_rules)
from mac.focus import proxy_blocks


class WindowsPolicy(unittest.TestCase):
    def test_executable_path_and_specific_schedule(self):
        r = defaults()
        path = r'C:\Games\Steam\game.exe'
        r.update(enabled=True, apps=[path], domains=['example.com'])
        r['schedules']['app:' + path] = dict(start='23:00', end='01:00', days=[1])
        now = dt.datetime(2026, 11, 11, 0, 30)
        self.assertFalse(blocked(r, 'app:' + path, now))
        self.assertTrue(proxy_blocks(r, 'example.com', now))
        self.assertTrue(blocked(r, 'app:' + path, now.replace(hour=1)))

    def test_lock_pause_relaunch_and_reboot(self):
        now = dt.datetime(2026, 11, 10, 14)
        r = defaults()
        r.update(enabled=True, lockedBoot='boot-a')
        with self.assertRaises(ValueError):
            change(r, dict(r, enabled=False), 'boot-a')
        paused = emergency(r, 'boot-a', now)
        self.assertFalse(blocked(paused, 'domain:example.com', now))
        self.assertTrue(blocked(paused, 'domain:example.com', now + dt.timedelta(minutes=15)))
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / 'rules.json'
            save(file, paused)
            restored = read(file)
            with self.assertRaises(ValueError):
                emergency(restored, 'boot-a', now + dt.timedelta(hours=1))
            after_boot = normalize_boot(restored, 'boot-b')
            self.assertFalse(after_boot['enabled'])
            self.assertIsNone(after_boot['lockedBoot'])
            self.assertEqual(after_boot['emergencyDay'], '2026-11-10')

    def test_invalid_schedules_rejected_without_destroying_saved_rules(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / 'rules.json'
            r = defaults()
            save(file, r)
            invalid = dict(r, schedules={'app:x': dict(start='12:00', end='12:00', days=[1])})
            with self.assertRaises(ValueError):
                save(file, invalid)
            self.assertEqual(read(file), r)


class ProtectedRules(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.file = Path(folder.name) / 'rules.json'
        self.now = dt.datetime(2026, 12, 27, 23, 45)
        self.tomorrow = self.now + dt.timedelta(days=1)
        self.rules = dict(defaults(), enabled=True, lockedBoot='a', persistentLock=True,
                          domains=['youtube.com'], start='22:00', end='02:00', days=[6], limitMinutes=60)
        self.key = 'domain:youtube.com'

    def test_pause_crossing_midnight_and_reboot(self):
        r = emergency(self.rules, 'a', self.now)
        save(self.file, r)
        after = sync_rules(self.file, 'b', self.now + dt.timedelta(minutes=5))
        self.assertTrue(locked(after, 'b'))
        self.assertEqual(after['pauseUntil'], r['pauseUntil'])
        for elapsed in (15 * 60, 3 * 3600, 86399):
            now = self.now + dt.timedelta(seconds=elapsed)
            with self.assertRaises(ValueError):
                emergency(after, 'b', now)
            self.assertFalse(pause_available(dict(after, lastPauseAt=None), now))
        legacy = normalize_boot(dict(r, persistentLock=False, lastPauseAt=None), 'b')
        self.assertFalse(pause_available(legacy, self.now + dt.timedelta(hours=1)))
        self.assertTrue(pause_available(after, self.tomorrow))
        self.assertFalse(pause_available(dict(after, lastPauseAt=None, pauseUntil=None), self.now))

    def test_week_subset_including_sunday_wrap_quota_and_audio(self):
        shorter = dict(start='00:00', end='01:00', days=[0], limitMinutes=30)
        r = edit_rule(self.rules, 'a', 'save', self.key, shorter)
        self.assertEqual(r['pendingChanges'], {})
        self.assertEqual(r['schedules'][self.key]['limitMinutes'], 30)
        for wider in (dict(shorter, end='02:10'), dict(shorter, days=[1]),
                      dict(shorter, scheduleEnabled=False), dict(shorter, limitMinutes=61),
                      dict(shorter, limitMinutes=0), dict(shorter, backgroundAudio=False),
                      dict(shorter, extraSlots=[dict(start='01:40', end='03:30', days=[0])])):
            changed = edit_rule(self.rules, 'a', 'save', self.key, wider, now=self.now)
            self.assertEqual(changed['schedules'], {})
            self.assertEqual(changed['pendingChanges'][self.key]['at'], self.tomorrow.timestamp())
        r = edit_rule(r, 'a', 'reset', self.key)
        self.assertEqual(r['pendingChanges'][self.key]['kind'], 'reset')
        r = edit_rule(r, 'a', 'save', 'common', dict(shorter, limitMinutes=10))
        self.assertEqual(r['limitMinutes'], 10)
        r = edit_rule(r, 'a', 'reset', self.key)
        self.assertEqual(r['pendingChanges'], {})
        self.assertNotIn(self.key, r['schedules'])

    def test_common_audio_only_for_sites_without_overrides(self):
        window = dict(start='22:00', end='02:00', days=[6], limitMinutes=30, backgroundAudio=False)
        self.assertIn('common', edit_rule(self.rules, 'a', 'save', 'common', window)['pendingChanges'])
        apps = dict(self.rules, apps=['example.exe'], domains=[])
        personal = dict(apps, domains=['youtube.com'], schedules={self.key: dict(window, backgroundAudio=True)})
        for rules in [apps, personal, dict(apps, domains=['example.org'])]:
            edited = edit_rule(rules, 'a', 'save', 'common', window)
            self.assertEqual(edited['limitMinutes'], 30)
            self.assertFalse(edited['pendingChanges'])

    def test_legacy_exclusions_and_union_of_adjacent_slots(self):
        first = dict(start='18:00', end='19:00', days=[0])
        r = dict(self.rules, **first, extraSlots=[dict(start='19:00', end='20:00', days=[0])])
        merged = dict(first, end='20:00', limitMinutes=60)
        self.assertFalse(edit_rule(r, 'a', 'save', 'common', merged)['pendingChanges'])
        r['scheduleMode'] = 'block'
        self.assertTrue(edit_rule(r, 'a', 'save', 'common', merged)['pendingChanges'])
        allowed = dict(merged, start='20:00', end='21:00')
        self.assertFalse(edit_rule(r, 'a', 'save', 'common', allowed)['pendingChanges'])

    def test_independent_deadlines_during_pause_and_stale_writes(self):
        r = emergency(self.rules, 'a', self.now)
        r = edit_rule(r, 'a', 'unlock', 'unlock', now=self.now)
        wider = dict(start='18:00', end='22:00', days=[1])
        r = edit_rule(r, 'a', 'save', self.key, wider, now=self.now)
        r = edit_rule(r, 'a', 'save', self.key, dict(wider, end='23:00'),
                      now=self.now + dt.timedelta(minutes=2))
        save(self.file, r)
        self.assertEqual(sync_rules(self.file, 'a', self.tomorrow - dt.timedelta(seconds=1)), r)
        unlocked = sync_rules(self.file, 'b', self.tomorrow)
        self.assertFalse(locked(unlocked, 'b'))
        self.assertTrue(unlocked['enabled'])
        self.assertEqual(list(unlocked['pendingChanges']), [self.key])
        with self.assertRaises(ValueError):
            commit_rules(self.file, r, dict(r, pendingChanges={}))
        applied = sync_rules(self.file, 'b', self.tomorrow + dt.timedelta(minutes=2))
        self.assertEqual(applied['schedules'][self.key]['end'], '23:00')
        self.assertFalse(applied['pendingChanges'])
        self.assertEqual(applied['lastPauseAt'], self.now.timestamp())
        self.assertEqual(sync_rules(self.file, 'b', self.tomorrow + dt.timedelta(days=1)), applied)

    def test_last_removal_releases_lock_and_cancel_does_not_remove(self):
        remove = edit_rule(self.rules, 'a', 'remove', self.key, now=self.now)
        self.assertEqual(edit_rule(remove, 'a', 'cancel', self.key), self.rules)
        save(self.file, remove)
        current = sync_rules(self.file, 'b', self.tomorrow)
        self.assertFalse(locked(current, 'b'))
        self.assertEqual(current['domains'], [])
        self.assertFalse(current['pendingChanges'])

    def test_locked_windows_paths(self):
        r = dict(self.rules, apps=[r'C:\Games\Example', r'C:\Editors\Example.exe'])
        self.assertFalse(can_append_app(r, 'c:/games/Example/../Example/game.exe'))
        self.assertFalse(can_append_app(r, 'C:/EDITORS/example.EXE'))
        self.assertFalse(can_append_app(r, 'C:/Editors'))
        self.assertTrue(can_append_app(r, 'C:/Games/Example2/game.exe'))


class WindowsEditorProtection(unittest.TestCase):
    def test_only_the_editor_pid_is_exempt_even_when_using_shared_python(self):
        import ctypes
        from unittest.mock import Mock, patch
        from windows import platform_win as win

        for relative in ('TimeBack/app/runtime/pythonw.exe', 'Python312/pythonw.exe'):
            with self.subTest(relative=relative), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                own = root / relative
                own.parent.mkdir(parents=True)
                paths = {101: str(own), 102: str(own), 103: str(root / 'other/pythonw.exe'),
                         104: str(root / 'game.exe')}
                user, kernel = Mock(), Mock()
                user.EnumWindows.side_effect = lambda visit, _: [visit(pid, 0) for pid in paths]
                user.GetWindowThreadProcessId.side_effect = lambda hwnd, ref: setattr(ref._obj, 'value', hwnd)
                kernel.OpenProcess.side_effect = lambda access, inherit, pid: pid
                def image(pid, flags, name, size):
                    name.value = paths[pid]
                    return True
                kernel.QueryFullProcessImageNameW.side_effect = image
                kernel.CreateMutexW.return_value = 555
                kernel.OpenMutexW.side_effect = lambda access, inherit, name: (
                    556 if name == kernel.CreateMutexW.call_args.args[2] else None)
                apis = {'user32': user, 'kernel32': kernel}
                with patch.object(ctypes, 'WinDLL', create=True, side_effect=lambda name, **_: apis[name]), \
                        patch.object(ctypes, 'get_last_error', create=True, return_value=0), \
                        patch.object(ctypes, 'WINFUNCTYPE', create=True, return_value=lambda fn: fn):
                    with patch.object(win.os, 'getpid', return_value=101):
                        self.assertEqual(win.register_editor(), 555)
                    with patch.object(win.os, 'getpid', return_value=100):
                        # A legacy rule matches our exe, its folder and an unrelated program.
                        targets = [str(own.parent), *paths.values()]
                        win.check_apps(targets, [])
                        self.assertEqual([call.args[0] for call in user.PostMessageW.call_args_list],
                                         [102, 103, 104])
                        user.GetForegroundWindow.return_value = 101
                        self.assertFalse(win.foreground_activity(targets)['matchedApps'])
                        user.GetForegroundWindow.return_value = 102
                        self.assertIn(str(own), win.foreground_activity(targets)['matchedApps'])
