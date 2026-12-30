"""Offline regressions. All paths, identifiers, observations and prices are synthetic."""
import datetime as dt
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time

cmd = [*sys.argv[1:-1], str(Path(sys.argv[-1]).resolve())]
now = int(time.time())
day = "2024-02-29"
period = ["--since", day, "--until", day]
fixture = ["--t3-file", "fixture.json"]
private = "NEVER_EMIT"


def iso(t):
    return dt.datetime.fromtimestamp(t, dt.timezone.utc).isoformat().replace("+00:00", "Z")


def run(*args, code=0):
    env = dict(os.environ, LOCALAPPDATA=str(Path.cwd()), USERPROFILE=str(Path.cwd()))
    result = subprocess.run(cmd + list(args), capture_output=True, env=env, timeout=12)
    assert result.returncode == code, (args, result.returncode, result.stderr[:160])
    assert private.encode() not in result.stdout + result.stderr
    if code:
        assert result.stderr and not result.stdout
    return result.stdout


def report(command, *args):
    o = json.loads(run(command, *args, "--json"))
    assert (o["format"], o["version"], o["kind"]) == ("ringbar-aggregates", 1, command)
    assert o["coverage"] in {"available", "partial", "missing"}
    assert all(r["provider"] and (r["account"] is None or type(r["account"]) is int) for r in o["rows"])
    return o


def save(data):
    Path("fixture.json").write_text(json.dumps(data), encoding="utf-8")


def duplicate(data, key, value):
    raw = json.dumps(data)
    field = json.dumps(key) + ": "
    assert field in raw
    Path("fixture.json").write_text(raw.replace(field, field + json.dumps(value) + ", " + field, 1),
                                   encoding="utf-8")


def local_history():
    mac = sqlite3.connect("mac.db")
    mac.executescript("""
        PRAGMA application_id=0x52474248;
        PRAGMA user_version=1;
        CREATE TABLE token_buckets(hour,provider,account,input,cache_read,cache_write,output,requests,scope);
        INSERT INTO token_buckets VALUES(unixepoch('2024-02-28T14:00:00Z'),'claude','NEVER_EMIT',1,2,3,4,2,'personal');
        INSERT INTO token_buckets SELECT hour,provider,account,93,0,0,0,3,'other' FROM token_buckets;
        INSERT INTO token_buckets SELECT hour,provider,account,71,0,0,0,1,NULL FROM token_buckets WHERE scope='personal';
        CREATE TABLE metered_calls AS SELECT * FROM token_buckets;
        UPDATE metered_calls SET provider='copilot';
    """)
    mac.close()
    before = Path("mac.db").read_bytes()
    assert report("tokens", "--db", "mac.db", *period)["totals"] is None
    result = report("tokens", "--db", "mac.db", *period, "--tz", "Australia/Brisbane")
    assert result["totals"]["totalTokens"] == 20 and result["totals"]["records"] == 4
    assert result["totals"]["cacheCreationTokens"] == 6
    assert report("tokens", "--db", "mac.db", *period, "--tz", "Australia/Brisbane",
                  "--provider", "claude")["totals"]["totalTokens"] == 10
    assert Path("mac.db").read_bytes()==before and not list(Path.cwd().glob("mac.db-*"))
    mac = sqlite3.connect("mac.db")
    mac.execute("UPDATE token_buckets SET cache_write=-1")
    mac.commit()
    mac.close()
    run("tokens", "--db", "mac.db", *period, "--tz", "Australia/Brisbane", code=1)
    print("PASS UTC and Brisbane cutoffs, leap day, read-only RingBar ledger and invalid counts")


