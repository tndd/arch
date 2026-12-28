#!/usr/bin/env python3
"""Preserve timestamps for identical tracked SwiftPM inputs across CI checkouts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time


MANIFEST = Path('.build/ci-inputs.json')


def tracked_inputs():
    output = subprocess.check_output([
        'git', 'ls-files', '-z', '--', 'Package.swift', 'Package.resolved',
        'Sources', 'Tests',
    ])
    for filename in output.split(b'\0'):
        if not filename:
            continue
        path = Path(os.fsdecode(filename))
        if path.is_file() and not path.is_symlink():
            yield path


def fingerprint(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save():
    inputs = {
        str(path): {'sha256': fingerprint(path), 'mtime_ns': path.stat().st_mtime_ns}
        for path in tracked_inputs()
    }
    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(json.dumps({'root': str(Path.cwd()), 'inputs': inputs}))
    print(f'Recorded {len(inputs)} SwiftPM inputs')


def restore():
    if not MANIFEST.is_file():
        print('No cached input timestamps')
        return
    manifest = json.loads(MANIFEST.read_text())
    if manifest['root'] != str(Path.cwd()):
        print('Cache was built in a different workspace')
        return
    inputs = manifest['inputs']
    reused = changed = 0
    for path in tracked_inputs():
        previous = inputs.get(str(path))
        stat = path.stat()
        if previous and previous['sha256'] == fingerprint(path):
            # llbuild は入力の更新時刻で変更を判定する。内容が一致する場合だけ復元する。
            os.utime(path, ns=(stat.st_atime_ns, previous['mtime_ns']))
            reused += 1
        else:
            # 内容が異なる場合は、古いコンパイル結果が使用されないよう更新時刻を進める。
            os.utime(path, ns=(stat.st_atime_ns, time.time_ns()))
            changed += 1
    print(f'Cached inputs: {reused} unchanged, {changed} new or changed')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('restore', 'save'))
    args = parser.parse_args()
    if args.action == 'restore':
        restore()
    else:
        save()
