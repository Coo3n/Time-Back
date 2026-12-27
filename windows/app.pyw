"""Time Back Windows shell. Shares the approved HTML/CSS with the Mac app."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import base64
from datetime import datetime
import json
import os
import threading
import time
from windows.core import SERIES_KEY, read, save, change, locked, emergency, normalize_boot, atomic_json
from windows.platform_win import RULES, STATUS, DATA, ROOT, boot_id, start_agent
from windows.catalog import discover_steam_games
from windows.icons import png_for
from mac.focus import normalize_rule_domain
from shared.policy import target_for_host, validate_window
from shared.worker import load_json
from windows.system_proxy import ProxyManager, WinInetSettings

SETS = {'video': ['youtube.com', 'tiktok.com', 'twitch.tv'],
        'cinema': ['kinopoisk.ru', 'ivi.ru', 'okko.tv', 'wink.ru', 'more.tv', 'start.ru', 'premier.one', 'kion.ru', 'amediateka.ru', 'netflix.com'],
        'shorts': ['tiktok.com', 'youtube.com', 'instagram.com'],
        'social': ['instagram.com', 'reddit.com', 'x.com', 'vk.com'],
        'news': ['reddit.com', 'x.com', 'dzen.ru', 'pikabu.ru'],
        'shopping': ['ozon.ru', 'wildberries.ru', 'avito.ru', 'aliexpress.com', 'aliexpress.ru'], 'all': ['*']}


class API:
    def __init__(self):
        self.mutex = threading.RLock()
        self.system_sites = ProxyManager(WinInetSettings(), DATA / "system-proxy-backup.json")
        self.boot = boot_id()
        r = normalize_boot(read(RULES), self.boot)
        save(RULES, r)
        self.names_file = DATA / 'names.json'
        self.names = load_json(self.names_file, {})
        self.catalogs = {}
        self.window = None
        start_agent()

    def call(self, action, payload=None):
        payload = payload or {}
        try:
            if action == 'icon':
                key = payload.get('key', '')
                r = read(RULES)
                if key in ('common', SERIES_KEY) or not self.known(r, key):
                    return {}
                value = key.split(':', 1)[1]
                if key.startswith('domain:') and target_for_host({'domains': SETS['cinema']}, value):
                    return {}
                data = png_for(value, key.startswith('app:'))
                return {'data': 'data:image/png;base64,' + base64.b64encode(data).decode()} if data else {}
            with self.mutex:
                return self.perform(action, payload)
        except Exception as error:
            return {'error': str(error)}

    def known(self, r, key):
        if key == SERIES_KEY:
            return r.get('series') is True
        return key == 'common' or key in ['app:' + p for p in r['apps']] + ['domain:' + d for d in r['domains']]

    def commit(self, proposed):
        current = read(RULES)
        save(RULES, change(current, proposed, self.boot))

    def perform(self, action, payload):
        r = read(RULES)
        if action == 'state':
            status = load_json(STATUS, {})
            ready = 0 <= time.time() - status.get('updated', 0) < 6
            return dict(systemSites=self.system_sites.status(), rules=r, names=self.names, usage=load_json(DATA / 'usage-state.json', {}),
                        locked=locked(r, self.boot),
                        emergencyAvailable=r.get('emergencyDay') != datetime.now().strftime('%Y-%m-%d') and (r.get('pauseUntil') or 0) <= time.time(),
                        backgroundReady=ready, proxyReady=ready and status.get('proxyRunning', False), platform='windows',
                        backgroundMessage=status.get('error') or ('Работает в фоне' if ready else 'Фоновая служба недоступна'))
        if action == 'connectSites':
            status = load_json(STATUS, {})
            if not (0 <= time.time() - status.get('updated', 0) < 6 and status.get('proxyRunning')):
                raise ValueError('Сначала запусти фоновую службу')
            self.system_sites.enable()
        elif action == 'disconnectSites':
            if locked(r, self.boot):
                raise ValueError('Правила закреплены до перезагрузки')
            self.system_sites.disable()
        elif action == 'toggle':
            enabled = payload.get('enabled', not r['enabled'])
            if type(enabled) is not bool:
                raise ValueError('Некорректное состояние ограничений')
            self.commit(dict(r, enabled=enabled))
        elif action == 'lock':
            if not r['apps'] and not r['domains'] and not r.get('series'):
                raise ValueError('Добавь хотя бы одно ограничение')
            self.commit(dict(r, enabled=True, lockedBoot=self.boot))
        elif action == 'emergency':
            save(RULES, emergency(r, self.boot))
        elif action in ('saveTarget', 'resetTarget', 'removeTarget'):
            key = payload.get('key')
            if not self.known(r, key):
                raise ValueError('Неизвестный элемент')
            if action == 'saveTarget':
                window = validate_window(payload['window']).copy()
                window.setdefault('extraSlots', [])
                window.setdefault('scheduleMode', 'allow')
                if len(window['extraSlots']) >= 8 or window['scheduleMode'] == 'block':
                    previous = r.get('schedules', {}).get(key, r)
                    if any(window[field] != previous.get(field, default) for field, default in
                           (('start', None), ('end', None), ('days', None),
                            ('extraSlots', []), ('scheduleMode', 'allow'))):
                        raise ValueError('Можно добавить до восьми окон доступа')
                allowed = ('start', 'end', 'days', 'scheduleEnabled', 'limitMinutes', 'backgroundAudio', 'scheduleMode', 'extraSlots')
                window = {k: v for k, v in window.items() if k in allowed}
                if key == 'common':
                    r.update(window)
                else:
                    r.setdefault('schedules', {})[key] = window
            elif key != 'common':
                r.setdefault('schedules', {}).pop(key, None)
                if action == 'removeTarget':
                    if key == SERIES_KEY:
                        r['series'] = False
                    else:
                        kind, value = key.split(':', 1)
                        r['apps' if kind == 'app' else 'domains'].remove(value)
            self.commit(r)
        elif action == 'addSeries':
            self.commit(dict(r, series=True))
        elif action == 'addSite':
            host = normalize_rule_domain(payload.get('value', ''))
            if host not in r['domains']:
                r['domains'].append(host)
            self.commit(r)
        elif action == 'pickApps':
            if locked(r, self.boot):
                raise ValueError('Правила закреплены до перезагрузки')
            paths = self.window.create_file_dialog(webview.FileDialog.OPEN, allow_multiple=True, file_types=('Приложения (*.exe)',))
            for path in paths or []:
                value = str(Path(path).resolve())
                if value.casefold() not in {p.casefold() for p in r['apps']}:
                    r['apps'].append(value)
                self.names[value] = Path(value).stem
            self.commit(r); atomic_json(self.names_file, self.names)
        elif action == 'catalog':
            kind = payload['kind']
            if kind == 'games':
                items = [dict(id=path, name=name) for path, name in discover_steam_games()]
            else:
                items = [dict(id=d, name='Все сайты (*)' if d == '*' else d) for d in SETS[kind]
                         if kind != 'cinema' or not target_for_host(r, d)]
            self.catalogs[kind] = items
            return {'items': items}
        elif action == 'addPreset':
            kind = payload['kind']; known = {item['id']: item for item in self.catalogs.get(kind, [])}
            if kind == 'cinema':
                if payload.get('always'):
                    raise ValueError('Для набора действуют общие правила')
                if any(ident not in known for ident in payload['ids']):
                    raise ValueError('Элемент не найден в наборе')
                additions = [d for d in dict.fromkeys(payload['ids']) if not target_for_host(r, d)]
                if additions:
                    self.commit(dict(r, domains=r['domains'] + additions))
                return {'ok': True}
            for ident in payload['ids']:
                if ident not in known:
                    raise ValueError('Элемент не найден в наборе')
                field = 'apps' if kind == 'games' else 'domains'
                if ident not in r[field]:
                    r[field].append(ident)
                self.names[ident] = known[ident]['name']
                if payload.get('always'):
                    r.setdefault('schedules', {})[('app:' if kind == 'games' else 'domain:') + ident] = dict(start='00:00', end='23:59', days=[])
            self.commit(r); atomic_json(self.names_file, self.names)
        elif action == 'browserSetup':
            from browser.install_browser import install
            folder = install(); os.startfile(folder)
            return {'message': 'Chrome/Edge: Расширения → Режим разработчика → Загрузить распакованное. Выбери эту папку.'}
        elif action == 'restartService':
            start_agent()
        elif action == 'close':
            self.window.destroy()
        elif action == 'minimize':
            self.window.minimize()
        else:
            raise ValueError('Неизвестная команда')
        return {'ok': True}


if __name__ == '__main__':
    try:
        from inspect import signature
        import webview
        api = API()
        api.window = webview.create_window('Time Back', url=(ROOT / 'desktop/index.html').as_uri(),
            js_api=api, width=390, height=566, resizable=False, frameless=True, easy_drag=False,
            background_color='#141924')
        icon = ROOT / 'assets' / 'TimeBack.ico'
        options = {}
        if icon.is_file() and 'icon' in signature(webview.start).parameters:
            options['icon'] = str(icon)
        webview.start(gui='edgechromium', debug=False, **options)
    except Exception as error:
        import ctypes
        ctypes.windll.user32.MessageBoxW(None, 'Не удалось открыть Time Back. Проверь WebView2 Runtime или переустанови приложение.\n\n' + ' '.join(str(error).split())[:120], 'Time Back', 0x10)
