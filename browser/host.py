#!/usr/bin/env python3
"""Bounded native-messaging transport; never accepts commands that edit rules."""
import io
import json
import os
from pathlib import Path
import re
import struct
import sys
import time
import uuid
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from datetime import datetime
from shared.policy import target_for_host, closed, effective, MEDIA_CATEGORIES
from shared.blocked import notice
from shared.worker import load_json, atomic_json, record_site_attempt

MAX_MESSAGE = 256 * 1024


def read_exact(stream, count):
    data = b''
    while len(data) < count:
        chunk = stream.read(count - len(data))
        if not chunk:
            raise ValueError('Truncated native message')
        data += chunk
    return data


def read_message(stream):
    prefix = stream.read(4)
    if not prefix:
        return None
    if len(prefix) != 4:
        raise ValueError('Truncated header')
    length = struct.unpack('<I', prefix)[0]
    if not 0 < length <= MAX_MESSAGE:
        raise ValueError('Message too large')
    result = json.loads(read_exact(stream, length).decode('utf-8'))
    if not isinstance(result, dict):
        raise ValueError('Expected object')
    return result


def write_message(stream, value):
    data = json.dumps(value, ensure_ascii=False).encode('utf-8')
    stream.write(struct.pack('<I', len(data)) + data); stream.flush()


def sanitize_pulse(message, rules, now):
    browser = message.get('browser')
    if browser not in ('chrome', 'edge', 'yandex', 'safari', 'firefox'):
        raise ValueError('Unknown browser')
    observed = message.get('observedAt', now)
    if type(observed) not in (int, float) or not 0 <= now - observed <= 3:
        return dict(updated=0, browser=browser, focused=False, audioSupported=False, tabs=[])
    tabs = message.get('tabs', [])
    if not isinstance(tabs, list) or len(tabs) > 500:
        raise ValueError('Too many tabs')
    safe = []
    audio_supported = message.get('audioSupported') is True
    for tab in tabs:
        if not isinstance(tab, dict):
            raise ValueError('Invalid tab')
        if not isinstance(tab.get('host'), str):
            continue
        host = tab['host'].lower().rstrip('.')
        if len(host) > 253 or not re.fullmatch('[a-z0-9.-]+', host):
            continue
        key = target_for_host(rules, host)
        if key:
            safe.append(dict(host=key[7:], active=tab.get('active') is True,
                             audible=audio_supported and tab.get('audible') is True))
    pulse = dict(updated=observed, browser=browser, focused=message.get('focused') is True,
                 audioSupported=audio_supported, tabs=safe)
    if browser in ('chrome', 'edge', 'yandex'):
        for name in MEDIA_CATEGORIES:
            if message.get(name + 'Supported') is not True:
                continue
            pulse[name + 'Supported'] = True
            if (pulse['focused'] and rules.get('enabled') is True and rules.get(name) is True
                    and message.get(name + 'Active') is True):
                pulse[name + 'Active'] = True
    return pulse


def report_attempt(folder, message, pulse, targets, healthy, now, *categories):
    # Check live native policy again. Never persist the browser message, URL,
    # rule index or supplied timestamp as part of the attempt.
    at = message.get('siteAttempt')
    if (healthy and pulse['focused'] and pulse['browser'] in ('chrome', 'edge', 'yandex')
            and type(at) in (float, int) and 0 <= now - at <= 3
            and (any(target['blocked'] for target in targets) or any(c and c['blocked'] for c in categories))):
        record_site_attempt(folder)


def policy_reply(rules, usage, now):
    seconds = usage.get('seconds', {}) if usage.get('date') == now.strftime('%Y-%m-%d') else {}

    def rule(key):
        used = seconds.get(key, 0)
        blocked = closed(rules, key, now, used)
        return dict(blocked=blocked, settings=effective(rules, key), used=used,
                    notice=notice(rules, key, now, used) if blocked else {})

    return dict(targets=[dict(domain=domain, **rule('domain:' + domain)) for domain in rules.get('domains', [])],
                **{name: rule('category:' + name) if rules.get(name) is True else None for name in MEDIA_CATEGORIES},
                enabled=rules.get('enabled') is True,
                healthy=0 <= now.timestamp() - usage.get('updated', 0) < 5)


def state_folder():
    if sys.platform == 'darwin':
        return Path.home() / 'Library/Application Support/FocusWindow'
    return Path(os.environ['LOCALAPPDATA']) / 'TimeBack'


def main():
    manifest = json.loads((Path(__file__).parent / 'extension/manifest.json').read_text(encoding='utf-8'))
    import hashlib, base64
    digest = hashlib.sha256(base64.b64decode(manifest['key'])).hexdigest()[:32]
    extension_id = ''.join(chr(ord('a') + int(c, 16)) for c in digest)
    if len(sys.argv) < 2 or sys.argv[1] != 'chrome-extension://' + extension_id + '/':
        raise ValueError('Unexpected extension origin')
    folder = state_folder(); browser_folder = folder / 'browsers'
    browser_folder.mkdir(parents=True, exist_ok=True)
    session_file = browser_folder / (str(uuid.uuid4()) + '.json')
    rules_file = folder / ('native-rules.json' if sys.platform == 'darwin' else 'rules.json')
    try:
        while True:
            message = read_message(sys.stdin.buffer)
            if message is None:
                break
            rules = load_json(rules_file, {})
            now = datetime.now()
            pulse = sanitize_pulse(message, rules, now.timestamp())
            atomic_json(session_file, pulse)
            usage = load_json(folder / 'usage-state.json', {})
            reply = policy_reply(rules, usage, now)
            report_attempt(folder, message, pulse, reply['targets'], reply['healthy'],
                           now.timestamp(), *(reply[c] for c in MEDIA_CATEGORIES))
            write_message(sys.stdout.buffer, reply)
    finally:
        session_file.unlink(missing_ok=True)


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print('Time Back bridge: ' + str(error), file=sys.stderr)
        sys.exit(1)
