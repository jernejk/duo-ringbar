# RingBar

**v0.2 (18 Nov 2026)** answers the open questions from this report. The decisions, and why, are in [docs/DECISIONS.md](docs/DECISIONS.md): pace stays 1.15 / 4/3, grace stays 3 points, the gap stays 60° with the outer anchor, T3 logs stay opt-in, there is no work ring, and Antigravity, Grok and every credential or network source stay unimplemented. Claude can opt in to a local statusline file. The rest of this file is the v0.1 overnight report, kept as the record of what shipped on 2 Nov.

# RingBar: overnight build report (1–2 Nov 2026)

Built unsupervised by Claude Opus 5.5 (max effort) in this repo, with Sol 6.1 reviews at three checkpoints via the Codex CLI on your personal account (`CODEX_HOME=~/.codex`). All commits are local; nothing was pushed, published, notarised, installed or registered.

## TL;DR

- **It works on your Mac with real data and zero network.** Claude Max 20x comes from your usage-guard cache; its week resets Sun 8 Nov 10:00 Brisbane, as reported. Codex $100 comes from Codex rollout files. One refresh takes about 6 ms; one icon render (1×+2×+3×) takes 83 µs.
- **Idle cost, measured on the final build:** 0.13 s of CPU in 12 minutes, including start-up and a live menu build. Each 5-minute poll costs about 10 ms of CPU, which averages out to roughly 0.003 % idle. Physical footprint is 15–17 MB. For comparison, Gordon's apps running on this Mac use 59 MB (CodexBar) and 120 MB (ClaudeBar) of footprint, and CodexBar averages 2 % CPU.
- **Every brief deliverable exists:**
  - `docs/RESEARCH.md` and `docs/DESIGN.md`.
  - The Swift package: `RingBarCore`, `RingBarUI`, the `RingBar` app and `RingBarSnapshots`.
  - **123 passing unit tests**, 153 PNGs (all combinations, contact sheet, dropdown mock).
  - README, `config.example.json`, the `.app` build script, and three Sol reviews with dispositions.
- **Deliberately not built:** every source that needs a credential or the network (Claude OAuth, Codex app-server, Copilot API, `agy`, Grok billing). Each either breaks a hard rule or can't be verified without you; designs are in docs/DESIGN.md §4.2. Antigravity, Grok and Muse therefore show grey, with the reason in the dropdown.

## Run it

```sh
cd ~/Developer/personal/pocs/duo-ringbar
./scripts/build-app.sh                                  # → build/RingBar.app (ad-hoc signed)
open build/RingBar.app                                  # one ring appears in the menu bar
build/RingBar.app/Contents/MacOS/RingBar --dump         # print what the dropdown shows, no UI
build/RingBar.app/Contents/MacOS/RingBar --demo         # fixture rings, reads nothing
```

- **First run** writes `~/Library/Application Support/RingBar/config.json` (same as `config.example.json` minus the disabled `extras` ring). Tonight every run used `--config build/dev-config.json`, so nothing was written under `~/Library`.
- **Quit** from the dropdown (⌘Q). No login item was installed; add one yourself if you like it.
- **Bartender** may tuck the new item away the first time.
- **Extras ring:** to see Copilot, Antigravity and Grok, set `"enabled": true` on `extras` in your config and choose Reload Config. Copilot currently reads **Far over**: 9 % of the month used on day 2, which is real data, not a bug.

## What works (with evidence)

