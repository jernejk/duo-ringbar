#!/bin/sh
# The core and final link can run in separate environments. In particular
# macos-arm64 needs only the generated .a and .h on the Mac with Xcode.
set -eu
cd "$(dirname "$0")/.."
target=${1:?choose macos-arm64, linux-arm64, linux-x64, or windows-x64}
phase=${2:-all}
out="$PWD/build/portable/$target"
case "$target" in
    macos-arm64|linux-arm64) export BLOOD_CPU=generic ;;
    linux-x64|windows-x64) export BLOOD_CPU=x86-64 ;;
    *) echo "Unsupported target" >&2; exit 2 ;;
esac
case "$phase" in all|core|link) ;; *) echo "Use core, link or all" >&2; exit 2 ;; esac
mkdir -p "$out"
if [ "$phase" != link ]; then
    blood --version | grep -F 'blood 0.0.26 ' >/dev/null
    (
        cd Portable/core
        if [ "$target" = windows-x64 ]; then
            BLOOD_CC="$PWD/../cross-win/clang" blood build ringcore --target "$target" \
                --emit cdylib --emit-header "$out/ringcore.h" -o "$out/ringcore.dll"
        else
            blood build ringcore --target "$target" --emit staticlib \
                --emit-header "$out/ringcore.h" -o "$out/ringcore.a"
        fi
    )
fi
if [ "$phase" = core ]; then exit 0; fi
set -- -std=c++17 -Os -Wall -Wextra -Werror -I"$out" Portable/cli/*.cpp
case "$target" in
    macos-arm64)
        xcrun clang++ -arch arm64 -mmacosx-version-min=15.0 "$@" "$out/ringcore.a" -lsqlite3 -o "$out/ringbar"
        ;;
    linux-*)
        "${CXX:-clang++}" "$@" "$out/ringcore.a" "${SQLITE_LIB:--lsqlite3}" -lpthread -ldl -o "$out/ringbar"
        ;;
    windows-x64)
        : "${SQLITE_SRC:?set SQLITE_SRC to a verified SQLite amalgamation directory}"
        x86_64-w64-mingw32-gcc -Os -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_THREADSAFE=1 \
            -c "$SQLITE_SRC/sqlite3.c" -o "$out/sqlite3.o"
        x86_64-w64-mingw32-g++ "$@" -I"$SQLITE_SRC" -municode -static -s \
            "$out/ringcore.lib" "$out/sqlite3.o" -o "$out/ringbar.exe"
        ;;
esac
