#!/usr/bin/env python3
"""Export AvaCodeStats usage aggregates, or push them to a RingBar hub. Python 3.10+."""

import argparse
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

UTC = dt.timezone.utc
EARLIEST = dt.datetime(2024, 1, 1, tzinfo=UTC)
MAX_BYTES = 8 * 1024 * 1024
MAX_ROWS = 50_000
BATCH_ROWS = 5_000
MAX_COUNT = 1_000_000_000_000
PROVIDERS = {"github-copilot": "copilot", "claude-code": "claude", "codex": "codex",
             "antigravity": "antigravity", "grok-bot": "grok"}
IDENTIFIER = re.compile(r"[A-Za-z0-9_.:@/-]{1,80}\Z", re.ASCII)


def identifier(value, model=False):
    if not isinstance(value, str) or not IDENTIFIER.fullmatch(value) or "@" in value or ".." in value or value.startswith("."):
        return False
    return (not value.startswith("/") and value.count("/") <= 1) if model else "/" not in value


def plain_name(value):
    return isinstance(value, str) and len(value) <= 80 and all(identifier(word) for word in value.split(" "))


def safe_path(path):
    path = Path(path).expanduser().absolute()
    for candidate in (path, path.resolve()):
        parts = str(candidate).replace("\\", "/").lower().split("/")
        if any(p.startswith((".claude-", ".codex-client")) and p != ".claude-plugin" for p in parts):
            raise ValueError("client account paths are refused")
    if path.is_symlink():
        raise ValueError("symlink files are refused")
    return path


def stamp(value):
    if not isinstance(value, str):
        raise ValueError("invalid timestamp")
    parsed = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("timestamp must include a timezone")
    return parsed.astimezone(UTC)


def iso(value):
    precision = "microseconds" if value.microsecond else "seconds"
    return value.astimezone(UTC).isoformat(timespec=precision).replace("+00:00", "Z")


def valid_time(value, now):
    return EARLIEST <= value <= now + dt.timedelta(days=1)


def profiles(path):
    path = safe_path(path)
    if not path.exists():
        return {}
    if not path.is_file() or path.stat().st_size > 1024 * 1024:
        raise ValueError("settings file exceeds 1 MB")
    document = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(document, dict):
        raise ValueError("invalid settings document")
    # Settings contain other fields; only these public mapping fields are ever used.
    result = {}
    for sub in document.get("subscriptions", document.get("Subscriptions", [])) or []:
        if not isinstance(sub, dict):
            raise ValueError("invalid subscription settings")
        fields = {key.lower(): value for key, value in sub.items()}
        provider, account = fields.get("provider"), fields.get("account")
        if provider in PROVIDERS and identifier(account):
            result[(provider, account)] = "work" if fields.get("profile") == "work" else "personal"
    return result


def quota(provider, metric):
    if (provider == "claude" and metric in ("seven_day", "weekly")) or (
        provider == "codex" and metric in ("secondary_10080", "primary_10080")) or (
        provider == "copilot" and metric == "premium_interactions") or (provider == "grok" and metric == "weekly"):
        return "main"
    return metric


