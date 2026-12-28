"""Windows adapter. No admin privilege, injection or forced process termination."""
import ctypes
from ctypes import wintypes as w
from pathlib import Path
import os
import subprocess
import sys

DATA = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'TimeBack'
RULES = DATA / 'rules.json'
STATUS = DATA / 'status.json'
ROOT = Path(__file__).resolve().parents[1]


def boot_id():
    command = '(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks'
    result = subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', command],
                            capture_output=True, text=True, timeout=20, creationflags=0x08000000)
    value = result.stdout.strip()
    if result.returncode or not value.isdigit():
        raise RuntimeError('Не удалось определить сеанс Windows')
    return value


def pythonw():
    candidate = Path(sys.executable).with_name('pythonw.exe')
    return str(candidate if candidate.exists() else Path(sys.executable))


def start_agent():
    subprocess.Popen([pythonw(), str(ROOT / 'windows/agent.py')], cwd=str(ROOT),
                     creationflags=0x00000008 | 0x00000200, close_fds=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def single_instance():
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.CreateMutexW.argtypes = [ctypes.c_void_p, w.BOOL, w.LPCWSTR]
    kernel.CreateMutexW.restype = w.HANDLE
    handle = kernel.CreateMutexW(None, False, 'Local\\TimeBack.Agent')
    if not handle:
        raise ctypes.WinError(ctypes.get_last_error())
    return handle, ctypes.get_last_error() != 183


def check_apps(paths, observe):
    """Match the executable, including a Steam game's real exe, and request WM_CLOSE."""
    user = ctypes.WinDLL('user32', use_last_error=True)
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    callback_type = ctypes.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    user.EnumWindows.argtypes = [callback_type, w.LPARAM]
    user.GetWindowThreadProcessId.argtypes = [w.HWND, ctypes.POINTER(w.DWORD)]
    user.IsWindowVisible.argtypes = [w.HWND]
    user.PostMessageW.argtypes = [w.HWND, w.UINT, w.WPARAM, w.LPARAM]
    kernel.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
    kernel.OpenProcess.restype = w.HANDLE
    kernel.QueryFullProcessImageNameW.argtypes = [w.HANDLE, w.DWORD, w.LPWSTR, ctypes.POINTER(w.DWORD)]
    kernel.CloseHandle.argtypes = [w.HANDLE]
    targets = {os.path.normcase(os.path.abspath(p)) for p in paths}
    folders = [p for p in targets if os.path.isdir(p)]
    running, waiting = set(), set()
    watched = {os.path.normcase(os.path.abspath(p)): p for p in observe}
    watched_folders = [p for p in watched if os.path.isdir(p)]

    @callback_type
    def visit(hwnd, _):
        if not user.IsWindowVisible(hwnd):
            return True
        pid = w.DWORD()
        user.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value == os.getpid():
            return True
        handle = kernel.OpenProcess(0x1000, False, pid.value)
        if handle:
            try:
                size = w.DWORD(32768)
                name = ctypes.create_unicode_buffer(size.value)
                if kernel.QueryFullProcessImageNameW(handle, 0, name, ctypes.byref(size)):
                    actual = os.path.normcase(os.path.abspath(name.value))
                    if actual in watched:
                        running.add(watched[actual])
                    for folder in watched_folders:
                        if actual.startswith(folder.rstrip('\\/') + os.sep):
                            running.add(watched[folder])
                    matches_folder = any(actual.startswith(p.rstrip('\\/') + os.sep) for p in folders)
                    if actual in targets or matches_folder:
                        user.PostMessageW(hwnd, 0x0010, 0, 0)
                        waiting.add(Path(name.value).name)
            finally:
                kernel.CloseHandle(handle)
        return True

    user.EnumWindows(visit, 0)
    return sorted(waiting), running


def foreground_activity(paths):
    import time
    user = ctypes.WinDLL('user32', use_last_error=True)
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    user.GetForegroundWindow.restype = w.HWND
    user.GetWindowThreadProcessId.argtypes = [w.HWND, ctypes.POINTER(w.DWORD)]
    user.OpenInputDesktop.argtypes = [w.DWORD, w.BOOL, w.DWORD]
    user.OpenInputDesktop.restype = w.HANDLE
    user.CloseDesktop.argtypes = [w.HANDLE]
    kernel.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]; kernel.OpenProcess.restype = w.HANDLE
    kernel.QueryFullProcessImageNameW.argtypes = [w.HANDLE, w.DWORD, w.LPWSTR, ctypes.POINTER(w.DWORD)]
    kernel.CloseHandle.argtypes = [w.HANDLE]
    desktop = user.OpenInputDesktop(0, False, 0x0100)
    locked_screen = not desktop
    if desktop:
        user.CloseDesktop(desktop)
    hwnd = user.GetForegroundWindow()
    path = ''
    if hwnd and not locked_screen:
        pid = w.DWORD(); user.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        handle = kernel.OpenProcess(0x1000, False, pid.value)
        if handle:
            try:
                size = w.DWORD(32768); value = ctypes.create_unicode_buffer(size.value)
                if kernel.QueryFullProcessImageNameW(handle, 0, value, ctypes.byref(size)):
                    path = os.path.normcase(value.value)
            finally:
                kernel.CloseHandle(handle)
    matched = []
    for target in paths:
        normalized = os.path.normcase(os.path.abspath(target))
        if path == normalized or (os.path.isdir(normalized) and path.startswith(normalized.rstrip('\\/') + os.sep)):
            matched.append(target)
    browser = {'chrome.exe': 'chrome', 'msedge.exe': 'edge', 'firefox.exe': 'firefox'}.get(os.path.basename(path))
    return dict(updated=time.time(), app=path, matchedApps=matched, browser=browser, locked=locked_screen)
