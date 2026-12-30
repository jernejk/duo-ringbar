"""Publish one read-only phone snapshot to the configured private HTTPS origin."""
import argparse
import http.client
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import time
from urllib.parse import urlsplit


def token_hours(database, windows, captured):
    """Return only [UTC hour, total tokens] for the current hour and preceding 192 hours."""
    if not database.is_file() or database.is_symlink():
        raise ValueError("Missing local history")
    first = captured // 3600 * 3600 - 8 * 86400
    db = sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True, timeout=2)
    try:
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA query_only=ON")
        db.execute("BEGIN")
        if windows:
            # AvaCodeStats records reasoning within output. Never count it twice.
            query = """SELECT CAST(strftime('%s',ts_utc) AS INTEGER)/3600*3600 AS hour,
                       sum(input+output+cache_read+cache_write_5m+cache_write_1h)
                       FROM token_events WHERE ts_utc>=date(?1,'unixepoch')
                       GROUP BY hour HAVING hour BETWEEN ?1 AND ?2 ORDER BY hour"""
        else:
            if db.execute("PRAGMA application_id").fetchone()[0] != 0x52474248:
                raise ValueError("Wrong history format")
            # Local rows only. Mirrored history has its own tables.
            fields = "hour,input+output+cache_read+cache_write AS n"
            local = f"SELECT {fields} FROM token_buckets WHERE hour BETWEEN ?1 AND ?2"
            if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='metered_calls'").fetchone():
                local += f" UNION ALL SELECT {fields} FROM metered_calls WHERE hour BETWEEN ?1 AND ?2"
            query = f"SELECT hour,sum(n) FROM ({local}) GROUP BY hour ORDER BY hour"
        rows = db.execute(query, (first, captured)).fetchall()
        if any(type(n) is not int or not 0 <= n <= 10**12 or type(hour) is not int
               or hour % 3600 or hour < first or hour > captured for hour, n in rows):
            raise ValueError("Invalid hour")
        return rows
    finally:
        db.close()


def plan_priority(plan):
    # AvaCodeStats has provider:account:metric keys. Keep the full key for alert history.
    fields = plan["id"].split(":")
    if len(fields) == 3:
        provider, _, metric = fields
        if provider == "codex" and metric in ("primary_10080", "secondary_10080"):
            return 0
        if provider == "claude-code" and metric in ("weekly_all", "seven_day", "weekly"):
            return 1
        if provider == "github-copilot" and metric == "premium_interactions":
            return 2
        if provider == "grok-bot" and metric == "weekly":
            return 3
        return 5
    priorities = ("codex-personal", "claude-personal", "copilot-personal", "grok-personal", "antigravity-personal")
    return priorities.index(plan["id"]) if plan["id"] in priorities else len(priorities)


def make_snapshot(cli, database, windows):
    captured = int(time.time())
    raw = subprocess.run([str(cli), "status", "--ava" if windows else "--db", str(database), "--json"],
                         capture_output=True, timeout=12, check=True,
                         creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
    status = json.loads(raw)
    if status["version"] != 1 or status["source"] != ("ava" if windows else "ringbar") or status["rejected"]:
        raise ValueError("Incomplete status")
    status["plans"].sort(key=plan_priority)
    return {"capturedAt": captured, "status": status, "hours": token_hours(database, windows, captured)}


def send(origin, data):
    url = urlsplit(origin)
    if (url.scheme != "https" or not url.hostname or not url.hostname.endswith(".ts.net")
            or url.username is not None or url.path or url.query or url.fragment):
        raise ValueError("Expected a Tailscale HTTPS origin")
    conn = http.client.HTTPSConnection(url.hostname, url.port, timeout=15)
    try:
        body = json.dumps(data, separators=(",", ":"), allow_nan=False).encode("utf-8")
        conn.request("PUT", "/phone/snapshot", body, {"Content-Type": "application/json", "X-RingBar": "1"})
        response = conn.getresponse()
        if response.status != 204:
            raise ValueError(f"Hub returned HTTP {response.status}")
    finally:
        conn.close()


def main():
    windows = sys.platform == "win32"
    directory = Path(__file__).resolve().parent
    default = (Path(os.environ["LOCALAPPDATA"]) / "AvaCodeStats/usage.db" if windows
               else Path.home() / "Library/Application Support/RingBar/history.sqlite")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=directory / "bin" / ("ringbar.exe" if windows else "ringbar"))
    parser.add_argument("--database", type=Path, default=default)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--origin")
    mode.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    data = make_snapshot(args.cli, args.database, windows)
    if args.origin:
        send(args.origin, data)
    print("Sent" if args.origin else "Ready", len(data["status"]["plans"]), "plans and", len(data["hours"]), "hours")


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.SubprocessError, ValueError, sqlite3.Error, KeyError, http.client.HTTPException):
        sys.exit("RingBar could not publish this snapshot. Check the local history, CLI and private connection.")
