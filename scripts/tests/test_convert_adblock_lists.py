from __future__ import annotations

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from convert_adblock_lists import convert_network_rule  # noqa: E402


def blocks(line: str, url: str) -> bool:
    rules = convert_network_rule(line)[0]
    return any(re.search(rule["trigger"]["url-filter"], url) for rule in rules)


def test_trailing_separator_does_not_match_longer_path():
    line = "||google.com/log^"
    assert blocks(line, "https://www.google.com/log?x=1")
    assert blocks(line, "https://www.google.com/log")
    assert not blocks(line, "https://www.google.com/logos/doodles/a.png")


def test_trailing_separator_does_not_match_longer_host():
    line = "||example.com^"
    assert blocks(line, "https://ads.example.com/a.js")
    assert blocks(line, "https://example.com:8080/")
    assert not blocks(line, "https://example.company/")