def ringbar_reports():
    # Exercise the macOS store's view + optional ledger layout. Only personal
    # records count, even when another scope uses the same account name.
    path = Path("RingBar history.sqlite")
    db = sqlite3.connect(path)
    db.executescript("""
        PRAGMA application_id=0x52474248;
        PRAGMA user_version=1;
        CREATE TABLE usage_samples(subscription_id,provider,status,used,observed_at,
            window_start,window_end,stale,scope,slot,backfilled);
        CREATE VIEW token_buckets AS
            SELECT unixepoch('2024-02-29') AS hour, 'claude' AS provider, 'NEVER_EMIT' AS account,
                   'personal' AS scope, 1 AS input, 2 AS output, 3 AS cache_read, 4 AS cache_write, 1 AS requests;
    """)
    db.execute("INSERT INTO usage_samples VALUES (?,?,?,?,?,?,?,?,?,?,?)",
               (private, "codex", "active", .54, now-5, now-600, now+17400, 0, "personal", now-5, 0))
    db.commit()
    args = ["--db", str(path), *period]
    assert report("tokens", *args)["totals"]["totalTokens"] == 10  # older v1 without metered_calls
    db.execute("""CREATE TABLE metered_calls(provider, identity, account, scope, hour, model,
                    input, output, cache_read, cache_write, requests, usd, PRIMARY KEY(provider, identity))""")
    meters = ("openai", "anthropic", "foundry", "copilot", "grok", "antigravity")
    for i, name in enumerate(meters, 1):
        for scope, tokens in (("personal", i), ("work", 1000), ("Personal", 2000)):
            db.execute("INSERT INTO metered_calls VALUES (?,?,?,?,unixepoch(?),?,?,2,3,4,1,NULL)",
                       (name, scope, private, scope, day, private, tokens))
    db.commit()
    db.close()
    before = path.read_bytes()
    result = json.loads(run("export", "tokens", *args))
    assert result["coverage"] == "available" and result["rejected"] == 0
    expected = {"claude": 10, **{p: i+9 for i, p in enumerate(meters, 1)}}
    assert {r["provider"]: r["totalTokens"] for r in result["rows"]} == expected
    assert result["totals"]["totalTokens"] == sum(expected.values())
    assert report("tokens", "--provider", "openai", *args)["totals"]["totalTokens"] == 10
    assert report("tokens", *args, "--provider", "anthropic")["totals"]["totalTokens"] == 11
    assert report("tokens", *args, "--provider", "codex")["totals"] is None
    for name in ("openai", "anthropic"):
        run("limits", "--db", str(path), "--provider", name, code=2)
        run("tokens", *fixture, "--provider", name, code=2)
        run("cost", *fixture, "--provider", name, code=2)
    if len(cmd) == 1:
        wrapper = Path(__file__).resolve().with_name("live_counts.py")
        check = [sys.executable, "-I", wrapper, cmd[0], "--day", day, "--db"]
        raw = subprocess.check_output([*check, path], timeout=15)
        limits, utc, brisbane = json.loads(raw)
        assert limits["windows"] == {"fresh": 1}
        for counts, zone in ((utc, "UTC"), (brisbane, "Australia/Brisbane")):
            assert counts == dict(kind="tokens", coverage="available", rejected=0,
                                  rows=7, providers=7, timeZone=zone)
        bad = subprocess.run([*check, private], capture_output=True, timeout=15)
        assert bad.returncode == 1 and not bad.stdout and private.encode() not in bad.stderr
    assert path.read_bytes() == before and not list(path.parent.glob(path.name+"-*"))
    print("PASS RingBar history v1, personal API reports, separate subscriptions and count-only checks")


