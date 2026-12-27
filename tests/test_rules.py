import datetime as dt
import socket
import socketserver
import threading
import unittest
from mac.focus import Rule, Proxy, normalize_domain

class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        while data := self.request.recv(4096):
            self.request.sendall(data)

class FocusTests(unittest.TestCase):
    def test_weekday_overnight_and_boundaries(self):
        rule = Rule(True, '23:00', '01:00', (4,), ('example.test',), ('example.game',))
        for stamp, allowed in [('2026-11-13T22:59', False), ('2026-11-13T23:00', True),
                               ('2026-11-14T00:59', True), ('2026-11-14T01:00', False)]:
            now = dt.datetime.fromisoformat(stamp)
            self.assertEqual(not rule.blocks('www.example.test', now), allowed)
            self.assertEqual(not rule.blocks_app('example.game', now), allowed)
            self.assertFalse(rule.blocks('badexample.test', now))

    def test_normalization(self):
        self.assertEqual(normalize_domain('https://EXAMPLE.test./shorts'), 'example.test')
        for value in ('a b', 'https://foo.test:55', '*.example.test', 'localhost'):
            with self.assertRaises(ValueError):
                normalize_domain(value)

    def test_local_health_without_forwarding(self):
        proxy = Proxy(('127.0.0.1', 0), lambda host: True)
        threading.Thread(target=proxy.serve_forever, daemon=True).start()
        self.addCleanup(proxy.server_close)
        self.addCleanup(proxy.shutdown)
        with socket.create_connection(proxy.server_address, timeout=3) as client:
            client.sendall(b'GET /_timeback/health HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n')
            response = client.recv(4096)
            self.assertIn(b'200', response)
            self.assertIn(b'X-TimeBack-Proxy: 1', response)

    def test_http_proxy_applies_domain_rules(self):
        proxy = Proxy(('127.0.0.1', 0), lambda host: host == 'example.test')
        threading.Thread(target=proxy.serve_forever, daemon=True).start()
        self.addCleanup(proxy.server_close)
        self.addCleanup(proxy.shutdown)
        with socket.create_connection(proxy.server_address, timeout=3) as client:
            client.sendall(b'GET http://example.test/ HTTP/1.1\r\nHost: example.test\r\n\r\n')
            self.assertIn(b'403', client.recv(4096))

    def test_proxy_stops_existing_tunnel_and_keeps_unselected_host(self):
        echo = socketserver.ThreadingTCPServer(('127.0.0.1', 0), Echo)
        echo.daemon_threads = True
        blocked = threading.Event()
        def connect(host, port):
            return socket.create_connection(echo.server_address, timeout=2)
        proxy = Proxy(('127.0.0.1', 0), lambda host: blocked.is_set() and host == 'example.test', connect)
        for server in (echo, proxy):
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
        def request(host):
            sock = socket.create_connection(proxy.server_address, timeout=3)
            self.addCleanup(sock.close)
            sock.sendall(f'CONNECT {host}:443 HTTP/1.1\r\nHost: {host}:443\r\n\r\n'.encode())
            header = b''
            while not header.endswith(b'\r\n\r\n'):
                chunk = sock.recv(1)
                if not chunk:
                    break
                header += chunk
            return sock, header
        tunnel, response = request('example.test')
        self.assertIn(b'200', response)
        tunnel.sendall(b'ping')
        self.assertEqual(tunnel.recv(4), b'ping')
        blocked.set()
        self.assertEqual(tunnel.recv(1), b'')
        self.assertIn(b'403', request('example.test')[1])
        self.assertIn(b'200', request('elsewhere.test')[1])

if __name__ == '__main__':
    unittest.main()

class GeneralProxyTests(unittest.TestCase):
    def test_connect_preserves_nonstandard_https_port(self):
        ports=[]
        echo=socketserver.ThreadingTCPServer(('127.0.0.1',0),Echo);echo.daemon_threads=True
        def connect(host,port):ports.append(port);return socket.create_connection(echo.server_address)
        proxy=Proxy(('127.0.0.1',0),lambda h:False,connect)
        for server in [echo,proxy]:
            threading.Thread(target=server.serve_forever,daemon=True).start();self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        with socket.create_connection(proxy.server_address,timeout=2) as sock:
            sock.sendall(b'CONNECT service.example:8443 HTTP/1.1\r\nHost: service.example:8443\r\n\r\n')
            data=b''
            while not data.endswith(b'\r\n\r\n'):data+=sock.recv(1)
            self.assertIn(b'200',data);self.assertEqual(ports,[8443])
            sock.sendall(b'hello');self.assertEqual(sock.recv(5),b'hello')
    def test_http_chunked_upload_and_port(self):
        captured=[]
        class Upload(socketserver.BaseRequestHandler):
            def handle(self):
                data=b''
                while not data.endswith(b'0\r\n\r\n'):data+=self.request.recv(4096)
                captured.append(data)
                self.request.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK')
        upstream=socketserver.ThreadingTCPServer(('127.0.0.1',0),Upload);upstream.daemon_threads=True
        proxy=Proxy(('127.0.0.1',0),lambda h:False,lambda h,p:socket.create_connection(upstream.server_address))
        for server in [upstream,proxy]:
            threading.Thread(target=server.serve_forever,daemon=True).start();self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        with socket.create_connection(proxy.server_address,timeout=3) as sock:
            sock.sendall(b'POST http://upload.example:8080/file HTTP/1.1\r\nHost: upload.example:8080\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n')
            self.assertIn(b'200 OK',sock.recv(4096))
        self.assertIn(b'Host: upload.example:8080',captured[0]);self.assertIn(b'Transfer-Encoding: chunked',captured[0]);self.assertTrue(captured[0].endswith(b'3\r\nabc\r\n0\r\n\r\n'))
