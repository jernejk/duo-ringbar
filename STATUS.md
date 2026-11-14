# RingBar: overnight polish status (14–15 Nov 2026)

**Status: in progress (02:40 AEST).** This file is written early so the work can continue from it; the final version replaces this note.

## Outcome so far

RingBar builds, tests and runs on the new M5 Max. A real run on this Mac turned up five rough edges, and they are fixed:
- the config the other RingBar build left in `~/Library` was rejected outright;
- the monochrome toggle wrote to a broken file;
- PathGuard had gaps around the config path, `codexBinary` and letter case;
- one malformed usage-guard lane blanked the others;
- the over-pace text wrapped mid-phrase.

Tests went from 185 to 236, and the README is rewritten around new screenshots.

## What changed (local commits on `main`)

| Commit | What |
|---|---|
| `5ef1520` | PathGuard: client folders in any letter case; `--config` and `bankedResets.codexBinary` guarded (written and resolved). Unavailable source ids are warnings, not fatal. Load errors are specific (line/column, valid choices, expected types). The monochrome toggle refuses an invalid file |
| `c64da85` | usage-guard lanes decode independently; clearer T3 binding message; missing/stale data tests |
| `4f5e702` | Pace and shade edge-case tests, including drawn-pixel checks |
| `b986257` | Wrapped config notices in the menu; Monochrome disabled on a fallback config; a second copy says which RingBar is running; `build-app.sh --dev`; readable `--dump` timings |
| `86ccf20` | Run-out projection on its own dropdown line; demo rings name real sources |
| `3df9aec` | New screenshots: hero, legend, pace states, realistic dropdown |
| `a663cef` | Process tests timed with `SuspendingClock` (this Mac idle-sleeps after a minute) |
| `7984dac` | README rewrite; DESIGN revision 5 |
| `febff80` | Warnings for misspelt or unknown config keys |

## Build, run, test

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # optional; the CLT toolchain also works
swift test                                   # 236 tests
./scripts/build-app.sh                       # build/RingBar.app
./scripts/build-app.sh --dev                 # build/RingBar-dev.app, runs beside another RingBar
build/RingBar.app/Contents/MacOS/RingBar --dump --config <file>
swift run RingBarSnapshots screenshots       # re-render screenshots/
```

## Still open (to be completed)

- Sol 6.1 bug hunt of the whole codebase is running; its findings and dispositions go here.
- A Sol 6.1 review of tonight's diff is still to run.