def t3_history():
    bucket = dict(day=day, provider="codex", model=private, records=1, costUsd=0.012345, unpricedRecords=0,
                  totals=dict(uncachedInputTokens=20, cachedInputTokens=2, cacheCreationTokens=7,
                              outputTokens=1, reasoningTokens=1))
    source = dict(fingerprint=dict(provider="codex", resolvedHomePath=private), status="ok")
    data = dict(contractVersion=6, timeZone="UTC", sinceDay=day, untilDay=day, readAt=iso(now-3600),
                buckets=[bucket, dict(bucket, model="second", costUsd=0, unpricedRecords=1),
                         dict(bucket, provider="claude")], sources=[source], totalTokens=90,
                pricing=dict(status="cached", source=private), accessRequests=[])
    save(data)
    o = report("tokens", *fixture, *period, "--provider", "codex")
    assert o["totals"]["totalTokens"] == 60 and o["rows"][0]["account"] is None
    assert o["coverage"] == "available" and o["freshness"] == "stale"
    assert o["source"] == "t3" and len(o["rows"]) == 1
    for key, value in (("totalTokens", 90), ("records", 1), ("outputTokens", 1)):
        duplicate(data, key, value)
        run("tokens", *fixture, *period, code=1)
    # The same bucket under two names must fail even if the summary agrees.
    canonical = dict(bucket, provider="claude")
    alias = dict(bucket, provider="claudeAgent")
    for pair in ([canonical,alias], [canonical,dict(alias,sourcePath=private)],
                 [dict(canonical,sourcePath=private),dict(alias,sourcePath=private)]):
        save(dict(data,buckets=pair,totalTokens=60))
        run("tokens", *fixture, *period, code=1)
    # Distinct models in one source aggregate together, distinct sources stay separate.
    separate = [dict(canonical,sourcePath=private), dict(alias,model="second",sourcePath=private),
                dict(alias,sourcePath=private+"B")]
    save(dict(data,buckets=separate))
    rows = report("tokens", *fixture, *period)["rows"]
    assert [(r["provider"],r["sourceIndex"],r["totalTokens"]) for r in rows] == [
        ("claude",1,60), ("claude",2,30)]
    print("PASS duplicate JSON properties and canonical T3 bucket identity across aliases")
    # Source unions are never allowed.
    run("tokens", *fixture, "--db", "mac.db", *period, code=2)
    run("tokens", "--db", "mac.db", "--t3", *period, code=2)
    save(dict(data, sources=[dict(source, refreshing=True)]))
    assert report("tokens", *fixture, *period)["coverage"] == "partial"
    split = [dict(bucket, sourcePath=private+suffix) for suffix in ("A", "B")]
    save(dict(data, buckets=split, totalTokens=60))
    rows = report("tokens", *fixture, *period)["rows"]
    assert len(rows) == 2 and {r["sourceIndex"] for r in rows} == {1, 2}
    assert all(r["account"] is None for r in rows)
    save(dict(data, buckets=split, totalTokens=30))
    run("tokens", *fixture, *period, code=1)
    save(dict(data, buckets=[bucket, split[0]], totalTokens=60))
    run("tokens", *fixture, *period, code=1)
    priced = dict(data, costKind="api-equivalent", readAt=iso(now-2), costUsd=.02469, unpricedRecords=1)
    priced.pop("totalTokens")
    save(priced)
    o = report("cost", *fixture, *period)
    assert o["totals"] == dict(records=3, unpricedRecords=1, costUsd=.02469)
    assert o["coverage"] == "partial" and o["freshness"] == "fresh"
    assert b"API-equivalent" in run("cost", *fixture, *period)
    save(dict(priced, buckets=[priced["buckets"][1]], costUsd=0))
    assert report("cost", *fixture, *period)["totals"]["costUsd"] is None
    save(dict(priced, buckets=[dict(bucket, costUsd=-1)]))
    run("cost", *fixture, *period, code=1)
    halves = [dict(bucket, model=model, costUsd=.0000005) for model in ("a","b")]
    micro = dict(priced, buckets=halves, costUsd=.000001, unpricedRecords=0)
    save(micro)
    result = report("cost", *fixture, *period)
    assert result["totals"]["costUsd"] == result["rows"][0]["costUsd"] == .000001
    save(dict(micro, buckets=[halves[0],dict(halves[1], provider="claude")]))
    assert report("cost", *fixture, *period)["totals"]["costUsd"] == .000001
    save(dict(micro, costUsd=.000002))
    run("cost", *fixture, *period, code=1)
    for invalid in [dict(contractVersion=7), dict(sinceDay="2024-02-28"), dict(timeZone="Australia/Brisbane"),
                    dict(readAt="now"), dict(readAt="2460370.5"), dict(readAt="2024-02-31T11:00:00Z"),
                    dict(buckets=[bucket, bucket], totalTokens=60), dict(buckets=[dict(bucket, day="2024-02-28")]),
                    dict(buckets=[dict(bucket, totals={})]), dict(buckets=[dict(bucket, records=True)]),
                    dict(buckets=[json.dumps(bucket)], totalTokens=30), dict(sources=[json.dumps(source)]),
                    dict(buckets=[dict(bucket, totals=dict(bucket["totals"], outputTokens=-1))])]:
        save(dict(data, **invalid))
        run("tokens", *fixture, *period, "--json", code=1)
    if os.name == "nt":
        # Exercise actual hidden Windows child launch without T3 or real homes.
        local = Path(".t3/bin")
        local.mkdir(parents=True)
        save(data)
        launcher = local/"t3.cmd"
        launcher.write_text('@echo off\nif not "%*"=="usage tokens --since 2024-02-29 --until 2024-02-29" exit /b 1\n'
                            'echo NEVER_EMIT 1>&2\ntype "%USERPROFILE%\\fixture.json"\n')
        assert report("tokens", "--t3", *period)["totals"]["totalTokens"] == 90
        launcher.write_text("@echo off\necho NEVER_EMIT\nexit /b 9\n")
        run("tokens", "--t3", *period, code=1)
    print("PASS T3 daily buckets, no reasoning double count, partial cost, stale cache, overlap and schema guards")


