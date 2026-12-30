"""Forecast transitions using the same clock, schedule and usage as enforcement."""
from datetime import datetime, timedelta
from math import ceil
from pathlib import PureWindowsPath

from shared.policy import allowed_by_schedule, effective
from windows.core import CATEGORIES, targets

PREVIEWS = (300, 900, 1800)
GRACE = 2  # Allow up to two missed one-second samples.
LOOKAHEAD = PREVIEWS[-1] + GRACE


def countdowns(rules, usage, now):
    if not rules.get('enabled'):
        return {}
    stamp = now.timestamp()
    start = max(stamp, rules.get('pauseUntil') or 0)
    horizon = stamp + LOOKAHEAD
    if start > horizon:
        return {}
    midnight = (now + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    keys = targets(rules)
    active = set(usage.get('active', []))
    schedules = rules.get('schedules') or {}
    deadlines, result = {}, {}
    # Only the end of a pause or a minute boundary can change schedule access.
    # Check the combined slots once per schedule, even for hundreds of sites.
    current = datetime.fromtimestamp(start)
    offset = current.hour * 60 + current.minute
    dst_jump = datetime.fromtimestamp(horizon) != now + timedelta(seconds=LOOKAHEAD)
    first_minute = int(start // 60) * 60
    for key in keys:
        setting = effective(rules, key)
        group = key if key in schedules else None
        if group not in deadlines:
            deadline = float('inf')
            if not allowed_by_schedule(setting, current):
                deadline = start
            elif setting['scheduleEnabled']:
                # Usually we can skip straight to a slot boundary. A DST jump
                # may cross one without visiting its wall time.
                if dst_jump:
                    offsets = range(1, ceil(LOOKAHEAD / 60) + 1)
                else:
                    boundary = 'start' if setting['scheduleMode'] == 'block' else 'end'
                    offsets = set()
                    for slot in (setting, *setting['extraSlots']):
                        hour, minute = map(int, slot[boundary].split(':'))
                        offsets.add((hour * 60 + minute - offset) % 1440)
                for minutes in offsets:
                    t = first_minute + minutes * 60
                    if start < t <= horizon and not allowed_by_schedule(setting, datetime.fromtimestamp(t)):
                        deadline = min(deadline, t)
            deadlines[group] = deadline
        end = deadlines[group]
        limit = setting['limitMinutes'] * 60
        if limit:
            used = usage['seconds'].get(key, 0)
            if key in active or used >= limit:
                due = max(start, stamp + limit - used)
                if due < midnight:
                    end = min(end, due)
                elif key in active:
                    end = min(end, max(start, midnight + limit))
        if stamp < end <= horizon:
            result[key] = ceil(end - stamp)
    return result


def label(keys):
    if len(keys) > 1:
        apps = any(k.startswith('app:') for k in keys)
        sites = any(k.startswith('domain:') for k in keys)
        if apps and sites:
            return 'Сайты и приложения'
        categories = [CATEGORIES[k] for k in keys if k in CATEGORIES]
        if len(categories) > 1:
            if apps:
                return 'Категории и приложения'
            return 'Сайты и категории' if sites else 'Категории'
        if categories:
            return categories[0] + ' и приложения' if apps else 'Сайты и ' + categories[0].lower()
        return 'Приложения' if apps else 'Сайты'
    key = keys[0]
    if key in CATEGORIES:
        return CATEGORIES[key]
    if key.startswith('app:'):
        return PureWindowsPath(key[4:]).stem
    return 'Все сайты' if key == 'domain:*' else key[7:]


class WarningStages:
    def __init__(self):
        self.closest = {}
        self.until = {}
        self.updated = None

    def update(self, remaining, now):
        recent = self.updated is not None and 0 <= now - self.updated <= GRACE + 1.5
        self.updated = now
        for key in self.closest.keys() - remaining.keys():
            self.closest.pop(key)
            self.until.pop(key, None)
        for key, left in remaining.items():
            previous = self.closest.get(key, left)
            # A real extension rearms the marks. Small quota oscillations
            # keep the lowest sample so the same preview cannot fire twice.
            extended = left > previous + GRACE
            self.closest[key] = left if extended else min(previous, left)
            if (not recent or extended or previous - left > GRACE + 1
                    or not 60 < left <= PREVIEWS[-1]):
                self.until.pop(key, None)
            elif any(left <= threshold < previous for threshold in PREVIEWS):
                self.until[key] = now + 10
        # A final countdown and several early reminders can all be due in one tick.
        previews = {remaining[key] for key, until in self.until.items() if until > now}
        by_time = {}
        for key, left in remaining.items():
            if 0 < left <= 60 or left in previews:
                by_time.setdefault(left, []).append(key)
        return [(label(by_time[left]), left) for left in sorted(by_time)]
