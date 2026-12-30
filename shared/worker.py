"""Background quota/proxy runtime shared by macOS and Windows adapters."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import argparse
from datetime import datetime
import json
import os
import threading
import time
from mac.focus import Proxy, Rule
from shared.policy import closed, target_for_host, validate_window, MEDIA_CATEGORIES
from shared.blocked import notice
from shared.usage import UsageStore, activity_reasons, fresh


def atomic_json(file, value):
    temporary = file.with_suffix('.tmp-' + str(os.getpid()))
    temporary.write_text(json.dumps(value, ensure_ascii=False), encoding='utf-8')
    temporary.replace(file)


_attempt_lock = threading.Lock()


def record_site_attempt(folder):
    """Single anonymous edge for the Mac agent. It owns deduplication and daily totals."""
    if sys.platform != 'darwin':
        return
    try:
        # The proxy is threaded. atomic_json uses one temporary path per process.
        with _attempt_lock:
            atomic_json(folder / 'site-attempt.json', {'at': time.time()})
    except OSError:
        pass  # An unavailable statistics file must never interrupt blocking.


def load_json(file, fallback):
    try:
        return json.loads(file.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return fallback


class UsageRuntime:
    def __init__(self, rules_file, port=8876):
        self.rules_file = rules_file
        self.folder = rules_file.parent
        self.folder.mkdir(parents=True, exist_ok=True)
        self.store = UsageStore(self.folder / 'usage.sqlite3')
        self.rules = dict(enabled=False, start='19:30', end='20:00', days=list(range(7)), apps=[], domains=[])
        self.snapshot = dict(seconds={})
        self.error = None
        self.proxy = None
        self.port = port
        self.proxy_attempt = float('-inf')
        self.last_tick_at = float('-inf')
        self.ensure_proxy()

    def healthy(self):
        return 0 <= time.monotonic() - self.last_tick_at < 8

    def ensure_proxy(self):
        now = time.monotonic()
        if self.proxy is not None or now - self.proxy_attempt < 3:
            return
        self.proxy_attempt = now
        try:
            self.proxy = Proxy(('127.0.0.1', self.port), self.blocks, notice=self.block_notice, healthy=self.healthy,
                               attempt=lambda: record_site_attempt(self.folder))
            threading.Thread(target=self.proxy.serve_forever, daemon=True).start()
            self.error = None
        except OSError as issue:
            self.error = 'Прокси: ' + str(issue)

    def _today_seconds(self, now):
        # A request can arrive before the first tick after midnight or resume.
        snapshot = self.snapshot
        return snapshot.get('seconds', {}) if snapshot.get('date') == now.strftime('%Y-%m-%d') else {}

    def blocks(self, host):
        rules = self.rules
        if not rules.get('enabled'):
            return False
        key = target_for_host(rules, host)
        if not key:
            return False
        now = datetime.now()
        return closed(rules, key, now, self._today_seconds(now).get(key, 0))

    def block_notice(self, host):
        rules, now = self.rules, datetime.now()
        key = target_for_host(rules, host)
        return notice(rules, key, now, self._today_seconds(now).get(key, 0)) if key else {}

    def tick(self, activity=None):
        self.ensure_proxy()
        error = self.error
        candidate = load_json(self.rules_file, None)
        if candidate is not None:
            try:
                validated = Rule.from_dict(dict(candidate, apps=[]))
                validate_window(candidate)
                for window in (candidate.get('schedules') or {}).values():
                    validate_window(window)
                # Normalize once before publishing a new snapshot. Relays only
                # need to match the host and consult live hours and usage.
                self.rules = dict(candidate, domains=list(validated.domains))
            except (KeyError, TypeError, ValueError):
                error = 'Не удалось прочитать правила; действуют последние корректные'
        now = datetime.now(); wall = now.timestamp()
        activity = activity if activity is not None else load_json(self.folder / 'activity.json', {})
        pulses = []
        browser_folder = self.folder / 'browsers'
        if browser_folder.exists():
            for file in browser_folder.glob('*.json'):
                pulse = load_json(file, {})
                if fresh(pulse, wall):
                    pulses.append(pulse)
                elif wall - pulse.get('updated', 0) > 3600:
                    try:
                        file.unlink()
                    except OSError:
                        pass
        reasons = activity_reasons(self.rules, activity, pulses, wall)
        active = self.store.sample(self.rules, reasons, now, time.monotonic())
        self.snapshot = self.store.snapshot(now)
        reasons = {key: reasons[key] for key in active}
        live = activity if fresh(activity, wall) else {}
        self.snapshot.update(active=sorted(reasons), reasons=reasons,
                             browser=live.get('browser'), tabStatus=live.get('tabStatus'),
                             tabAccess=live.get('tabAccess', {}), agentLive=bool(live),
                             browsers=sorted({p.get('browser', '') for p in pulses}),
                             **{c + 'Browsers': sorted({p['browser'] for p in pulses if p.get(c + 'Supported') is True})
                                for c in MEDIA_CATEGORIES},
                             audioBrowsers=sorted({p['browser'] for p in pulses if p.get('audioSupported') is True}),
                             proxyRunning=self.proxy is not None, error=error)
        atomic_json(self.folder / 'usage-state.json', self.snapshot)
        # A listener can still accept sockets while its accounting loop is stuck.
        self.last_tick_at = time.monotonic()
        return self.snapshot


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--state', type=Path, required=True)
    parser.add_argument('--parent', type=int)
    parser.add_argument('--proxy-port', type=int, default=8876)
    args = parser.parse_args()
    runtime = UsageRuntime(args.state, args.proxy_port)
    while not args.parent or os.getppid() == args.parent:
        runtime.tick()
        time.sleep(1)


if __name__ == '__main__':
    main()
