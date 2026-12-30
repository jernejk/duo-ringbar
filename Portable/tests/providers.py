"""Offline subscription coverage. Only generated inputs and a disposable Windows launcher."""
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

exe = Path(sys.argv[1]).resolve()
now = int(time.time())
private = "PRIVATE_SYNTHETIC"

def run(*args, code=0, prefer=False):
    env = dict(os.environ, USERPROFILE=str(root), LOCALAPPDATA=str(root), HOME=str(root))
    env.pop("RINGBAR_SOURCE",None)
    if prefer:
        env["RINGBAR_SOURCE"]="personal-t3"
    p = subprocess.run([exe,*args], cwd=root, env=env, capture_output=True, timeout=12, text=True)
    assert p.returncode==code, (args,p.returncode,p.stderr[:160])
    assert private not in p.stderr+p.stdout and str(root) not in p.stderr+p.stdout
    if code:
        assert not p.stdout and p.stderr
        return p.stderr
    return p.stdout

def save(obj, file="input.json"):
    (root/file).write_text(json.dumps(obj),encoding="utf8")

def status(*args, prefer=False):
    doc=json.loads(run("status", *args, "--json", prefer=prefer))
    assert doc["format"]=="ringbar-providers" and doc["version"]==1
    assert doc["liveVerified"] is False
    index={row["provider"]:row for row in doc["providers"]}
    assert all(r["direct"]=="unsupported" for r in index.values())
    return doc, index

def iso(n):
    return dt.datetime.fromtimestamp(now-n,dt.timezone.utc).isoformat()

