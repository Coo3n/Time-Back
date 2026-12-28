"""Shared rule validation and loopback HTTP/HTTPS proxy."""
from dataclasses import dataclass
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import argparse
import json
import os
import re
import selectors
import socket
import time

HERE = Path(__file__).resolve().parent
if __name__ == '__main__':
    import sys
    sys.path.insert(0, str(HERE.parent))
TIME = re.compile(r'(?:[01][0-9]|2[0-3]):[0-5][0-9]')
LABEL = re.compile(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')
BUNDLE = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,254}')

def normalize_domain(value):
    raw = value.strip()
    url = urlsplit(raw if '://' in raw else 'https://' + raw)
    if url.scheme not in ('https', 'http') or url.username is not None or url.port is not None:
        raise ValueError('Укажи домен или адрес сайта без порта')
    host = (url.hostname or '').rstrip('.').encode('idna').decode('ascii').lower()
    parts = host.split('.')
    if len(host) > 253 or len(parts) < 2 or not all(LABEL.fullmatch(p) for p in parts):
        raise ValueError('Некорректный домен: ' + raw)
    return host

def normalize_rule_domain(value):
    value = value.strip()
    if value == '*':
        return '*'
    if value.startswith('*.'):
        value = value[2:]
    return normalize_domain(value)

@dataclass(frozen=True)
class Rule:
    enabled: bool = False
    start: str = '19:30'
    end: str = '20:00'
    days: tuple = (0, 1, 2, 3, 4, 5, 6)
    domains: tuple = ()
    apps: tuple = ()

    @classmethod
    def from_dict(cls, data):
        enabled, start, end, days, domains, apps = (
            data[k] for k in ('enabled', 'start', 'end', 'days', 'domains', 'apps')
        )
        if type(enabled) is not bool or not TIME.fullmatch(start) or not TIME.fullmatch(end) or start == end:
            raise ValueError('Укажи разные часы начала и конца')
        if not isinstance(days, list) or any(type(d) is not int or not 0 <= d <= 6 for d in days):
            raise ValueError('Некорректные дни недели')
        if not isinstance(domains, list) or not isinstance(apps, list) or any(not BUNDLE.fullmatch(a) for a in apps):
            raise ValueError('Некорректный список сайтов или приложений')
        return cls(enabled, start, end, tuple(sorted(set(days))),
                   tuple(dict.fromkeys(map(normalize_rule_domain, domains))), tuple(dict.fromkeys(apps)))

    def is_closed(self, now):
        if not self.enabled:
            return False
        current = now.strftime('%H:%M')
        day = now.weekday()
        if self.start < self.end:
            return not (day in self.days and self.start <= current < self.end)
        return not ((day in self.days and current >= self.start)
                    or ((day - 1) % 7 in self.days and current < self.end))

    def blocks(self, host, now):
        return self.is_closed(now) and any(d == '*' or host == d or host.endswith('.' + d) for d in self.domains)

    def blocks_app(self, bundle, now):
        return self.is_closed(now) and bundle in self.apps

def proxy_blocks(data, host, now, usage=None):
    from shared.policy import target_for_host, closed
    # Validation intentionally excludes OS-specific application identifiers.
    rule = Rule.from_dict(dict(data, apps=[]))
    normalized = dict(data, domains=list(rule.domains))
    key = target_for_host(normalized, host)
    return bool(key and closed(normalized, key, now, (usage or {}).get(key, 0)))

# poll handles high file descriptors without allocating a kqueue per tunnel.
# Windows uses its socket-only selector with just two members.
RelaySelector = getattr(selectors, 'PollSelector', selectors.DefaultSelector)

