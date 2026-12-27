import datetime as dt
import tempfile
from pathlib import Path
import unittest
from windows.core import defaults, blocked, save, read, change, emergency, normalize_boot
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
