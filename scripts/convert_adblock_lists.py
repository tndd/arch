#!/usr/bin/env python3
"""Convert Adblock Plus filter lists into WebKit content-rule resources.

Build-time conversion step for Issue #1: the app no longer hardcodes ad /
tracker / cosmetic lists in Swift. This script converts the standard lists
(EasyList, EasyPrivacy, Fanboy Annoyances) plus the local Japanese
supplement files (scripts/adblock/*.txt, kept as data) into the JSON
resources bundled under Sources/ArchCore/Resources/AdBlock/:

  <name>-webkit.json   network rules (WebKit content rule list JSON)
  <name>-cosmetic.json cosmetic selectors for that source {global, domains}
  conversion-report.json  per-source counts and the catalogue of filters
                          dropped during conversion, with reasons

Usage:
  python3 scripts/convert_adblock_lists.py \
      --source easylist=path/to/easylist.txt \
      --source easyprivacy=path/to/easyprivacy.txt \
      --source annoyances=path/to/fanboy-annoyance.txt \
      --source japan-ads=scripts/adblock/japan-ads.txt \
      --source japan-trackers=scripts/adblock/japan-trackers.txt \
      --out Sources/ArchCore/Resources/AdBlock

Download the upstream lists from https://easylist.to/ (EasyList,
EasyPrivacy, Fanboy Annoyances) before running. Conversion notes:

  * Block rules are emitted first, exception rules (@@) afterwards as
    "ignore-previous-rules", so exceptions win regardless of source order,
    matching Adblock Plus semantics inside one WebKit rule list.
  * $domain= becomes if-domain / unless-domain; $third-party becomes
    load-type. Resource types map to WebKit resource-type where the
    mapping is exact; rules using negated resource types or options with
    no WebKit equivalent (redirect, removeparam, csp, ...) are dropped
    and catalogued in the report.
  * Regex filters (/pattern/) are dropped: the WebKit url-filter dialect
    differs and they need manual review.
  * WebKit's url-filter dialect rejects "$" anywhere except as the
    final character of the whole pattern (a "(...|$)" group included),
    so a final ABP separator "^" becomes "[/:]" after a bare host, or
    two rules (separator, or end of URL) otherwise; "^" followed by more
    pattern is a plain separator group. Every emitted url-filter is validated
    against that rule and dropped with a catalogue entry when it
    cannot be represented. Domain entries with wildcards (e.g.
    "google.*") or non-ASCII names are likewise dropped and counted,
    because if-domain / unless-domain only accept plain host names.
  * A $domain= option mixing positive and negative domains keeps only
    the positive side (if-domain): WebKit rejects triggers combining
    if-domain with unless-domain. The dropped negations are counted in
    the report.
  * Procedural cosmetic filters (:has-text(), :xpath(), ##^, scriptlets,
    style rules) are dropped; plain CSS selectors (including :has(),
    which the in-page cosmetic engine supports via querySelector) are
    kept. Cosmetic exceptions (#@#) are applied by subtraction.
"""

import argparse
import json
import re
import sys
from collections import Counter, OrderedDict
from pathlib import Path

SEPARATOR = r"[^a-zA-Z0-9_\-.%]"
RESOURCE_TYPE_MAP = {
    "script": "script",
    "image": "image",
    "stylesheet": "style-sheet",
    "font": "font",
    "xmlhttprequest": "raw",
    "media": "media",
    "svg": "svg-document",
}
# Options that cannot be represented in a WebKit content rule list.
UNSUPPORTED_OPTIONS = {
    "redirect", "redirect-rule", "removeparam", "csp", "permissions",
    "webrtc", "elemhide", "generichide", "genericblock", "badfilter",
    "header", "method", "mime", "denyallow", "to", "queryprune",
    "replace", "network", "hls", "websocket", "ping", "object",
    "other", "document", "subdocument", "popup", "match-case",
}
PROCEDURAL_MARKERS = (
    ":has-text(", ":contains(", ":xpath(", ":style(", ":matches-path(",
    ":matches-attr(", ":matches-css(", ":remove(", ":watch-attr",
    ":min-text-length", ":upward(", ":others(", ":is(", "[-ext-",
    ":has(",  # placeholder removed below; :has is supported by the JS engine
)
# :has() is valid for the in-page cosmetic engine (querySelector), and the
# app filters it out of the native rule itself, so it is NOT procedural here.
PROCEDURAL_MARKERS = tuple(m for m in PROCEDURAL_MARKERS if m != ":has(")


