"""Single-writer SQLite accounting with heartbeat expiry and monotonic intervals."""
from datetime import datetime, timedelta, time
import sqlite3
from shared.policy import effective, target_for_host, closed, MEDIA_CATEGORIES


def fresh(event, now, ttl=3):
    updated = event.get('updated')
    return isinstance(updated, (int, float)) and 0 <= now - updated <= ttl


def activity_reasons(rules, activity, pulses, now):
    """Combine independent sources once per rule. Native 'ok' includes a non-matching tab."""
    if not rules.get('enabled'):
        return {}
    reasons = {}
    foreground = (fresh(activity, now) and not activity.get('locked')
                  and activity.get('visible', True) is True)
    if foreground:
        app = activity.get('app')
        if app in rules.get('apps', []):
            reasons['app:' + app] = 'app'
        # Windows game presets can identify the installation directory.
        for path in activity.get('matchedApps', []):
            if path in rules.get('apps', []):
                reasons['app:' + path] = 'app'
    browser = activity.get('browser') if foreground else None
    status = activity.get('tabStatus')
    native = status == 'ok' and fresh({'updated': activity.get('tabUpdated')}, now)
    if browser and native:
        key = activity.get('tabTarget')
        if isinstance(key, str) and key.startswith('domain:') and key[7:] in rules.get('domains', []):
            reasons[key] = 'tab'
    live = [p for p in pulses if fresh(p, now)]
    # Profile workers can disagree briefly after switching windows. A newer
    # focused profile replaces the entire previous selection, even on a non-target.
    selected = None
    categories = [name for name in MEDIA_CATEGORIES if rules.get(name) is True]
    if browser and (not native or categories) and status != 'inactive':
        focused = [p for p in live if browser == p.get('browser') and p.get('focused') is True]
        if focused:
            latest = max(p['updated'] for p in focused)
            current = [p for p in focused if p['updated'] == latest]
            if len(current) == 1:
                selected = current[0]
            elif all(p.get('tabs') == current[0].get('tabs') and
                     all(p.get(c + 'Active') == current[0].get(c + 'Active') for c in categories)
                     for p in current):
                selected = current[0]
    # Both detectors can recognise the same document. Prefer the richer DOM
    # classification where available. Never bill two categories for one tab.
    for source in (selected, activity if browser and native else None):
        category = next((name for name in categories if source and source.get(name + 'Active') is True), None)
        if category:
            reasons['category:' + category] = 'tab'
            break
    for pulse in live:
        browser_active = pulse is selected and not native
        for tab in pulse.get('tabs', []):
            key = target_for_host(rules, tab.get('host', ''))
            if not key:
                continue
            if browser_active and tab.get('active') is True:
                reasons[key] = 'tab'
                browser_active = False
            elif (tab.get('audible') is True and pulse.get('audioSupported') is True
                  and effective(rules, key)['backgroundAudio']):
                reasons.setdefault(key, 'audio')
    return {key: reason for key, reason in reasons.items() if effective(rules, key)['limitMinutes'] > 0}


def active_targets(rules, activity, pulses, now):
    return set(activity_reasons(rules, activity, pulses, now))


class UsageStore:
    def __init__(self, file):
        file.parent.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(file)
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('CREATE TABLE IF NOT EXISTS usage (day TEXT, target TEXT, seconds REAL NOT NULL, PRIMARY KEY(day,target))')
        self.previous = set()
        self.last_tick = None
        self.last_wall = None

    def sample(self, rules, active, now, monotonic):
        elapsed = 0 if self.last_tick is None else monotonic - self.last_tick
        # macOS monotonic time can stop during sleep. Reject a gap on either clock.
        wall_elapsed = now.timestamp() - self.last_wall if self.last_wall is not None else 0
        if rules.get('enabled') and 0 < elapsed <= 2.5 and 0 < wall_elapsed <= 2.5:
            cursor = now.timestamp() - elapsed
            finish = now.timestamp()
            while cursor < finish:
                local = datetime.fromtimestamp(cursor)
                midnight = datetime.combine(local.date() + timedelta(days=1), time()).timestamp()
                end = min(midnight, finish)
                day = local.strftime('%Y-%m-%d')
                for key in self.previous:
                    if effective(rules, key)['limitMinutes'] <= 0:
                        continue
                    row = self.db.execute('SELECT seconds FROM usage WHERE day=? AND target=?', (day, key)).fetchone()
                    used = row[0] if row else 0
                    # Emergency pauses bypass enforcement, but still consume time.
                    if not closed(rules, key, local, used):
                        self.db.execute('INSERT INTO usage VALUES(?,?,?) ON CONFLICT(day,target) DO UPDATE SET seconds=seconds+excluded.seconds', (day, key, end - cursor))
                cursor = end
            self.db.commit()
        # A newly granted emergency pause must not charge the preceding blocked interval.
        used_today = self.snapshot(now)['seconds'] if active else {}
        self.previous = {key for key in active if rules.get('enabled') and effective(rules, key)['limitMinutes'] > 0
                         and not closed(rules, key, now, used_today.get(key, 0))}
        self.last_tick = monotonic
        self.last_wall = now.timestamp()
        return self.previous

    def snapshot(self, now):
        day = now.strftime('%Y-%m-%d')
        seconds = dict(self.db.execute('SELECT target,seconds FROM usage WHERE day=?', (day,)))
        return dict(date=day, updated=now.timestamp(), seconds=seconds)

    def close(self):
        self.db.close()
