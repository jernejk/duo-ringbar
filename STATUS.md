# RingBar: overnight polish status (14–15 Nov 2026)

**Outcome.** RingBar now builds, tests and runs cleanly on the new M5 Max. The night fixed everything a real run here turned up, plus every finding from eleven Sol 6.1 reviews, three of them whole-codebase bug hunts. One finding is kept as a documented limit: Codex sessions resumed from more than about two months of day folders back aren't read.

The suite grew from 185 to 273 tests, and every new guard was broken on purpose to prove its test catches it. The README is rewritten around new screenshots. All work is in 38 local commits on `main` (`80d01a8..HEAD`); nothing was pushed, published or installed.

I stopped at about 03:50 rather than 09:30. Every item in the definition of done was met, the last review rounds were finding only narrow points, and each round spends your personal Codex allowance.

## What changed

**Found in a real build and run on this Mac**

| Found | Fix |
|---|---|
| `~/Library/Application Support/RingBar/config.json` was written by the other RingBar build (`~/Developer/personal/tools/ringbar`). It names sources this build doesn't have (`app-server`, `copilot-api`, `grok-billing`), so this build threw the whole file away and showed the 2-ring default | An unavailable source is a warning and is skipped; the 4-subscription ring loads |
| A plain `./scripts/build-app.sh` failed: `xcode-select` points at the Command Line Tools, which lack the SwiftUI macro plugin the MacReactions dependency needs | The script uses `/Applications/Xcode.app` in that case |
| The other RingBar runs with the same bundle id, so this build quit silently at launch | A second copy says which RingBar is running; `build-app.sh --dev` builds `me.jkdev.RingBar.dev` to run beside it |
| Monochrome Icon patched a config file with errors, with no visible effect | The toggle refuses, and the item is disabled on a fallback config |
| Three config error lines, about 95 characters each, made the menu very wide | Wrapped notice rows, 320 pt wide |
| "Over pace (+11 pts ahead) · runs out ~Sat 13:01 (1d\n12h early)" | The projection gets its own line |
| `--dump` printed `0.002040584 seconds` | `2.0 ms` / `118 µs` |
| Opt-in `t3-logs` said "T3 has no provider instance claudeAgent", although T3 has one (implicit) | It now says T3's settings don't list it, so its account can't be checked. The rule is unchanged; see open decision 1 |
| The Mac idle-slept mid-test, giving wall-clock "durations" of 483 s and 909 s against a 6 s bound | Timing tests use `SuspendingClock` and wait on events, not sleeps |

**Hardening, from the real run and the reviews**

- **Paths:**
  - Client folders (`.claude-asf*`, `.codex-client*`) are matched in any letter case.
  - Paths are checked as written, standardized and resolved.
  - That covers `--config`/`RINGBAR_CONFIG` (typed paths keep their spelling) and `bankedResets.codexBinary`. A relative or client-folder binary is never launched.
- **Config:**
  - Errors give the line and column, list the valid choices and name the expected type.
  - Unknown or misspelt keys are warnings.
  - A file that vanishes after a good load keeps the last good config.
- **Usage data:**
  - usage-guard lanes decode independently;
  - Codex rollouts are found in the 62 newest day folders, not 8;
  - the dropdown follows time zone changes.
- **T3 logs:**
  - A moved binding cutoff also applies to cached readings.
  - The discovery probe looks past long lines, and only a genuine `[ISO8601] TAG: {json}` event line of another instance can rule a log out.
- **Scheduler:**
  - Injected readings, and polls that land in a replaced loop, get their freshness and reset wakes.
  - Restarts follow a revision counter of accepted readings, so loops can't ping-pong.
  - Reload races and shared refreshes are tested.
- **Command line:**
  - Strict: a missing value, an unknown option or conflicting modes exit 2.
  - `--banked-check` contacts only accounts named by a config that actually loaded, and exits non-zero on failure.
- **Display:**
  - used up is always red;
  - unlimited plans show "Unlimited", not percentages;
  - the dropdown honours colour alpha;
  - notifications show while RingBar is the active app.
