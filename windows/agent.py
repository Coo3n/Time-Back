import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from datetime import datetime
import time
from windows.core import read, save, blocked, normalize_boot, atomic_json
from windows.platform_win import RULES, STATUS, DATA, boot_id, single_instance, close_blocked_apps, foreground_activity
from shared.worker import UsageRuntime


def main():
    mutex, first = single_instance()
    if not first:
        return
    boot = boot_id()
    original = read(RULES)
    normalized = normalize_boot(original, boot)
    if normalized != original or not RULES.exists():
        save(RULES, normalized)
    runtime = UsageRuntime(RULES)
    while True:
        activity = foreground_activity(runtime.rules.get('apps', []))
        usage = runtime.tick(activity)
        error = usage.get('error')
        try:
            r = runtime.rules
            targets = [p for p in r['apps'] if blocked(r, 'app:' + p, used_seconds=usage['seconds'].get('app:' + p, 0))]
            waiting = close_blocked_apps(targets) if targets else []
            if waiting:
                error = 'Ожидают закрытия: ' + ', '.join(waiting)
        except OSError as issue:
            error = str(issue)
        atomic_json(STATUS, dict(updated=time.time(), proxyRunning=runtime.proxy is not None, error=error, boot=boot))
        time.sleep(1)


if __name__ == '__main__':
    try:
        main()
    except Exception:
        import traceback
        DATA.mkdir(parents=True, exist_ok=True)
        (DATA / 'agent-error.log').write_text(traceback.format_exc(), encoding='utf-8')
        raise
