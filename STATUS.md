# RingBar: overnight polish status (14–15 Nov 2026)

**Outcome.** RingBar now builds, tests and runs cleanly on the new M5 Max. Everything a real run here turned up is fixed with tests, along with the findings of ten Sol 6.1 reviews; one finding is kept as a documented limit (Codex sessions resumed from more than about two months of day folders back). The suite grew from 185 to 272 tests, and the README is rewritten around new screenshots. All work is in local commits on `main`; nothing was pushed, published or installed.

## What changed

**Found in a real build and run on this Mac**

| Found | Fix |
|---|---|
| `~/Library/Application Support/RingBar/config.json` was written by the other RingBar build (`~/Developer/personal/tools/ringbar`). It names sources this build doesn't have (`app-server`, `copilot-api`, `grok-billing`), so this build discarded the whole file and fell back to the 2-ring default | An unavailable source is a warning and is skipped; the 4-subscription ring loads |
| A plain `./scripts/build-app.sh` failed: `xcode-select` points at the Command Line Tools, which lack the SwiftUI macro plugin the MacReactions dependency needs | The script uses `/Applications/Xcode.app` in that case. The README no longer claims the CLT can build it |
| The other RingBar runs with the same bundle id, so this build quit silently at launch | A second copy now says which RingBar is running; `build-app.sh --dev` builds `me.jkdev.RingBar.dev` to run beside it |
| Monochrome Icon patched a config file with errors, with no visible effect | The toggle refuses (`.invalid`, `.missing`), and the item is disabled on a fallback config |
| Three config error lines, about 95 characters each, made the menu very wide | Wrapped notice rows, 320 pt wide |
| "Over pace (+11 pts ahead) · runs out ~Sat 13:01 (1d\n12h early)" | The projection gets its own line |
| `--dump` printed `0.002040584 seconds` | Prints `2.0 ms` / `118 µs` |
| Opt-in `t3-logs`: "T3 has no provider instance claudeAgent", although T3 has one (implicit) | The message now says T3's settings don't list it, so its account can't be checked. The rule itself is unchanged; see open decision 1 |
| The Mac idle-slept mid-test, giving wall-clock "durations" of 483 s and 909 s against a 6 s bound | Timing tests use `SuspendingClock`; `caffeinate` held the Mac awake overnight |

**Hardening and edge cases**
- **PathGuard:**
  - client folders (`.claude-asf*`, `.codex-client*`) are matched in any letter case;
  - `touchesClientAccount` checks a path as written, standardized, and with its existing part resolved;
  - it guards `--config` / `RINGBAR_CONFIG` (typed paths keep their spelling) and `bankedResets.codexBinary`;
  - a relative `codexBinary` is never launched.
- **Config IO:**
  - errors give the line and column, list the valid choices and name the expected type;
  - unknown or misspelt keys are warnings;
  - a file that vanishes after a good load keeps the last good config instead of being replaced by the defaults.
- **Usage data:** usage-guard lanes decode independently.
- **T3 logs:**
  - when T3's settings change, the binding cutoff also applies to cached readings;
  - the T3 probe looks past a long last line, and only a real event line of another instance can rule a log out.
- **Tests added for:**
  - missing and stale data;
  - pace and shade edges, including drawn-pixel checks;
  - config IO;
  - PathGuard;
  - exact banked-reset spending boundaries.
- **Mutation checks:** every new guard was broken on purpose, and its test failed.
- **Dropdown and demo:** demo rings name the sources they stand in for. The README images come from a coherent demo week and are byte-identical to a fresh render.

**Commits** (`git log --oneline 80d01a8..HEAD`):
- `5ef1520`, `c64da85`, `4f5e702`, `b986257`: hardening, usage data, pace tests, app polish.
- `86ccf20`, `3df9aec`, `7984dac`, `febff80`: dropdown, screenshots, README/DESIGN, config keys.
- `a663cef`, `d5699b8`: sleep-proof timing tests, banked boundaries.
- `f503622`, `469cf01`, `36b49d6`, `964f8ee`, `1045315`: fixes from Sol's reviews.
- `372702f`: the build script picks Xcode.
- `d89624d`: third bug hunt.
  - A strict command line (bad forms exit 2), and `--banked-check` refuses a broken config and exits non-zero on failure.
  - Notifications show while RingBar is in front.
  - Used up is always red, and unlimited plans show no percentages.
  - The dropdown honours colour alpha, and the README matches the code.
- `bc69dd3`, `be8d31e`, `414ff73`, `92dbb52`: fixes and tests from the second bug hunt and its re-checks. Injected readings and superseded polls reschedule the loop; Codex sessions in older day folders (up to about two months) are found; the dropdown follows time zone changes; reload races are covered.
- The rest: review records and this file.

## Build, run, test

```sh
cd ~/Developer/personal/pocs/duo-ringbar
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # required for swift test/run here (xcode-select → CLT)
swift test                                     # 272 tests, about 5 s
./scripts/build-app.sh                         # build/RingBar.app (me.jkdev.RingBar); picks Xcode by itself
./scripts/build-app.sh --dev                   # build/RingBar-dev.app (me.jkdev.RingBar.dev), runs beside another RingBar
build/RingBar-dev.app/Contents/MacOS/RingBar --dump --config <file>    # what the dropdown would show, no UI
build/RingBar-dev.app/Contents/MacOS/RingBar --demo                    # demo rings, reads nothing
swift run RingBarSnapshots screenshots         # re-render screenshots/
```