def build_bundle(database, machine, mapping=None, now=None, days=None):
    now = now or dt.datetime.now(UTC)
    mapping = mapping or {}
    database = safe_path(database)
    if not database.is_file():
        raise ValueError("AvaCodeStats database is missing")
    cutoff = now - dt.timedelta(days=days or 35)
    token_cutoff = now - dt.timedelta(days=days) if days else EARLIEST
    tokens, limits = {}, {}
    rejected = 0
    connection = sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True)
    try:
        connection.execute("PRAGMA query_only=ON")
        connection.execute("BEGIN")
        # Never select session_id, event_id, metric_name, plan, paths, or scan state.
        for source, timestamp, model, inp, read, write5, write1, output in connection.execute(
            "SELECT source, ts_utc, model, input, cache_read, cache_write_5m, cache_write_1h, output FROM token_events"
        ):
            try:
                provider_id, account = source.split(":", 1)
                provider = PROVIDERS[provider_id]
                if account == "~local":
                    candidates = [a for p, a in mapping if p == provider_id]
                    account = candidates[0] if len(candidates) == 1 else "default"
                at = stamp(timestamp)
                counts = (inp, read, write5, write1, output)
                if not identifier(account) or not identifier(model, model=True) or not valid_time(at, now) or any(
                    type(n) is not int or not 0 <= n <= MAX_COUNT for n in counts
                ):
                    raise ValueError("invalid token row")
                if at < token_cutoff:
                    continue
                scope = mapping.get((provider_id, account), "personal")
                hour = iso(at.replace(minute=0, second=0, microsecond=0))
                key = (hour, provider, account, scope, model)
                row = tokens.setdefault(key, dict(zip(("hour", "provider", "account", "scope", "model"), key),
                                                  input=0, output=0, cacheRead=0, cacheWrite=0, reasoning=0, requests=0))
                row["input"] += inp
                row["output"] += output
                row["cacheRead"] += read
                row["cacheWrite"] += write5 + write1
                row["requests"] += 1
            except (ValueError, TypeError, KeyError, OverflowError):
                rejected += 1
        for provider_id, account, metric, timestamp, used, entitlement, unlimited, start, end in connection.execute(
            "SELECT provider, account, metric, ts_utc, used, entitlement, unlimited, period_start_utc, period_end_utc FROM samples"
        ):
            try:
                provider = PROVIDERS[provider_id]
                if not identifier(account) or not identifier(metric):
                    raise ValueError("invalid limit identifier")
                if not math.isfinite(used) or not math.isfinite(entitlement) or used < 0 or entitlement < 0:
                    raise ValueError("invalid limit counts")
                if unlimited or entitlement <= 0:
                    continue
                fraction = used / entitlement
                at, start, end = stamp(timestamp), stamp(start), stamp(end)
                if not math.isfinite(fraction) or not 0 <= fraction <= 2 or not valid_time(at, now) or not valid_time(start, now) or not (
                    start <= at <= end and start < end <= start + dt.timedelta(days=45)
                ):
                    raise ValueError("invalid limit row")
                if at < cutoff:
                    continue
                q = quota(provider, metric)
                scope = mapping.get((provider_id, account), "personal")
                slot = int(at.timestamp()) // 300
                key = (provider, account, q, slot)
                row = {"provider": provider, "account": account, "quota": q, "scope": scope, "at": iso(at),
                       "used": fraction, "start": iso(start), "end": iso(end)}
                if key not in limits or stamp(limits[key]["at"]) < at:
                    limits[key] = row
            except (ValueError, TypeError, KeyError, OverflowError, ZeroDivisionError):
                rejected += 1
    finally:
        connection.close()
    good = []
    for key in sorted(tokens):
        row = tokens[key]
        if any(row[name] > MAX_COUNT for name in ("input", "output", "cacheRead", "cacheWrite", "requests")):
            rejected += 1
        else:
            good.append(row)
    return {"format": "ringbar-usage", "version": 1, "machine": machine, "sentAt": iso(now),
            "limits": [limits[key] for key in sorted(limits)], "tokens": good}, rejected


def encode(bundle):
    if len(bundle["limits"]) + len(bundle["tokens"]) > MAX_ROWS:
        raise ValueError("bundle exceeds 50,000 rows; use --days for a smaller export")
    data = json.dumps(bundle, ensure_ascii=True, allow_nan=False, separators=(",", ":")).encode("utf-8")
    if len(data) > MAX_BYTES:
        raise ValueError("bundle exceeds 8 MB; use --days for a smaller export")
    return data


def batches(bundle):
    limits, tokens = bundle["limits"], bundle["tokens"]
    for offset in range(0, len(limits) + len(tokens), BATCH_ROWS):
        end = offset + BATCH_ROWS
        yield dict(bundle, limits=limits[offset:end], tokens=tokens[max(0, offset - len(limits)):max(0, end - len(limits))])