- **Tests added for:**
  - missing and stale data;
  - pace and shade edges, with drawn-pixel checks;
  - config IO;
  - PathGuard;
  - exact banked-reset spending boundaries;
  - the running scheduler;
  - the command line.

**Commits** (`git log --oneline 80d01a8..HEAD`):
- `5ef1520`, `c64da85`, `4f5e702`, `b986257`: the real-run fixes, usage data, pace tests, app polish.
- `86ccf20`, `3df9aec`, `7984dac`, `febff80`: dropdown, screenshots, README/DESIGN, config keys.
- `a663cef`, `d5699b8`, `372702f`: sleep-proof timing tests, banked boundaries, the build script picking Xcode.
- `f503622`, `469cf01`, `36b49d6`, `964f8ee`, `1045315`: fixes from the first bug hunt and its reviews.
- `bc69dd3`, `be8d31e`, `414ff73`, `92dbb52`, `9ab790f`: second bug hunt.
- `d89624d`, `e26ca4a`: third bug hunt.
- The rest: review records (`docs/reviews/08`–`18`) and this file.

## Build, run, test

```sh
cd ~/Developer/personal/pocs/duo-ringbar
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # needed for swift test/run here (xcode-select → CLT)
swift test                                     # 273 tests, about 5 s
./scripts/build-app.sh                         # build/RingBar.app (me.jkdev.RingBar); picks Xcode by itself
./scripts/build-app.sh --dev                   # build/RingBar-dev.app (me.jkdev.RingBar.dev), runs beside another RingBar
build/RingBar-dev.app/Contents/MacOS/RingBar --dump --config <file>    # the dropdown's rows as text, no UI
build/RingBar-dev.app/Contents/MacOS/RingBar --demo                    # demo rings, reads nothing
swift run RingBarSnapshots screenshots         # re-render screenshots/ (byte-identical at HEAD)
```

Both bundles in `build/` were built from HEAD and are ad-hoc signed. `build/RingBar.app` shares its bundle id with your running `tools/ringbar` build, so to try this one alongside it, use `RingBar-dev.app` with its own `--config`.

**Live checks** used the dev build and a scratch copy of the real config:
- **`--dump`:** read Codex from its rollouts (24–26 % used over the night, resets Wed 18 Nov 00:56).
- **Menus:** `--exercise-menu` built the real 17-item menu, and `layout: separate` gave two status items.
- **`--banked-check`:** made one read-only call through Codex 0.167.0 on `~/.codex` and saw 2 banked credits. It left no process behind.
- **Bad command lines** exit 2. A missing or broken `--config` stops `--banked-check` with exit 1, before Codex is contacted.
- **Cost:** the app held a 14 MB footprint and used 0.10 s of CPU in its first 59 minutes, including start-up. An icon render (1×+2×+3×) takes about 0.1 ms and a refresh 2–4 ms.

## Reviews (Sol 6.1 via T3's `codex` instance, personal account)

| Review | Scope | Result |
|---|---|---|
| [08](docs/reviews/08-overnight-bug-hunt.md) | Bug hunt, whole codebase at `80d01a8` | 4 bugs (3 medium). Fixed, with tests |
| [09](docs/reviews/09-overnight-diff.md) | Tonight's diff `80d01a8..ce58daf` | "Ship with fixes": 2 medium, 1 low. Fixed |
| [10](docs/reviews/10-recheck-review-fixes.md) | Re-check `ce58daf..469cf01` | "Ship with fixes": 2 medium, 1 low. Fixed; the moved-thread tail is a documented trade-off |
| [11](docs/reviews/11-final-pass.md) | `72c2d7b..40123ad` | "Ship with fixes": 1 medium, 1 low. Fixed |
| [12](docs/reviews/12-last-round.md) | `40123ad..e4cd390` | "Ship with fixes": 1 medium, 1 low. Fixed in `1045315`. Fifth round on the T3 probe, so not reviewed again |
| [13](docs/reviews/13-second-bug-hunt.md) | Second bug hunt at `6589dd7` | 3 bugs (2 medium, 1 low). Fixed; the rollout one bounded at 62 day folders |
| [14](docs/reviews/14-recheck-hunt-2.md) | Re-check `6589dd7..fc86377` | "Ship with fixes": 2 medium, 2 low. Fixed in `414ff73`; the folder bound is a documented limit |
| [15](docs/reviews/15-scheduler-restart.md) | `414ff73` | "Ship with fixes": no progress invariant; test ordering. Fixed in `92dbb52` |
| [16](docs/reviews/16-revision-invariant.md) | `92dbb52` | "Ship with fixes", **no product defect**: test ordering and wording. Fixed in `9ab790f` |
| [17](docs/reviews/17-third-bug-hunt.md) | Third bug hunt at `9bf0d85` (UI, command line, README) | 6 bugs (3 medium) and 8 README mismatches. Fixed in `d89624d` |
| [18](docs/reviews/18-recheck-hunt-3.md) | Re-check `d89624d` | "Ship with fixes": a missing `--config` still reached the default account (medium); a filename note (low). Fixed in `e26ca4a` |

