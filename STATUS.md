# RingBar: overnight polish status (14–15 Nov 2026)

**Status: nearly final (03:00 AEST).** Three Sol 6.1 reviews tonight, each "ship with fixes" or a bug list; every finding is fixed or documented as a design trade-off. A last narrow Sol pass on `36b49d6` is running and will be recorded below.

## Outcome

RingBar builds, passes its tests and runs on the new M5 Max. A real run here found eight rough edges:
- a config written by the other RingBar build lost all its rings;
- the monochrome toggle wrote to a broken file;
- PathGuard left the config path and `codexBinary` open and was case-sensitive;
- one malformed usage-guard lane blanked the others;
- over-pace text wrapped mid-phrase;
- a vanished config was replaced by the defaults;
- T3's binding cutoff could be bypassed from a cache;
- a long last log line hid a personal T3 log.

All eight are fixed, with tests. The suite grew from 185 to 255 tests, and the README is rewritten around new screenshots. Everything is in local commits on `main`; nothing was pushed.

## What changed

| Commit | Change |
|---|---|
| `5ef1520` | **PathGuard:** client folders (`.claude-asf*`, `.codex-client*`) are matched in any letter case. `touchesClientAccount` guards `--config`/`RINGBAR_CONFIG` and `bankedResets.codexBinary`. **Config:** a source this build can't use is a warning and is skipped; load errors give the line and column, the valid choices and the expected type; the monochrome toggle refuses a file with errors |
| `c64da85` | usage-guard lanes decode independently. Clearer T3 binding message. Tests for missing and stale data |
| `4f5e702` | Pace and shade edge-case tests, including drawn-pixel checks |
| `b986257` | Config notices wrap in the menu. Monochrome is disabled on a fallback config. A second copy says which RingBar is running. `build-app.sh --dev`. `--dump` timings in ms/µs |
| `86ccf20` | The run-out projection gets its own dropdown line. Demo rings name the sources they stand in for |
| `3df9aec` | New screenshots: `hero-*`, `legend-*`, `pace-states-*`, and a realistic `dropdown-*` |
| `a663cef` | Process tests are timed with `SuspendingClock` (this Mac idle-sleeps after a minute) |
| `7984dac` | README rewrite; DESIGN revision 5 |
| `febff80` | Warnings for misspelt or unknown config keys |
| `f503622` | Fixes for Sol's bug hunt: a vanished config keeps the last good one; T3's cutoff applies to cached readings; the T3 probe looks past a long last line |
| `ce58daf` | [docs/reviews/08-overnight-bug-hunt.md](docs/reviews/08-overnight-bug-hunt.md) with dispositions |
| `d5699b8` | Boundary table for the banked-reset spending checks |
| `469cf01` | Fixes for Sol's review of the diff: blank lines and footers no longer rule a T3 log out; `touchesClientAccount` also checks the written spelling (`.codex-client/../x`) |
| `36b49d6` | Fixes for Sol's re-check: only another instance's envelope field counts as evidence; typed config paths keep their spelling (`PathGuard.userFileURL`); a relative `codexBinary` is never launched; docs give the real limits |

## Found in the real run on this Mac

| Found | Fix |
|---|---|
| `~/Library/Application Support/RingBar/config.json` was written by the other RingBar build (`~/Developer/personal/tools/ringbar`). It names sources this build doesn't have (`app-server`, `copilot-api`, `grok-billing`), so this build discarded the whole file and showed the 2-ring default | Those sources are skipped with a warning; the 4-subscription ring loads (`5ef1520`) |
| Monochrome Icon patched an invalid config file with no visible effect | The toggle refuses (`.invalid`) and the menu item is disabled on a fallback config |
| Three config error lines about 95 characters long made the menu very wide | Wrapped notice rows, 320 pt wide |
| "Over pace (+11 pts ahead) · runs out ~Sat 13:01 (1d\n12h early)" | The projection gets its own line |
| `RingBar --dump` printed `0.002040584 seconds` | Prints `2.0 ms` / `118 µs` |
| The other RingBar is running with the same bundle id, so this build quit silently at launch | It now says which copy is running; `build-app.sh --dev` builds `me.jkdev.RingBar.dev` to run beside it |
| The Mac idle-slept mid-test: "durations" of 483 s and 909 s failed a 6 s bound | `SuspendingClock` in the tests; `caffeinate` held the Mac awake for the rest of the night |