def tests():
    assert "no source" in run() and "providers v1" in run("--version")
    assert json.loads(run("providers","--demo","--json"))["providers"][0]["status"]=="partial"
    assert "No usage data opened" in run("doctor")
    assert "Select --t3" in run("limits",code=1)
    assert "explicit" in run("tokens",code=2)
    assert "explicit" in run("cost",code=2)
    doc, providers=status()
    assert doc["source"]=="none" and len(providers)==11 and not doc["plans"]
    assert all(r["status"]=="notConfigured" for r in providers.values())
    run("doctor","--t3",code=2)
    run("limits","--demo","--t3",code=2)
    run("status","--demo","--provider",private,code=2)
    print("PASS discovery, explicit sources and no implicit usage reads")
    args=["--observations","input.json"]
    measured=dict(provider="codex",window="weekly",status="observed",observedAt=now-90,remainingPercent=72)
    rows=[measured,dict(measured,window="session",observedAt=now-2300),
          dict(measured,provider="grok",observedAt=now-50000),
          dict(measured,provider="gemini",remainingPercent=0),
          dict(measured,provider="cursor",resetAt=now-30),
          dict(provider="copilot",status="notAuthenticated"),
          dict(provider="foundry",status="unsupported"),
          dict(provider="pi",status="notConfigured"),dict(provider="muse",status="error")]
    body=dict(format="ringbar-observations",version=1,rows=rows)
    save(body)
    doc,p=status(*args)
    assert {k:p[k]["status"] for k in p}==dict(codex="partial",grok="stale",gemini="available",
        copilot="notAuthenticated",foundry="unsupported",cursor="stale",claude="missing",
        antigravity="missing",opencode="missing",pi="notConfigured",muse="error")
    assert p["cursor"]["reset"]==p["grok"]["expired"]==1 and doc["coverage"]=="partial"
    limits=json.loads(run("export","limits",*args))
    assert limits["source"]=="ringbar" and limits["kind"]=="limits" and len(limits["rows"])==5
    assert [r["remaining"] for r in limits["rows"]]==[.72,.72,None,0,None]
    assert all(r["projectedAtReset"] is None for r in limits["rows"])
    assert "providers" not in limits and all("id" not in r for r in limits["rows"])
    for bad in ([measured,measured], [json.dumps(measured)], [dict(measured,account=private)], [dict(measured,remainingPercent=True)],
                [dict(measured,remainingPercent=100.1)], [dict(measured,observedAt=now+500)],
                [dict(measured,status="unknown")], [measured,dict(provider="codex",status="error")]):
        save(dict(body,rows=bad))
        assert "personal observations" in run("status",*args,code=1)
    print("PASS observations, explicit states, duplicate refusal, reset, stale, zero and missing")
    file="ringbar-statusline.json"
    week=dict(observed_at=now-120.5,used_percent=35,resets_at=now+3000)
    save(week,file)
    doc,p=status("--claude-statusline",file)
    assert doc["plans"][0]["remaining"]==.65 and p["claude"]["status"]=="available"
    assert doc["coverage"]=="available"
    assert json.loads(run("limits","--claude-statusline",file,"--json"))["coverage"]=="available"
    assert p["codex"]["status"]=="unsupported"
    for bad in (dict(week,extra=private),dict(week,used_percent=True),dict(week,observed_at=now+999)):
        save(bad,file)
        run("status","--claude-statusline",file,code=1)
    print("PASS Claude weekly aggregate with unknown fields and wrong types rejected")
    w=dict(kind="weekly",usedPercent=24,resetsAt=iso(-1200),windowDurationMins=10080)
    def account(driver,age,windows):
        return dict(driver=driver,limits=dict(checkedAt=iso(age),windows=windows))
    t3=dict(cached=True,readAt=iso(0),accounts=[
        account("claudeAgent",32,[w,dict(w,kind="session"),dict(w,kind="other")]),
        account("codex",120,[w]),account("codex",3600,[w])],notices=[],quotaSources=[])
    save(t3)
    doc,p=status("--t3-file","input.json")
    assert doc["mode"]=="localFile" and p["claude"]["fresh"]==3
    assert doc["coverage"]=="partial"
    assert status("--t3-file","input.json","--provider","claude")[0]["coverage"]=="available"
    assert status("--t3-file","input.json","--provider","foundry")[0]["coverage"]=="missing"
    assert p["codex"]["status"]=="partial" and p["codex"]["stale"]==1
    assert p["grok"]["status"]==p["copilot"]["status"]=="missing"
    save(dict(t3,accounts=t3["accounts"]+[account("codex",5,[dict(w,usedPercent=-1)])],
              notices=[private],quotaSources=[dict(label=private)]))
    doc,p=status("--t3-file","input.json")
    assert doc["rejected"]==3 and p["codex"]["skipped"]==1 and len(doc["plans"])==5
    save(dict(t3,cached=False))
    assert "T3 offline file" in run("status","--t3-file","input.json",code=1)
    if os.name=="nt":
        assert "launcher unavailable" in run("status","--t3",code=1)
        launcher=root/".t3/bin/t3.cmd"
        launcher.parent.mkdir(parents=True)
        save(t3)
        launcher.write_text('@echo off\nif not "%*"=="usage limits" exit /b 4\n'
                            'echo marker > "%USERPROFILE%\\invoked"\ntype "%USERPROFILE%\\input.json"\n')
        assert json.loads(run("doctor","--json",prefer=True))["t3LauncherFound"]
        assert not (root/"invoked").exists()
        for option in (["--t3"],[]):
            result,index=status(*option,prefer=not option)
            assert result["mode"]=="localCache" and len(result["plans"])==5
            assert index["claude"]["fresh"]==3 and index["codex"]["status"]=="partial"
            stable=lambda rows:[(r["provider"],r["state"],r["remaining"],r["observedAt"]) for r in rows]
            assert stable(result["plans"])==stable(doc["plans"])
        assert (root/"invoked").is_file()
        launcher.write_text("@echo off\necho "+private+" 1>&2\nexit /b 7\n")
        assert "T3 local cache" in run("limits","--t3",code=1)
    print("PASS synthetic T3 3+2 windows, no mirror sums, notices, safe failures and isolated launcher")

if not __debug__:
    sys.exit("Assertions required")
with tempfile.TemporaryDirectory(prefix="RingBar coverage ") as temp:
    root=Path(temp)
    tests()
