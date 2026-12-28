"""Loopback-only regressions for the HTTP proxy and live policy worker."""
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPConnection
from pathlib import Path
import json
import os
import selectors
import socket
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from mac.focus import ProxyHandler, RelaySelector, Rule
from shared.worker import UsageRuntime


def receive(sock, size):
    data = bytearray()
    while len(data) < size:
        chunk = sock.recv(size - len(data))
        if not chunk:
            break
        data.extend(chunk)
    return bytes(data)


class RelayTests(unittest.TestCase):
    def open_relay(self, *, high=None, plain=False, blocked=None, timeout=120, stalled=None):
        # Exercise the actual parser and CONNECT handshake without DNS or a
        # listening server. The two endpoints stand in for browser and origin.
        browser, client = socket.socketpair()
        remote, origin = socket.socketpair()
        if stalled is not None:
            class ObservedSocket(socket.socket):
                def send(self, data):
                    try:
                        written = super().send(data)
                    except BlockingIOError:
                        stalled.set()
                        raise
                    if written < len(data):
                        stalled.set()
                    return written
            remote = ObservedSocket(fileno=remote.detach())
        if high:
            import fcntl
            sock = client if high == 'client' else remote
            duplicate = socket.socket(fileno=fcntl.fcntl(sock, fcntl.F_DUPFD, 1050))
            sock.close()
            if high == 'client':
                client = duplicate
            else:
                remote = duplicate
        browser.settimeout(2)
        origin.settimeout(2)
        remote.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 8192)
        origin.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 32768)
        server = SimpleNamespace(blocks=blocked or (lambda host: False),
                                 connect=lambda host, port: remote)
        errors = []

        class Handler(ProxyHandler):
            policy_interval = 0.02
            stall_timeout = timeout

        def run():
            try:
                with client, remote:
                    Handler(client, ('test', 0), server)
            except Exception as error:
                errors.append(error)

        def finish():
            browser.close()
            origin.close()
            thread.join(2)
            self.assertFalse(thread.is_alive(), 'relay did not release its thread')
            if errors:
                raise errors[0]

        thread = threading.Thread(target=run, daemon=True)
        self.addCleanup(finish)
        thread.start()
        if plain:
            browser.sendall(b'GET http://example.test/a HTTP/1.1\r\nHost: example.test\r\n\r\n')
        else:
            browser.sendall(b'CONNECT example.test:443 HTTP/1.1\r\nHost: example.test\r\n\r\n')
            header = b'HTTP/1.0 200 Connection established\r\n\r\n'
            self.assertEqual(receive(browser, len(header)), header)
        return browser, origin, thread

    def upload(self, browser, payload):
        # Windows implements socketpair with TCP. Fill the actual kernel
        # buffers asynchronously instead of assuming a particular capacity.
        pool = ThreadPoolExecutor(max_workers=1)
        self.addCleanup(pool.shutdown)
        def send():
            browser.sendall(payload)
            browser.shutdown(socket.SHUT_WR)
        return pool.submit(send)

    @unittest.skipUnless(os.name == 'posix', 'F_DUPFD is POSIX-specific')
    def test_large_descriptor_on_either_end(self):
        import resource
        limit = resource.getrlimit(resource.RLIMIT_NOFILE)[0]
        if limit != resource.RLIM_INFINITY and limit <= 1050:
            self.skipTest('process descriptor limit too low')
        for side in ('client', 'upstream'):
            with self.subTest(side=side):
                browser, origin, _ = self.open_relay(high=side)
                browser.sendall(b'ping')
                self.assertEqual(receive(origin, 4), b'ping')
                origin.sendall(b'pong')
                self.assertEqual(receive(browser, 4), b'pong')

    def test_slow_receiver_preserves_reverse_traffic_and_drains_before_fin(self):
        # Exercise the fallback used on Windows as well as the local backend.
        for backend in dict.fromkeys((RelaySelector, selectors.SelectSelector)):
            with self.subTest(backend=backend.__name__), patch('mac.focus.RelaySelector', backend):
                stalled = threading.Event()
                browser, origin, thread = self.open_relay(stalled=stalled)
                payload = bytes(range(256)) * 8192
                sender = self.upload(browser, payload)
                self.assertTrue(stalled.wait(1), 'no backpressure on this platform')
                first = origin.recv(1)
                origin.sendall(b'ack')
                self.assertEqual(receive(browser, 3), b'ack')
                self.assertEqual(first + receive(origin, len(payload) - 1), payload)
                sender.result(timeout=2)
                self.assertEqual(origin.recv(1), b'')
                origin.sendall(b'done')
                origin.shutdown(socket.SHUT_WR)
                self.assertEqual(receive(browser, 4), b'done')
                thread.join(1)
                self.assertFalse(thread.is_alive())

    def test_stalled_write_checks_policy_and_has_a_deadline(self):
        for revoke in (True, False):
            with self.subTest(revoke=revoke):
                stop = threading.Event()
                stalled = threading.Event()
                calls = []
                def blocked(host):
                    calls.append(host)
                    return stop.is_set()
                browser, origin, thread = self.open_relay(
                    blocked=blocked, timeout=120 if revoke else 0.25, stalled=stalled)
                self.upload(browser, b'x' * 2097152)
                self.assertTrue(stalled.wait(1), 'no backpressure on this platform')
                calls.clear()
                if revoke:
                    stop.set()
                thread.join(1)
                self.assertFalse(thread.is_alive())
                self.assertLess(len(calls), 100, 'selector was spinning on a blocked writer')

    def test_plain_http_fin_does_not_wait_for_browser(self):
        browser, origin, thread = self.open_relay(plain=True)
        request = b'GET /a HTTP/1.1\r\nHost: example.test\r\nConnection: close\r\n\r\n'
        self.assertEqual(receive(origin, len(request)), request)
        response = b'HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nOK'
        origin.sendall(response)
        origin.shutdown(socket.SHUT_WR)
        self.assertEqual(receive(browser, len(response)), response)
        thread.join(1)
        self.assertFalse(thread.is_alive())
        self.assertEqual(browser.recv(1), b'')

    def test_client_cancel_during_reply_is_quiet(self):
        with patch.object(ProxyHandler, 'handle_one_request', side_effect=BrokenPipeError):
            handler = ProxyHandler.__new__(ProxyHandler)
            handler.handle()
            self.assertTrue(handler.close_connection)


class WorkerTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.path = Path(root.name) / 'rules.json'

    def test_health_tracks_completed_ticks(self):
        with patch('shared.worker.time') as clock:
            clock.monotonic.return_value = 10
            runtime = UsageRuntime(self.path, port=0)
            self.addCleanup(runtime.store.close)
            self.addCleanup(runtime.proxy.server_close)
            self.addCleanup(runtime.proxy.shutdown)

            def health():
                client = HTTPConnection(*runtime.proxy.server_address, timeout=2)
                try:
                    client.request('GET', '/_timeback/health')
                    return client.getresponse().status
                finally:
                    client.close()

            self.assertEqual(health(), 503)
            runtime.tick({})
            self.assertEqual(health(), 200)
            clock.monotonic.return_value = 17
            self.assertEqual(health(), 200)
            with patch('shared.worker.atomic_json', side_effect=OSError), self.assertRaises(OSError):
                runtime.tick({})
            clock.monotonic.return_value = 18
            self.assertEqual(health(), 503)
            runtime.tick({})
            self.assertEqual(health(), 200)

    def test_normalize_on_tick_not_on_each_packet(self):
        with patch.object(UsageRuntime, 'ensure_proxy'):
            runtime = UsageRuntime(self.path)
            self.addCleanup(runtime.store.close)
            for enabled in (False, True, False):
                self.path.write_text(json.dumps(dict(enabled=enabled, apps=[], days=[], start='00:00',
                    end='01:00', domains=['*.EXAMPLE.test', 'YouTube.com'])), encoding='utf-8')
                runtime.tick({})
                with patch.object(Rule, 'from_dict', side_effect=AssertionError('reparsed rules')):
                    for host in ('example.test', 'm.example.test.', 'youtu.be'):
                        self.assertEqual(runtime.blocks(host), enabled)
                    self.assertFalse(runtime.blocks('unrelated.test'))
