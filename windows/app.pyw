"""Time Back Windows shell. Shares the approved HTML/CSS with the Mac app."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import base64
from datetime import datetime
from uuid import uuid4
import os
import threading
import time
from windows.core import (CATEGORIES, atomic_json, can_append_app, can_append_domain, change,
                          commit_rules, edit_rule, editor_window, emergency, locked,
                          pause_available, read, sync_rules, targets)
from windows.platform_win import RULES, STATUS, DATA, ROOT, boot_id, is_own_executable, register_editor, start_agent
from windows.catalog import discover_steam_games
from windows.icons import png_for
from mac.focus import normalize_rule_domain
from shared.policy import effective, target_for_host
from shared.worker import load_json
from windows.system_proxy import ProxyManager, WinInetSettings

SETS = {'video': ['youtube.com', 'tiktok.com', 'twitch.tv'],
        'cinema': ['kinopoisk.ru', 'ivi.ru', 'okko.tv', 'wink.ru', 'more.tv', 'start.ru', 'premier.one', 'kion.ru', 'amediateka.ru', 'netflix.com'],
        'shorts': ['tiktok.com', 'youtube.com', 'instagram.com'],
        'gaming': ['poki.com', 'crazygames.com', 'roblox.com', 'itch.io', 'games.mail.ru', 'yandexgames.com'],
        'streams': ['twitch.tv', 'kick.com', 'trovo.live', 'goodgame.ru'],
        'social': ['instagram.com', 'reddit.com', 'x.com', 'vk.com'],
        'news': ['reddit.com', 'x.com', 'dzen.ru', 'pikabu.ru'],
        'shopping': ['ozon.ru', 'wildberries.ru', 'avito.ru', 'aliexpress.com', 'aliexpress.ru'], 'all': ['*']}


class API:
    def __init__(self):
        self.mutex = threading.RLock()
        self.system_sites = ProxyManager(WinInetSettings(), DATA / "system-proxy-backup.json")
        self.boot = boot_id()
        sync_rules(RULES, self.boot)
        self.draft = None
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
                if key == 'common' or key in CATEGORIES or key not in targets(r):
                    return {}
                value = key.split(':', 1)[1]
                if key.startswith('domain:') and target_for_host({'domains': SETS['cinema']}, value):
                    return {}
                data = png_for(value, key.startswith('app:'))
                return {'data': 'data:image/png;base64,' + base64.b64encode(data).decode()} if data else {}
            with self.mutex:
                return self._perform(action, payload)
        except Exception as error:
            return {'error': str(error)}

    def _add(self, r, *, apps=None, domains=(), category=None, always=False):
        # Only native file-picker, catalog and validated address results enter a draft.
        self.draft = None
        protected = locked(r, self.boot)
        if protected and always:
            raise ValueError('Правила закреплены')
        proposed = dict(r, apps=r['apps'].copy(), domains=r['domains'].copy(),
                        schedules=(r.get('schedules') or {}).copy())
        keys, names = [], {}
        known_paths = {path.casefold(): path for path in r['apps']}
        for path, name in (apps or {}).items():
            if protected and not can_append_app(proposed, path):
                continue
            if path.casefold() not in known_paths:
                known_paths[path.casefold()] = path
                proposed['apps'].append(path)
                keys.append('app:' + path)
                names[path] = name
            elif always:
                keys.append('app:' + known_paths[path.casefold()])
        for host in domains:
            if protected and not can_append_domain(proposed, host):
                continue
            if host not in proposed['domains']:
                proposed['domains'].append(host)
                keys.append('domain:' + host)
            elif always:
                keys.append('domain:' + host)
        if category and not r[category]:
            proposed[category] = True
            keys.append('category:' + category)
        if protected:
            if not keys or any(key in proposed['schedules'] for key in keys):
                raise ValueError('Правила закреплены. Этот ресурс уже входит в список.')
            draft = dict(id=uuid4().hex, keys=keys, names={'app:' + path: name for path, name in names.items()})
            if category:
                draft['names'][keys[0]] = CATEGORIES[keys[0]]
            self.draft = (draft, r, proposed, names)
            return {'draft': draft}
        if always:
            for key in keys:
                proposed = edit_rule(proposed, self.boot, 'save', key, dict(start='00:00', end='23:59', days=[]))
        if keys:
            commit_rules(RULES, r, proposed)
            if names:
                self.names.update(names)
                atomic_json(self.names_file, self.names)
        return {'ok': True}

    def _commit_addition(self, r, payload):
        if not self.draft or not locked(r, self.boot):
            raise ValueError('Добавь ресурс заново')
        draft, base, proposed, names = self.draft
        if payload.get('id') != draft['id'] or base != r:
            raise ValueError('Список изменился. Добавь ресурс заново.')
        windows = payload.get('windows')
        if not isinstance(windows, dict) or not windows.keys() <= set(draft['keys']):
            raise ValueError('Проверь время, дни и лимит')
        # Don't mutate the stored draft on validation failure.
        proposed = dict(proposed, schedules=proposed['schedules'].copy())
        for key in draft['keys']:
            if key in windows:
                proposed['schedules'][key] = editor_window(windows[key], r)
            setting = effective(proposed, key)
            if not setting['scheduleEnabled'] and not setting['limitMinutes']:
                raise ValueError('Выбери часы доступа или дневной лимит')
        commit_rules(RULES, r, proposed)
        self.draft = None
        if names:
            self.names.update(names)
            atomic_json(self.names_file, self.names)

    def _perform(self, action, payload):
        r = sync_rules(RULES, self.boot)
        if action == 'state':
            status = load_json(STATUS, {})
            ready = 0 <= time.time() - status.get('updated', 0) < 6
            return dict(systemSites=self.system_sites.status(), rules=r, names=self.names, usage=load_json(DATA / 'usage-state.json', {}),
                        locked=locked(r, self.boot),
                        emergencyAvailable=pause_available(r, datetime.now()),
                        backgroundReady=ready, proxyReady=ready and status.get('proxyRunning', False), platform='windows',
                        backgroundMessage=status.get('error') or ('Работает в фоне' if ready else 'Фоновая служба недоступна'))
        if action == 'connectSites':
            status = load_json(STATUS, {})
            if not (0 <= time.time() - status.get('updated', 0) < 6 and status.get('proxyRunning')):
                raise ValueError('Сначала запусти фоновую службу')
            self.system_sites.enable()
        elif action == 'disconnectSites':
            if locked(r, self.boot):
                raise ValueError('Правила закреплены')
            self.system_sites.disable()
        elif action == 'toggle':
            enabled = payload.get('enabled', not r['enabled'])
            if type(enabled) is not bool:
                raise ValueError('Некорректное состояние ограничений')
            commit_rules(RULES, r, change(r, dict(r, enabled=enabled), self.boot))
        elif action in ('lock', 'persistLock'):
            upgrade = action == 'persistLock'
            if locked(r, self.boot) != upgrade or r.get('persistentLock'):
                raise ValueError('Состояние замка изменилось')
            if not any(targets(r)):
                raise ValueError('Добавь хотя бы одно ограничение')
            if r['pendingChanges']:
                raise ValueError('Отмени отложенные изменения или дождись их применения')
            proposed = dict(r, enabled=True, lockedBoot=self.boot, persistentLock=True)
            commit_rules(RULES, r, proposed if upgrade else change(r, proposed, self.boot))
        elif action == 'emergency':
            commit_rules(RULES, r, emergency(r, self.boot))
        elif action in ('saveTarget', 'resetTarget', 'removeTarget', 'unlock', 'cancelChange'):
            kind = {'saveTarget': 'save', 'resetTarget': 'reset', 'removeTarget': 'remove',
                    'unlock': 'unlock', 'cancelChange': 'cancel'}[action]
            key = 'unlock' if kind == 'unlock' else payload.get('key')
            proposed = edit_rule(r, self.boot, kind, key, payload.get('window'))
            commit_rules(RULES, r, proposed)
        elif action in ('addSeries', 'addMovies', 'addShorts'):
            return self._add(r, category=action[3:].lower())
        elif action == 'addSite':
            return self._add(r, domains=[normalize_rule_domain(payload.get('value', ''))])
        elif action == 'pickApps':
            self.draft = None
            paths = self.window.create_file_dialog(webview.FileDialog.OPEN, allow_multiple=True,
                                                   file_types=('Приложения (*.exe)',))
            if not paths:
                return {}
            apps = {str(Path(path).resolve()): Path(path).stem for path in paths if not is_own_executable(path)}
            if not apps:
                raise ValueError('Time Back нельзя добавить в список ограничений.')
            return self._add(r, apps=apps)
        elif action == 'catalog':
            kind = payload['kind']
            protected = locked(r, self.boot)
            if kind == 'games':
                items = [dict(id=path, name=name) for path, name in discover_steam_games()
                         if not protected or can_append_app(r, path)]
            else:
                items = [dict(id=d, name='Все сайты (*)' if d == '*' else d) for d in SETS[kind]
                         if (kind != 'cinema' or not target_for_host(r, d))
                         and (not protected or can_append_domain(r, d))]
            self.catalogs[kind] = items
            return {'items': items}
        elif action == 'addPreset':
            kind = payload['kind']
            ids = payload['ids']
            if not isinstance(ids, list) or len(ids) > 1000:
                raise ValueError('Некорректный набор')
            known = {item['id']: item['name'] for item in self.catalogs.get(kind, [])}
            if any(ident not in known for ident in ids):
                raise ValueError('Элемент не найден в наборе')
            always = payload.get('always') is True
            if kind == 'games':
                return self._add(r, apps={ident: known[ident] for ident in ids}, always=always)
            if kind == 'cinema' and always:
                raise ValueError('Для набора действуют общие правила')
            domains = [d for d in dict.fromkeys(ids) if kind != 'cinema' or not target_for_host(r, d)]
            return self._add(r, domains=domains, always=always)
        elif action == 'commitAddition':
            self._commit_addition(r, payload)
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
        editor_marker = register_editor()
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
