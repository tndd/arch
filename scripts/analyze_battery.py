#!/usr/bin/env python3
"""Correlate macOS `pmset -g log` sleep drain with Arch BehaviorLog JSONL (#13, #41).

Usage:
  uv run scripts/analyze_battery.py
  uv run scripts/analyze_battery.py --since 2026-12-21
  uv run scripts/analyze_battery.py --pmset-file /tmp/pmset.log --log-dir /tmp/BehaviorLog --json
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass, field
from datetime import datetime
import glob
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Iterable


# Issue #13 pre-Arch baseline reference (2026-12-14..17)
BASELINE_ALL_RATE_LOW = 0.06
BASELINE_ALL_RATE_HIGH = 0.09
BASELINE_PRE_ARCH_ALL = 0.086
BASELINE_PRE_ARCH_LONG = 0.059
BASELINE_WORST_POST_ARCH = 0.185


PMSET_LINE_RE = re.compile(
    r"^(?P<ts>\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}\s+[+-]\d{4})\s+"
    r"(?P<category>\S+)\s+(?P<rest>.+)$"
)
CHARGE_RE = re.compile(r"\(Charge:(?P<charge>\d+)%\)")
POWER_SRC_RE = re.compile(r"Using\s+(?P<src>AC|BATT|Batt)\b")
DURATION_RE = re.compile(r"\b(?P<secs>\d+)\s+secs\b")
REASON_QUOTED_RE = re.compile(r"due to '([^']+)'")
REASON_DUE_RE = re.compile(r"due to\s+(.+?)\s+Using\s+(?:AC|BATT|Batt)\b")


@dataclass
class DarkWakeRecord:
    ts: str
    epoch: float
    reason: str
    duration_secs: int
    charge: int | None
    power_source: str


@dataclass
class SleepSession:
    start_ts: str
    start_epoch: float
    end_ts: str
    end_epoch: float
    duration_hours: float
    start_charge: int | None
    end_charge: int | None
    charge_drop: int | None
    drain_per_hour: float | None
    power_source_start: str
    power_source_end: str
    used_ac: bool
    sleep_reason: str
    dark_wakes: list[DarkWakeRecord] = field(default_factory=list)
    # Correlated Arch BehaviorLog summary
    arch_system_will_sleep: int = 0
    arch_sleep_quit: int = 0
    arch_events_during_sleep: int = 0
    arch_sleep_disablers: list[str] = field(default_factory=list)
    arch_audio_events: list[str] = field(default_factory=list)
    arch_notes: list[str] = field(default_factory=list)


def parse_pmset_timestamp(ts_str: str) -> float:
    dt = datetime.strptime(ts_str, "%Y-%m-%d %H:%M:%S %z")
    return dt.timestamp()


def extract_reason(rest: str) -> str:
    m = REASON_QUOTED_RE.search(rest)
    if m:
        return m.group(1).strip()
    m = REASON_DUE_RE.search(rest)
    if m:
        return m.group(1).strip()
    return "unknown"


def parse_pmset_sessions(lines: Iterable[str], min_duration_minutes: float = 5.0) -> list[SleepSession]:
    """Group pmset Sleep / DarkWake / Maintenance Sleep / FullWake lines into sleep sessions."""
    sessions: list[SleepSession] = []
    current: dict | None = None

    def close_session(end_ts: str, end_epoch: float, end_charge: int | None, end_src: str) -> None:
        nonlocal current
        if current is None:
            return
        dur_secs = max(0.0, end_epoch - current["start_epoch"])
        dur_hours = dur_secs / 3600.0
        if dur_secs >= min_duration_minutes * 60.0:
            sc = current["start_charge"]
            ec = end_charge if end_charge is not None else current["last_charge"]
            drop = (sc - ec) if (sc is not None and ec is not None) else None
            rate = (drop / dur_hours) if (drop is not None and dur_hours > 0) else None
            sessions.append(
                SleepSession(
                    start_ts=current["start_ts"],
                    start_epoch=current["start_epoch"],
                    end_ts=end_ts,
                    end_epoch=end_epoch,
                    duration_hours=round(dur_hours, 3),
                    start_charge=sc,
                    end_charge=ec,
                    charge_drop=drop,
                    drain_per_hour=round(rate, 4) if rate is not None else None,
                    power_source_start=current["power_source_start"],
                    power_source_end=end_src,
                    used_ac=current["used_ac"] or (end_src == "AC"),
                    sleep_reason=current["sleep_reason"],
                    dark_wakes=current["dark_wakes"],
                )
            )
        current = None

    for raw in lines:
        m = PMSET_LINE_RE.match(raw.strip())
        if not m:
            continue
        ts_str = m.group("ts")
        cat = m.group("category")
        rest = m.group("rest")

        if cat not in ("Sleep", "Wake", "DarkWake"):
            continue

        charge_m = CHARGE_RE.search(rest)
        charge = int(charge_m.group("charge")) if charge_m else None
        src_m = POWER_SRC_RE.search(rest)
        power_src = src_m.group("src").upper() if src_m else "UNKNOWN"
        dur_m = DURATION_RE.search(rest)
        dur_secs = int(dur_m.group("secs")) if dur_m else 0
        epoch = parse_pmset_timestamp(ts_str)

        if cat == "Sleep" and "Entering Sleep state" in rest:
            if current is None:
                current = {
                    "start_ts": ts_str,
                    "start_epoch": epoch,
                    "start_charge": charge,
                    "last_charge": charge,
                    "power_source_start": power_src,
                    "used_ac": power_src == "AC",
                    "sleep_reason": extract_reason(rest),
                    "dark_wakes": [],
                }
            else:
                # Maintenance Sleep / Notification Wake Back to Sleep continues same sleep interval
                if charge is not None:
                    current["last_charge"] = charge
                if power_src == "AC":
                    current["used_ac"] = True
        elif cat == "DarkWake" and "DarkWake from" in rest:
            if current is not None:
                if charge is not None:
                    current["last_charge"] = charge
                if power_src == "AC":
                    current["used_ac"] = True
                current["dark_wakes"].append(
                    DarkWakeRecord(
                        ts=ts_str,
                        epoch=epoch,
                        reason=extract_reason(rest),
                        duration_secs=dur_secs,
                        charge=charge,
                        power_source=power_src,
                    )
                )
        elif cat == "Wake" and ("Wake from" in rest or "DarkWake to FullWake" in rest):
            if current is not None:
                close_session(ts_str, epoch, charge, power_src)

    return sessions


def load_behavior_events(log_dir: Path) -> list[dict]:
    events: list[dict] = []
    if not log_dir.exists():
        return events
    for path in sorted(glob.glob(str(log_dir / "behavior-*.jsonl"))):
        try:
            with open(path, "r", encoding="utf-8") as fh:
                for line in fh:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        obj = json.loads(line)
                        if isinstance(obj, dict) and "epoch" in obj and "kind" in obj:
                            events.append(obj)
                    except json.JSONDecodeError:
                        continue
        except OSError:
            continue
    events.sort(key=lambda e: float(e.get("epoch", 0)))
    return events


def correlate_sessions(
    sessions: list[SleepSession],
    events: list[dict],
    margin_seconds: float = 300.0,
) -> list[SleepSession]:
    """Attach Arch BehaviorLog events around and inside each sleep session."""
    for s in sessions:
        win_start = s.start_epoch - margin_seconds
        win_end = s.end_epoch + margin_seconds
        relevant = [e for e in events if win_start <= float(e["epoch"]) <= win_end]

        # Strict interior: 15s after sleep start to 15s before wake (excludes quit/wake handshake)
        interior_start = s.start_epoch + 15.0
        interior_end = s.end_epoch - 15.0

        disablers: list[str] = []
        audio_ev: list[str] = []
        notes: list[str] = []

        for e in relevant:
            ep = float(e["epoch"])
            kind = str(e.get("kind", ""))
            detail = str(e.get("detail") or "")
            url = str(e.get("url") or "")

            if kind == "systemWillSleep":
                s.arch_system_will_sleep += 1
            elif kind == "appTerminating" and "sleepQuit" in detail:
                s.arch_sleep_quit += 1
            elif kind == "sleepDisablerAcquired":
                disablers.append(url or detail or "unknown")
            elif kind in ("audioStarted", "audioStopped"):
                audio_ev.append(f"{kind}:{url or detail or 'tab'}")

            if interior_start < ep < interior_end:
                s.arch_events_during_sleep += 1
                notes.append(f"during-sleep {kind} ({detail or url})")

        s.arch_sleep_disablers = disablers
        s.arch_audio_events = audio_ev
        s.arch_notes = notes[:10]
    return sessions


def summarize_battery_sessions(sessions: list[SleepSession]) -> dict:
    batt = [s for s in sessions if not s.used_ac and s.charge_drop is not None and s.duration_hours > 0]
    total_hours = sum(s.duration_hours for s in batt)
    total_drop = sum(s.charge_drop for s in batt if s.charge_drop is not None)
    overall_rate = (total_drop / total_hours) if total_hours > 0 else None

    long_batt = [s for s in batt if s.duration_hours >= 2.0]
    long_hours = sum(s.duration_hours for s in long_batt)
    long_drop = sum(s.charge_drop for s in long_batt if s.charge_drop is not None)
    long_rate = (long_drop / long_hours) if long_hours > 0 else None

    very_long = [s for s in batt if s.duration_hours >= 10.0]
    vl_hours = sum(s.duration_hours for s in very_long)
    vl_drop = sum(s.charge_drop for s in very_long if s.charge_drop is not None)
    vl_rate = (vl_drop / vl_hours) if vl_hours > 0 else None

    events_during_sleep = sum(s.arch_events_during_sleep for s in batt)
    sleep_quit_sessions = sum(1 for s in batt if s.arch_sleep_quit > 0)

    verdict = "INSUFFICIENT_DATA"
    primary_rate = vl_rate if vl_rate is not None else (long_rate if long_rate is not None else overall_rate)
    if primary_rate is not None:
        if primary_rate <= BASELINE_ALL_RATE_HIGH and events_during_sleep == 0:
            verdict = "RESOLVED_WITHIN_BASELINE"
        elif primary_rate <= 0.12:
            verdict = "IMPROVED_NEAR_BASELINE"
        else:
            verdict = "ELEVATED_INVESTIGATE"

    return {
        "battery_session_count": len(batt),
        "total_battery_sleep_hours": round(total_hours, 2),
        "total_charge_drop_pct": total_drop,
        "overall_drain_pct_per_hour": round(overall_rate, 4) if overall_rate is not None else None,
        "long_2h_plus_sessions": len(long_batt),
        "long_2h_plus_drain_pct_per_hour": round(long_rate, 4) if long_rate is not None else None,
        "long_10h_plus_sessions": len(very_long),
        "long_10h_plus_drain_pct_per_hour": round(vl_rate, 4) if vl_rate is not None else None,
        "sleep_quit_verified_sessions": sleep_quit_sessions,
        "arch_events_during_sleep_total": events_during_sleep,
        "issue_13_baseline_pct_per_hour": f"{BASELINE_ALL_RATE_LOW:.2f}-{BASELINE_ALL_RATE_HIGH:.2f}",
        "verdict": verdict,
    }


def format_report(sessions: list[SleepSession], summary: dict, include_ac: bool = False) -> str:
    lines: list[str] = []
    lines.append("=== Arch Battery & Sleep Log Correlation Report (#13 / #41) ===")
    lines.append(
        f"Battery-only sleep sessions: {summary['battery_session_count']} "
        f"({summary['total_battery_sleep_hours']}h total, -{summary['total_charge_drop_pct']}%)"
    )
    overall = summary["overall_drain_pct_per_hour"]
    long2 = summary["long_2h_plus_drain_pct_per_hour"]
    long10 = summary["long_10h_plus_drain_pct_per_hour"]
    lines.append(
        f"Overall drain rate: {f'{overall:.4f}%/h' if overall is not None else 'N/A'} "
        f"(2h+: {f'{long2:.4f}%/h' if long2 is not None else 'N/A'}, "
        f"10h+: {f'{long10:.4f}%/h' if long10 is not None else 'N/A'})"
    )
    lines.append(
        f"Issue #13 reference: pre-Arch {BASELINE_PRE_ARCH_ALL:.3f}%/h "
        f"(10h+ {BASELINE_PRE_ARCH_LONG:.3f}%/h, target {summary['issue_13_baseline_pct_per_hour']}%/h) "
        f"| post-Arch regression {BASELINE_WORST_POST_ARCH:.3f}%/h"
    )
    lines.append(
        f"Arch sleepQuit verified: {summary['sleep_quit_verified_sessions']}/{summary['battery_session_count']} sessions "
        f"| Arch events during sleep: {summary['arch_events_during_sleep_total']}"
    )
    lines.append(f"Verdict: {summary['verdict']}")
    lines.append("")
    lines.append("Sessions:")

    for s in sessions:
        if s.used_ac and not include_ac:
            continue
        tag = "AC" if s.used_ac else "BATT"
        drop_str = f"{s.start_charge}%->{s.end_charge}% ({-s.charge_drop if s.charge_drop is not None else '?'}%)"
        rate_str = f"{s.drain_per_hour:.3f}%/h" if s.drain_per_hour is not None else "N/A"
        arch_flags = []
        if s.arch_sleep_quit:
            arch_flags.append(f"sleepQuit={s.arch_sleep_quit}")
        if s.arch_system_will_sleep and not s.arch_sleep_quit:
            arch_flags.append(f"willSleep={s.arch_system_will_sleep}(noQuit)")
        if s.arch_sleep_disablers:
            arch_flags.append(f"sleepDisabler={len(s.arch_sleep_disablers)}")
        if s.arch_events_during_sleep:
            arch_flags.append(f"DURING_SLEEP={s.arch_events_during_sleep}")
        arch_str = ", ".join(arch_flags) if arch_flags else "arch=inactive"
        lines.append(
            f"  [{tag}] {s.start_ts[:19]} -> {s.end_ts[:19]} "
            f"({s.duration_hours:5.2f}h) | {drop_str} | {rate_str} "
            f"| DarkWake={len(s.dark_wakes)} | {arch_str}"
        )
        for note in s.arch_notes:
            lines.append(f"        ! {note}")
    return "\n".join(lines)


def read_pmset_log(pmset_file: Path | None) -> list[str]:
    if pmset_file is not None:
        return pmset_file.read_text(encoding="utf-8", errors="replace").splitlines()
    proc = subprocess.run(["pmset", "-g", "log"], capture_output=True, text=True, check=True)
    return proc.stdout.splitlines()


def default_log_dir() -> Path:
    return Path.home() / "Library" / "Application Support" / "Arch" / "BehaviorLog"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Analyze macOS pmset sleep drain alongside Arch BehaviorLog.")
    parser.add_argument("--pmset-file", type=Path, default=None, help="Path to saved `pmset -g log` output.")
    parser.add_argument("--log-dir", type=Path, default=default_log_dir(), help="Arch BehaviorLog directory.")
    parser.add_argument("--since", type=str, default=None, help="Filter sessions starting on/after YYYY-MM-DD.")
    parser.add_argument("--min-minutes", type=float, default=15.0, help="Minimum sleep session length in minutes.")
    parser.add_argument("--include-ac", action="store_true", help="Include AC-powered sleep sessions in listing.")
    parser.add_argument("--json", action="store_true", help="Output structured JSON instead of text report.")
    args = parser.parse_args(argv)

    pmset_lines = read_pmset_log(args.pmset_file)
    sessions = parse_pmset_sessions(pmset_lines, min_duration_minutes=args.min_minutes)
    if args.since:
        sessions = [s for s in sessions if s.start_ts[:10] >= args.since]

    events = load_behavior_events(args.log_dir)
    correlate_sessions(sessions, events)
    summary = summarize_battery_sessions(sessions)

    if args.json:
        payload = {
            "summary": summary,
            "sessions": [asdict(s) for s in sessions if args.include_ac or not s.used_ac],
        }
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print(format_report(sessions, summary, include_ac=args.include_ac))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