def escape_regex_literal(text: str) -> str:
    out = []
    for ch in text:
        if ch in r".+?()[]{}|\\":
            out.append("\\" + ch)
        else:
            out.append(ch)
    return "".join(out)


def expand_trailing_separator(base: str, host_only: bool):
    """Express a final ABP "^" (separator or end of URL) as url-filters.

    An optional group would also match any continuation ("/log^" would
    block "/logos/..."). WebKit has no "(...|$)", so a host is followed by
    "/" or ":" (URLs always carry one after the host), and everything else
    needs one rule for the separator and one for the end of the URL.
    """
    if host_only:
        return [base + "[/:]"]
    return [base + SEPARATOR, base + "$"]


def convert_pattern(pattern: str):
    """Convert an ABP network pattern to WebKit url-filter regexes.

    Returns None when the pattern cannot be represented.
    """
    if not pattern:
        return None
    if any(ord(c) > 127 for c in pattern):
        return None
    result = ""
    host_only = False
    anchored_start = False
    if pattern.startswith("||"):
        # Host-anchored: scheme + optional subdomain + host...
        rest = pattern[2:]
        # Split host from the remainder at the first separator/path char.
        m = re.match(r"^([A-Za-z0-9\-.*~]+)(.*)$", rest, re.DOTALL)
        if not m:
            return None
        host, tail = m.group(1), m.group(2)
        if "*" in host:
            host_re = escape_regex_literal(host).replace(r"\*", "[^/]*")
        else:
            host_re = escape_regex_literal(host)
        result = r"^https?://([^/]+\.)?" + host_re
        pattern_tail = tail
        host_only = tail == "^" and "*" not in host
        anchored_start = True
    elif pattern.startswith("|"):
        result = "^"
        pattern_tail = pattern[1:]
        anchored_start = True
    else:
        pattern_tail = pattern

    ends_with_separator = pattern_tail.endswith("^")
    if ends_with_separator:
        pattern_tail = pattern_tail[:-1]
    tail_re = ""
    tail_chars = list(pattern_tail)
    for idx, ch in enumerate(tail_chars):
        is_last = idx == len(tail_chars) - 1
        if ch == "*":
            tail_re += ".*"
        elif ch == "^":
            # More pattern follows, so the URL cannot end here.
            tail_re += "(" + SEPARATOR + ")"
        elif ch == "|":
            if not is_last:
                return None
            tail_re += "$"
        else:
            tail_re += escape_regex_literal(ch)
    result += tail_re
    if ends_with_separator:
        return expand_trailing_separator(result, host_only)
    return [result]


