"""Presentation-only data for a blocked navigation. Never include a tab URL."""
from datetime import datetime, timedelta
from functools import lru_cache

from shared.policy import allowed_by_schedule, effective


def notice(rules, key, now, seconds):
    window = effective(rules, key)
    limit = window['limitMinutes']
    exhausted = limit > 0 and seconds >= limit * 60
    times = {'00:00'}
    if window['scheduleEnabled']:
        field = 'end' if window['scheduleMode'] == 'block' else 'start'
        times.update(slot[field] for slot in [window, *window['extraSlots']])
    # Opening is possible at midnight or a slot boundary. Validate the union
    # again at each candidate, so overlapping legacy blocks stay closed.
    today = now.replace(hour=0, minute=0, second=0, microsecond=0)
    clocks = [tuple(map(int, stamp.split(':'))) for stamp in sorted(times)]
    for offset in range(1 if exhausted else 0, 8):
        day = today + timedelta(days=offset)
        for hour, minute in clocks:
            candidate = day.replace(hour=hour, minute=minute)
            if candidate > now and allowed_by_schedule(window, candidate):
                return dict(reason='limit' if exhausted else 'schedule', at=int(candidate.timestamp()))
    return {}


@lru_cache(maxsize=1)
def _template():
    from pathlib import Path
    root = Path(__file__).resolve().parents[1]
    try:
        page = (root / 'browser/extension/blocked.html').read_text(encoding='utf-8')
    except OSError:
        return '<!doctype html><html lang="ru"><meta charset="utf-8"><title>Time Back</title><main><h1>Сайт на паузе</h1></main></html>'
    return page.replace('<script defer src="blocked.js"></script>', '')


def render(reason=None, at=None, *, now=None):
    """Server pages have a script-free CSP. Only locally formatted text reaches the HTML."""
    now = now or datetime.now()
    scene = ('morning' if 5 <= now.hour < 11 else 'day' if 11 <= now.hour < 17
             else 'sunset' if 17 <= now.hour < 21 else 'night')
    page = _template().replace('data-scene="night"', f'data-scene="{scene}"', 1)
    if reason in ('limit', 'schedule') and str(at).isascii() and str(at).isdigit() and len(str(at)) <= 11:
        if now.timestamp() < int(at) <= (now + timedelta(days=8)).timestamp():
            date = datetime.fromtimestamp(int(at))
            months = 'января февраля марта апреля мая июня июля августа сентября октября ноября декабря'.split()
            label = f'с {date:%H:%M}' if now.date() == date.date() else f'{date.day} {months[date.month-1]} в {date:%H:%M}'
            title = 'Лимит исчерпан' if reason == 'limit' else 'Сайт на паузе'
            start, _, rest = page.partition('<main>')
            _, _, end = rest.partition('</main>')
            page = f'{start}<main><h1>{title}</h1><p>Доступ <strong>{label}</strong></p></main>{end}'
    return page.encode('utf-8')
