from __future__ import annotations

import json
from pathlib import Path
import sys

# Ensure scripts/ is importable
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import analyze_battery as ab


SAMPLE_PMSET = """
2026-12-21 23:00:00 +0900 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=disabled Using Batt (Charge:80%) 3600 secs
2026-12-22 00:00:00 +0900 DarkWake            \tDarkWake from Deep Idle [CDN] : due to rtc/Maintenance Using BATT (Charge:80%) 5 secs
2026-12-22 00:00:05 +0900 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=disabled Using Batt (Charge:80%) 14395 secs
2026-12-22 04:00:00 +0900 Wake                \tWake from Deep Idle [CDNVA] : due to lid/HID Activity Using BATT (Charge:80%)
2026-12-22 05:00:00 +0900 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active Using AC (Charge:90%) 7200 secs
2026-12-22 07:00:00 +0900 Wake                \tWake from Deep Idle [CDNVA] : due to lid/HID Activity Using AC (Charge:100%)
""".strip().splitlines()


def test_parse_pmset_groups_darkwakes_and_separates_ac():
    sessions = ab.parse_pmset_sessions(SAMPLE_PMSET, min_duration_minutes=10.0)
    assert len(sessions) == 2

    batt = sessions[0]
    assert batt.used_ac is False
    assert batt.duration_hours == 5.0
    assert batt.start_charge == 80
    assert batt.end_charge == 80
    assert batt.charge_drop == 0
    assert batt.drain_per_hour == 0.0
    assert len(batt.dark_wakes) == 1
    assert "rtc/Maintenance" in batt.dark_wakes[0].reason

    ac = sessions[1]
    assert ac.used_ac is True
    assert ac.duration_hours == 2.0


def test_correlate_sessions_detects_sleep_quit_and_interior_events(tmp_path: Path):
    sessions = ab.parse_pmset_sessions(SAMPLE_PMSET, min_duration_minutes=10.0)
    batt = sessions[0]

    log_file = tmp_path / "behavior-2026-12-21.jsonl"
    events = [
        {"ts": "2026-12-21T22:59:58+09:00", "epoch": batt.start_epoch - 2.0, "kind": "systemWillSleep", "detail": "willQuit"},
        {"ts": "2026-12-21T22:59:59+09:00", "epoch": batt.start_epoch - 1.0, "kind": "appTerminating", "detail": "sleepQuit"},
        {"ts": "2026-12-21T22:58:00+09:00", "epoch": batt.start_epoch - 120.0, "kind": "sleepDisablerAcquired", "url": "https://example.com"},
    ]
    log_file.write_text("\n".join(json.dumps(e) for e in events) + "\n", encoding="utf-8")

    loaded = ab.load_behavior_events(tmp_path)
    ab.correlate_sessions(sessions, loaded)

    assert batt.arch_system_will_sleep == 1
    assert batt.arch_sleep_quit == 1
    assert batt.arch_events_during_sleep == 0
    assert batt.arch_sleep_disablers == ["https://example.com"]

    summary = ab.summarize_battery_sessions(sessions)
    assert summary["battery_session_count"] == 1
    assert summary["sleep_quit_verified_sessions"] == 1
    assert summary["verdict"] == "RESOLVED_WITHIN_BASELINE"


def test_correlate_flags_arch_activity_during_sleep(tmp_path: Path):
    sessions = ab.parse_pmset_sessions(SAMPLE_PMSET, min_duration_minutes=10.0)
    batt = sessions[0]
    batt.end_charge = 78
    batt.charge_drop = 2
    batt.drain_per_hour = 0.4

    log_file = tmp_path / "behavior-2026-12-22.jsonl"
    events = [
        {"ts": "2026-12-22T01:30:00+09:00", "epoch": batt.start_epoch + 5400.0, "kind": "powerDecision", "detail": "unexpectedAwake"}
    ]
    log_file.write_text("\n".join(json.dumps(e) for e in events) + "\n", encoding="utf-8")

    loaded = ab.load_behavior_events(tmp_path)
    ab.correlate_sessions(sessions, loaded)
    assert batt.arch_events_during_sleep == 1
    summary = ab.summarize_battery_sessions(sessions)
    assert summary["verdict"] == "ELEVATED_INVESTIGATE"
