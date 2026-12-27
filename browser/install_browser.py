"""User-local native-host registration, run explicitly from Time Back settings."""
from pathlib import Path
import json
import os
import shlex
import sys


def install():
    root = Path(__file__).resolve().parents[1]
    extension_id = (root / 'browser/extension-id.txt').read_text().strip()
    origin = 'chrome-extension://' + extension_id + '/'
    if sys.platform == 'darwin':
        folder = Path.home() / 'Library/Application Support/FocusWindow'
        folder.mkdir(parents=True, exist_ok=True)
        launcher = folder / 'browser-host.sh'
        launcher.write_text('#!/bin/sh\nexec ' + shlex.quote(sys.executable) + ' -I -B -u ' + shlex.quote(str(root / 'browser/host.py')) + ' "$@"\n')
        launcher.chmod(0o755)
        destinations = [Path.home() / 'Library/Application Support/Google/Chrome/NativeMessagingHosts',
                        Path.home() / 'Library/Application Support/Yandex/YandexBrowser/NativeMessagingHosts',
                        Path.home() / 'Library/Application Support/Microsoft Edge/NativeMessagingHosts']
    else:
        folder = Path(os.environ['LOCALAPPDATA']) / 'TimeBack'
        folder.mkdir(parents=True, exist_ok=True)
        launcher = folder / 'browser-host.cmd'
        python = sys.executable.replace('%', '%%')
        host = str(root / 'browser/host.py').replace('%', '%%')
        launcher.write_text('@echo off\r\n"' + python + '" -B -u "' + host + '" %*\r\n')
        destinations = [folder]
    manifest = dict(name='local.timeback.browser', description='Time Back local usage bridge',
                    path=str(launcher), type='stdio', allowed_origins=[origin])
    for directory in destinations:
        directory.mkdir(parents=True, exist_ok=True)
        file = directory / 'local.timeback.browser.json'
        file.write_text(json.dumps(manifest, indent=2), encoding='utf-8')
    if sys.platform == 'win32':
        import winreg
        for browser in ('Google\\Chrome', 'Microsoft\\Edge'):
            with winreg.CreateKey(winreg.HKEY_CURRENT_USER, 'Software\\' + browser + '\\NativeMessagingHosts\\local.timeback.browser') as key:
                winreg.SetValueEx(key, '', 0, winreg.REG_SZ, str(file))
    return str(root / 'browser/extension')


if __name__ == '__main__':
    print(install())
