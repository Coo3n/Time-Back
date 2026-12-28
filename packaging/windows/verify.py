"""Smoke test for the staged or installed Windows payload, run from its root."""
from pathlib import Path
import runpy
import sqlite3
import ssl
import sys

app = Path.cwd().resolve()
runtime = app / 'runtime'
assert sys.flags.isolated and Path(sys.executable).resolve().parent == runtime
assert all(Path(entry).resolve().is_relative_to(runtime) for entry in sys.path), sys.path
import clr  # noqa: E402
import webview  # noqa: E402
from PIL import Image  # noqa: E402

assert Path(webview.__file__).resolve().is_relative_to(runtime)
assert Path(Image.__file__).resolve().is_relative_to(runtime)
assert (Path(webview.__file__).parent / 'lib/runtimes/win-x64/native/WebView2Loader.dll').is_file()
for file in ('windows/app.pyw', 'windows/agent.py', 'browser/host.py', 'browser/install_browser.py'):
    runpy.run_path(str(app / file), run_name='_timeback_check')
# Exercise the non-activating layered window without ever showing it.
from windows.warning_panel import WarningPanel
panel = WarningPanel()
try:
    panel.draw([('Сайты и приложения', 60), ('Сериалы', 300)])
    panel.draw([('Time Back', 1)])
finally:
    panel.close()
assert (app / 'desktop/index.html').is_file()
assert (app / 'assets/TimeBack.ico').is_file()
assert (app / 'browser/extension/manifest.json').is_file()
