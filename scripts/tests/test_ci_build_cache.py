import json
import os
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import ci_build_cache as cache


def test_only_identical_tracked_inputs_restore_timestamps(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    subprocess.run(['git', 'init', '-q'], check=True)
    Path('Sources').mkdir()
    unchanged = Path('Sources/Unchanged.swift')
    changed = Path('Sources/Changed.swift')
    removed = Path('Sources/Removed.swift')
    for path in (unchanged, changed, removed):
        path.write_text('let value = 1\n')
        os.utime(path, ns=(1_000_000_000, 1_000_000_000))
    subprocess.run(['git', 'add', 'Sources'], check=True)
    cache.save()

    unchanged.touch()
    changed.write_text('let value = 2\n')
    removed.unlink()
    added = Path('Sources/Added.swift')
    added.write_text('let added = 1\n')
    subprocess.run(['git', 'add', str(added)], check=True)
    untracked = Path('Sources/Untracked.swift')
    untracked.write_text('let untracked = 1\n')
    untracked_mtime = untracked.stat().st_mtime_ns

    cache.restore()

    assert unchanged.stat().st_mtime_ns == 1_000_000_000
    assert changed.stat().st_mtime_ns > 1_000_000_000
    assert changed.read_text() == 'let value = 2\n'
    assert added.stat().st_mtime_ns > 1_000_000_000
    assert not removed.exists()
    assert untracked.stat().st_mtime_ns == untracked_mtime


def test_cache_from_different_workspace_is_ignored(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    cache.MANIFEST.parent.mkdir()
    cache.MANIFEST.write_text(json.dumps({'root': '/another/workspace', 'inputs': {}}))
    # 別の作業場所のキャッシュからは入力ファイルを探索・変更しない。
    cache.restore()