def parse_options(option_text: str):
    """Parse the $option list. Returns (trigger_extras, drop_reason, notes).

    Notes are non-fatal losses (counted in the report like drops, but the
    rule itself is kept).
    """
    trigger = {}
    load_types = []
    resource_types = []
    if_domains = []
    unless_domains = []
    notes = []

    def add_domain_entry(entry):
        # Entries become "*<entry>" in an if-domain / unless-domain list;
        # WebKit only accepts lower-case ASCII host names there (no
        # wildcards such as "google.*").
        if "*" in entry or not entry.isascii():
            notes.append("domain entry dropped (not expressible in WebKit)")
        elif entry.startswith("~"):
            unless_domains.append("*" + entry[1:])
        else:
            if_domains.append("*" + entry)
    for raw in option_text.split(","):
        opt = raw.strip()
        if not opt:
            continue
        negated = opt.startswith("~")
        name = opt[1:] if negated else opt
        if name == "third-party":
            load_types.append("first-party" if negated else "third-party")
        elif name.startswith("domain="):
            for entry in name[len("domain="):].split("|"):
                entry = entry.strip().lower()
                if entry:
                    add_domain_entry(entry)
        elif name.startswith("from="):
            for entry in name[len("from="):].split("|"):
                entry = entry.strip().lower()
                if entry:
                    add_domain_entry(entry)
        elif name in RESOURCE_TYPE_MAP and not negated:
            resource_types.append(RESOURCE_TYPE_MAP[name])
        elif name == "important":
            # WebKit has no priority flag; ignore-previous-rules ordering
            # covers the practical cases. Flag is ignored, not dropped.
            continue
        elif name in UNSUPPORTED_OPTIONS or negated and name in RESOURCE_TYPE_MAP:
            return None, f"unsupported option ${opt}", []
        elif "=" in name:
            return None, f"unsupported option ${opt}", []
        elif name in ("all",):
            continue
        else:
            return None, f"unsupported option ${opt}", []
    if load_types:
        trigger["load-type"] = sorted(set(load_types))
    if resource_types:
        trigger["resource-type"] = sorted(set(resource_types))
    if if_domains:
        trigger["if-domain"] = if_domains
        if unless_domains:
            # WebKit rejects triggers combining if-domain with
            # unless-domain. Keep the positive restriction and drop the
            # negations; the caller counts this in the report.
            notes.append("unless-domain dropped (combined with if-domain)")
    elif unless_domains:
        trigger["unless-domain"] = unless_domains
    return trigger, None, notes



def is_valid_webkit_url_filter(url_filter: str) -> bool:
    """Conservative check for WebKit's url-filter dialect: a "$" is only
    allowed as the final character of the whole pattern. Any other "$"
    (including inside a "(...|$)" group) makes WKContentRuleListStore
    reject the whole list ("Invalid or unsupported regular expression")."""
    core = url_filter.replace("\\$", "")
    if core.endswith("$"):
        core = core[:-1]
    return "$" not in core

def convert_network_rule(line: str):
    """Returns (rule_dicts, is_exception, drop_reason, notes)."""
    is_exception = line.startswith("@@")
    body = line[2:] if is_exception else line
    if "$" in body:
        pattern, _, option_text = body.partition("$")
    else:
        pattern, option_text = body, ""
    if pattern.startswith("/") and pattern.endswith("/") and len(pattern) > 2:
        return None, is_exception, "regex filter", []
    url_filters = convert_pattern(pattern)
    if url_filters is None:
        return None, is_exception, "unconvertible pattern", []
    if not all(is_valid_webkit_url_filter(f) for f in url_filters):
        return None, is_exception, "invalid WebKit url-filter", []
    extras = {}
    notes = []
    if option_text:
        extras, reason, notes = parse_options(option_text)
        if reason:
            return None, is_exception, reason, []
    action = {"type": "ignore-previous-rules"} if is_exception else {"type": "block"}
    rules = [{"trigger": {"url-filter": f, **extras}, "action": dict(action)} for f in url_filters]
    return rules, is_exception, None, notes


def split_cosmetic(line: str):
    """Split a cosmetic filter into (domains_part, marker, selector)."""
    for marker in ("#@#", "#$#", "#%#", "#?#", "##"):
        idx = line.find(marker)
        if idx >= 0:
            return line[:idx], marker, line[idx + len(marker):]
    return None


def is_procedural(selector: str) -> bool:
    return any(m in selector for m in PROCEDURAL_MARKERS) or selector.startswith("^")


