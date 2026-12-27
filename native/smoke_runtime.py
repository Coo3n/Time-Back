"""Run with the bundled interpreter in isolated mode; no services or user state."""
import importlib
import json
import os
from pathlib import Path
import sqlite3
import ssl
import subprocess
import sys
import tempfile

resources = Path(sys.argv[1]).resolve()
runtime = resources / 'python'
assert Path(sys.executable).resolve().is_relative_to(runtime)
assert sys.flags.isolated and sys.flags.no_user_site
assert '/opt/homebrew' not in str(sys.path) and '/usr/local' not in str(sys.path)
for name in ('_ssl', '_sqlite3', '_ctypes', '_socket', '_hashlib', 'zlib', '_bz2', '_lzma'):
    module = importlib.import_module(name)
    if hasattr(module, '__file__'):
        assert Path(module.__file__).resolve().is_relative_to(runtime), (name, module.__file__)
    else:
        assert name in sys.builtin_module_names, name
with tempfile.TemporaryDirectory() as temporary:
    db = sqlite3.connect(str(Path(temporary) / 'smoke.sqlite3'))
    assert db.execute('select 6 * 7').fetchone()[0] == 42
    db.close()
sys.path.insert(0, str(resources))
from shared.worker import UsageRuntime  # noqa: E402; import covers worker dependency tree without binding a port
from shared.policy import effective
import browser.install_browser  # import only: must not register a native host
subprocess.run([sys.executable, '-I', '-B', str(resources / 'shared/worker.py'), '--help'], check=True, stdout=subprocess.DEVNULL)
print(json.dumps({'python': sys.version.split()[0], 'executable': sys.executable,
                  'sqlite': sqlite3.sqlite_version, 'ssl': ssl.OPENSSL_VERSION,
                  'path': os.environ.get('PATH'), 'result': 'PASS'}, indent=2))
