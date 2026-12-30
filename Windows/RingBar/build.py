"""Build an isolated RingBar popup. The existing universal CLI is an optional T3 adapter."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

here = Path(__file__).resolve().parent
root = here.parents[1]
p = argparse.ArgumentParser()
p.add_argument("--blood", type=Path, required=True, help="Blood 0.0.26 distribution root")
p.add_argument("--llvm", type=Path, required=True, help="LLVM-MinGW UCRT bin directory")
p.add_argument("--cache",type=Path,help="Local NuGet cache root containing a nuget directory")
p.add_argument("--with-cli",action="store_true",help="Build, test and pin the CLI from this same checkout")
p.add_argument("--out", type=Path, required=True)
p.add_argument("--offline", action="store_true")
a = p.parse_args()
blood, llvm = a.blood.resolve(), a.llvm.resolve()
out = a.out.resolve()
out.mkdir(parents=True)
tmp = out/"obj"
tmp.mkdir()
app = out/"RingBar"
cache = a.cache.resolve() if a.cache else root/"build/dotnet"
env = dict(os.environ, DOTNET_CLI_TELEMETRY_OPTOUT="1", DOTNET_NOLOGO="1",
           DOTNET_CLI_HOME=str(cache), DOTNET_GENERATE_ASPNET_CERTIFICATE="false",
           NUGET_PACKAGES=str(cache/"nuget"), NUGET_HTTP_CACHE_PATH=str(cache/"http"))
native = dict(env, BLOOD_JOBS="1", BLOOD_CPU="x86-64", BLOOD_CC=str(tmp/"clang.exe"), RB_CLANG=str(llvm/"clang.exe"),
              PATH=str(llvm)+os.pathsep+env["PATH"])
for key in ("TEMP","TMP","HOME","USERPROFILE","APPDATA","LOCALAPPDATA","XDG_CACHE_HOME","BLOOD_HOME"):
    native[key] = str(tmp)

def run(*cmd, cwd=tmp, settings=native):
    subprocess.run(cmd, check=True, cwd=cwd, env=settings)

def sha(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()

compiler = blood/"bin/blood.exe"
if not subprocess.check_output([compiler,"--version"],env=native,text=True).startswith("blood 0.0.26 "):
    raise SystemExit("Expected Blood 0.0.26")
core = root/"Portable/core"
pins = {"ringbar.exe":"", "ringcore.dll":""}
if a.with_cli:
    reader = tmp/"cli"
    run(sys.executable,"-I","-B",root/"Portable/windows.py","--blood",blood,
        "--llvm",llvm.parent,"--out",reader,"--package",out/"RingBar-CLI-Blood-windows-x64.zip",
        settings=env)
    pins = {name:sha(reader/name) for name in pins}
    shutil.copy2(reader/"ringcore.dll",tmp)
else:
    run(compiler,"test","--offline","--engine","vm",cwd=core)
    run(llvm/"clang++.exe","-std=c++20","-static","-municode","-O2",root/"Portable/clang_bridge.cpp",
        "-o",tmp/"clang.exe")
    run(compiler,"build","ringcore","--target","windows-x64","--emit","cdylib",
        "--emit-header",tmp/"ringcore.h","-o",tmp/"ringcore.dll",cwd=core)
flags = ["--source",str(cache/"nuget")] if a.offline else []
run("dotnet","publish",here/"RingBar.csproj","--artifacts-path",tmp/"managed","-c","Release",
    "-o",app,"-m:1","-p:ReaderHash="+pins["ringbar.exe"],"-p:CoreHash="+pins["ringcore.dll"],
    *flags,settings=env)
shutil.copy2(tmp/"ringcore.dll",app)
notices = app/"notices"
notices.mkdir()
for f in ("LICENSE","UNICODE-LICENSE.txt","THIRD-PARTY-NOTICES.md"):
    shutil.copy2(blood/f,notices/f)
shutil.copy2(llvm.parent/"LICENSE.TXT",notices/"LLVM.txt")
frameworks = json.loads((app/"RingBar.Desktop.runtimeconfig.json").read_text())["runtimeOptions"]["includedFrameworks"]
for pattern in ("microsoft.netcore.app.runtime.win-x64","microsoft.windowsdesktop.app.runtime.win-x64"):
    name = "Microsoft.WindowsDesktop.App" if "windowsdesktop" in pattern else "Microsoft.NETCore.App"
    package = cache/"nuget"/pattern/next(f["version"] for f in frameworks if f["name"]==name)
    for f in package.iterdir():
        if f.name.lower() in ("license","license.txt","third-party-notices.txt"):
            shutil.copy2(f,notices/(pattern+"-"+f.name))
if a.with_cli:
    # Only the two pinned binaries. No tests, user files or alternate device readers.
    dest = app/"reader"
    dest.mkdir()
    for name, digest in pins.items():
        shutil.copy2(reader/name,dest/name)
        if sha(dest/name)!=digest:
            raise SystemExit("Reader pin mismatch")
print(app)
