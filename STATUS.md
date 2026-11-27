# RingBar: attention rings, Antigravity, usage dashboard (overnight 24 Nov 2026, finished 27 Nov)

**Outcome.** RingBar now ranks subscriptions by how much attention they need, and the icon shows the four that matter most. Codex's 76 % left with a day to go gets a green "Room to burn" nudge. It reads Antigravity, and it records usage, tokens and API-equivalent money into a local history behind a new dashboard (Personal / Work / Unified). The icon was redrawn for contrast, and a dev build of it is running in your menu bar on real data.

Status:
- everything is on branch `attention-dashboard`, 58 local commits on top of `main`, which is untouched;
- **399 tests pass**;
- nothing was pushed, installed or switched;
- your running RingBar and its config are untouched.

## Three days later (27 Nov)

The overnight work finished at about 02:10 on 24 Nov, but this session then paused until Friday 27 Nov, 18:00. Sol's last cross-check was cut off, so this report wasn't sent. The dev ring kept running the whole time, and the three days of real use are the best evidence:

- **It recorded 2,793 live samples over 3 days and 16 hours** at a five-minute cadence. There are gaps where the Mac slept once the 12-hour keep-awake hold expired. It used 67 s of CPU in total.
- **The burn nudge did its job.** Codex was at 24 % with a day left when you asked; its week ended at **94 %** on 25 Nov. SuperGrok's week ended at **55 %**. Both are visible in "How each window ended".
- **Memory.** The footprint is 33 MB now, with a 216 MB peak at some point. A cold token scan of today's 1.38 GB of logs peaks at only 12 MB (4.2 s), so the peak came from elsewhere. Drawing the dashboard offscreen peaks around 300 MB, which fits the dashboard window having been opened; the app returns to its steady size when the window closes.
- **Found and fixed (`a348df0`): agy 1.5.18 changed its reply.**
  - An unused group's reset now comes back as `1970-01-01`, and the Argon group is gone.
  - That 1970 "week" was taken as the headline and then rejected, so Antigravity showed grey since about the 25th.
  - A week with nothing used and no future reset now counts as not started.

Today the icon shows Claude, Codex, Copilot and SuperGrok:

| | Used | Status | Icon? |
|---|---|---|---|
| Claude Max 20x | 51 % | **Room to burn**, needs 2.1× pace (1d 15h left; ~33 % would go unused) | yes |
| Copilot Max | 99 % | Over pace, runs out about Sat 01:19 | yes |
| Codex $100 | 4 % | Room to burn, needs 1.5× pace (new week, 4d 6h left) | yes |
| SuperGrok Plus | 9 % | Under pace | yes |
| Antigravity | 0 % | Week starts on first use | Menu only |

**The last 7 days:** 1.62 B tokens and $531 of API-equivalent value, against $69 of plan cost for the same period (7.7×). Claude Opus 5.5 accounts for $479 of it.

## See it first

| What | Where |
|---|---|
| UI v1 (Astra 6.2) vs UI v2 (Opus 5.5), side by side | [compare-menu-bar](screenshots/compare/compare-menu-bar.png) · [compare-icon-zoom](screenshots/compare/compare-icon-zoom.png) · [compare-dropdown-dark](screenshots/compare/compare-dropdown-dark.png) · [compare-dashboard-dark](screenshots/compare/compare-dashboard-dark.png) |
| v2, the default on the branch | `screenshots/opus/` (icon sheet, menu bar, dropdown and dashboard, light and dark) |
| v1, kept on branch `ui-v1-astra` | `screenshots/astra/` |
| **Your real data**, rendered on 27 Nov by `RingBarSnapshots --live` | `~/Developer/tmp/ringbar-live/shots/` (not committed: it holds your real usage numbers) |
| **The live app** | The second ring in your menu bar is `RingBar-dev`, running this branch with your five subscriptions and recording history. Click it; ⌘D opens the dashboard |

## What you asked for → what's there