**Not cross-reviewed:**
- `1045315`, the strict T3 event-line shape (it came after the fifth round on that item);
- `9ab790f`, test ordering only;
- `e26ca4a`, the `--banked-check` fallback refusal;
- this file and the review records.

Each of the three code changes has a test that fails without it.

## Still open: decisions for JK

1. **Claude is grey on this Mac.**
   - **Why:** `~/.claude/usage-guard/state.json` doesn't exist here, because your `ai_usage.py` hooks haven't run on the new Mac. The opt-in `t3-logs` also refuses, because T3's settings don't list the `claudeAgent` instance (T3 uses its built-in one), so the account can't be verified. Twenty T3 logs here do contain personal Claude rate-limit events.
   - **Options:**
     - install the hooks;
     - add an explicit `"claudeAgent": {"driver": "claudeAgent", "config": {"homePath": ""}}` to T3's `providerInstances`;
     - accept an implicit instance as `~/.claude`. That loosens a provenance rule, so I didn't.
2. **Two RingBars.** `~/Developer/personal/tools/ringbar` is running and owns the `~/Library` config, which uses network sources this POC deliberately doesn't build. Decide which project to keep.
3. **Open menu relayout.** If a refresh changes a row's height while the menu is open (a row going over pace gains a line), the menu doesn't relayout until it reopens. It's untested live: the screen was locked all night. The foreground-notification fix is also unverified live for the same reason.
4. **Known limits (documented trade-offs):**
   - A T3 log whose last 64 KB belong to another instance (a thread that moved away) is skipped. New personal events in it are still read.
   - A Codex session resumed from more than 62 day folders back isn't read. Codex usage is account-wide, so any newer session still reports it.
5. **Claude orange vs. over-pace orange.** Claude's brand colour sits close to the orange shade, so its wedge is the least distinct when over pace.
6. **Earlier questions** in [DONE.md](DONE.md) still stand: the pace thresholds, the grace, the gap size and the T3 default.

## Notes

- **No secrets were read**, and no Keychain item or credential file was opened. No client or ASF path was read.
- **T3 logs** were only counted: files containing the personal marker, line shapes and tag tokens, never content.
- **`~/Library/Application Support/RingBar/config.json`** was read and copied to a scratch folder for testing, never written. Your running RingBar was not touched.
- **Dev app runs** used scratch `--config` files and were all quit afterwards.
- **Review worktrees:** the 11 that T3 made for the Sol reviews (`~/.t3/worktrees/duo-ringbar/*`) were removed with `lane end`, along with their merged `t3/*` branches. Older lanes on this Mac (two stopped cells, stale refs) were left alone.
- **Codex usage:** the eleven Sol reviews and the one `--banked-check` ran on your personal Codex account. The weekly reading went from 20 % to 26 % over the night, under pace.
- **`caffeinate -i -s`** kept the Mac from idle-sleeping during the work (it sleeps after one minute idle). No power setting was changed, and the hold was released at the end.
- **`OVERNIGHT-BRIEF.md`** is left untracked on purpose: it names a private person.
- **To continue on Sol 6.1 (`codex`):**
  - start from this file and `git log 80d01a8..HEAD`;
  - run `swift test` with `DEVELOPER_DIR` set;
  - the open items are the decisions above, plus cross-checks of `1045315` and `e26ca4a` if wanted.
