from datetime import datetime, timedelta
from http.client import HTTPConnection
from pathlib import Path
import threading
import unittest

from mac.focus import Proxy
from shared.blocked import notice, render


class BlockedPage(unittest.TestCase):
    def test_schedule_and_quota(self):
        def date(day, hour=0, minute=0):
            return datetime(2026, 12, day, hour, minute)
        key = 'domain:example.test'
        window = dict(start='18:15', end='03:30', days=[0, 1, 2, 3, 4], limitMinutes=15)
        rules = dict(schedules={key: window})
        for when, exhausted, opening in (
            (date(25, 16), False, date(25, 18, 15)),
            (date(26, 3, 30), False, date(28, 18, 15)),
            (date(25, 23), True, date(26)),
            (date(26, 2), True, date(28, 18, 15)),
        ):
            self.assertEqual(notice(rules, key, when, 900 if exhausted else 0),
                             dict(reason='limit' if exhausted else 'schedule', at=int(opening.timestamp())))
        window.update(scheduleMode='block', extraSlots=[dict(start='03:00', end='09:15', days=[5])])
        self.assertEqual(notice(rules, key, date(25, 23), 0)['at'], int(date(26, 9, 15).timestamp()))
        window.update(scheduleEnabled=False)
        self.assertEqual(notice(rules, key, date(25, 23), 900)['at'], int(date(26).timestamp()))
        self.assertEqual(notice({'days': []}, key, date(25, 23), 0), {})

    def test_extensions_share_script_free_fallback(self):
        root = Path(__file__).resolve().parents[1]
        self.assertEqual(render(now=datetime(2026, 12, 24, 23)), (root / 'browser/safari/extension/blocked.html').read_bytes())

    def test_sky_and_access_copy(self):
        for hour, scene in [(4,'night'), (5,'morning'), (10,'morning'), (11,'day'),
                            (16,'day'), (17,'sunset'), (20,'sunset'), (21,'night')]:
            now = datetime(2026, 12, 26, hour)
            page = render('schedule', int((now + timedelta(minutes=45)).timestamp()), now=now).decode()
            self.assertIn(f'<html lang="ru" data-scene="{scene}">', page)
            self.assertIn(f'Доступ <strong>с {hour:02d}:45</strong>', page)
        at = datetime(2026, 12, 28, 18, 15)
        self.assertIn('Доступ <strong>28 декабря в 18:15</strong>', render('limit', int(at.timestamp()), now=now).decode())

    def test_local_and_http_responses(self):
        opening = datetime.now() + timedelta(hours=5)
        at = int(opening.timestamp())
        proxy = Proxy(('127.0.0.1', 0), lambda host: True, notice=lambda host: dict(reason='limit', at=at))
        threading.Thread(target=proxy.serve_forever, daemon=True).start()
        self.addCleanup(proxy.server_close)
        self.addCleanup(proxy.shutdown)
        for url, status, expected in (
                (f'/_timeback/blocked?reason=schedule&at={at}', 200, 'Доступ <strong>'),
                ('http://example.test/secret?private', 403, 'Лимит исчерпан'),
                ('/_timeback/blocked?reason=limit&at=%3Cscript%3Esecret', 200, '<p hidden>')):
            conn = HTTPConnection(*proxy.server_address, timeout=3)
            self.addCleanup(conn.close)
            conn.request('GET', url)
            reply = conn.getresponse()
            self.assertEqual(reply.status, status)
            self.assertIn("default-src 'none'", reply.getheader('Content-Security-Policy'))
            self.assertEqual(reply.getheader('Cache-Control'), 'no-store')
            content = reply.read().decode()
            self.assertIn(expected, content)
            self.assertIn('class="scene"', content)
            self.assertNotIn('<script', content)
            self.assertNotIn('secret', content)
            self.assertNotIn('example.test', content)
            if '%3C' not in url:
                self.assertIn(opening.strftime('%H:%M'), content)
