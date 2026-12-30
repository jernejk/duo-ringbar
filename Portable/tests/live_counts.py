"""Opt-in coverage check for a selected RingBar database. Never print usage values."""
import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess
import sys


def check(cli, database, day, zone=None):
    kind = "tokens" if zone else "limits"
    args = [cli, "export", kind, "--db", database]
    if zone:
        args.extend(["--since", day, "--until", day, "--tz", zone])
    # Leave all file checks and personal scope selection to the CLI. Do not
    # forward its stdout, stderr, input paths or exceptions to the console.
    result = subprocess.run(args, capture_output=True, timeout=30, check=True)
    doc = json.loads(result.stdout)
    if (doc["format"], doc["version"], doc["source"], doc["kind"]) != (
            "ringbar-aggregates", 1, "ringbar", kind):
        raise ValueError
    rows = doc["rows"]
    if doc["coverage"] not in ("available", "partial", "missing") or type(doc["rejected"]) is not int:
        raise ValueError
    counts = dict(kind=kind, coverage=doc["coverage"], rejected=doc["rejected"],
                  rows=len(rows), providers=len({r["provider"] for r in rows}))
    if zone:
        if (doc["since"], doc["until"], doc["timeZone"]) != (day, day, zone):
            raise ValueError
        groups = {(r["provider"], r["account"]) for r in rows}
        if len(groups) != len(rows) or any(r["day"] != day for r in rows):
            raise ValueError
        if rows:
            for field in ("records", "uncachedInputTokens", "cachedInputTokens",
                          "cacheCreationTokens", "outputTokens", "totalTokens"):
                if sum(r[field] for r in rows) != doc["totals"][field]:
                    raise ValueError
        elif doc["totals"] is not None:
            raise ValueError
        counts["timeZone"] = zone
    else:
        states = Counter(r["state"] for r in rows)
        if states.keys() - {"fresh", "stale", "missing", "reset", "expired"}:
            raise ValueError
        counts["windows"] = states
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--db", required=True, type=Path)
    parser.add_argument("--day", required=True, help="Calendar date YYYY-MM-DD in each zone")
    args = parser.parse_args()
    try:
        reports = [check(args.cli.resolve(), args.db, args.day, zone)
                   for zone in (None, "UTC", "Australia/Brisbane")]
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        sys.exit("Could not verify RingBar coverage.")
    print(json.dumps(reports))


if __name__ == "__main__":
    main()
