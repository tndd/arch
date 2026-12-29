from __future__ import annotations

from pathlib import Path
import re
import subprocess


REPO_ROOT = Path(__file__).resolve().parents[2]
RUN_CI_TESTS = REPO_ROOT / "scripts" / "run_ci_tests.sh"
VERIFY_SCRIPT = REPO_ROOT / "scripts" / "verify.sh"
TESTS_DIR = REPO_ROOT / "Tests" / "ArchCoreTests"


def test_shell_scripts_have_valid_bash_syntax():
    for script in (RUN_CI_TESTS, VERIFY_SCRIPT):
        result = subprocess.run(
            ["bash", "-n", str(script)],
            capture_output=True,
            text=True,
            check=False,
        )
        assert result.returncode == 0, f"{script.name}: {result.stderr}"


def test_pure_suites_in_run_ci_tests_exist_in_swift_tests():
    content = RUN_CI_TESTS.read_text(encoding="utf-8")
    match = re.search(r"^pure_suites='([^']+)'", content, re.MULTILINE)
    assert match is not None, "pure_suites definition not found in run_ci_tests.sh"

    declared_suites = match.group(1).split("|")
    assert declared_suites

    swift_sources = "\n".join(
        path.read_text(encoding="utf-8") for path in sorted(TESTS_DIR.glob("*.swift"))
    )
    missing = [
        suite
        for suite in declared_suites
        if not re.search(rf"\b(?:struct|class|actor)\s+{re.escape(suite)}\b", swift_sources)
    ]
    assert not missing, f"pure_suites contains unknown test suite(s): {missing}"


def test_verify_script_help_succeeds():
    result = subprocess.run(
        [str(VERIFY_SCRIPT), "--help"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 0
    assert "--unit" in result.stdout
    assert "--fast" in result.stdout
    assert "--full" in result.stdout
    assert "--release" in result.stdout
