"""Find installed Steam game folders, including additional library locations."""
from pathlib import Path
import os
import re


def steam_roots():
    roots = []
    try:
        import winreg
        for hive, key, field in [(winreg.HKEY_CURRENT_USER, r'Software\Valve\Steam', 'SteamPath'),
                                 (winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\WOW6432Node\Valve\Steam', 'InstallPath')]:
            try:
                with winreg.OpenKey(hive, key) as handle:
                    roots.append(Path(winreg.QueryValueEx(handle, field)[0]))
            except OSError:
                pass
    except ImportError:
        pass
    for variable in ('PROGRAMFILES(X86)', 'PROGRAMFILES'):
        if os.environ.get(variable):
            roots.append(Path(os.environ[variable]) / 'Steam')
    return roots


def discover_steam_games(roots=None):
    roots = steam_roots() if roots is None else roots
    libraries = set(roots)
    for root in roots:
        try:
            data = (root / 'steamapps/libraryfolders.vdf').read_text(encoding='utf-8')
            libraries.update(Path(p.replace('\\\\', '\\')) for p in re.findall(r'"path"\s+"([^"]+)"', data))
        except OSError:
            continue
    found = {}
    for library in libraries:
        base = (library / 'steamapps/common').resolve()
        for manifest in (library / 'steamapps').glob('appmanifest_*.acf'):
            try:
                fields = dict(re.findall(r'"([^"\n]+)"\s+"([^"\n]+)"', manifest.read_text(encoding='utf-8')))
                game = (base / fields['installdir']).resolve()
                if game.is_dir() and game != base and base in game.parents:
                    found[str(game)] = fields.get('name', game.name)
            except (OSError, KeyError, UnicodeError):
                continue
    return sorted(found.items(), key=lambda pair: pair[1].casefold())