| You asked | Done |
|---|---|
| Support Antigravity | `agy` source: `agy -p /usage --output-format json`, read-only. It shows the weekly quota of the most-used model group, with the other groups and the 5-hour window as detail lines (see Antigravity below) |
| Only four rings (segments) fit; there are now five | A ring holds up to 12 subscriptions. The icon draws `icon.maxSegments` (default 4): pinned first (`"pinned": true`), then the highest attention, in config order so colours keep their places. Near-ties don't flap; the stickiness only holds while the same subscriptions have readings. The dropdown lists all of them, sorted by attention, and marks the hidden ones "Menu only" |
| Rank by attention, not usage; burning fast **or** too much buffer | Score tiers: used up › over pace or room to burn (by strength) › calm (by distance from even pace) › no window › no reading. On pace ranks lowest among known readings |
| Green, not red, for lots left and little time | New status **Room to burn**. It starts when using the rest by the reset needs ≥ 1.5× the even rate (full strength at 3×) and you're more than 3 points behind. Lime mark on the icon, green line in the menu: "Room to burn · 5× pace to use it all" / "At this rate ~70% goes unused" |
| A dashboard like T3's: history, tokens and money burnt | Open Dashboard… (⌘D). Its sections are listed under Dashboard below. I couldn't open T3's own usage page for reference (its web UI needs pairing), so the dashboard matches T3's data sources (the same logs, the same LiteLLM prices) rather than its look |
| Sample about every 5 minutes, keep it indefinitely; InfluxDB or SQLite | **SQLite** at `~/Library/Application Support/RingBar/history.sqlite`, with a 5-minute heartbeat on a monotonic clock. Nothing is ever purged. The InfluxDB decision is under Decisions below |
| Personal / Work / Unified | `scope` per ring (`personal` by default; `work` for work rings), stored with every sample and token so later config edits don't rewrite history. On this Mac, Work shows "No work subscriptions in the config yet" |
| The icon is hard to read; make usage easy to spot | Redrawn (UI v2), detailed under Icon below |
| Process: Codex does most of it, Astra reviews the plan, Astra's UI first, then Opus with comparisons, final reviews by Opus, Astra and Sol | Done, see Who did what. Sol 6.2's image generation gave the concept boards in `~/Developer/tmp/ringbar-concepts/` |

**Antigravity:**
- **Guards.** A version check (agy 1.x, minor ≥ 5) and a reply check (`num_turns == 0`, `total_tokens == 0`, `command == usage`).
- **On a bad sign it stops.** A reply showing a model turn, a timeout, or an unsupported version stops the source until the config is reloaded.
- **Ordinary failures** (offline, agy updating itself) keep the last reading and back off from 15 minutes to 4 hours.
- **Unused groups.** An unused group's rolling week is treated as not started, so it neither nags nor fires reset celebrations.

**Dashboard sections:**
- current windows, ranked by attention, each with a sparkline against the even pace;
- usage history as one lane per subscription, with an even-pace line per window and drops at each reset;
- tokens burnt and API-equivalent value per hour or day, compared with what the plans cost over the same period;
- how each week (or month) ended, which shows wasted allowance;
- cost by model;
- an honest "No local token logs" for Copilot, Grok and Antigravity.

**Where history and money come from:**
- **Tokens** come from your Claude Code and Codex logs. Each Claude request and each Codex session is identified, so moved, archived or copied logs aren't double counted.
- **Money** is computed when shown: config `pricing` overrides first, then a built-in table (LiteLLM, 23 Nov 2026), then T3's cached rates.
- **Codex's weekly usage was backfilled** from its rollouts, so the charts aren't empty on day one.

