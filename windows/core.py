"""Platform-independent rules; Windows UI and agent share this implementation."""
from contextlib import contextmanager
from datetime import datetime
import json
import math
import ntpath
import os
import tempfile
from mac.focus import Rule, normalize_rule_domain
from shared.policy import MEDIA_CATEGORIES, SITE_ALIASES, closed, effective, target_for_host, validate_window

SERIES_KEY = 'category:series'
MOVIES_KEY = 'category:movies'
SHORTS_KEY = 'category:shorts'
CATEGORIES = {SERIES_KEY: 'Сериалы', MOVIES_KEY: 'Фильмы', SHORTS_KEY: 'Короткие видео'}
DAY = 24 * 60 * 60
PAUSE = 15 * 60
WINDOW_FIELDS = ('start', 'end', 'days', 'scheduleEnabled', 'limitMinutes', 'backgroundAudio',
                 'scheduleMode', 'extraSlots')


def defaults():
    return dict(enabled=False, start='19:30', end='20:00', days=list(range(7)),
                domains=[], apps=[], series=False, movies=False, shorts=False, schedules={},
                lockedBoot=None, persistentLock=False, pendingChanges={},
                emergencyDay=None, pauseUntil=None, lastPauseAt=None)


def targets(r):
    yield from ('app:' + path for path in r['apps'])
    yield from ('domain:' + host for host in r['domains'])
    yield from ('category:' + name for name in MEDIA_CATEGORIES if r.get(name) is True)


def validate(r):
    # Executable paths are platform-specific; schedules and domains are shared.
    Rule.from_dict(dict(r, apps=[]))
    validate_window(r)
    if any(type(r.get(name, False)) is not bool for name in MEDIA_CATEGORIES):
        raise ValueError('Некорректный переключатель категории')
    if not isinstance(r['apps'], list) or any(not isinstance(p, str) or not p for p in r['apps']):
        raise ValueError('Некорректный путь приложения')
    for s in (r.get('schedules') or {}).values():
        validate_window(s)
    if type(r.get('persistentLock', False)) is not bool:
        raise ValueError('Некорректное закрепление')
    pending = r.get('pendingChanges', {})
    if not isinstance(pending, dict):
        raise ValueError('Некорректные отложенные изменения')
    if pending:
        known = set(targets(r))
        for key, entry in pending.items():
            kind = entry.get('kind') if isinstance(entry, dict) else None
            allowed = ('save', 'reset', 'remove') if key in known else ()
            if key == 'unlock':
                allowed = ('unlock',)
            elif key == 'common':
                allowed = ('save',)
            if kind not in allowed or type(entry.get('at')) not in (int, float) or not math.isfinite(entry['at']):
                raise ValueError('Некорректное отложенное изменение')
            if kind == 'save':
                validate_window(entry.get('window'))
    return r


def read(file):
    if not file.exists():
        return defaults()
    return validate(dict(defaults(), **json.loads(file.read_text(encoding='utf-8'))))


def atomic_json(file, data):
    file.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(dir=file.parent, suffix='.tmp')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            json.dump(data, stream, ensure_ascii=False)
        os.replace(temporary, file)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def save(file, data):
    atomic_json(file, validate(data))


def blocked(r, key, now=None, used_seconds=0):
    if key in CATEGORIES and r.get(key.removeprefix('category:')) is not True:
        return False
    return closed(r, key, now, used_seconds)


def locked(r, boot):
    return bool(r['enabled'] and (r.get('persistentLock') or boot and r.get('lockedBoot') == boot))


def change(current, proposed, boot):
    """Generic writes are never permitted while locked; edits use edit_rule below."""
    if locked(current, boot):
        raise ValueError('Правила закреплены')
    return validate(proposed)


def _pause_start(r):
    if r.get('lastPauseAt') is not None:
        return r['lastPauseAt']
    return r['pauseUntil'] - PAUSE if r.get('pauseUntil') else None


def pause_available(r, now):
    if (r.get('pauseUntil') or 0) > now.timestamp():
        return False
    started = _pause_start(r)
    if started is None:
        return r.get('emergencyDay') != now.strftime('%Y-%m-%d')
    return now.timestamp() >= started + DAY


def emergency(r, boot, now=None):
    now = now or datetime.now()
    if not locked(r, boot) or not pause_available(r, now):
        raise ValueError('Пауза доступна раз в 24 часа при закреплённых правилах')
    return dict(r, emergencyDay=now.strftime('%Y-%m-%d'), lastPauseAt=now.timestamp(),
                pauseUntil=now.timestamp() + PAUSE)


def normalize_boot(r, boot):
    if not r.get('persistentLock') and boot and r.get('lockedBoot') and r['lockedBoot'] != boot:
        # Existing sessions were explicitly locked only until the next reboot.
        return dict(r, lockedBoot=None, enabled=False, pauseUntil=None, lastPauseAt=_pause_start(r),
                    pendingChanges={k: v for k, v in r.get('pendingChanges', {}).items() if k != 'unlock'})
    return r


def editor_window(value, previous):
    window = validate_window(value).copy()
    window.setdefault('extraSlots', [])
    window.setdefault('scheduleMode', 'allow')
    if len(window['extraSlots']) >= 8 or window['scheduleMode'] == 'block':
        if any(window[field] != previous.get(field, default) for field, default in
               (('start', None), ('end', None), ('days', None),
                ('extraSlots', []), ('scheduleMode', 'allow'))):
            raise ValueError('Можно добавить до восьми окон доступа')
    return {k: window[k] for k in WINDOW_FIELDS if k in window}