class ProxyHandler(BaseHTTPRequestHandler):
    rbufsize = 0
    policy_interval = 0.5
    stall_timeout = 120

    def setup(self):
        self.request.settimeout(10)
        super().setup()

    def log_message(self, *_):
        pass

    def handle(self):
        try:
            super().handle()
        except (ConnectionError, socket.timeout):
            # A browser can cancel before we finish reading or replying.
            self.close_connection = True

    def relay(self, upstream, host, initial=b'', *, close_on_response=False):
        self.close_connection = True
        peers = {self.connection: upstream, upstream: self.connection}
        pending = {}  # destination -> remainder of one read, never an unbounded queue
        deadlines = {}
        eof = set()
        interests = {}

        def watch():
            for sock, other in peers.items():
                events = 0
                if sock not in eof and other not in pending:
                    events |= selectors.EVENT_READ
                if sock in pending:
                    events |= selectors.EVENT_WRITE
                if events == interests.get(sock, 0):
                    continue
                if not events:
                    selector.unregister(sock)
                elif interests.get(sock):
                    selector.modify(sock, events)
                else:
                    selector.register(sock, events)
                interests[sock] = events

        def write(sock, data):
            nonlocal last_activity
            try:
                written = sock.send(data)
            except BlockingIOError:
                if sock in pending:
                    return  # no progress, keep the original deadline
                written = 0
            else:
                if not written:
                    raise ConnectionError('Closed socket')
                last_activity = time.monotonic()
            if written < len(data):
                pending[sock] = memoryview(data)[written:]
                deadlines[sock] = time.monotonic() + self.stall_timeout
            elif sock in pending:
                del pending[sock], deadlines[sock]
            else:
                return  # normal fast path, no change to selector interests
            watch()

        try:
            with RelaySelector() as selector:
                for sock in peers:
                    sock.setblocking(False)
                watch()
                last_activity = time.monotonic()
                if initial:
                    write(upstream, initial)
                while selector.get_map():
                    ready = selector.select(self.policy_interval)
                    now = time.monotonic()
                    if self.server.blocks(host):
                        return
                    # Preserve idle tunnels. Bound only stalled writes and
                    # abandoned half-closed sockets, even if the reverse side is busy.
                    if deadlines and now >= min(deadlines.values()):
                        return
                    if eof and now - last_activity >= self.stall_timeout:
                        return
                    for key, events in ready:
                        sock = key.fileobj
                        if events & selectors.EVENT_WRITE:
                            write(sock, pending[sock])
                        if events & selectors.EVENT_READ:
                            try:
                                data = sock.recv(65536)
                            except BlockingIOError:
                                continue
                            if data:
                                write(peers[sock], data)
                            else:
                                # Plain HTTP asks the origin for Connection: close.
                                # Its EOF completes the response, even if the
                                # browser hasn't closed its writing side yet.
                                if sock is upstream and close_on_response:
                                    return
                                # Forward a FIN after draining this direction.
                                # The opposite endpoint may still owe a reply.
                                eof.add(sock)
                                last_activity = now
                                peers[sock].shutdown(socket.SHUT_WR)
                                watch()
        except OSError:
            return

    def blocked_page(self, status, notice):
        from shared.blocked import render
        body = render(**notice)
        self.send_response(status)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(body)
        self.close_connection = True
        # The local page is already counted by BrowserGuard. A plain HTTP 403
        # counts only for a user-initiated top-level navigation, never CONNECT.
        if (status == 403 and self.server.attempt and self.command in ('GET', 'POST')
                and self.headers.get('Sec-Fetch-Dest') == 'document'
                and self.headers.get('Sec-Fetch-Mode') == 'navigate'
                and self.headers.get('Sec-Fetch-User') == '?1'
                and not self.headers.get('Purpose') and not self.headers.get('Sec-Purpose')
                and not re.search(r'no-cache|max-age\s*=\s*0\b', self.headers.get('Cache-Control', ''), re.I)
                and urlsplit(self.path).path != '/_timeback/blocked'):
            self.server.attempt()

    def do_GET(self):
        """Streaming HTTP forwarding, including uploads and other ports."""
        path, _, query = self.path.partition('?')
        if self.command == 'GET' and path == '/_timeback/blocked':
            params = parse_qs(query) if len(query) <= 100 else {}
            self.blocked_page(200, dict(reason=params.get('reason', [None])[0], at=params.get('at', [None])[0]))
            return
        if self.command == 'GET' and self.path == '/_timeback/health':
            self.send_response(200 if self.server.healthy() else 503)
            self.send_header('X-TimeBack-Proxy', '1')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', '0')
            self.send_header('Connection', 'close')
            self.end_headers()
            self.close_connection = True
            return
        try:
            url = urlsplit(self.path)
            if url.scheme != 'http' or url.username is not None or url.fragment:
                raise ValueError('Expected absolute HTTP URL')
            port = url.port or 80
            if not 1 <= port <= 65535:
                raise ValueError('Invalid port')
            host = normalize_domain(url.hostname or '')
            if self.headers.get('Transfer-Encoding') and self.headers.get('Content-Length'):
                raise ValueError('Ambiguous body encoding')
            if any('\r' in v or '\n' in v for _, v in self.headers.items()):
                raise ValueError('Invalid header')
        except ValueError:
            self.send_error(400, 'Invalid HTTP proxy request')
            return
        if self.server.blocks(host):
            self.blocked_page(403, self.server.notice(host))
            return
        try:
            upstream = self.server.connect(host, port)
        except OSError:
            self.send_error(502, 'Connection unavailable')
            return
        with upstream:
            if self.server.blocks(host):
                self.blocked_page(403, self.server.notice(host))
                return
            path = (url.path or '/') + ('?' + url.query if url.query else '')
            excluded = {'host', 'connection', 'proxy-connection', 'proxy-authorization'}
            headers = ''.join(k + ': ' + v + '\r\n' for k, v in self.headers.items() if k.lower() not in excluded)
            connection = 'Upgrade' if self.headers.get('Upgrade') else 'close'
            authority = host + (':' + str(port) if port != 80 else '')
            request = f'{self.command} {path} HTTP/1.1\r\nHost: {authority}\r\nConnection: {connection}\r\n{headers}\r\n'
            self.relay(upstream, host, request.encode('latin-1'), close_on_response=connection == 'close')
        self.close_connection = True

    do_HEAD = do_GET
    do_POST = do_GET
    do_PUT = do_GET
    do_PATCH = do_GET
    do_DELETE = do_GET
    do_OPTIONS = do_GET

    def do_CONNECT(self):
        host, sep, port = self.path.rpartition(':')
        try:
            if not sep or not port.isdigit() or not 1 <= int(port) <= 65535 or any(c in host for c in '/?#@'):
                raise ValueError('Invalid CONNECT authority')
            # Bracketed IP literals are valid CONNECT authorities.
            if host.startswith('[') and host.endswith(']'):
                socket.inet_pton(socket.AF_INET6, host[1:-1])
                host = host[1:-1]
            else:
                host = normalize_domain(host)
        except (ValueError, OSError):
            self.send_error(400, 'Expected a host and valid port')
            return
        if self.server.blocks(host):
            self.send_error(403, 'Outside the allowed window')
            return
        try:
            upstream = self.server.connect(host, int(port))
        except OSError:
            self.send_error(502, 'Connection unavailable')
            return
        with upstream:
            if self.server.blocks(host):
                self.send_error(403, 'Outside the allowed window')
                return
            self.send_response_only(200, 'Connection established')
            self.end_headers()
            self.wfile.flush()
            self.relay(upstream, host)

class Proxy(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self, address, blocks, connect=None, notice=None, attempt=None, healthy=None):
        super().__init__(address, ProxyHandler)
        self.blocks = blocks
        self.notice = notice or (lambda host: {})
        self.healthy = healthy or (lambda: True)
        self.attempt = attempt
        self.connect = connect or (lambda host, port: socket.create_connection((host, port), timeout=5))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--proxy-only', action='store_true', required=True)
    parser.add_argument('--parent', type=int)
    parser.add_argument('--proxy-port', type=int, default=8766)
    parser.add_argument('--state', type=Path,
                        default=Path.home() / 'Library/Application Support/FocusWindow/rules.json')
    args = parser.parse_args()

    def blocks_from_file(host):
        try:
            data = json.loads(args.state.read_text())
            return proxy_blocks(data, host, datetime.now())
        except (OSError, ValueError, TypeError, KeyError):
            return False

    with Proxy(('127.0.0.1', args.proxy_port), blocks_from_file) as proxy:
        if args.parent:
            proxy.timeout = 1
            while os.getppid() == args.parent:
                proxy.handle_request()
        else:
            proxy.serve_forever()
