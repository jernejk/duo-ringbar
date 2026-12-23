# RingBar research

Written 1 Nov 2026 (late evening, Brisbane) before any code. Everything here was gathered read-only.

**How it was gathered**
- Web and GitHub source reading, plus shallow clones into a scratch folder outside this repo.
- `strings`, `plutil` and `ps` against the installed apps.
- Redacted key dumps of their preferences.
- Reading JK's own helpers.

**What was not done**
- No usage endpoint was called.
- No token, cookie or Keychain item was read.
- Nothing under `~/.claude-client` or `~/.codex-client` was opened.
- No installed app was launched, quit or modified.

Claims that could not be checked are marked **unverified**.

## 1. Existing apps compared

| App | Licence | Stack and UI | Data sources | Refresh | Footprint |
|---|---|---|---|---|---|
| **Gordon Beeming — ClaudeBar** ([GordonBeeming/claude-bar](https://github.com/GordonBeeming/claude-bar)), installed v0.6 | MIT since v0.7 (2026-10-12). The installed v0.6 shipped with **no licence** | SwiftPM, SwiftUI `MenuBarExtra(.window)`; ~2.5k lines at v0.6 | `GET api.anthropic.com/api/oauth/usage` (`anthropic-beta: oauth-2025-04-20`), token from Keychain `Claude Code-credentials` via `SecItemCopyMatching`, or its own OAuth sign-in (JK uses `selfContained`) | Fixed 60 s loop, refresh on wake, no backoff, no `Retry-After` | Measured here: **52.8 MB RSS, 0.42 % average CPU** over 34.5 h |
| **Gordon Beeming — CodexBar** ([GordonBeeming/codex-bar](https://github.com/GordonBeeming/codex-bar)), installed v0.6 | Same as ClaudeBar | Same structure, ~1.9k lines | Spawns `codex app-server --stdio` **once per poll**, calls `account/rateLimits/read`; never touches tokens | Fixed 60 s loop, no wake observer, no backoff | Measured here: **58–63 MB RSS, 2.0 % average CPU** (41.7 CPU-minutes in 34.5 h), with ~1.3 s bursts per poll |
| **steipete/CodexBar** ([steipete/CodexBar](https://github.com/steipete/CodexBar)) | MIT | SwiftPM, AppKit `NSStatusItem` + `NSMenu` with SwiftUI cards; ~332k lines and ~110 providers at 0.83.1 | Claude OAuth/web cookies/CLI PTY; Codex app-server, `wham/usage`, hidden `WKWebView`; Copilot device flow; Antigravity local server or Cloud Code | 1/2/5/15/30 min or Adaptive (2–30 min, 30 min in Low Power Mode); 429 backoff honours `Retry-After` | Many CPU issues over time (see §4). One contributor measured 53 MB RSS idle in Low Power Mode |
| **Claude Usage** ([hamed-elfayome/Claude-Usage-Tracker](https://github.com/hamed-elfayome/Claude-Usage-Tracker)), installed 3.1.1 | MIT | SwiftUI + AppKit `NSStatusItem`, `NSPopover`, Sparkle; 27 MB bundle | claude.ai web API with the `sessionKey` cookie; Claude Code token used for a 1-token Haiku call to read `anthropic-ratelimit-unified-*` headers | 30 s default, 10 % timer tolerance, no backoff | Past bugs: 99–104 % CPU from an appearance-KVO loop; history rewritten every poll (~10–17 GB/h) |
| **OpenUsage** ([robinebers/openusage](https://github.com/robinebers/openusage)) | not checked | Native Swift menu bar app | Own sign-in per provider; never opens other apps' credentials | 5 min, backoff 5 min → 1 h, honours `Retry-After` | Not measured |
| tddworks/ClaudeBar (different app, same name) | Apache-2.0 | Swift | `claude /usage` in a PTY, or OAuth via `/usr/bin/security` | API mode capped at 1 request per 15 min | — |
| Others: Usage4Claude, Blimp-Labs/claude-usage-bar, ClaudeMeter, ccseva, ccusage | mostly MIT | — | Cookie, OAuth or local JSONL token counting | — | ccusage-style tools count local tokens only and cannot see server-side limits |

### Gordon's apps in detail (JK's suggested basis)

**What is good and worth adopting** (MIT at HEAD; keep the notice; the embedded Claude/OpenAI logos are excluded from the licence and must not be copied):
- **Small SwiftPM layout.** A testable `…Core` library, a thin app target and a Makefile that assembles the `.app`. RingBar uses the same shape.
- **Composed bitmap icon.** It is a template image when the state is neutral and a colour image when it needs to signal. RingBar's monochrome/colour switch follows the same rule.
- **Lenient decoding.** `percent` arrives as an int or a double, and `resets_at` carries 6-digit fractional seconds.
- **Minute-rounded reset strings**, which stop flicker from sub-second jitter.
- **Pace as fraction of the window elapsed**, with the window start derived from the reset time (`start = resetsAt − duration`). RingBar uses the same core, plus a grace term and a continuous shade (§5).
- **`UsageSnapshotStabilizer`.** A drop of 10 points or more is held until it is seen in 3 consecutive samples, unless the reset time moved forward by at least half a window. This guards against one-off backend glitches. RingBar adopts it (adapted, credited).
- **Dropdown row anatomy.** Title and percent, a capsule bar with a steady-pace tick, "Resets 15:00 · in 6m", and an "ahead of pace" caption.

**What RingBar changes:**
- **One app and one ring for all subscriptions**, instead of one app per provider.
- **No process spawn on a timer by default.** Gordon's CodexBar costs ~2 % CPU on this Mac. Its executable locator re-sorts the 27,034 entries in `~/.local/state/fnm_multishells` on every poll, which measured 1.34 s per call; this was reproduced by the research agent, not profiled. It also bypasses JK's `~/.local/bin/codex` wrapper, because `/opt/homebrew/bin` is searched first.
- **Backoff and `Retry-After`.** Gordon's apps have neither.
- **Default refresh of 5 min**, with timer tolerance and no fixed 60 s loop.
- **No Keychain reads through `SecItemCopyMatching`.** Claude Code rewrites its item's ACL when it rotates the token, which brings back the prompt. RingBar's opt-in OAuth source shells out to `/usr/bin/security` (as JK's tooling does) and never refreshes.
- **AppKit `NSStatusItem`/`NSMenu` instead of SwiftUI `MenuBarExtra`.** This supports a dynamic number of status items and a smaller resident set (see DESIGN.md).

## 2. Data sources by provider

Personal accounts only. `~/.claude-client*` and `~/.codex-client` are never used.

### Claude (Max 20x, personal)

| Source | Network | Credential handling | Freshness | Notes |
|---|---|---|---|---|
| **usage-guard cache** `~/.claude/usage-guard/state.json` (written by JK's `ai_usage.py`), lane `claude` | none (RingBar side) | none | Refreshed at most every 180 s whenever any agent hook runs; `observed_at` stored | 9 KB file. It also holds client lanes, which RingBar's decoder never reads. Today: `seven_day 8 %`, resets `Sun 8 Nov 09:59:59.936 AEST` |
| **T3 provider logs** `~/.t3/userdata/logs/provider/events.*.log`, `rate_limit_event` for instance `claudeAgent` | none | none | Every personal T3 Claude turn | Line shape: `[ISO] TAG: {json}`; `event.payload.rate_limit_info.unifiedWindows.seven_day.{utilization 0–1, resetsAt epoch}`. 516 MB across 124 files, so only tails of recently modified files are read |
| Claude Code statusline payload | none | none | Each statusline render | `rate_limits.{five_hour,seven_day}.{used_percentage, resets_at}` since Claude Code 2.1.80 (JK runs 2.1.316). JK's statusline already reads it but writes nothing RingBar can consume. **Future option:** a tiny tee script (not installed tonight; it would edit `~/.claude`) |
| OAuth endpoint `GET https://api.anthropic.com/api/oauth/usage` | yes | Token from Keychain `Claude Code-credentials` (no suffix = `~/.claude`); `~/.claude/.credentials.json` is absent on this Mac | On demand | Response: `seven_day{utilization 0–100, resets_at}`, `five_hour`, `seven_day_opus/sonnet`, `extra_usage`, and a `limits[]` array (`kind: weekly_all`, `percent`, `resets_at`). Persistent 429s are widely reported, and **JK's CLAUDE.md forbids extra calls** because they get every seat rate-limited. Opt-in only, ≥ 15 min apart |

**Decision:** the default sources are the usage-guard cache and T3 logs, and the freshest valid reading wins. OAuth stays off by default.

*Later change:* after review 03, T3 logs became opt-in and the usage-guard cache is the only default. The reason is that the current instance binding can't prove which account produced a historical event.

**Caveat:** if no agent runs for hours, the reading ages. Claude.ai web or desktop usage still counts against the week, but only the OAuth source would see it, so RingBar shows the age and dims or greys the segment rather than guessing.

### Codex / ChatGPT ($100 plan, `prolite`, personal)

| Source | Network | Credentials | Notes |
|---|---|---|---|
| **Rollout files** `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` | none | none | `token_count` events carry `rate_limits{limit_id, primary/secondary{used_percent, window_minutes, resets_at epoch}, plan_type}`. On `prolite` the **weekly window is `primary`** (10080 min) and `secondary` is null, so windows are mapped by `window_minutes`, never by position. Skip non-`codex` limit ids (the Spark bucket). There are 5,531 files in 267 day folders, so read only the newest day folders, not a full scan. Today: 42 %, resets `Fri 6 Nov 01:30 AEST` |
| usage-guard cache lane `codex` | none | none | The same rollout data, re-shaped by `ai_usage.py` |
| `codex app-server` → `account/rateLimits/read` | yes, done by Codex | Codex owns its auth and may refresh it | Newline-delimited JSON without a `jsonrpc` key: `initialize{clientInfo}` → `initialized` → `account/rateLimits/read`. The result has `rateLimits`/`rateLimitsByLimitId`, and each window has `{usedPercent, windowDurationMins, resetsAt}` in camelCase. Spawning a process per poll is what makes Gordon's CodexBar expensive, so RingBar makes it **opt-in**, ≥ 15 min apart, with an explicit binary and `CODEX_HOME` |
| `chatgpt.com/backend-api/wham/usage` | yes | Needs `auth.json` tokens | Not used. Codex refresh tokens are single-use (`refresh_token_reused`), so touching them can log the CLI out |

**Decision:** default to rollouts plus the cache. App-server is opt-in.

### GitHub Copilot (Max, `individual_max`, personal)

| Source | Notes |
|---|---|
| **usage-guard cache** `copilot` + `copilot_fetched_at` | Today: 2.9 % used, 19,431 / 20,000 credits left, resets 1 Dec 00:00 UTC. Zero network |
| `GET https://api.github.com/copilot_internal/user` | Unofficial, but VS Code Copilot Chat and copilot.vim depend on it. Read `quota_snapshots.premium_interactions.{entitlement, remaining, percent_remaining, unlimited}`, `quota_reset_date`, `copilot_plan`. `gho_` tokens do not expire. Possible tokens: opencode's `~/.local/share/opencode/auth.json` (what `ai_usage.py` uses) or `~/.config/github-copilot/apps.json` (exists, world-readable 0644). Whether `gh auth token` works is unverified. Opt-in |

**Window:** a calendar month, reset at 00:00 UTC on the 1st, so pace uses a monthly window. Since 2026-06-01 the unit is AI credits (Max 20,000), so RingBar shows percentages.

### Google Antigravity

| Source | Notes |
|---|---|
| usage-guard cache `antigravity` | Per-model `pct` and `resets_at`, but **no timestamp and no plan**; today every model reads 0 % with null resets. RingBar treats it as unknown, because a number of unknown age is not reliable |
| `agy -p "/usage" --output-format json` | First-party since CLI 1.1.11. The CLI answers the slash command locally without running a model, and it owns auth. Shape: `groups[].buckets[]{id, window: "5h"/"weekly", remaining_fraction, reset_time}`. `agy` is installed here. **Not implemented tonight.** It would be opt-in, rate-limited, with `AGY_CLI_DISABLE_AUTO_UPDATE=true` |
| Running Antigravity app's local language server, `RetrieveUserQuotaSummary` over loopback TLS with the CSRF token from `ps` | Zero credentials, but only while the app runs (it was not running tonight). Not implemented |
| Cloud Code API `cloudcode-pa.googleapis.com/v1internal:*` | Needs OAuth with a client secret, and spoofs a client user agent. Google suspended accounts in early 2026 over third-party Antigravity OAuth use. `ai_usage.py` refreshes and **writes back** `~/.codexbar/antigravity/oauth_creds.json`. RingBar will not use this route |

**Windows:** Pro refreshes every 5 h until a weekly cap; there are two pools, "Gemini Models" and "Claude and GPT models", each with 5 h and weekly buckets.

### Grok (Grok Bot), xAI

- Paid Grok plans have **one shared weekly pool** across Chat, Imagine, Voice, Build and Grok Bot.
  - "Grok Bot" is xAI's hosted "AI teammates" product.
  - It runs in Cursor's cloud and draws from that pool.
  - It is not a Telegram or Discord bot.
- A real but fragile source exists: the official open-source `grok` CLI (Grok Build) answers `_x.ai/billing` over `grok agent stdio`.
  - Behind it is `GET https://cli-chat-proxy.grok.com/v1/billing?format=credits`.
  - The response carries `config.creditUsagePercent` and `config.currentPeriod{type: WEEKLY, start, end}`.
  - The `grok` CLI is installed here (`~/.grok/bin/grok`), with a plaintext token in `~/.grok/auth.json` that lasts about 7 days and that the CLI refreshes.
- **Decision tonight:** the Grok provider is a stub that reports unknown (grey). The CLI-mediated billing call is the planned source and needs one supervised test, since nothing was verified live.

### Muse (Meta)

- **Muse Code** is a coding CLI with 5 h and weekly windows. Its only known usage read is `POST api.meta.ai/muse-code/key`, which **mints an inference key** as a side effect, so it is not a pure read. It also uses a foreign Keychain item.
- **Meta Muse (muse.ai)** has no usage API.
- **Verdict:** no reliable source. A Muse subscription would show as unknown.

## 3. What JK's Mac already tracks (inventory and suggestions)

**Running**
- Gordon's **ClaudeBar** (self-contained sign-in) and **CodexBar**, one icon each.
- Bartender 6 is installed.

**Not running**
- **steipete CodexBar**, last configured in July (`~/.codexbar/config.json`; enabled ids only were read).
  - Enabled: `codex`, `claude`, `copilot`, `antigravity`, `openrouter`, `jetbrains`, and `llmproxy` (label "Nexus", a local Python service on `127.0.0.1:9100`).
  - Disabled: 52 others, including perplexity, gemini, cursor and opencode.
- **Claude Usage**, last updated June 2026.

**JK's helpers**
- `ai_usage.py` (the usage guard) tracks Claude and Codex (personal plus client lanes), Copilot (`individual_max`) and Antigravity.
- `t3-usage` reads T3 logs.

**CLIs present:** `claude` 2.1.316, `codex` (the wrapper; 0.164 via fnm, 0.162.1 via Homebrew), `agy`, `grok`, `copilot`, `gh`, `opencode`.

**Security observations (not fixed; outside this repo)**
- Claude Usage keeps `claudeSessionKey` and the full `cliCredentialsJSON` in plaintext in `~/Library/Preferences/HamedElfayome.Claude-Usage.plist`. Upstream tracks this as GHSA-mfxh-xpwm-23c7 (affects 3.0.0–3.1.1; fixed properly in 3.3.0). Since the app is unused since June, consider deleting its profile or uninstalling it.
- `~/.codexbar/config.json` holds API keys and a cookie header (mode 0600).
- `~/.config/github-copilot/apps.json` holds a Copilot OAuth token and is world-readable (0644).

**Suggested rings** (all personal):
1. `personal`: Claude Max 20x + Codex $100 (default), later + Grok as a third segment.
2. `extras`: Copilot Max (monthly) + Antigravity (weekly bucket) + Grok. The example config ships this ring disabled until sources are verified.
3. Not subscription windows, so not ring material: OpenRouter credits, JetBrains AI (no quota file found here), Nexus/Azure budgets (JK's `azure-ai-spend` skill covers those).

## 4. Performance lessons from other apps

Avoid:
- **Spawning processes on a timer.** Gordon's CodexBar app-server per 60 s, plus its locator scan. steipete #2923 relaunched a 280 MB Claude CLI every cycle.
- **Hidden WebViews.** steipete issues #139, #236, #251, #623, #678, #713: the hidden `chatgpt.com` WebView was the main CPU cause.
- **Appearance KVO loops.** Setting `button.image` re-triggered `effectiveAppearance` observers (Claude Usage 3.0.0, ~100 % CPU).
- **Main-thread menu rebuilds** (steipete #1274), **code-signature or `spctl` checks per refresh** (#3837, #4078), and **rewriting history files on every poll** (Claude Usage #337).
- **Animations that run while nothing changes.** ClaudeBar's ~0.3 % idle is a candidate for a ticking `TimelineView` (unverified).

Copy:
- Icon caching keyed on quantised values (steipete's 64-entry LRU, and an identity check before setting `button.image`).
- Timer tolerance, adaptive or slow refresh with Low Power Mode awareness, refresh on menu open when stale, and backoff with `Retry-After`.

## 5. Pace approaches compared

| App | Expected usage | Over-pace rule | Grace near start | Display |
|---|---|---|---|---|
| Gordon | `elapsed = (now − (reset − d)) / d` | `percent − elapsed% > 0` | 5-point usage floor | Flame icon; "Ahead of pace by N%" |
| steipete | same | `delta = used − expected`, stages at ±2/6/12 | Hidden until 3 % elapsed | "N% in deficit/reserve", "Runs out in …" |
| Claude Usage | same | `projected = used / elapsed`, bands 0.5/0.75/0.9/1.0/1.2 | None below 3 % elapsed; fill colour after 15 % | 6-tier pace marker colour, radial time tick |
| JK's `ai_usage.py` | sampled burn rate over 30 min | Projected to hit 100 % before reset | `PACE_FLOOR` 60 % | Hook warnings |

RingBar uses a ratio with an absolute grace and maps it to a continuous shade; the details are in DESIGN.md §5.

## 6. Credential lessons

- **One owner per rotating refresh token.** Anthropic and Codex refresh tokens are single-use, so a third party that refreshes them logs the CLI out (steipete #1161). RingBar never refreshes anything.
- **Keychain prompts.** Claude Code rewrites its item on rotation, which resets the ACL. `SecItem` readers then re-prompt; Gordon's README and steipete's docs both document this. `/usr/bin/security` works headlessly for JK's tooling today (`ai_usage.py`, statusline), so the opt-in RingBar OAuth source uses it. A prompt can never block a background poll, because the default sources need no credentials.
- **Do not impersonate first-party clients** (user agents, OAuth client ids). RingBar sends an honest `User-Agent: RingBar/<version>`.
- **Never store or log tokens.** Tokens stay in local variables for the single request, and are never included in errors, logs, tests or snapshots.

## 7. Sources

- **Gordon:** github.com/GordonBeeming/claude-bar (HEAD `bc9de5c`, v0.11), github.com/GordonBeeming/codex-bar (HEAD `50b86e1`, v0.10), v0.6 tags `6fb3441` and `67bbd05`. Key files: `UsageWindow.swift`, `UsageSnapshotStabilizer.swift`, `CodexAppServerClient.swift`, `MenuBarIconRenderer.swift`.
- **steipete:** github.com/steipete/CodexBar 0.83.1 (`897bff31`); local stale clone `~/Developer/personal/git/CodexBar` (0.39.1).
- **Claude Usage:** github.com/hamed-elfayome/Claude-Usage-Tracker (v3.1.1 tag `5146e15`).
- **Codex:** openai/codex `codex-rs/app-server-protocol/src/protocol/common.rs`, `codex-rs/login/src/auth/manager.rs`.
- **Grok:** xai-org/grok-build `crates/codegen/xai-grok-shell/src/extensions/billing.rs`.
- **Antigravity:** antigravity.google/docs/plans, /docs/cli/headless, /docs/changelog.
- **Local:** `~/Developer/automation/codex-automations/scripts/ai-usage/ai_usage.py`, `~/.claude/skills/t3-code/scripts/t3-usage`, `~/.claude/statusline-command.sh`.
