"""Run on synthetic data. Pass a runner before the binary for cross builds."""
import datetime as dt
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time

CMD = [*sys.argv[1:-1], str(Path(sys.argv[-1]).resolve())]
NOW = int(time.time())
AT = NOW - 15
START = AT - 428400
END = START + 604800


def stamp(n):
    return dt.datetime.fromtimestamp(n, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def call(*args, expected=0):
    p = subprocess.run(CMD + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=12)
    assert p.returncode == expected, (args, p.returncode, p.stderr[:250])
    if expected:
        assert not p.stdout
    return p.stdout


def status(*args):
    doc = json.loads(call("status", *args, "--json"))
    assert doc["version"] == 1
    plans = {r["id"]: r for r in doc["plans"]}
    assert len(plans) == len(doc["plans"])
    return plans


def check_demo():
    assert b"ringbar status" in call("--help")
    assert b"9h 23m" in call("status", "--demo")
    assert b"4h 41m" in call("status", "--demo", "--rate", "2")
    for rate in (0.5, 1, 1.5, 2, 4):
        rows = status("--demo", "--rate", str(rate))
        assert rows["codex"]["remaining"] == .76 and rows["codex"]["pace"] == "burn"
        assert abs(rows["codex"]["projectedAtReset"] - (.76 - .24 * 176400 * rate / 428400)) < 1e-9
        assert rows["copilot"]["remaining"] == .08 and rows["copilot"]["pace"] == "farOver"
        assert abs(rows["copilot"]["runoutSeconds"] - .08 * 388800 / (.92 * rate)) < 1e-6
        for plan in ("missing", "reset"):
            assert rows[plan]["state"] == plan and rows[plan]["remaining"] is None
        assert rows["stale"]["state"] == "stale" and rows["stale"]["projectedAtReset"] is None
    for args in (["--rate", "nan"], ["--rate", "0.1"], ["--rate", "5"], ["--json", "--json"],
                 ["--db", "other"], ["--rate", "1", "--rate", "2"], ["--demo"], ["--rate", "1x"]):
        call("status", "--demo", *args, expected=2)
    print("PASS demo, five rates, missing, stale, reset and invalid arguments")


def check_sources():
    db = Path("Synthetic #1.sqlite")
    store = sqlite3.connect(db)
    store.executescript("""
        PRAGMA application_id=0x52474248;
        PRAGMA user_version=1;
        CREATE TABLE usage_samples(
          subscription_id TEXT NOT NULL, slot INTEGER NOT NULL, observed_at REAL NOT NULL,
          recorded_at REAL NOT NULL, provider TEXT NOT NULL, scope TEXT NOT NULL,
          used REAL NOT NULL, window_start REAL, window_end REAL, source TEXT NOT NULL, plan TEXT,
          status TEXT, catch_up REAL, attention REAL, backfilled INTEGER NOT NULL, stale INTEGER NOT NULL,
          PRIMARY KEY(subscription_id,slot)
        ) WITHOUT ROWID;
        CREATE INDEX usage_by_slot ON usage_samples(slot, subscription_id);
    """)
    def put(name, used, age=0, stale=0, peer=0, start=START, end=END, status="Under pace", slot=None, scope="personal"):
        slot = (NOW-age)//300*300 if slot is None else slot
        store.execute("INSERT INTO usage_samples VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                      (name, slot, AT-age, NOW, "codex", scope, used, start, end,
                       "peer" if peer else "sample", "not-for-display", status, None, None, peer, stale))
    put("a", .22, age=600)
    put("a", .24, age=300, start=START-300, end=END-300)
    put("a", .99, peer=1)
    put("a", .98, age=100, slot=NOW//300*300-1, scope="other")
    put("outside", .91, scope="other")
    put("unmarked", .92, scope="")
    put("held", .45, stale=1)
    put("elapsed", .3, age=2000)
    put("expired", .42, age=44000)
    put("past", .99, start=AT-86400, end=AT+1)
    put("monthly", .3, start=AT-7*86400, end=AT+23*86400)
    put("no-window", .8, start=None, end=None, status=None)
    put("unmetered", 0.0, status=None)
    put("early", .01, start=AT+290)
    put("bad-new", .5, age=300)
    put("bad-new", .25, start=AT+301)
    put("private id", .1)
    # Keep this future observation near the read even on slow test hosts.
    put("clock", .4, age=AT-(int(time.time())+60))
    store.commit()
    store.close()
    before = db.read_bytes()
    masked = status("--db", db.name, "--rate", "2")
    # Sorted synthetic slots are known here. Their private keys never leave the file.
    names = sorted(["a","held","elapsed","expired","past","monthly","no-window","unmetered",
                    "clock","early","private id"])
    assert list(masked)==[f"codex:{n+1}" for n in range(len(names))]
    rows = dict(zip(names,masked.values(),strict=True))
    assert rows["a"]["remaining"] == .76 and .56 < rows["a"]["projectedAtReset"] < .57
    assert rows["a"]["observedAt"] == AT-300 and rows["a"]["resetAt"] == END-300
    assert rows["a"]["ageSeconds"] >= 315
    for key in ("held", "elapsed"):
        assert rows[key]["state"] == "stale" and rows[key]["projectedAtReset"] is None
    assert rows["expired"]["state"] == "expired" and rows["past"]["state"] == "reset"
    assert rows["monthly"]["state"] == "fresh" and rows["no-window"]["remaining"] == .2
    assert rows["no-window"]["pace"] is None and rows["no-window"]["projectedAtReset"] is None
    assert rows["unmetered"]["remaining"] is None
    assert rows["clock"]["ageSeconds"] == 0 and rows["early"]["projectedAtReset"] is None
    assert rows["clock"]["state"]=="missing" and rows["clock"]["remaining"] is None
    assert "bad-new" not in str(masked) and "private id" not in str(masked)
    assert json.loads(call("status", "--db", db.name, "--json"))["rejected"] == 1
    assert "not-for-display" not in str(rows)
    assert before == db.read_bytes() and not list(Path(".").glob("*.sqlite-*"))
    call("status", "--db", "absent.sqlite", expected=1)
    assert not Path("absent.sqlite").exists()
    Path("wrong.db").write_bytes(b"wrong")
    call("status", "--db", "wrong.db", expected=1)
    for path in (".claude-other", ".CODEX-client2"):
        Path(path).mkdir()
        (Path(path) / db).write_bytes(before)
        call("status", "--db", str(Path(path) / db), expected=1)
    Path(str(db) + "-wal").write_bytes(b"pending")
    call("status", "--db", db.name, expected=1)
    Path(str(db) + "-wal").unlink()
    store = sqlite3.connect(db)
    assert store.execute("PRAGMA journal_mode=WAL").fetchone()[0] == "wal"
    put("wal", .5)
    store.commit()
    assert len(status("--db", db.name)) == len(names)+1
    store.close()
    print("PASS RingBar v1, WAL, path checks, observed time, freshness and no peer overrides")

    reading = dict(provider="codex", account="default", quota="main", scope="personal",
                   at=stamp(AT), start=stamp(START), end=stamp(END), used=.24)
    bundle = dict(format="ringbar-usage", version=1,
                  limits=[reading, dict(reading, used=.15, at=stamp(AT-120))], sentAt=stamp(AT), tokens=[])
    Path("sample.json").write_text(json.dumps(bundle))
    imported, = status("--bundle", "sample.json").values()
    assert imported["observedAt"]==AT and imported["resetAt"]==END
    assert imported["remaining"]==.76 and imported["pace"]=="burn"
    assert abs(imported["projectedAtReset"]-(.76-.24*176400/428400)) < 1e-9
    Path("invalid.json").write_text(json.dumps(dict(bundle, version=2)))
    call("status", "--bundle", "invalid.json", expected=1)
    mixed = [reading, dict(reading, quota="other", used=9), dict(reading, account="private sample"), "bad"]
    Path("mixed.json").write_text(json.dumps(dict(bundle, limits=mixed)))
    result = json.loads(call("status", "--bundle", "mixed.json", "--json"))
    assert result["rejected"] == 2 and len(result["plans"]) == 2
    assert all(r["remaining"] == .76 for r in result["plans"])
    assert "private sample" not in str(result)
    def check_bundle(items):
        Path("sample.json").write_text(json.dumps(dict(bundle, limits=items)))
        return json.loads(call("status", "--bundle", "sample.json", "--json"))

    unmarked = dict(reading)
    del unmarked["scope"]
    excluded = [dict(reading, scope="other", at=stamp(AT+1), used=.99),
                dict(reading, scope=None, quota="other"), unmarked]
    assert not check_bundle(excluded)["plans"]
    personal, = check_bundle([reading, *excluded])["plans"]
    assert personal["remaining"] == .76
    # Reject the document before scope selection can expose a superseded balance.
    for items in ([reading], bundle["limits"]):
        raw = json.dumps(dict(bundle, limits=items))
        raw = raw.replace('"scope": "personal"', '"scope":"personal","scope":"personal"', 1)
        Path("sample.json").write_text(raw)
        call("status", "--bundle", "sample.json", "--json", expected=1)
    newer = dict(reading, provider="claudeAgent", used=.9)
    older = dict(newer, provider="claude", at=stamp(AT-120), used=.2)
    other = dict(newer, provider="claude-code", account="second", used=.4)
    plans = check_bundle([newer, older, other])["plans"]
    assert [(p["provider"],p["account"],p["remaining"]) for p in plans] == [
        ("claude",1,.1), ("claude",2,.6)]
    bad = check_bundle([older, dict(newer, used=9)])
    assert bad["rejected"] == 1 and not bad["plans"]
    stale = dict(older, at=stamp(AT-2400))
    for items, expected in (([stale],"stale"), ([stale,dict(newer,quota="other",used=9)],"partial")):
        coverage = next(p for p in check_bundle(items)["providers"] if p["provider"]=="claude")
        assert coverage["status"] == expected and coverage["stale"] == 1 and coverage["skipped"] == len(items)-1
    print("PASS unique scope, latest canonical quota, account ordinals and stale plus invalid coverage")
    for invalid in [dict(used=True), dict(used=False), dict(at="invalid"),
                    dict(at="now"), dict(at="2460370.5"), dict(at="2023-02-29T08:00:00Z"),
                    dict(start="2024-02-31T01:00:00Z"), dict(end="now"),
                    dict(start="invalid", end="invalid"), dict(start=True, end=False)]:
        result = check_bundle([bundle["limits"][1], dict(reading, **invalid)])
        assert result["rejected"] == 1 and not result["plans"]
    leap = dict(reading, at="2024-02-29T00:10:00.100Z", start="2024-02-28T14:00:00Z",
                end="2024-02-29T01:00:00Z")
    latest = dict(leap, at="2024-02-29T10:10:00.100000001+10:00")
    # Both timestamps fall in the same millisecond. The later observation wins.
    result = check_bundle([latest, dict(leap, used=True)])
    assert len(result["plans"]) == 1 and result["rejected"] == 0
    assert check_bundle([dict(leap, start="2024-02-28T24:00:00Z")])["rejected"] == 1
    assert check_bundle([dict(leap, start="2024-02-30T00:00:00Z")])["rejected"] == 1
    march = dict(leap, at="2024-03-01T00:10:00Z", end="2024-03-01T01:00:00Z")
    assert check_bundle([dict(march, start="2024-02-30T00:00:00Z")])["rejected"] == 1
    Path("invalid.json").write_text(json.dumps(dict(bundle, version=True)))
    call("status", "--bundle", "invalid.json", expected=1)
    print("PASS personal scope before ranking, typed bundle values, deduplication and masked identifiers")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: verify.py [runner] path-to-ringbar")
    original = Path.cwd()
    with tempfile.TemporaryDirectory() as tmp:
        try:
            os.chdir(tmp)
            check_demo()
            check_sources()
        finally:
            # Windows keeps the process's current directory open.
            os.chdir(original)
