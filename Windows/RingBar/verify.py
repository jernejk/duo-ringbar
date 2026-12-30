"""Synthetic-only desktop checks. Never enable an installed T3 or open an existing source."""
import argparse
import ctypes as c
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser()
parser.add_argument("app", type=Path)
parser.add_argument("--captures", type=Path)
args = parser.parse_args()
if not __debug__:
    raise SystemExit("Assertions required")
app = args.app.resolve()
exe = app/"RingBar.Desktop.exe"
probe = Path(__file__).with_name("probe.ps1").resolve()
u = c.WinDLL("user32")
u.FindWindowW.restype = c.c_void_p
u.IsWindowVisible.argtypes = [c.c_void_p]
u.GetWindowThreadProcessId.argtypes = [c.c_void_p,c.POINTER(c.c_ulong)]


def row(provider, age, left=None, reset=9000, projected=None, unlimited=False):
    return dict(provider=provider, account=1, window="weekly", unlimited=unlimited,
                state="fresh", pace=None, remaining=left, projectedAtReset=projected,
                runoutSeconds=None, observedAt=now-age, ageSeconds=age, resetAt=now+reset)


def offline_t3():
    # The public usage limits shape, with only invented measurements.
    def iso(second):
        return datetime.fromtimestamp(second, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")

    window = dict(kind="weekly",usedPercent=24,remainingPercent=76,
                  resetsAt=iso(now+176400),windowDurationMins=10080)
    group = dict(driver="codex",limits=dict(checkedAt=iso(now-60),windows=[window]))
    example = dict(readAt=iso(now),cached=True,accounts=[group],quotaSources=[],notices=[])
    raw = Path(temp)/"generated-input.json"
    raw.write_text(json.dumps(example), encoding="utf-8")
    reader = app/"reader/ringbar.exe"
    assert (app/"ringcore.dll").read_bytes()==(reader.parent/"ringcore.dll").read_bytes()
    assert b"providers v1" in subprocess.check_output([reader,"--version"],env=env,timeout=8)
    decoded = subprocess.check_output([reader,"export","limits","--t3-file",raw],env=env,timeout=8)
    aggregate = json.loads(decoded)
    assert aggregate["source"] == "t3" and len(aggregate["rows"]) == 1
    assert aggregate["rows"][0]["remaining"] == .76
    file.write_bytes(decoded)
    exercise("offlineT3","--snapshot",file)
    launcher=Path(temp)/".t3/bin/t3.cmd"
    launcher.parent.mkdir(parents=True)
    launcher.write_text('@echo off\nif not "%*"=="usage limits" exit /b 1\n'
                        'type "%USERPROFILE%\\generated-input.json"\n')
    exercise("personalT3","--personal-t3")
    launcher.write_text("@echo off\necho synthetic-private 1>&2\nexit /b 7\n")
    exercise("missingReader","--personal-t3")


def exercise(step,*switches):
    def check(name):
        cmd = ["powershell.exe","-NoProfile","-NonInteractive","-File",probe,str(h),str(p.pid),name]
        if args.captures and name in ("choose","demo"):
            args.captures.mkdir(exist_ok=True,parents=True)
            cmd.append(args.captures.resolve()/(name+".png"))
        subprocess.run(cmd,cwd=temp,env=env,check=True,timeout=90 if name=="aged" else 16)

    p = subprocess.Popen([exe,*switches],cwd=app,env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    try:
        for _ in range(180):
            h = u.FindWindowW(None,"RingBar")
            owner = c.c_ulong()
            if h and u.IsWindowVisible(h) and u.GetWindowThreadProcessId(h,c.byref(owner)) and owner.value == p.pid:
                break
            if p.poll() is not None:
                raise RuntimeError(f"Desktop exit {p.returncode}")
            time.sleep(.05)
        else:
            raise TimeoutError("No owned popup")
        if step == "choose":
            assert subprocess.run([exe],env=env,timeout=6).returncode == 3
        check(step)
        if step in ("report","retained"):
            file.write_text("{",encoding="utf-8")
            check("fail")
            file.write_text(json.dumps(dict(report, rows=[],coverage="missing",rejected=0)),encoding="utf-8")
            if step == "retained":
                # A good replacement is available. The timer must age the old rows
                # without reading that replacement until the explicit refresh.
                check("aged")
            check("empty")
        streams = p.communicate(timeout=8)
        assert p.returncode == 0 and not any(streams)
        print("PASS",step,flush=True)
    finally:
        if p.poll() is None:
            p.terminate()
            p.wait(8)


with tempfile.TemporaryDirectory(prefix="RingBar generated ") as temp:
    env = dict(os.environ, LOCALAPPDATA=temp, USERPROFILE=temp, APPDATA=temp)
    file = Path(temp)/"synthetic-private.json"
    now = int(time.time())
    report = dict(format="ringbar-aggregates",version=1,kind="limits",source="ringbar",
                  generatedAt=now,provider=None,rejected=1,rate=1,coverage="partial",rows=[
                      row("codex",120,.65,projected=.48),row("codex",2400,.46,projected=.13),
                      row("grok",49000,.8),row("copilot",75,unlimited=True),row("claude",60,.9,reset=-1)])
    exercise("choose")
    exercise("demo","--demo")
    if not (app/"reader").exists():
        exercise("missingReader","--personal-t3")
    else:
        offline_t3()
    for source in ("ringbar","t3"):
        file.write_text(json.dumps(dict(report,source=source)),encoding="utf-8")
        exercise("report","--snapshot",file)
    now = int(time.time())
    retained = dict(report, generatedAt=now, rows=[
        row("codex",60,.65,reset=40,projected=.48), row("grok",43200-40,.46)])
    file.write_text(json.dumps(retained),encoding="utf-8")
    exercise("retained","--snapshot",file)
    for invalid in (dict(report,extra="synthetic-private"),dict(report,version=2),dict(report,source="demo"),
                    dict(report,rows=[dict(report["rows"][0],provider="synthetic-private")])):
        file.write_text(json.dumps(invalid),encoding="utf-8")
        exercise("invalid","--snapshot",file)