**Icon (UI v2):**
- What's left is a thick band with a thin dark keyline; what's used is a hairline. Used vs left reads by shape, not only colour.
- Brand colours keep their hue and move into a lightness band per appearance. Claude is terracotta again, and Grok's grey becomes near-white in dark mode and graphite in light mode.
- Over pace is a small **crimson** mark inside the segment, solid when far over or used up, so it no longer looks like Claude's orange. Room to burn is **lime**, a different hue from Codex's teal.
- A tiny remainder (Copilot's 5 %) keeps an end mark.
- Every fill passes a rendered-pixel contrast check on dark, light, your slate bar `#6C83A4` and two tinted bars.

## Switching to this build (when you want to)

The app you run today is the other checkout, `~/Developer/personal/tools/ringbar`, at its old base with uncommitted CLI sources. Those sources are now in this repo, hardened.

**Don't copy the five-subscription config into place before switching.** The old build rejects five subscriptions in a ring and would fall back to defaults.

```sh
cd ~/Developer/personal/pocs/duo-ringbar          # branch attention-dashboard
./scripts/build-app.sh                             # build/RingBar.app (me.jkdev.RingBar)
osascript -e 'quit app "RingBar"'                  # quit the old one (or use its menu)
cp ~/Library/Application\ Support/RingBar/config.json ~/Library/Application\ Support/RingBar/config.backup.json
cp docs/config.jk-5.json ~/Library/Application\ Support/RingBar/config.json
open build/RingBar.app
```

- **What the config has.** `docs/config.jk-5.json` is your live config plus Antigravity, with `monthlyPrice` 200 for Claude Max 20x and 100 for Codex $100. The other plan prices are unknown, so they're unset.
- **Quit the dev ring first.** Then delete its scratch history if you like (`~/Developer/tmp/ringbar-history/`). The production app starts its own history at the default path and backfills it from your logs.
- **Banked resets** only ever run in the production bundle, whatever a config says.

## Decisions I made (tell me if you want any changed)

1. **Built on `duo-ringbar`, ported the CLI sources from `tools/ringbar`.**
   - Your running build's uncommitted Copilot (`gh`), Grok billing and Codex app-server sources now live here, read-only copied, with two hardenings: an allowlisted child environment and malformed-T3-settings refusal.
   - That checkout was never written.
   - Its rule that T3's unlisted built-in `claudeAgent` instance means `~/.claude` is ported too. That settles open decision 1 of the 15 Nov report the way your running build already did.
2. **SQLite, not the InfluxDB container.**
   - `jk-influxdb-local-v2` has no stable localhost address (the VM IP changes, and 127.0.0.1:8086 resets), doesn't auto-start, keeps 90 days, and needs a token, which RingBar never reads.
   - An Influx export from SQLite can come later.
3. **The Antigravity version gate accepts agy 1.x from 1.5 on.**
   - Astra's review asked for exactly 1.5.x. But agy updates itself often (1.5.15 on 24 Nov, 1.5.18 by the 27th), and pinning would grey Antigravity out on every minor update.
   - The worst case of a future agy treating `/usage` as a prompt is one small model turn, after which the reply check revokes the source.
4. **UI v2 (Opus) is the default; v1 stays on branch `ui-v1-astra`.** v2's dashboard keeps v1's structure and replaces only the usage chart: five overlapping sawtooth lines became one lane per subscription.
5. **The 24-hour view prices tokens per hour, not per day.** One daily bar says little.
6. **History is recorded only from a config loaded from your file.** A broken scratch config falls back to built-in defaults, which would otherwise write to the default history file.

## Who did what

| Step | Model | Result |
|---|---|---|
| Research, plan, contract commit | Opus 5.5 (lead) | [docs/PLAN-attention-dashboard.md](docs/PLAN-attention-dashboard.md). The contract commit (burn maths, `Attention`, config fields, history API) let three lanes build in parallel |
| Plan review | Astra 6.2 | 4 blockers, 12 majors, all accepted (plan §11) |
| UI concept images | Sol 6.2 (image generation) | `~/Developer/tmp/ringbar-concepts/`: hairline track, keylines and lime/red marks came from here |
| Core lane: CLI sources, Antigravity, `--dump` with attention | Sol 6.2 | 8 commits |
| History lane: SQLite store, token ledger, prices, Codex backfill | Sol 6.2 | 12 commits. A cold scan of 821 MB of real logs took 4.3 s (3.9 s CPU, 61 MB peak); unchanged logs read 0 bytes |
| UI v1 | Astra 6.2 | 5 commits, `screenshots/astra/` |
| UI v2 | Opus 5.5 | 4 commits, `screenshots/opus/` and `screenshots/compare/` |
| Final review A: core, history, integration | Astra 6.2 | 1 critical, 17 major, 6 minor |
| Final review B: UI, dashboard | Sol 6.2 | 5 major, 8 minor |
| Re-check of all fix commits | Astra 6.2 | 16 findings, 12 fixed in `f02478e` |
| Cross-check of `f02478e` and `a348df0` | Sol 6.2 | 9 findings, 8 fixed in `6a638cb` (the first attempt was cut off by the pause and rerun on 27 Nov) |
| Fixes | Opus 5.5 (app level), Sol 6.2 (history) | See below |
| Lead review, merges, live checks | Opus 5.5 | 5 defects found by running it live and fixed: listed after the review table |

**Review findings and what happened**

| Review | Fixed | Not changed, and why |
|---|---|---|
| A (Astra), app level | **critical:** a dev build could construct banked-reset controllers against your real Codex account → only the production bundle does; history only from a real config; a 5-minute monotonic heartbeat; a failed agy run that printed a model turn now revokes; a T3 binding is dropped if `~/.claude` stops passing PathGuard; an open dashboard rebinds on reload; the celebration latch on an Antigravity group switch; menu rounding | the agy gate (decision 3) |
| A (Astra), history (14 findings) | 11 fixed, each with a regression test: a shared parent folder's permissions are left alone (#6); private model paths are redacted (#7); a missing Codex counter no longer re-bills the others (#9); same-size rewrites are replayed (#10); an archive move keeps correction authority (#11); partial Claude ids are reconciled (#13); window endings are chosen by observation time (#15); the pricing fallback stays within the bucket's provider (#18); a late Codex session id replays earlier records (#20); cancelling one scan waiter stays local (#21); live source labels are stored (#22) | 3 documented limits, all needing per-event provenance: a forked Codex session can count its inherited prefix twice (#8); a corrected Codex log can move its earlier calls to the current scope (#12); an equal-time backfill correction isn't replaced (#14) |
| Re-check of the fixes (Astra), 16 findings | heartbeat vs config reload; agy work evidence read field by field; dot paths and old stored values in model names; legacy zero-token rows; read-only open of a copy; Unified plan value stays within a scope; order-independent window clusters with live over backfill; the dashboard after a cancelled scope switch; snapshot argument checks | 4 rare ledger cases (#1 sparse Codex counter pairs; #4 two complete Claude pairs sharing a message id, which the API doesn't produce; #5 an archive move corrected before the next scan; #6 a copied rollout with a different filename UUID and late metadata). After three rounds on the ledger I stopped there rather than churn it |
| Cross-check (Sol) of `f02478e`, `a348df0` | agy evidence counts only real counters (not booleans, timings or `max_output_tokens`) across the whole output; the zero-row filter is Claude-only, so Codex reasoning-only usage is kept; rows merge after model sanitising; account matching is scoped by provider; `--live` can't write inside the checkout and the v1 baseline can't be overwritten through a symlink; an Antigravity group with 5-hour use has started its week | a used week whose reset just passed reads as not started: after the reset the allowance really is restored, and agy reports the old bucket lazily |
| B (Sol) | used up without a reset draws the full mark; the plan-value ratio uses one mapping on both sides; refreshes no longer blank the dashboard; `--demo` uses one consistent fixture; stale cards say so; colour alpha; `--astra` can't overwrite the v1 baseline | hourly value in 24 h (decision 5); icon-cache keying (redraws cost 0.1 ms); gamut mapping at extreme colours; host time zone in snapshots |

**Found by running it live:**
- At launch, hysteresis kept the first four by position. Fixed: incumbency only holds while the same subscriptions have readings.
- A 1-second jitter in Codex's reset time split one week into two.
- Claude Code's zero-token synthetic messages appeared as an "unknown-model".
- `agy` failures (offline, mid-update) disabled Antigravity until a reload. Fixed with back-off.
- agy 1.5.18 (by 27 Nov) reports an unused group's reset as 1970, which turned Antigravity grey. Fixed in `a348df0`.

## Build, run, test

```sh
cd ~/Developer/personal/pocs/duo-ringbar
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # swift test/run need Xcode here
swift test                                    # 399 tests
./scripts/build-app.sh --dev                  # build/RingBar-dev.app, runs beside another RingBar
build/RingBar-dev.app/Contents/MacOS/RingBar --dump --config <file>          # rows plus attention, no UI
build/RingBar-dev.app/Contents/MacOS/RingBar --history-stats --config <file> # samples, tokens, $ (read-only)
swift run RingBarSnapshots --opus             # screenshots/opus/
swift run RingBarSnapshots --compare          # screenshots/compare/ (v1 vs v2)
swift run RingBarSnapshots --live <config> <dir>   # the same pictures from real data, read-only
```

## Still open

1. **Switch builds when you're ready** (see Switching to this build). Until then the old RingBar keeps your menu bar and the dev ring runs beside it.
2. **Claude via T3 logs can lag.** On 24 Nov the dashboard showed Claude's card as stale ("Reading 36 min old"), and the dropdown's source line says "search budget reached": T3's logs are 264 MB and the reader caps how much it scans per refresh. This is pre-existing, not from this work. The usage-guard hooks (not installed on this Mac) or a larger scan budget would fix it.
3. **Three ledger edge cases** remain, all needing per-event provenance:
   - forked Codex sessions;
   - a corrected Codex log moving earlier calls between scopes;
   - equal-time backfill corrections.

   All three are rare.
4. **Plan prices.** Only Claude Max 20x ($200) and Codex $100 have `monthlyPrice`. Add Copilot Max, SuperGrok Plus and Antigravity's to include them in the value comparison.
5. **Token history covers Claude Code and Codex only.** Copilot, Grok and Antigravity keep no local token logs that RingBar can read without message text. T3 scans Grok sessions and Antigravity data, so this may be possible later. Claude's *usage %* history isn't backfilled from T3 logs; Codex's is.
6. **Review B items left alone, on purpose:**
   - icon-cache keying (a redraw costs 0.1 ms);
   - gamut mapping at extreme colours;
   - the host time zone in snapshots;
   - hourly value in the 24 h view (decision 5).
7. **Optional:** an InfluxDB export from the SQLite history.
8. **The old `history.sqlite` rows** in the dev ring's scratch database still hold three zero-token "unknown-model" requests written before that fix. The dashboard hides them, and a fresh production history won't have them.

## Housekeeping

- **The dev app** runs with `~/Developer/tmp/ringbar-live/config.json` and writes history to `~/Developer/tmp/ringbar-history/history.sqlite`. Celebrations and banked resets are off. Quit it from its menu, or run `kill $(cat ~/Developer/tmp/ringbar-live/app.pid)`.
- **Briefs** for every lane are in `~/Developer/tmp/ringbar-briefs/`; T3 child threads hold the transcripts.
- **No secrets were read.** No Keychain item or credential file was opened, and no client folder was touched. The vendor CLIs signed themselves in.
- **The real config was never written.** Its SHA-256 is unchanged: `8fae81cf…`.
- **Keeping the Mac awake.** `caffeinate -i -s` held the Mac awake for the first 12 hours, then expired. Gaps in the history after that are where the Mac slept.
- **`OVERNIGHT-BRIEF.md`** (from 15 Nov) stays untracked.
- **The previous report** is now [docs/status/2026-11-15-overnight-polish.md](docs/status/2026-11-15-overnight-polish.md).
