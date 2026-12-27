"""Assemble a private, relocatable Windows app from a clean setup-python install."""
from pathlib import Path
import json
import shutil
import subprocess
import sys
import sysconfig

ROOT = Path(__file__).resolve().parents[2]


def copy_app(destination):
    for pattern in (
        'windows/*.py', 'windows/app.pyw', 'mac/focus.py', 'shared/*.py',
        'assets/TimeBack.ico', 'desktop/*.html', 'desktop/*.css', 'desktop/*.js',
        'desktop/assets/*', 'browser/host.py', 'browser/install_browser.py',
        'browser/extension-id.txt', 'browser/extension/*',
    ):
        files = [p for p in ROOT.glob(pattern) if p.is_file() and not p.name.startswith('.')]
        if not files:
            raise FileNotFoundError(pattern)
        for file in files:
            target = destination / file.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, target)
    extension = destination / 'browser/extension'
    manifest = json.loads((extension / 'manifest.json').read_text(encoding='utf-8'))
    for resource in [*manifest['icons'].values(), manifest['background']['service_worker']]:
        if not (extension / resource).is_file():
            raise FileNotFoundError(resource)


def copy_runtime(destination):
    home = Path(sys.base_prefix)
    destination.mkdir()
    for name in ('python.exe', 'pythonw.exe', 'python3.dll', 'python312.dll', 'LICENSE.txt'):
        shutil.copyfile(home / name, destination / name)
    for dll in home.glob('vcruntime*.dll'):
        shutil.copyfile(dll, destination / dll.name)
    if not (destination / 'vcruntime140.dll').is_file():
        raise FileNotFoundError('CPython requires the Visual C++ runtime DLL')
    # The desktop UI uses pywebview and Edge Chromium. No component imports Tk.
    excluded = shutil.ignore_patterns('site-packages', 'test', 'tests', 'ensurepip', 'idlelib',
                                     '__pycache__', '*.pyc', '*.pdb', 'tkinter', '_tkinter.pyd',
                                     'tk86t.dll', 'tcl86t.dll', 'turtledemo')
    for folder in ('DLLs', 'Lib'):
        shutil.copytree(home / folder, destination / folder, ignore=excluded)
    packages = destination / 'Lib/site-packages'
    subprocess.run([sys.executable, '-I', '-B', '-m', 'pip', 'install', '--disable-pip-version-check',
                    '--no-compile', '--ignore-installed', '--target', str(packages),
                    'Pillow==12.2.0', 'pywebview==6.2.1'], check=True)
    # Both executables ignore PYTHONPATH, other Python installations and user packages.
    (destination / 'python312._pth').write_text('.\nLib\nDLLs\nLib/site-packages\nimport site\n', encoding='ascii')


def validate(app):
    # Exercise both entry points without starting the GUI, registering a host or touching rules.
    check = Path(__file__).with_name('verify.py')
    for name in ('python.exe', 'pythonw.exe'):
        subprocess.run([str(app / 'runtime' / name), '-I', '-B', str(check)], cwd=app,
                       check=True, timeout=90)


def main():
    if sys.version_info[:2] != (3, 12) or sysconfig.get_platform() != 'win-amd64':
        raise RuntimeError('Use CPython 3.12 x64 on Windows')
    destination = Path(sys.argv[1]).resolve()
    destination.mkdir()
    copy_app(destination)
    copy_runtime(destination / 'runtime')
    validate(destination)


if __name__ == '__main__':
    main()
