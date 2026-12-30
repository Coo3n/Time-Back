import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from datetime import datetime
import time
from windows.core import atomic_json, blocked, sync_rules
from windows.platform_win import RULES, STATUS, DATA, boot_id, single_instance, check_apps, foreground_activity
from windows.closing_warning import WarningStages, countdowns
from windows.warning_panel import WarningPanel
from shared.worker import UsageRuntime


def enforce(rules, usage, now):
    targets = [p for p in rules['apps'] if blocked(rules, 'app:' + p, now, usage['seconds'].get('app:' + p, 0))]
    remaining = countdowns(rules, usage, now)
    observe = [p for p in rules['apps'] if 'app:' + p in remaining]
    if not targets and not observe:
        return [], remaining
    waiting, running = check_apps(targets, observe)
    for path in observe:
        if path not in running:
            del remaining['app:' + path]
    return waiting, remaining


def main():
    mutex, first = single_instance()
    if not first:
        return
    boot = boot_id()
    sync_rules(RULES, boot)
    runtime = UsageRuntime(RULES)
    warnings = WarningStages()
    panel = None
    while True:
        started = time.monotonic()
        # No additional I/O on normal ticks. A due edit is committed before
        # publishing the next snapshot, even if the desktop window is closed.
        error = None
        try:
            if any(entry['at'] <= time.time() for entry in runtime.rules.get('pendingChanges', {}).values()):
                sync_rules(RULES, boot)
        except (OSError, KeyError, TypeError, ValueError, AttributeError):
            error = 'Не удалось применить отложенные изменения. Повторим автоматически.'
        activity = foreground_activity(runtime.rules.get('apps', []))
        usage = runtime.tick(activity)
        error = error or usage.get('error')
        remaining = {}
        try:
            waiting, remaining = enforce(runtime.rules, usage, datetime.now())
            if waiting:
                error = 'Ожидают закрытия: ' + ', '.join(waiting)
        except OSError as issue:
            error = str(issue)
        groups = warnings.update(remaining, started)
        try:
            if groups:
                if panel is None:
                    panel = WarningPanel()
                panel.update(groups)
            elif panel is not None:
                panel.close()
                panel = None
        except Exception:
            # A failed notification must not interrupt the proxy or app rules.
            if panel is not None:
                panel.close()
                panel = None
            error = error or 'Не удалось показать предупреждение о блокировке.'
        atomic_json(STATUS, dict(updated=time.time(), proxyRunning=runtime.proxy is not None, error=error, boot=boot))
        time.sleep(max(0, 1 - (time.monotonic() - started)))


if __name__ == '__main__':
    try:
        main()
    except Exception:
        import traceback
        DATA.mkdir(parents=True, exist_ok=True)
        (DATA / 'agent-error.log').write_text(traceback.format_exc(), encoding='utf-8')
        raise