| Area | Status | Evidence |
|---|---|---|
| Ring icon: 1–4 segments, fill = remaining, inner pace wedge, dividers, grey dashed unknown, dimmed stale, light/dark, monochrome template | Done | `screenshots/contact-sheet.png`, `screenshots/icons/**` (128 PNGs), `screenshots/extras/**` |
| Pace: ratio with grace, labels Under / On pace / Over / Far over, continuous yellow → orange → red, run-out projection, reset fallback with time zones | Done | `PaceTests`, `ShadeTests`, `WindowTests`, `BoundaryMathTests` (Sun 10:00 Brisbane at 09:59:59.5 / 10:00 / 10:00:00.5, Sydney DST week = 167 h) |
| Dropdown: used, left and elapsed %, pace status, projection when over, reset time (local), source and age | Done | `RowPresenterTests`. `screenshots/dropdown-{light,dark}.png` are drawn by the real row views. In the running app `--exercise-menu` built the real `NSMenu` (10 items, live rows "Claude Max 20x: 11% used", "Codex $100: 44% used") and tore it down |
| Real data | Done | `--dump` against your files: Claude 10–11 % used (week 8–9 % elapsed, On pace +2 pts); Codex 44 % (42 % elapsed, On pace +2 pts) |
| Config: example, first-run default, validation (≤ 4 per ring, forbidden dirs), conflict-aware monochrome toggle | Done | `ConfigTests`, `ConfigStoreTests`, `ConfigHardeningTests` |
| Credential rules | Done | Personal roots only, canonical paths, `O_NOFOLLOW`/`O_NONBLOCK` bounded reads, no token, Keychain or network access in shipped code. Tests: `BoundaryTests`, `ConfigTests` (symlinks both ways, `..`, `-client-2`, aliases), `ConfigHardeningTests` |
| Efficiency | Done | One tolerant timer that also wakes for freshness and reset transitions; incremental bounded reads; render only on change. See measurements below |

## Measurements

These are `ps` and `footprint` samples of my own instance, launched with the dev config and `--exercise-menu`; the logs are kept locally in `build/perf*.log`.

| Build | Window | CPU time | Physical footprint | RSS (includes shared framework pages) |
|---|---|---|---|---|
| First (`e423d4a`) | 10 min 48 s, two 5-min polls | 0.11 s at 48 s → **0.12 s** at 10:48. Idle ≈ 0.01 s per 10 min (≈ 0.002 %) | 20 MB → 23 MB after the first poll → **15 MB** | 78–87 MB |
| Final (review-03 code; the app behaves the same as HEAD) | 12 min 5 s, two 5-min polls | 0.10 s at 4 s → 0.11 s after the menu exercise → 0.12 s after poll 1 → **0.13 s** after poll 2 | 17 MB → **15–16 MB** | 69–81 MB |

Same metrics for Gordon's apps (read-only `ps`/`footprint`, running 34 h):

| App | Physical footprint | Average CPU | Note |
|---|---|---|---|
| ClaudeBar | 120 MB | 0.42 % | RSS 51 MB |
| CodexBar | 59 MB | 2.0 % (43 CPU-minutes) | Spawns `codex app-server` every 60 s, after an expensive executable search |

## What doesn't work, or wasn't done

- **No credential or network sources** (see TL;DR). Claude.ai web and desktop usage therefore shows up only after your agents' usage-guard hook refreshes the cache. With no agent running the segment dims after 30 min and goes grey after 12 h.
- **T3 logs are opt-in, not default.** The final review showed that T3's current instance binding can't prove which account produced a historical event. Opt in with `"sources": ["usage-guard", "t3-logs"]`; events older than the last `settings.json` change are then ignored.
- **No real menu-bar screenshot.** It would need a Screen Recording prompt, so the dropdown image is drawn from the real row views and `extras/menubar-context-*.png` is a mock bar.
- **Menu actions not clicked live.** Refresh, Monochrome, Open and Reload Config weren't clicked overnight, because UI automation needs an Accessibility prompt. Their logic is unit-tested (config patch, reload generations), and menu construction ran in the live app.
- **No SwiftUI.** The brief said "Swift 6 / SwiftUI, MenuBarExtra (or NSStatusItem …)". AppKit `NSStatusItem` + `NSMenu` fits the efficiency-first addendum and the dynamic number of rings; reasoning in DESIGN §2.
- **No Xcode project.** SwiftPM plus `scripts/build-app.sh` instead, as the brief allowed.
- **Smaller limits:**
  - Changing an open menu's row heights doesn't relayout it until it reopens.
  - Reload during an open menu shows grey for the moment it takes to refresh.

## Data-source findings

Full write-up in [docs/RESEARCH.md](docs/RESEARCH.md).