def convert_source(name: str, text: str):
    stats = Counter()
    dropped = {}
    block_rules = []
    exception_rules = []
    global_cosmetic = []
    domain_cosmetic = OrderedDict()
    cosmetic_exceptions_global = set()
    cosmetic_exceptions_domain = {}

    def note_drop(reason, example):
        stats[f"dropped:{reason}"] += 1
        dropped.setdefault(reason, [])
        if len(dropped[reason]) < 5:
            dropped[reason].append(example)

    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("!") or line.startswith("["):
            continue
        stats["total_filters"] += 1

        cosmetic = split_cosmetic(line)
        if cosmetic is not None:
            domains_part, marker, selector = cosmetic
            selector = selector.strip()
            if marker in ("#$#", "#%#", "#?#"):
                note_drop(f"cosmetic {marker} (style/scriptlet/extended)", line)
                continue
            if not selector:
                note_drop("empty cosmetic selector", line)
                continue
            if any(ord(c) > 127 for c in selector):
                note_drop("non-ASCII cosmetic selector", line)
                continue
            if is_procedural(selector):
                note_drop("procedural cosmetic selector", line)
                continue
            domains = [d.strip().lower() for d in domains_part.split(",") if d.strip()]
            positive = [d for d in domains if not d.startswith("~")]
            expressible = [d for d in positive if "*" not in d and d.isascii()]
            if len(expressible) != len(positive):
                note_drop("cosmetic domain not expressible in WebKit", line)
                positive = expressible
            if marker == "#@#":
                if positive:
                    for d in positive:
                        cosmetic_exceptions_domain.setdefault(d, set()).add(selector)
                else:
                    cosmetic_exceptions_global.add(selector)
                stats["cosmetic_exceptions"] += 1
                continue
            # ## rule
            if not domains:
                global_cosmetic.append(selector)
                stats["cosmetic_global"] += 1
            elif positive:
                for d in positive:
                    domain_cosmetic.setdefault(d, []).append(selector)
                stats["cosmetic_domain"] += 1
            else:
                note_drop("cosmetic with exception domains only", line)
            continue

        rules, is_exception, reason, notes = convert_network_rule(line)
        if reason:
            note_drop(reason, line)
            continue
        for note in notes:
            note_drop(note, line)
        if is_exception:
            exception_rules.extend(rules)
            stats["network_exceptions"] += 1
        else:
            block_rules.extend(rules)
            stats["network_block"] += 1

    # Apply cosmetic exceptions by subtraction.
    removed = 0
    kept_global = []
    for sel in global_cosmetic:
        if sel in cosmetic_exceptions_global:
            removed += 1
        else:
            kept_global.append(sel)
    for domain, sels in domain_cosmetic.items():
        exc = cosmetic_exceptions_domain.get(domain, set())
        kept = [s for s in sels if s not in exc and s not in cosmetic_exceptions_global]
        removed += len(sels) - len(kept)
        domain_cosmetic[domain] = kept
    stats["cosmetic_exceptions_applied"] = removed

    rules = block_rules + exception_rules
    report = {
        "source": name,
        "stats": dict(stats),
        "dropped": {reason: {"count": stats[f"dropped:{reason}"], "examples": examples}
                    for reason, examples in sorted(dropped.items())},
    }
    cosmetic_part = {"global": kept_global,
                     "domains": {d: s for d, s in domain_cosmetic.items() if s}}
    return rules, cosmetic_part, report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", action="append", required=True,
                        help="NAME=path/to/list.txt (repeatable)")
    parser.add_argument("--out", required=True, help="output directory")
    args = parser.parse_args()

    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    def dedup(items):
        seen = set()
        out = []
        for item in items:
            if item not in seen:
                seen.add(item)
                out.append(item)
        return out

    reports = []
    for spec in args.source:
        name, _, path = spec.partition("=")
        text = Path(path).read_text(encoding="utf-8", errors="replace")
        rules, cosmetic_part, report = convert_source(name, text)
        (out_dir / f"{name}-webkit.json").write_text(
            json.dumps(rules, separators=(",", ":"), ensure_ascii=True))
        cosmetic_part["global"] = dedup(cosmetic_part["global"])
        cosmetic_part["domains"] = {
            d: dedup(s) for d, s in cosmetic_part["domains"].items() if s
        }
        (out_dir / f"{name}-cosmetic.json").write_text(
            json.dumps(cosmetic_part, separators=(",", ":"), ensure_ascii=True))
        reports.append(report)
        print(f"{name}: {report['stats']}")
        print(f"  cosmetic global: {len(cosmetic_part['global'])}, "
              f"domains: {len(cosmetic_part['domains'])}")

    (out_dir / "conversion-report.json").write_text(
        json.dumps({"sources": reports}, indent=1, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