def t3_limits():
    window = dict(kind="weekly", label=private, usedPercent=25, resetsAt=iso(now+86400), windowDurationMins=10080)
    def account(age, *windows):
        return dict(id=private, driver="claudeAgent", displayName=private,
                    limits=dict(checkedAt=iso(now-age), windows=list(windows)))
    data = dict(readAt=iso(now), cached=True, accounts=[
        account(10, window, dict(window, windowDurationMins=None, resetsAt=iso(now-1))),
        account(1900, window), account(50000, window), account(10),
        account(10, dict(window, usedPercent=101))], notices=[], quotaSources=[])
    save(data)
    report1 = report("limits", *fixture, "--provider", "claude")
    assert report1["rejected"] == 1 and report1["coverage"] == "partial"
    rows = report1["rows"]
    assert [r["state"] for r in rows] == ["fresh", "reset", "stale", "expired", "missing"]
    assert rows[0]["account"] == rows[1]["account"] != rows[2]["account"]
    assert rows[0]["remaining"] == .75 and rows[1]["remaining"] is None
    assert rows[2]["projectedAtReset"] is None and rows[3]["remaining"] is None
    for key,value in (("cached", True), ("checkedAt", iso(now-10)), ("usedPercent", 95)):
        duplicate(data, key, value)
        run("limits", *fixture, code=1)
    for invalid in ("now", "2460370.5", "2024-02-30T02:01:00Z", "2024-02-29T24:00:00Z",
                    "2024-02-29T13:60:00Z", "2024-02-29T19:00:60Z", "2024-02-29T12:00:00",
                    "2024-02-29T12:00:00.Z", "2024-02-29T12:00:00+14:01", "2024-02-29T12:00:00-05:60"):
        save(dict(data, readAt=invalid))
        run("limits", *fixture, code=1)
        item = account(10, window)
        item["limits"]["checkedAt"] = invalid
        save(dict(data, accounts=[item, account(10, dict(window,resetsAt=invalid))]))
        rejected = report("limits", *fixture)
        assert not rejected["rows"] and rejected["rejected"] == 2
    item = account(10, window)
    offset = dt.timezone(dt.timedelta(hours=-3, minutes=-30))
    item["limits"]["checkedAt"] = dt.datetime.fromtimestamp(now-10, offset).isoformat()
    save(dict(data, accounts=[item], readAt=iso(now).replace("Z", ".999999999Z")))
    assert report("limits", *fixture)["rows"][0]["observedAt"] == now-10
    save(dict(data, cached=False))
    run("limits", *fixture, code=1)
    print("PASS cached limits, grouped accounts, deadline without duration, stale/expired/missing and privacy")


def errors():
    assert b"tokens" in run("--help") and b"UTC" in run("cost", "--help")
    Path("fixture.json").write_text('{"broken":"NEVER_EMIT"')
    run("cost", *fixture, *period, code=1)
    run("tokens", "--db", "absent.db", code=1)
    assert not Path("absent.db").exists()
    run("tokens", "--db", "fixture.json", code=1)
    for args in [["tokens", "--t3", "--tz", "Australia/Brisbane"], ["tokens", "--t3", "--since", "2025-02-29"],
                 ["tokens", "--t3", "--since", "2024-02-29", "--until", "2024-02-01"],
                 ["tokens", "--t3", "--since", "2024-01-01", "--until", "2025-01-01"],
                 ["cost", "--db", "mac.db"], ["tokens", "--rate", "3"], ["limits", "--until", day],
                 ["cost", "--provider", private], ["export", "status"], ["tokens", "--demo"],
                 ["limits", "--provider", "claude", "--provider", "codex"], ["tokens", "--t3", "--db", "mac.db"]]:
        run(*args, code=2)
    print("PASS missing files, unsupported combinations, invalid calendars, safe errors and exit codes")


if __name__ == "__main__":
    original = Path.cwd()
    with tempfile.TemporaryDirectory(prefix="RingBar synthetic ") as directory:
        try:
            os.chdir(directory)
            local_history()
            ringbar_reports()
            t3_history()
            t3_limits()
            errors()
        finally:
            os.chdir(original)
