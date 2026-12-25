#!/usr/bin/env python3
"""Generate SwiftPM-compatible .lproj/Localizable.strings files from Resources/Localizable.xcstrings."""

from __future__ import annotations

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
XCSTRINGS = ROOT / "Resources" / "Localizable.xcstrings"
OUT_ROOT = ROOT / "Sources" / "ArchCore" / "Resources"


def escape_strings_value(val: str) -> str:
    return (
        val.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def main() -> None:
    catalog = json.loads(XCSTRINGS.read_text(encoding="utf-8"))
    strings = catalog.get("strings", {})
    by_lang: dict[str, list[tuple[str, str]]] = {}

    for key in sorted(strings.keys()):
        locs = strings[key].get("localizations", {})
        for lang, payload in locs.items():
            val = payload.get("stringUnit", {}).get("value", "")
            by_lang.setdefault(lang, []).append((key, val))

    for lang, pairs in sorted(by_lang.items()):
        lproj = OUT_ROOT / f"{lang}.lproj"
        lproj.mkdir(parents=True, exist_ok=True)
        lines = [
            f"/* Generated from Resources/Localizable.xcstrings ({lang}) */",
            "",
        ]
        for key, val in pairs:
            lines.append(f'"{escape_strings_value(key)}" = "{escape_strings_value(val)}";')
        lines.append("")
        (lproj / "Localizable.strings").write_text("\n".join(lines), encoding="utf-8")
        print(f"Wrote {lproj / 'Localizable.strings'} ({len(pairs)} keys)")


if __name__ == "__main__":
    main()