**Live checks** used the dev build and a scratch copy of the real config:
- **`--dump`:** read Codex from its rollouts (24–25 % used, resets Wed 18 Nov 00:56).
- **Menus:** `--exercise-menu` built the real 17-item menu, and `layout: separate` gave two status items.
- **`--banked-check`** (read-only, through Codex 0.167.0 on `~/.codex`) saw 2 banked credits and left no process behind.
- **`--config` paths:** relative ones work, and `.codex-client…/..` spellings are refused.
- **Cost:** the app held a 14 MB footprint and used 0.10 s of CPU in its first 59 minutes, including start-up. An icon render (1×+2×+3×) takes about 0.1 ms and a refresh 2–3 ms.

## Reviews (Sol 6.1 via T3's `codex` instance, personal account)

| Review | Scope | Result |
|---|---|---|
| [08](docs/reviews/08-overnight-bug-hunt.md) | Whole codebase at `80d01a8` | 4 bugs (3 medium). All fixed, with tests that fail without the fixes |
| [09](docs/reviews/09-overnight-diff.md) | Tonight's diff `80d01a8..ce58daf` | "Ship with fixes": 2 medium, 1 low. Fixed |
| [10](docs/reviews/10-recheck-review-fixes.md) | Re-check `ce58daf..469cf01` | "Ship with fixes": 2 medium, 1 low. Fixed; a moved-thread tail is kept as a documented trade-off |
| [11](docs/reviews/11-final-pass.md) | `72c2d7b..40123ad` | "Ship with fixes": 1 medium, 1 low. Fixed |
| [12](docs/reviews/12-last-round.md) | `40123ad..e4cd390` | "Ship with fixes": 1 medium, 1 low. Fixed in `1045315`, **not cross-reviewed**: fifth round on the T3 probe, so it is recorded rather than sent for a sixth |
| [13](docs/reviews/13-second-bug-hunt.md) | Second whole-codebase hunt at `6589dd7` (coordinator, app layer, rollouts, formatting) | 3 bugs (2 medium, 1 low). Fixed in `bc69dd3` with tests; the rollout one is bounded at 62 day folders |
| [14](docs/reviews/14-recheck-hunt-2.md) | Re-check `6589dd7..fc86377` | "Ship with fixes": 2 medium (a poll landing after an injection lost its wake; the folder bound only postpones the miss), 2 low (test timing). Fixed in `414ff73`; the folder bound is documented as a supported-history limit |
| [15](docs/reviews/15-scheduler-restart.md) | `414ff73` (scheduler restart) | "Ship with fixes": the restart rule lacked a progress invariant; the test didn't pin the ordering. Fixed in `92dbb52` with a revision counter and an ordered test |
| [17](docs/reviews/17-third-bug-hunt.md) | Third hunt at `9bf0d85` (UI, command line, README) | 6 bugs (3 medium, 3 low) and 8 README mismatches, all fixed in `d89624d`. The foreground-notification fix isn't verified live (locked screen) |
| [16](docs/reviews/16-revision-invariant.md) | `92dbb52` (revision invariant) | "Ship with fixes", **no product defect**: two test-ordering issues and a wording nit, all fixed. Round 4 on the scheduler; nothing left open |

Not cross-reviewed: `1045315` (the strict T3 event-line shape), plus this file and the review records.

## Still open: decisions for JK

1. **Claude is grey on this Mac.**
   - **Why:** `~/.claude/usage-guard/state.json` doesn't exist here, because your `ai_usage.py` hooks haven't run on the new Mac. The opt-in `t3-logs` also refuses, because T3's settings don't list the `claudeAgent` instance (T3 uses its built-in one), so the account can't be verified. Twenty T3 logs here do contain personal Claude rate-limit events.
   - **Options:**
     - install the hooks;
     - add an explicit `"claudeAgent": {"driver": "claudeAgent", "config": {"homePath": ""}}` to T3's `providerInstances`;
     - accept an implicit instance as `~/.claude`. That loosens a provenance rule, so I didn't.
2. **Two RingBars.** `~/Developer/personal/tools/ringbar` is running and owns the `~/Library` config, which uses network sources this POC deliberately doesn't build. Decide which project to keep.
3. **Open menu relayout.** If a refresh changes a row's height while the menu is open (a row going over pace now gains a line), the menu doesn't relayout until it reopens. It couldn't be tested live: the screen was locked all night.
4. **Moved T3 threads.** A log whose last 64 KB belong to another instance is skipped cheaply. Older personal readings in a thread that moved away are therefore not searched; new personal events are. This is a deliberate trade-off (DESIGN §4.1).
5. **Claude orange vs. over-pace orange.** Claude's brand colour sits close to the orange shade, so its wedge is the least distinct when over pace.
6. **Earlier questions** in [DONE.md](DONE.md) still stand: the pace thresholds, the grace, the gap size and the T3 default.

## Notes

- **No secrets were read**, and no Keychain item or credential file was opened. No client or ASF path was read.
- **T3 logs** were only counted: files containing the personal marker, line shapes and tag tokens, never content.
- **`~/Library/Application Support/RingBar/config.json`** was read and copied to a scratch folder for testing, never written. Your running RingBar was not touched.
- **Dev app runs:** all used scratch `--config` files and were quit afterwards.
- **Codex:** `--banked-check` made one read-only call on the personal account.
- **`caffeinate -i -s`** (no setting changed) kept the Mac awake for the night; it is released when the work ends.
- **`OVERNIGHT-BRIEF.md`** is left untracked on purpose: it names a private person.
- **To continue on Sol 6.1 (`codex`):**
  - start from this file and `git log 80d01a8..HEAD`;
  - run `swift test` with `DEVELOPER_DIR` set;
  - the open items are the decisions above, plus a cross-check of `1045315` if wanted.
