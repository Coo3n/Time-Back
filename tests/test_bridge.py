import io
import json
import struct
import unittest
from pathlib import Path
import tempfile
from unittest.mock import patch
from browser.host import read_message, write_message, sanitize_pulse

class BridgeTests(unittest.TestCase):
    def test_native_host_on_windows_legacy_code_page(self):
        from browser import host
        # A Windows UI language must not change the encoding of the manifest.
        original = Path.read_text
        def read_text(file, encoding=None, **options):
            return original(file, encoding=encoding or 'cp1252', **options)

        extension = Path(host.__file__).parent / 'extension-id.txt'
        origin = 'chrome-extension://' + extension.read_text(encoding='ascii').strip() + '/'
        with tempfile.TemporaryDirectory() as folder, patch.object(Path, 'read_text', read_text), \
                patch('browser.host.state_folder', return_value=Path(folder)), \
                patch('sys.argv', ['host.py', origin]), patch('sys.stdin') as source, patch('sys.stdout') as dest:
            source.buffer = io.BytesIO()
            write_message(source.buffer, {'browser': 'edge', 'focused': True, 'tabs': []})
            source.buffer.seek(0)
            dest.buffer = io.BytesIO()
            host.main()
            dest.buffer.seek(0)
            self.assertEqual(read_message(dest.buffer)['targets'], [])
            self.assertEqual(list((Path(folder) / 'browsers').iterdir()), [])

    def test_delayed_message_does_not_refresh_old_focus(self):
        msg = dict(browser='chrome', focused=True, observedAt=97.5,
                   tabs=[dict(host='youtube.com', active=True)])
        self.assertEqual(sanitize_pulse(msg,dict(domains=['youtube.com']),100)['updated'],97.5)
        msg['observedAt']=101
        self.assertFalse(sanitize_pulse(msg,dict(domains=['youtube.com']),100)['focused'])

    def test_host_keeps_only_rule_identity(self):
        events = [dict(host='sub.youtube.com',active=True,audible=True),
                  dict(host='private.example',active=False,audible=False)]
        for browser in ['chrome', 'edge', 'yandex']:
            msg = dict(browser=browser, focused=True, audioSupported=True, tabs=events)
            pulse = sanitize_pulse(msg, dict(domains=['youtube.com','*']), now=1)
            self.assertEqual(pulse['tabs'][0]['host'], 'youtube.com')
            self.assertEqual(pulse['tabs'][1]['host'], '*')
            self.assertTrue(pulse['audioSupported'])
            self.assertEqual(pulse['browser'], browser)
            msg['audioSupported'] = False
            self.assertFalse(sanitize_pulse(msg,dict(domains=['youtube.com']),now=1)['tabs'][0]['audible'])

    def test_registration_in_isolated_home(self):
        from browser.install_browser import install
        with tempfile.TemporaryDirectory() as root, patch('pathlib.Path.home', return_value=Path(root)), \
                patch('sys.platform', 'darwin'):
            install()
            for name in ['Google/Chrome', 'Microsoft Edge', 'Yandex/YandexBrowser']:
                file = Path(root)/'Library/Application Support'/name/'NativeMessagingHosts/local.timeback.browser.json'
                self.assertTrue(file.is_file(), name)
                self.assertEqual(len(json.loads(file.read_text())['allowed_origins']), 1)

    def test_native_message_framing(self):
        output = io.BytesIO(); write_message(output, {'hello': 'привет'})
        self.assertEqual(read_message(io.BytesIO(output.getvalue())), {'hello': 'привет'})
        with self.assertRaises(ValueError):
            read_message(io.BytesIO(struct.pack('<I', 300000)))
        with self.assertRaises(ValueError):
            read_message(io.BytesIO(struct.pack('<I', 10) + b'{}'))

    def test_sanitize_only_selected_hosts_and_limit_size(self):
        rules = dict(domains=['youtube.com'])
        pulse = sanitize_pulse({'browser':'chrome','focused':True,'tabs':[
            dict(host='www.youtube.com',active=True,audible=False),
            dict(host='bank.example',active=True,audible=False)]}, rules, now=123)
        self.assertEqual(len(pulse['tabs']), 1)
        self.assertEqual(pulse['updated'], 123)
        with self.assertRaises(ValueError):
            sanitize_pulse(dict(browser='chrome', tabs=[{}]*501), rules, now=123)
        with self.assertRaises(ValueError):
            sanitize_pulse(dict(browser='made-up', tabs=[]), rules, now=123)