- **Your `CodexBar.app` and `ClaudeBar.app` are Gordon Beeming's** (`com.gordonbeeming.*`, v0.6), not steipete's. His repos are MIT from v0.7, but the v0.6 builds you have shipped with no licence.
  - **CodexBar** polls by spawning `codex app-server` every 60 s, after an executable search that re-sorts ~27k entries in `~/.local/state/fnm_multishells`. The search alone is about 1.3 s per poll.
  - **CodexBar** also skips your `~/.local/bin/codex` wrapper.
  - **Neither app** backs off on errors or honours `Retry-After`.
  - **What RingBar adapts** (credited in `THIRD_PARTY_NOTICES.md`): his pace-line idea and usage stabilizer.
- **Your `ai_usage.py` usage-guard cache is the right Claude source.** It already holds the OAuth endpoint's numbers, refreshed under a lock at most every 3 min. RingBar decodes only the personal lanes, so it respects your "never call `/api/oauth/usage` yourself" rule.
- **T3 provider logs** carry Claude `rate_limit_event`s only at the start of each user turn. Most busy logs belong to other instances, so RingBar probes a file's last 64 KB for the personal instance before scanning it.
- **Codex rollouts** carry `rate_limits` on every turn. On your `prolite` plan the weekly window is `primary`, so windows are matched by `window_minutes`; the Spark bucket is skipped.
- **Viable future sources** (designs in DESIGN §4.2):
  - Antigravity via `agy -p "/usage" --output-format json` (first-party, no credentials of RingBar's own).
  - Grok via the official `grok` CLI's `_x.ai/billing`, a weekly pool that Grok Bot shares.
  - Muse Code has no read-only source: its usage call mints a key.
- **Security observations** (left unchanged; outside this repo):
  - Claude Usage 3.1.1 stores your claude.ai `sessionKey` and the full Claude Code credentials JSON in plaintext in `~/Library/Preferences/HamedElfayome.Claude-Usage.plist` (upstream advisory GHSA-mfxh-xpwm-23c7). It has been unused since June; consider deleting that profile or the app.
  - `~/.config/github-copilot/apps.json` holds a Copilot token and is world-readable (0644).
- **Other things you track:** steipete CodexBar's July config also enables OpenRouter, JetBrains AI and a local "Nexus" llmproxy on `127.0.0.1:9100`. Those are balances, not windows, so they don't fit a ring.

## Screenshots

- `screenshots/contact-sheet.png`: every segment count × pace state × appearance, at 8× plus actual size.
- `screenshots/icons/<N>seg/<under|on|over|far-over>-<light|dark>-{1x,2x,3x,8x}.png`: 128 files.
- `screenshots/dropdown-light.png`, `screenshots/dropdown-dark.png`: real row views, demo data.
- `screenshots/extras/`:
  - `fill-levels-*` (0/1/50/99/100 %), `mixed-states-*` (fresh, stale, unknown and far over in one ring), `monochrome-*`;
  - `anchors-*` (outer vs clockwise), `two-rings-*` (combined layout), `menubar-context-*` (mock bar).

## Reviews (Sol 6.1, `gpt-6.1-sol` at high effort, Codex CLI read-only on `~/.codex`)

| Review | Findings | Outcome |
|---|---|---|
| [01-design](docs/reviews/01-design.md) | 19 (2 blockers) | Design revision 2: credential sources deferred, allowlist path guard, raw pace ratio, concrete windows, bounded readers, stabilizer rules |
| [02-mid-implementation](docs/reviews/02-mid-implementation.md) | 14 (1 blocker: parent-symlink escape) | All fixed or redesigned, with 22 regression tests |
| [03-pre-done](docs/reviews/03-pre-done.md) | 8 (3 major) — "ship with fixes" | All addressed: config I/O hardening, T3 opt-in with a provenance floor, timestamp limits, reload barrier, accessibility, cursor limit, structural monochrome patch, docs claims |
| [04-celebrations-banked](docs/reviews/04-celebrations-banked.md) | 10 (2 blockers) — "do not ship with auto mode enabled" | All fixed: account-wide history with a cross-process lock, a full hold after first use or lost history, reload revocation, fresh eligibility before any retry, validated live readings, a monotonic cooldown restarted by every send, a hard process deadline with group kill and cancellation, plus three minor fixes. 21 regression tests |
| [05-banked-fixes](docs/reviews/05-banked-fixes.md) | 7 new (3 major) — "do not ship with auto mode enabled yet" | All fixed: authorization checked right before the consume request is written, a hold that restarts after the exchange and on settlement, monotonic confirmation and retry timing, reconcile before giving up, current-controller checks after every await, play-id celebration gate, window history kept past pruning. 10 regression tests |
| [06-banked-verification](docs/reviews/06-banked-verification.md) | 3 new (2 major) — "not yet" | All fixed: a credit stuck in `redeeming` is never abandoned, earlier-format history still loads conservatively, and the consume write is serialized with revocation. 3 regression tests |
| [07-banked-final-check](docs/reviews/07-banked-final-check.md) | 1 new (medium, very low likelihood) — "ship with fixes; keep auto off pending it" | Fixed: a redemption once seen is remembered until Codex reports a final state. 1 regression test. Not re-reviewed by Sol |

## Open questions for you

Answered in v0.2. See [docs/DECISIONS.md](docs/DECISIONS.md). The original questions:

1. **Pace defaults.** Red is at ratio 4/3 ("run out with 25 % of the week left", from your prose) and orange at 1.15. Your example JSON had 1.25 / 1.6; switch them in config if you prefer.
2. **Grace.** It now means "a lead of up to 3 points never counts as over, and the tint fades in over the next 3". That cured early-week false alarms: at 8 % elapsed, a 2-point lead was showing orange. Too lenient or too strict?
3. **Fill direction and gap.** `outer` (default) drains each side from the top like two falling levels; `clockwise` is the alternative, compared in `extras/anchors-*.png`. Is the 60° gap right?
4. **Claude freshness without agents.** Options:
   - **Statusline tee (cheapest):** a two-line addition to `~/.claude/statusline-command.sh` that writes Claude Code's `rate_limits` to a file RingBar can read.
   - **Opt-in OAuth source:** this adds calls, which your CLAUDE.md currently forbids.
5. **T3 logs.** Keep them opt-in, or would you vouch that `claudeAgent` has always been personal and make them default again?
6. **Work rings.** Your usage-guard cache already holds client lane numbers, which RingBar never decodes. Should a work ring ever exist, and through which sanctioned source?
7. **Antigravity and Grok.** OK to verify the `agy /usage` and `grok` billing sources in a supervised session?

## Follow-up outside this repo (not touched tonight)

`pocs/POCS-INDEX.md` doesn't list this POC yet. A suggested row:

`| [duo-ringbar](duo-ringbar/README.md) | working | One menu bar ring for all AI subscriptions: remaining allowance per segment, pace shading inside; native AppKit, zero-network sources |`

## Nothing needed an admin password or a human

- Xcode 27.2 didn't need `xcodebuild -runFirstLaunch` for SwiftPM: `swift build` and `swift test` worked as-is.
- No sudo, prompts or installs.
- Your menu bar apps were never quit or modified. Only my own RingBar test instances were started and stopped.

## Follow-up, 2 Nov 2026: celebrations and banked resets

**Celebrations** use Gordon Beeming's MIT [MacReactions](https://github.com/GordonBeeming/mac-reactions), pinned to `0.1.0`.

| Trigger | Default effect |
|---|---|
| Weekly reset | fireworks |
| Crossing into over pace | rain (fires once, re-arms after you're back under pace) |
| A banked reset used | confetti |

- **Where:** effects play full-screen and click-through, follow Reduce Motion, and can be previewed from the dropdown's **Preview Celebration** menu.
- **Verified:** a confetti run in the live app.
- **Memory:** it peaked at **398 MB** while playing across two displays (3–5 s), then returned to **24 MB**. Idle cost is unchanged: nothing runs between effects.

**Banked Codex resets** go through Codex's own app-server, so RingBar never touches a token. `account/rateLimits/read` gives the banked count; `account/rateLimitResetCredit/consume` uses one with an idempotency key.
- **Default:** `off` in config. Turn it on for your Codex subscription with `"bankedResets": { "mode": "auto", … }`; `notify` only tells you.
- **Your interpretation question:** I read "weekly usage goes under 3%" as **remaining** ≤ 3 % (`whenRemainingBelow: 0.03`).
- **Guard rails in auto mode:**
  - Two live confirmations at least 90 s apart, from readings that pass validation.
  - At least one banked reset available.
  - The week doesn't reset on its own within 12 h (`minHoursToReset`, my addition, set 0 to disable).
  - **No automatic use within 24 h of the last send and at most one per window**, recorded *before* Codex is asked. The 24 h counts only time the Mac is on, so clock changes can't shorten it.
  - **A 24 h wait after you first switch auto on**, and again if its history file is lost.
  - The soonest-expiring credit is used. A retry reads again first and reuses the same key only if you're still eligible.
- **One account, one owner:** the history is per Codex account in `~/Library/Application Support/RingBar/banked-resets.json`, behind a lock, and only one subscription per account may turn the feature on.
- **Manual use:** "Use a Banked Codex Reset…" in the dropdown, with a confirmation dialog. It skips the wait but restarts it.
- **Live check (read-only, your personal Codex):** `RingBar --banked-check` → weekly 53 % used, resets Fri 6 Nov 01:31, **3 banked resets** expiring **Sat 7 Nov 09:36**, Tue 1 Dec and Wed 2 Dec. Nothing was consumed. Note that the 7 Nov one expires a day after your next natural reset.
- **Tests:** 185 passing. They cover:
  - the spend state machine (confirmation, hold, per-window, restarts, lost or unreadable history, account sharing, the cross-process lock, revocation including mid-handshake, retry eligibility, lost replies, slow redemption, a long pause before sending, clock jumps both ways and reboots, pruning, notify mode);
  - the real-process client against a fake `codex` (protocol, `CODEX_HOME`, timeout, a server that ignores SIGTERM, a descendant holding stdout, cancellation, early exit);
  - the celebration triggers, reload reseeding, the one-at-a-time gate, and config validation.
- **Mutation checks:** I broke each new guard on purpose, and each one failed its test; the code was then restored. Guards checked:
  - hold, revocation, retry eligibility, the lock, the group SIGKILL, pending clearing, usage validation, the child's working directory;
  - after review 05: transport authorization, the hold after the exchange and on settlement, monotonic confirmation and throttling, reconcile-before-abandon, attempt lifetime, pruning, the celebration play id;
  - after review 06: never abandoning `redeeming`, earlier-format decoding, and serializing the send with revocation;
  - after review 07: remembering an observed redemption.
- **Reviews:**
  - Sol 6.1 [review 04](docs/reviews/04-celebrations-banked.md) said "do not ship with auto mode enabled" (2 blockers, 5 major, 3 minor). All 10 findings are fixed.
  - Sol re-checked the fixes in [review 05](docs/reviews/05-banked-fixes.md) and still said "not yet": 7 new findings (3 major, 4 minor) about narrower timing and revocation windows. All 7 are fixed.
  - [Review 06](docs/reviews/06-banked-verification.md) confirmed most of those and found 3 more (a credit stuck in `redeeming`, earlier-format history, and a last tiny revocation window). All 3 are fixed.
  - [Review 07](docs/reviews/07-banked-final-check.md), a narrow final pass, moved to "ship with fixes". It confirmed the earlier-history and revocation fixes and raised one very-low-likelihood case: a redemption once seen could be forgotten. That is fixed, and the fix fails its test when removed, but no Sol pass has re-checked it.
  - Dispositions are in each review file.
- **Found while verifying:** JK's `codex` wrapper routes a client PR-review workspace to `~/.codex-client` *before* it honours an explicit `CODEX_HOME`. The app-server child inherited RingBar's working directory, so launching RingBar from such a folder could have used the client account. The child now always runs inside `~/.codex`; a test checks this, and it fails without the fix.
- **Live check after the fixes:** the same read-only `--banked-check` through the new process runner took 1.45 s, saw the same 3 credits, and left no `codex app-server` process behind.
- **Not verified live (by design):** an actual automatic or manual spend. That needs you to choose to spend a real credit.