def _week(window):
    """One bit per allowed minute, including Sunday intervals ending Monday."""
    minutes = 7 * 1440
    full = (1 << minutes) - 1
    if window.get('scheduleEnabled') is False:
        return full
    mask = 0
    for slot in (window, *window.get('extraSlots', [])):
        start, end = [int(value[:2]) * 60 + int(value[3:]) for value in (slot['start'], slot['end'])]
        span = (1 << ((end - start) % 1440)) - 1
        for day in slot['days']:
            mask |= span << (day * 1440 + start)
    mask = (mask & full) | (mask >> minutes)
    return full ^ mask if window.get('scheduleMode') == 'block' else mask


def _relaxes(before, after, key):
    old, new = effective(before, key), effective(after, key)
    if _week(new) & ~_week(old):
        return True
    if old['limitMinutes']:
        if not new['limitMinutes'] or new['limitMinutes'] > old['limitMinutes']:
            return True
        if key.startswith('domain:') and old['backgroundAudio'] and not new['backgroundAudio']:
            return True
        if key == 'common' and before.get('backgroundAudio') != after.get('backgroundAudio'):
            # YouTube counts background audio by default. Personal overrides are unaffected.
            sites = ('domain:' + host for host in before['domains'])
            return any(effective(before, k)['backgroundAudio'] and not effective(after, k)['backgroundAudio']
                       for k in sites if k not in before['schedules'])
    return False


def _apply(r, key, entry):
    """Apply just this key to the latest state, never an old snapshot."""
    kind = entry['kind']
    pending = r.get('pendingChanges', {}).copy()
    pending.pop(key, None)
    next_rules = dict(r, pendingChanges=pending)
    if kind == 'unlock':
        next_rules.update(persistentLock=False, lockedBoot=None)
    elif key == 'common':
        for field in WINDOW_FIELDS:
            next_rules.pop(field, None)
        next_rules.update({k: v for k, v in entry['window'].items() if k in WINDOW_FIELDS})
    else:
        schedules = (r.get('schedules') or {}).copy()
        next_rules['schedules'] = schedules
        if kind == 'save':
            schedules[key] = entry['window']
        else:
            schedules.pop(key, None)
        if kind == 'remove':
            if key in CATEGORIES:
                next_rules[key.removeprefix('category:')] = False
            else:
                target, value = key.split(':', 1)
                field = 'apps' if target == 'app' else 'domains'
                next_rules[field] = [v for v in r[field] if v != value]
            if not any(targets(next_rules)):
                next_rules.update(persistentLock=False, lockedBoot=None)
                pending.pop('unlock', None)
    return next_rules


def edit_rule(r, boot, kind, key, window=None, now=None):
    pending = r.get('pendingChanges', {}).copy()
    if kind == 'cancel':
        if key not in pending:
            raise ValueError('Изменение уже применено или отменено')
        del pending[key]
        return dict(r, pendingChanges=pending)
    if kind == 'unlock':
        if key != 'unlock' or not locked(r, boot) or key in pending:
            raise ValueError('Снятие закрепления недоступно')
    elif (kind not in ('save', 'remove', 'reset') or
          key not in targets(r) and not (key == 'common' and kind == 'save')):
        raise ValueError('Неизвестный элемент')
    entry = {'kind': kind}
    if kind == 'save':
        entry['window'] = editor_window(window, effective(r, key))
    proposed = _apply(r, key, entry)
    if locked(r, boot) and (kind in ('remove', 'unlock') or _relaxes(r, proposed, key)):
        pending[key] = dict(entry, at=(now or datetime.now()).timestamp() + DAY)
        return dict(r, pendingChanges=pending)
    return proposed


def can_append_domain(r, host):
    """An existing budget must keep direct matches, wildcard and alias traffic."""
    hosts = {normalize_rule_domain(d) for d in r['domains']}
    return not target_for_host({'domains': hosts}, host) and not any(
        alias.endswith('.' + host) for domain in hosts for alias in SITE_ALIASES.get(domain, ()))


def can_append_app(r, path):
    # Both a Steam folder and executables below it can identify the same game.
    value = ntpath.normcase(ntpath.normpath(path))
    for other in r['apps']:
        previous = ntpath.normcase(ntpath.normpath(other))
        if (previous == value or value.startswith(previous + ntpath.sep)
                or previous.startswith(value + ntpath.sep)):
            return False
    return True


@contextmanager
def _write_lock(file):
    # Lock a stable sibling. rules.json itself gets replaced atomically.
    file.parent.mkdir(parents=True, exist_ok=True)
    with file.with_suffix('.lock').open('a+b') as handle:
        if os.name == 'nt':
            import msvcrt
            handle.seek(0)
            msvcrt.locking(handle.fileno(), msvcrt.LK_LOCK, 1)
        else:
            import fcntl
            fcntl.flock(handle, fcntl.LOCK_EX)
        yield  # Closing the handle releases the OS lock, even on failure.


def sync_rules(file, boot, now=None):
    """Resolve deadlines in either process. Read-only refreshes need no writer lock."""
    stamp = (now or datetime.now()).timestamp()
    current = read(file)
    if (file.exists() and normalize_boot(current, boot) is current and
            all(e['at'] > stamp for e in current['pendingChanges'].values())):
        return current
    with _write_lock(file):
        original = read(file)
        current = normalize_boot(original, boot)
        for key, entry in sorted(current['pendingChanges'].items(), key=lambda item: item[1]['at']):
            if entry['at'] > stamp:
                break
            if key in current['pendingChanges']:
                current = _apply(current, key, entry)
        if current != original or not file.exists():
            save(file, current)
        return current


def commit_rules(file, base, proposed):
    with _write_lock(file):
        if read(file) != base:
            raise ValueError('Правила изменились. Открой их заново.')
        save(file, proposed)