Live checks, using the dev build and a copy of the real config:
- `--dump` reads Codex from rollouts: 24–25 % used, resets Wed 18 Nov 00:56.
- `--exercise-menu` built the real 17-item menu.
- `layout: separate` gave two status items.
- `--banked-check` (read-only, through Codex 0.167.0) saw 2 banked credits and left no process behind.
- The app held a 14 MB footprint and used 0.10 s of CPU in 59 minutes, including start-up. An icon render takes about 0.1 ms; a refresh takes 2–3 ms.

## Build, run, test

```sh
cd ~/Developer/personal/pocs/duo-ringbar
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # required here: xcode-select points at the CLT, which can't build MacReactions' SwiftUI macros
swift test                                     # 255 tests, about 5 s
./scripts/build-app.sh                         # build/RingBar.app (bundle id me.jkdev.RingBar)
./scripts/build-app.sh --dev                   # build/RingBar-dev.app (me.jkdev.RingBar.dev), runs beside another RingBar
build/RingBar-dev.app/Contents/MacOS/RingBar --dump --config <file>    # what the dropdown would show, no UI
build/RingBar-dev.app/Contents/MacOS/RingBar --demo                    # demo rings, reads nothing
swift run RingBarSnapshots screenshots         # re-render screenshots/
```

## Reviews

| Review | Result |
|---|---|
| [08: Sol 6.1 bug hunt](docs/reviews/08-overnight-bug-hunt.md) of the whole codebase at `80d01a8` | 4 findings (3 medium, 1 low). All fixed, each with a regression test that fails without its fix |
| [09: Sol 6.1 review of tonight's diff](docs/reviews/09-overnight-diff.md) `80d01a8..ce58daf` | "Ship with fixes": 2 medium (a blank footer still hid a personal T3 log; a written `..` spelling slipped past the client-folder guard), 1 low (STATUS stale). All fixed, with tests that fail without the fixes |
| [10: Sol 6.1 re-check](docs/reviews/10-recheck-review-fixes.md) of `ce58daf..469cf01` | "Ship with fixes": 2 medium (conversation text counted as evidence; a relative `--config` lost its spelling), 1 low (docs). Fixed in `36b49d6`; a genuine other-instance tail is kept as a documented trade-off |
| [11: Sol 6.1 final pass](docs/reviews/11-final-pass.md) on `72c2d7b..40123ad` | "Ship with fixes": a footer with the exact field text still counted as evidence (medium); the banked-file location was documented wrongly (low). Fixed: evidence must parse as a real T3 envelope with a top-level foreign session |

## Still open: decisions for JK

1. **Claude is grey on this Mac.** `~/.claude/usage-guard/state.json` doesn't exist here, because the `ai_usage.py` usage-guard hooks haven't run on the new Mac. The opt-in `t3-logs` source also refuses, because T3's settings don't list the `claudeAgent` instance (T3 uses its built-in one), so RingBar can't verify the account. Twenty T3 logs here do hold personal Claude rate-limit events. Options:
   - install the hooks;
   - add an explicit `claudeAgent` instance with `"homePath": ""` to T3's settings;
   - decide that an implicit instance counts as `~/.claude`. That would loosen a provenance rule, so I didn't.
2. **Two RingBars.** `~/Developer/personal/tools/ringbar` is running, and its config uses network sources this POC deliberately doesn't build. Decide which project is the one to keep.
3. **Open menu relayout.** If a refresh changes a row's height while the menu is open, it doesn't relayout until it reopens. This is now more likely, since a row going over pace gains a line. It wasn't verified live: the screen was locked.
4. **Claude orange vs. over-pace orange.** Claude's brand colour is close to the orange pace shade, so Claude's wedge is the least distinct when it's over pace. Codex green contrasts well.
5. **Earlier questions** in [DONE.md](DONE.md) still stand: the pace thresholds, the grace, the gap size and the T3 default.

## Notes

- **No secrets were read**, and no Keychain item or credential file was opened. No client or ASF path was read.
- **T3 logs:** the only access was to count files containing the personal instance marker.
- **`~/Library/Application Support/RingBar/config.json`** was read and copied to a scratch folder for testing, never written. JK's running RingBar was not touched.
- **Dev builds:** all runs used `--config` with scratch files. The dev app was started and quit three times; it isn't running now.
- **`caffeinate -i -s -t 26100`** holds the Mac awake until about 09:45 and then exits on its own. No power setting was changed.
- **`OVERNIGHT-BRIEF.md`** is left untracked on purpose: it names a private person.
- **To continue on Sol 6.1 (`codex`):** start from this file and `git log 80d01a8..HEAD`. Run `swift test` first. Remaining items are the decisions above.