def write_private(path, data, force=False):
    path = safe_path(path)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    flags = os.O_WRONLY | os.O_CREAT | (0 if force else os.O_EXCL) | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("output must be a regular file without hard links")
        if hasattr(os, "fchmod"):
            os.fchmod(fd, 0o600)
        os.ftruncate(fd, 0)
        with os.fdopen(fd, "wb", closefd=False) as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    finally:
        os.close(fd)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def post(url, key, bundle):
    parsed = urllib.parse.urlsplit(url)
    if not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment or parsed.path not in ("", "/") or (
        parsed.scheme != "https" and not (parsed.scheme == "http" and parsed.hostname in ("127.0.0.1", "localhost"))
    ):
        raise ValueError("hub URL requires HTTPS, except HTTP on localhost or 127.0.0.1")
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", key, re.ASCII):
        raise ValueError("invalid sync key")
    request = urllib.request.Request(url.rstrip("/") + "/v1/usage", data=encode(bundle), method="POST",
                                     headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"})
    with urllib.request.build_opener(NoRedirect()).open(request, timeout=30) as response:
        data = response.read(65537)
        if response.status != 200 or len(data) > 65536:
            raise ValueError("invalid hub reply")
        return json.loads(data)


def main(argv=None):
    default = Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local")))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--database", type=Path, default=default / "AvaCodeStats" / "usage.db")
    parser.add_argument("--settings", type=Path)
    parser.add_argument("--key-file", type=Path, default=default / "RingBar" / "sync-key")
    parser.add_argument("--state-file", type=Path)
    parser.add_argument("--name", default="Windows laptop")
    parser.add_argument("--days", type=int)
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--url")
    mode.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    if (not args.dry_run and not args.url and not args.out) or not plain_name(args.name) or (args.days is not None and not 1 <= args.days <= 36600):
        parser.error("choose --url or --out; names must be short plain words, and --days must be positive")
    try:
        state_path = safe_path(args.state_file or args.key_file.with_name("sync-state.json"))
        if state_path.exists() and (not state_path.is_file() or state_path.stat().st_size > 65536):
            raise ValueError("invalid state file")
        state = json.loads(state_path.read_text(encoding="utf-8")) if state_path.exists() else {}
        machine_id = state.get("machine") or "win-" + str(uuid.uuid4())
        if not identifier(machine_id):
            raise ValueError("invalid stored machine id")
        machine = {"id": machine_id, "name": args.name, "os": "Windows", "app": "AvaCodeStats"}
        bundle, rejected = build_bundle(args.database, machine, profiles(args.settings or args.database.with_name("settings.json")), days=args.days)
        print(f"{len(bundle['limits'])} limits, {len(bundle['tokens'])} token hours, {rejected} rejected rows")
        if args.dry_run:
            return 0
        if not state:
            write_private(state_path, json.dumps({"machine": machine_id, "last_sent": None}).encode())
        if args.out:
            write_private(args.out, encode(bundle), force=args.force)
        else:
            key = os.environ.get("RINGBAR_SYNC_KEY")
            if key is None:
                key_path = safe_path(args.key_file)
                if not key_path.is_file() or key_path.stat().st_size > 128:
                    raise ValueError("invalid key file")
                key = key_path.read_text(encoding="ascii").strip()
            for batch in batches(bundle):
                reply = post(args.url, key, batch)
                if reply.get("rejected", 0):
                    raise ValueError("hub rejected rows; state was not advanced")
        write_private(state_path, json.dumps({"machine": machine_id, "last_sent": bundle["sentAt"]}).encode(), force=True)
        return 0
    except (OSError, ValueError, sqlite3.Error, urllib.error.URLError, KeyError, TypeError):
        # Exception text can contain provider account names or a URL. Keep diagnostics aggregate-only.
        print("Usage export failed; check database, settings, output path, key file and hub URL.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
