"""Shared quota/schedule policy; no OS access and no mutable state."""
from datetime import datetime
import re

MEDIA_CATEGORIES = ('series', 'movies', 'shorts')
TIME = re.compile(r'(?:[01][0-9]|2[0-3]):[0-5][0-9]')


def effective(rules, key):
    override = (rules.get('schedules') or {}).get(key)
    source = override if override is not None else rules
    host = key[7:] if key and key.startswith('domain:') else ''
    return dict(start=source.get('start', rules.get('start', '19:30')),
                end=source.get('end', rules.get('end', '20:00')),
                days=source.get('days', rules.get('days', list(range(7)))),
                scheduleMode=source.get('scheduleMode', 'allow'),
                extraSlots=source.get('extraSlots', []),
                scheduleEnabled=source.get('scheduleEnabled', True),
                limitMinutes=source.get('limitMinutes') or 0,
                backgroundAudio=source.get('backgroundAudio', host == 'youtube.com' or host.endswith('.youtube.com')))


def _validate_slot(window, allow_empty):
    if not isinstance(window, dict):
        raise ValueError('Некорректный интервал')
    for name in ('start', 'end'):
        if not isinstance(window.get(name), str) or not TIME.fullmatch(window[name]):
            raise ValueError('Время должно быть в формате ЧЧ:ММ')
    if window['start'] == window['end']:
        raise ValueError('Начало и конец должны отличаться')
    if not isinstance(window.get('days'), list) or any(type(d) is not int or not 0 <= d <= 6 for d in window['days']):
        raise ValueError('Некорректные дни недели')
    if not allow_empty and not window['days']:
        raise ValueError('Выбери дни недели')


def validate_window(window):
    if not isinstance(window, dict) or window.get('scheduleMode', 'allow') not in ('allow', 'block'):
        raise ValueError('Некорректное расписание')
    more = window.get('extraSlots', [])
    if not isinstance(more, list) or len(more) > 63:
        raise ValueError('Некорректный список интервалов')
    _validate_slot(window, not more and window.get('scheduleMode') != 'block')
    for slot in more:
        _validate_slot(slot, False)
    limit = window.get('limitMinutes') or 0
    if type(limit) is not int or not 0 <= limit <= 1440:
        raise ValueError('Лимит должен быть от 1 до 1440 минут')
    for name in ('scheduleEnabled', 'backgroundAudio'):
        if name in window and type(window[name]) is not bool:
            raise ValueError('Некорректный переключатель')
    return window


SITE_ALIASES = {
    'youtube.com': ('youtu.be', 'youtube-nocookie.com', 'googlevideo.com', 'youtubei.googleapis.com'),
    'discord.com': ('discord.gg', 'discordapp.com', 'discordapp.net', 'discord.media', 'discordcdn.com'),
}


def target_for_host(rules, host):
    host = host.lower().rstrip('.')
    domains = [d.removeprefix('*.') for d in rules.get('domains', [])]
    matches = [d for d in domains if d == '*' or host == d or host.endswith('.' + d)]
    direct = [d for d in matches if d != '*']
    if direct:
        return 'domain:' + max(direct, key=len)
    for domain, aliases in SITE_ALIASES.items():
        if domain in domains and any(host == d or host.endswith('.' + d) for d in aliases):
            return 'domain:' + domain
    return 'domain:*' if matches else None


def _contains(slot, current, day):
    start, end, days = slot['start'], slot['end'], slot['days']
    if start < end:
        return day in days and start <= current < end
    return (day in days and current >= start) or ((day - 1) % 7 in days and current < end)


def allowed_by_schedule(window, now):
    if window.get('scheduleEnabled') is False:
        return True
    current, day = now.strftime('%H:%M'), now.weekday()
    inside = _contains(window, current, day) or any(
        _contains(slot, current, day) for slot in window.get('extraSlots', []))
    return not inside if window.get('scheduleMode') == 'block' else inside


def closed(rules, key, now=None, used_seconds=0):
    now = now or datetime.now()
    if not rules.get('enabled') or (rules.get('pauseUntil') or 0) > now.timestamp():
        return False
    window = effective(rules, key)
    limit = window['limitMinutes']
    return not allowed_by_schedule(window, now) or (limit > 0 and used_seconds >= limit * 60)
