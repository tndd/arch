from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess


BUNDLE_SCRIPT = Path(__file__).resolve().parents[1] / "bundle_app.sh"


def git(cwd: Path, *args: str) -> None:
    subprocess.run(
        ["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid",
         "-c", "commit.gpgsign=false", *args],
        cwd=cwd, check=True, capture_output=True,
    )


def run_install(tmp_path: Path, *, behind: bool) -> tuple[subprocess.CompletedProcess[str], bool]:
    """偽の swift を使い、ビルドに進んだかを見る。偽物は必ず失敗するので実際には入れない。"""
    origin = tmp_path / "origin"
    origin.mkdir()
    git(origin, "init", "-q", "-b", "main")
    (origin / "scripts").mkdir()
    shutil.copy(BUNDLE_SCRIPT, origin / "scripts" / "bundle_app.sh")
    git(origin, "add", "-A")
    git(origin, "commit", "-q", "-m", "base")
    clone = tmp_path / "clone"
    git(tmp_path, "clone", "-q", str(origin), str(clone))
    if behind:
        git(origin, "commit", "-q", "--allow-empty", "-m", "fix")

    marker = tmp_path / "swift-called"
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    fake_swift = bin_dir / "swift"
    fake_swift.write_text(f'#!/bin/sh\ntouch "{marker}"\nexit 1\n')
    fake_swift.chmod(0o755)
    env = {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}"}
    env.pop("ARCH_ALLOW_STALE_INSTALL", None)

    result = subprocess.run(
        ["bash", str(clone / "scripts" / "bundle_app.sh"), "release", "--install"],
        capture_output=True, text=True, env=env, check=False,
    )
    return result, marker.exists()


def test_install_is_refused_when_head_lacks_latest_main(tmp_path: Path):
    result, built = run_install(tmp_path, behind=True)
    assert result.returncode != 0
    assert "origin/main" in result.stderr
    assert not built


def test_install_proceeds_when_head_contains_latest_main(tmp_path: Path):
    _, built = run_install(tmp_path, behind=False)
    assert built
