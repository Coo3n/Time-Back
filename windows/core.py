"""Platform-independent rules; Windows UI and agent share this implementation."""
from datetime import datetime
import json
import os
from pathlib import Path
import tempfile
from mac.focus import Rule
from shared.policy import closed, validate_window

SERIES_KEY = 'category:series'


def defaults():
    return dict(enabled=False, start='19:30', end='20:00', days=list(range(7)),
                domains=[], apps=[], series=False, schedules={}, lockedBoot=None,
                emergencyDay=None, pauseUntil=None)


def validate(r):
    # Executable paths are platform-specific; schedules and domains are shared.
    Rule.from_dict(dict(r, apps=[]))
    validate_window(r)
    if type(r.get('series', False)) is not bool:
        raise ValueError('Некорректный переключатель сериалов')
    if not isinstance(r['apps'], list) or any(not isinstance(p, str) or not p for p in r['apps']):
        raise ValueError('Некорректный путь приложения')
    for s in (r.get('schedules') or {}).values():
        validate_window(s)
        Rule.from_dict(dict(r, apps=[], start=s['start'], end=s['end'], days=s['days']))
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
    if key == SERIES_KEY and r.get('series') is not True:
        return False
    return closed(r, key, now, used_seconds)


def locked(r, boot):
    return bool(boot and r['enabled'] and r.get('lockedBoot') == boot)


def change(current, proposed, boot):
    if locked(current, boot):
        raise ValueError('Правила закреплены до перезагрузки')
    return validate(proposed)


def emergency(r, boot, now=None):
    now = now or datetime.now()
    today = now.strftime('%Y-%m-%d')
    if not locked(r, boot) or r.get('emergencyDay') == today:
        raise ValueError('Экстренная пауза уже использована или правила не закреплены')
    return dict(r, emergencyDay=today, pauseUntil=now.timestamp() + 900)


def normalize_boot(r, boot):
    if boot and r.get('lockedBoot') and r['lockedBoot'] != boot:
        return dict(r, lockedBoot=None, enabled=False, pauseUntil=None)
    return r
