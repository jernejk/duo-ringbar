"""Native Windows x64 CLI build using the local Blood and LLVM-MinGW tools."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import time
import zipfile

here = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--blood", type=Path, required=True, help="Blood 0.0.26 root with bin and share")
parser.add_argument("--llvm", type=Path, required=True, help="LLVM-MinGW UCRT root with bin")
parser.add_argument("--out", type=Path, default=here.parent/"build/portable/windows-x64")
parser.add_argument("--package", type=Path, help="new .zip path, also runs synthetic tests")
args = parser.parse_args()
blood_root, llvm, out = [p.resolve() for p in (args.blood, args.llvm, args.out)]
blood = blood_root/"bin/blood.exe"
tools = llvm/"bin"
tmp = out/"obj"
tmp.mkdir(parents=True, exist_ok=True)
env = os.environ.copy()
for key in ("TEMP", "TMP", "HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CACHE_HOME", "BLOOD_HOME"):
    env[key] = str(tmp)
env.pop("RINGBAR_SOURCE",None)
env.update(BLOOD_CPU="x86-64", BLOOD_JOBS="1", RB_CLANG=str(tools/"clang.exe"), BLOOD_CC=str(tmp/"clang.exe"),
           PATH=str(tools)+os.pathsep+env["PATH"])


def run(*command, cwd=tmp):
    subprocess.run(command, env=env, cwd=cwd, check=True)


started = time.perf_counter()
version = subprocess.check_output([blood, "--version"], env=env, cwd=tmp, text=True)
if not version.startswith("blood 0.0.26 "):
    raise SystemExit("Expected Blood 0.0.26")
print(version.strip(), flush=True)
cxx = tools/"clang++.exe"
run(cxx, "-std=c++20", "-static", "-municode", "-O2", here/"clang_bridge.cpp",
    "-o", tmp/"clang.exe")
run(blood, "build", "ringcore", "--target", "windows-x64", "--emit", "cdylib", "--emit-header",
    tmp/"ringcore.h", "-o", out/"ringcore.dll", cwd=here/"core")
print(f"Core and bridge {time.perf_counter()-started:.2f}s", flush=True)
header = (here/"cli/sqlite.hpp").read_text()
symbols = re.findall(r"\b(sqlite3_\w+)\(", header)
(tmp/"sqlite.def").write_text("LIBRARY winsqlite3.dll\nEXPORTS\n" + "\n".join(symbols) + "\n")
run(tools/"llvm-dlltool.exe", "-m", "i386:x86-64", "-d", "sqlite.def", "-l", "sqlite.a")
run(cxx, "-std=c++17", "-Os", "-DNDEBUG", "-DRINGBAR_WINSQLITE", "-Wall", "-Wextra", "-Werror",
    "-municode", "-static", "-Wl,--no-insert-timestamp", "-s", "-I", tmp, *sorted((here/"cli").glob("*.cpp")),
    out/"ringcore.dll", tmp/"sqlite.a", "-o", out/"ringbar.exe")
print(f"Full Release build {time.perf_counter()-started:.2f}s", flush=True)

if args.package:
    import sys
    env["BLOOD_NO_VERDICT_CACHE"] = "1"
    run(blood, "check", cwd=here/"core")
    run(blood, "lint", cwd=here/"core")
    run(blood, "test", "--offline", "--engine", "vm", cwd=here/"core")
    tests = ["tests/verify.py", "tests/aggregates.py", "tests/providers.py"]
    for script in tests:
        run(sys.executable, "-I", here/script, out/"ringbar.exe")
    files = {name: out/name for name in ("ringbar.exe", "ringcore.dll")}
    files["README.md"] = here/"AGGREGATES.md"
    files.update({name: here/name for name in ["aggregates-v1.schema.json", "limits-v1.schema.json", "PROVIDERS.md",
                                              "tests/live_counts.py", *tests]})
    files.update({"notices/"+name: blood_root/name for name in
                  ("LICENSE", "THIRD-PARTY-NOTICES.md", "UNICODE-LICENSE.txt")})
    files["notices/LLVM.txt"] = llvm/"LICENSE.TXT"
    with zipfile.ZipFile(args.package, "x", zipfile.ZIP_DEFLATED) as archive:
        hashes = []
        for name, path in files.items():
            data = path.read_bytes()
            archive.writestr(name, data)
            hashes.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
        archive.writestr("SHA256SUMS", "".join(hashes))
        print("Extracted bytes", sum(f.file_size for f in archive.infolist()))
    print("Archive bytes", args.package.stat().st_size)
    print("SHA256", hashlib.sha256(args.package.read_bytes()).hexdigest())
