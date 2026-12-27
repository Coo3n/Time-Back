"""Ephemeral loopback fixture only. Never read or edit live Time Back data."""
from datetime import datetime
from http.client import HTTPConnection
import json
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from browser.host import sanitize_pulse, report_attempt
from shared.worker import UsageRuntime


class SiteAttempt(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.file = self.folder / 'site-attempt.json'
        self.rules = dict(enabled=True, domains=['example.test'], start='01:00', end='02:00',
                          days=[], apps=[], scheduleEnabled=True)

    def verify_file(self):
        data = json.loads(self.file.read_text())
        self.assertEqual(list(data.keys()), ['at'])
        self.assertIsInstance(data['at'], float)
        self.assertLess(abs(time.time() - data['at']), 4)
        self.assertEqual(list(self.folder.glob('site-attempt*')), [self.file])

    @patch('shared.worker.sys.platform', 'darwin')
    def test_browser_pulse(self):
        now = datetime.now().timestamp()
        payload = dict(browser='chrome', focused=True, observedAt=now, siteAttempt=now, tabs=[])
        def send(healthy=True, blocked=True, **kwargs):
            message = dict(payload, **kwargs)
            pulse = sanitize_pulse(message, self.rules, now)
            self.assertNotIn('siteAttempt', pulse)
            report_attempt(self.folder, message, pulse, [{'blocked':blocked}], healthy, now)

        for sample in ({'focused':False}, {'siteAttempt':True}, {'siteAttempt':now-4},
                       {'siteAttempt':now+1}, {'siteAttempt':None}, {'observedAt':now-5},
                       {'blocked':False}, {'healthy':False}):
            send(**sample)
            self.assertFalse(self.file.exists(), sample)
        with patch('shared.worker.sys.platform', 'win32'):
            send()
            self.assertFalse(self.file.exists())
        send()
        self.verify_file()

    @patch('shared.worker.sys.platform', 'darwin')
    def test_proxy_counts_only_user_document_navigation(self):
        path = self.folder / 'native-rules.json'
        path.write_text(json.dumps(self.rules))
        worker = UsageRuntime(path, 0)
        self.addCleanup(worker.store.close)
        self.assertIsNotNone(worker.proxy)
        self.addCleanup(worker.proxy.server_close)
        self.addCleanup(worker.proxy.shutdown)
        worker.tick({})
        event = threading.Event()
        callback = worker.proxy.attempt
        def written():
            callback()
            event.set()
        worker.proxy.attempt = written
        navigation = {'Sec-Fetch-Dest':'document', 'Sec-Fetch-Mode':'navigate', 'Sec-Fetch-User':'?1'}
        def request(headers, method='GET', target='http://example.test/secret?search', status=403):
            conn = HTTPConnection(*worker.proxy.server_address, timeout=3)
            try:
                conn.request(method, target, headers=headers)
                reply = conn.getresponse()
                self.assertEqual(reply.status, status)
                reply.read()
            finally:
                conn.close()

        request(navigation, 'CONNECT', 'example.test:443')
        request(navigation, 'GET', '/_timeback/blocked?reason=limit', 200)
        request(navigation, 'GET', 'http://example.test/_timeback/blocked')
        request({})
        for extra in [{'Sec-Fetch-User':'?0'}, {'Sec-Fetch-Mode':'cors'}, {'Sec-Fetch-Dest':'image'},
                      {'Sec-Fetch-Dest':'iframe'}, {'Purpose':'prefetch'}, {'Cache-Control':'max-age=0'}]:
            request({**navigation, **extra})
        self.assertFalse(event.wait(.1))
        self.assertFalse(self.file.exists())
        request(navigation)
        self.assertTrue(event.wait(1))
        self.verify_file()
