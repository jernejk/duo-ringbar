# Plan: attention-ranked rings, Antigravity, usage history dashboard, icon contrast

Written 24 Nov 2026, about 00:50 Brisbane, by the lead (Opus 5.5) on branch `attention-dashboard`.
Review: Astra 6.2 (plan). Implementation: Codex lanes (Sol 6.2, Astra 6.2) plus an Opus UI pass.
Final reviews: Opus 5.5, Astra 6.2 and Sol 6.2.

## 0. What JK asked for (24 Nov, 00:30)

1. **Antigravity.** Support it; it is now used a lot.
2. **Attention, not usage, decides what shows.** The icon shows at most four segments, and there are now five
   subscriptions. Rank them by how much attention they need: burning fast (over pace) **or** too much
   buffer for the time left. Example: Codex has 76 % left with about a day to go. It should get a **green**
   "burn it" nudge, not a red warning. On-pace subscriptions rank lowest.
3. **Dashboard.** Open a dashboard from the menu with usage history, tokens burnt and money burnt, like T3
   Code's usage view. Write a sample about every 5 minutes and keep it indefinitely. Group it as
   **Personal**, **Work**, and **Unified** (both). This Mac has no work subscriptions yet; everything is Personal.
4. **Icon contrast.** The icon is hard to read. Copilot's sliver is almost invisible, which is right because
   it is nearly used up, but colours and contrast must make usage easy to spot.
5. **Process.** Lead plans, Astra 6.2 reviews the plan, Codex (Sol 6.2, Astra 6.2) implements most of it.
   Sol's image generation supplies UI ideas. Astra does a first UI pass with screenshots, then Opus tweaks it
   or redoes it, with comparison screenshots for JK in the morning. Final reviews by Opus, Astra and Sol.

## 1. Facts found tonight (they shape the design)

- **Two RingBars.** JK runs `~/Developer/personal/tools/ringbar/build/RingBar.app` (since 14 Nov). It is
  `80d01a8` plus **uncommitted** work:
  - `CLISources.swift` with three live sources: `copilot-api` (`gh api /copilot_internal/user`),
    `grok-billing` (`grok agent stdio` → `_x.ai/billing`) and `app-server` (Codex `account/rateLimits/read`);
  - `T3Binding` accepting T3's unlisted built-in `claudeAgent` instance as `~/.claude`;
  - their tests.

  JK's screenshot comes from that build, and the live config
  (`~/Library/Application Support/RingBar/config.json`) names those sources. This repo (`duo-ringbar`) is
  that same base plus 38 commits of hardening. **Decision:** build on `duo-ringbar` and port that WIP across
  (read-only from the other checkout). Then this build is a superset JK can switch to. Do not touch
  `tools/ringbar`, the running app, or the live config.
- **The live config must not change tonight.** The running old build treats five subscriptions in a ring as
  an error and would fall back to defaults. Ship a ready config instead (`docs/config.jk-5.json`).
- **Antigravity has a clean read-only usage call.** `agy -p "/usage" --output-format json` (agy 1.5.15 at
  `/opt/homebrew/bin/agy`) returns `{"status":"SUCCESS","num_turns":0,"usage":{…all 0…},
  "command":{"name":"usage","data":{"groups":[{"name","description","buckets":[{"id","name",
  "window":"weekly"|"5h","remaining_fraction","reset_time"}]}]}}}`. It runs no model turn and uses 0 tokens.
  Tonight's groups:

  | Group | Weekly left | Resets (UTC) | 5-hour left |
  |---|---|---|---|
  | Gemini Models | 84 % | 28 Nov 14:27 | 93 % |
  | Claude and GPT models | 100 % | 30 Nov | 100 % |
  | Gemini 4 Argon | 100 % | 30 Nov | — |

  An unused group's weekly reset sits about 7 days out: a rolling window that hasn't started.
- **Token logs are local and readable without secrets:**

  | Log | Folder | Size tonight | Record | Model |
  |---|---|---|---|---|
  | Claude Code | `~/.claude/projects/**/*.jsonl` | 512 MB, 250 files | assistant lines carry `message.usage{input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens}`, deduplicated by `message.id` + `requestId` | `message.model` |
  | Codex | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` | 160 MB, 21 files | `event_msg` → `token_count` with `info.total_token_usage` / `last_token_usage{input_tokens, cached_input_tokens, cache_write_input_tokens, output_tokens, reasoning_output_tokens, total_tokens}` and `rate_limits` | latest `turn_context.model` |

  T3 Code scans the same folders for its own usage view.
- **Prices.** T3 caches LiteLLM's price table at `~/.t3/userdata/usage-model-rates.json`
  (`{fetchedAtMs, document:{"<model>":{input_cost_per_token, output_cost_per_token,
  cache_read_input_token_cost, cache_creation_input_token_cost}}}`). Per-token USD tonight:

  | Model | Input | Output | Cache read | Cache write |
  |---|---|---|---|---|
  | claude-opus-5-5 | 4e-6 | 2e-5 | 2e-7 | 5e-6 |
  | claude-sonnet-5-5 | 2e-6 | 1e-5 | 1e-7 | 2.5e-6 |
  | claude-haiku-5-5 | 1e-7 | 5e-7 | 1e-8 | 1.25e-7 |
  | claude-fable-5-2 | 8e-6 | 4e-5 | 2e-7 | 1e-5 |
  | gpt-6.2-sol, gpt-6.1-sol | 2e-6 | 1e-5 | 1e-7 | 2.5e-6 |
  | gpt-6.2-astra | 8e-6 | 4e-5 | 4e-7 | 1e-5 |
  | gpt-6.1-terra | 1e-6 | 5e-6 | 5e-8 | 1.25e-6 |
  | gpt-6-luna | 1e-7 | 5e-7 | 1e-8 | 1.25e-7 |
  | gpt-6-astra | 1e-5 | 5e-5 | 1e-6 | 1.25e-5 |
  | grok-4.7 | 2e-6 | 6e-6 | 5e-7 | — |
  | gemini-3.8-flash | 7.5e-7 | 3.75e-6 | 7.5e-8 | — |
  | gemini-4-neon | 3e-6 | 1.5e-5 | 1.5e-7 | — |
  | gemini-4-hydrogen | 1.5e-6 | 7.5e-6 | 7.5e-8 | — |
  | gemini-4-argon | 2e-6 | 1e-5 | 1e-7 | — |
- **InfluxDB exists but doesn't fit.** The `jk-influxdb-local-v2` container (Apple `container`, 2.7.12) has no
  stable localhost address: the VM IP changes and 127.0.0.1:8086 resets. It doesn't auto-start, its bucket
  keeps 90 days, and it needs a token from `local.env`, while RingBar never reads tokens. **Decision:**
  SQLite (the system `libsqlite3`, no dependency) at `~/Library/Application Support/RingBar/history.sqlite`.
  An Influx export can come later.
- **Why the icon is hard to read** (pixels sampled from JK's screenshot). The bar is a mid-tone slate
  (`#6C83A4`, pill `#7F93B0`). The dark palette's white-22 % track lands at about `#92A2BB`, which sits close
  to every fill:
  - Grok's grey `#B4B4B8` fill is nearly the track;
  - Copilot's 8 % purple sliver is a few pixels;
  - the over-pace wedge's orange reads like Claude's orange (STATUS open item 5).

  Mid-tone bars are the worst case, so contrast must come from shape as well as colour.
- Baseline: `swift test` has 273 tests, all green, in about 11 s (`DEVELOPER_DIR` set).

## 2. Attention model (core maths)

Notation for a reading with a window: `u` is the used fraction and `e` the elapsed fraction at the reading.
`g` is `pace.graceFraction` (0.03).

### 2.1 Over side: unchanged

The status (`over` / `farOver`), the shade position and opacity, and the run-out projection stay exactly as
they are (`Pace.swift`, README table). Used up is always full red.

### 2.2 Burn side: new

- `catchUp = (1 − u) / max(1 − e, 1e-6)`: the multiple of the even rate needed to use the rest by the reset
  (0 when `u ≥ 1`).
- `behind = e − u`: points under the even line.
- **Burn** applies when the over side doesn't, `behind − g > 0`, `catchUp ≥ pace.burnFrom` (default 1.5), and
  `e < 1`. A reading at the very end of its window has no time left to act on.
- `burnPosition = clamp((ln catchUp − ln burnFrom) / (ln burnStrongAt − ln burnFrom), 0, 1)`, with
  `burnStrongAt` defaulting to 3.0.
- `burnOpacity = smoothstep((behind − g) / g)`, the same fade-in as the over side.
- New `PaceStatus.burn`, display text **"Room to burn"**. It replaces `under`/`onPace` when burn applies.
- **Projection:** `unusedAtReset = max(0, 1 − u / e)` once `e ≥ g`. Copy: "At this rate ~72 % goes unused".
- **Checks against tonight's screenshot:**

  | Subscription | u | e | catchUp | Result |
  |---|---|---|---|---|
  | Codex | 0.24 | 0.85 | 5.07 | full green |
  | SuperGrok | 0.35 | 0.78 | 2.95 | about 98 % green |
  | Claude | 0.12 | 0.23 | 1.14 | calm |
  | Antigravity (Gemini) | 0.16 | 0.29 | 1.18 | calm |
  | Copilot | — | — | — | orange, as today |

  Early in a window `catchUp` stays near 1, so a quiet Monday doesn't nag.
- Config: `pace.burnFrom` (1.5) and `pace.burnStrongAt` (3.0), validated as `1 < burnFrom < burnStrongAt ≤ 20`.

### 2.3 Attention score (ranking)

`score = tier + fraction`, with `fraction` in [0, 1):

| Tier | When | Fraction |
|---|---|---|
| 3 | used up (`u ≥ 1`) | `0.999 · (1 − e)`: used up early ranks higher |
| 2 | a visible indicator: over-side intensity or burn intensity > 0 | `0.98 · intensity + 0.019 · min(abs(ln catchUp), 3) / 3` |
| 1 | known reading, calm | `0.999 · min(abs(ln catchUp), 3) / 3` |
| 0 | unlimited plan, or no window (pace unknown) | 0 |
| −1 | no reliable reading (unknown) | 0 |

- **Intensity** is `(0.25 + 0.75 · position) · opacity` on whichever side is active: position is the shade
  position on the over side and `burnPosition` on the burn side.
- **Stale** readings score the same as fresh ones. Their indicators are already dimmed.

### 2.4 Which segments the icon shows

- `icon.maxSegments`: default 4, range 1–4. A ring may now hold any number of subscriptions, 1–12; the old
  rule was 1–4.
- **Selection, per ring:**
  1. All subscriptions if `count ≤ maxSegments`.
  2. Otherwise, every `pinned: true` subscription first, then the highest scores.
  3. A subscription shown last time gets a **+0.15** hysteresis bonus, so near-ties don't flap.
  4. The chosen ones are drawn in **config position order**, so colours keep stable places.
- `icon.selection`: `"attention"` (default) or `"position"` (the old first-N behaviour).
- **Menu order:** dropdown rows within a ring section sort by `(tier desc, round(fraction, 1) desc,
  position asc)`. The order is computed when the menu opens; while it is open, rows update in place and are
  never reordered. Rows not on the icon get a subtle "not in the menu bar" marker.
- Celebrations, banked resets and everything else keep working on all subscriptions, shown or not.

## 3. Antigravity source (`agy`)

- **Source id `agy`**, label "Antigravity /usage".
  - It is in `ProviderKind.antigravity.sourceIDs` and opt-in like the other CLI sources: never in the
    default source list.
  - It comes out of `deferredSourceIDs`.
- **Running `agy`:**
  - Binary: the first executable of `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, `~/.local/bin/agy`.
  - Overrides: `antigravity.binary` in the subscription (absolute, outside client folders); validated like
    `bankedResets.codexBinary`.
  - Command: `agy -p /usage --output-format json`, through the ported `CLIRunner` (HOME pinned, minimal
    PATH, `NO_COLOR=1`).
  - Working directory `~/.gemini` if it exists, else HOME. Timeout 30 s. `ThrottledReading` minimum interval
    900 s.
- **Reply guard.** Accept only `status == "SUCCESS"`, `command.name == "usage"`, `num_turns == 0` and
  `usage.total_tokens == 0`. Anything else is an error that disables the source until the next config
  reload, so a changed CLI can never start a model turn that costs quota. Check this; don't assume it.
- **Reading:**
  - The headline is the **binding weekly bucket**: the weekly bucket with the lowest `remaining_fraction`.
    Ties go to the group listed first.
  - `used = 1 − remaining_fraction`; `window = fixed(end: reset_time, length: 7 d)`; `observedAt = now`
    (the reply has no time of its own).
  - `plan = nil`; `note = "<group name>"` of the binding bucket.
- **New `details: [ReadingDetail]`** (`text` plus `warning`) on `SourceReading` and `UsageSnapshot`, default
  `[]`, shown by `RowPresenter` under the reset line:
  - the binding group's 5-hour bucket ("5-hour: 93 % left · resets 05:22");
  - each other group's weekly bucket ("Claude and GPT models: 100 % left this week").

  A 5-hour bucket at 0 % left gets the warning tone.
- Codex may use `details` for its 5-hour primary window, if the rollout reading already carries it. Optional.
- **Example config:** Antigravity gets colour `#4285F4`, `sources: ["agy"]` and `scope` personal.

## 4. Port the CLI sources from `tools/ringbar` (read-only copy)

- Bring `CLISources.swift`, the `LineSession.readToEnd` addition in `ChildProcess.swift`, the
  `ProviderKind` source lists, the `ProviderFactory` cases, the T3 built-in instance rule and both test
  files into this repo. The diff is in `~/Developer/personal/tools/ringbar` (`git diff`, plus the untracked
  `CLISources.swift` and `CLISourceTests.swift`). Adapt to this repo's later changes in `Config.swift`,
  `Providers.swift` and `T3LogSource.swift`.
- **Keep the opt-in rule.** The CLI sources (`app-server`, `copilot-api`, `grok-billing`, `agy`) are never
  default sources.
- **Resolves STATUS open decision 1.** JK's running build already trusts the unlisted built-in `claudeAgent`
  instance as `~/.claude` while no other Claude instance is listed. Port that rule and its test.
- **README.** Update "Data sources" and its "designed but not built" list.

## 5. History store and token ledger

### 5.1 Storage (SQLite, WAL, `PRAGMA user_version` migrations)

- **File.** Default `~/Library/Application Support/RingBar/history.sqlite`. Config
  `history: {"enabled": true, "path": "…"}`; `path` goes through `PathGuard` (no client folders, absolute
  after `~` expansion). `--demo` never writes history.
- **Writes are guarded.** The file is never written through a symlink and is a regular file, as with
  `banked-resets.json`.

```sql
CREATE TABLE usage_samples (
  subscription_id TEXT NOT NULL, observed_at INTEGER NOT NULL, recorded_at INTEGER NOT NULL,
  provider TEXT NOT NULL, scope TEXT NOT NULL, used REAL NOT NULL,
  window_start INTEGER, window_end INTEGER, source TEXT NOT NULL, plan TEXT,
  status TEXT, catch_up REAL, attention REAL, backfilled INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (subscription_id, observed_at)) WITHOUT ROWID;
CREATE TABLE token_buckets (                 -- hourly, UTC
  hour INTEGER NOT NULL, provider TEXT NOT NULL, account TEXT NOT NULL, scope TEXT NOT NULL,
  model TEXT NOT NULL, input INTEGER NOT NULL DEFAULT 0, output INTEGER NOT NULL DEFAULT 0,
  cache_read INTEGER NOT NULL DEFAULT 0, cache_write INTEGER NOT NULL DEFAULT 0,
  reasoning INTEGER NOT NULL DEFAULT 0, requests INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (hour, provider, account, model)) WITHOUT ROWID;
CREATE TABLE scan_files (                    -- incremental scan state; paths are never stored
  path_hash TEXT PRIMARY KEY, source TEXT NOT NULL, inode INTEGER, size INTEGER, offset INTEGER,
  mtime INTEGER, state BLOB) WITHOUT ROWID;
```

- **Usage samples.** After every accepted coordinator output (about every 5 min), each subscription with a
  fresh or stale reading is written with `INSERT OR IGNORE`, so one observation is stored once. About 5 × 288
  rows a day, roughly 60 MB a year. Kept indefinitely.
- **Money is never stored.** Cost is computed when queried, from token counts × prices, so a price fix applies
  to all history.
- **Privacy.** No paths, working directories, project names, session ids or message text are stored.
  `scan_files` keys on SHA-256 of the path, so client folder names never land in RingBar's database.

### 5.2 Token scanner

- **What it reads.** Claude Code transcripts under the configured `configDir` (only `~/.claude`) and Codex
  rollouts under `codexHome` (only `~/.codex`), plus `archived_sessions`. Both go through `PathGuard`.
  Grok (`~/.grok/sessions`, 600 KB) and Antigravity (`~/.gemini/antigravity/…`) are stretch goals: only if
  their records carry token counts and model ids without decoding message text.
- **How it reads.** Incremental by `(inode, size, offset)`; a shrunk or replaced file is rescanned from 0.
  Files are opened with `O_NOFOLLOW`. Lines over 16 MB are skipped. Lines are pre-filtered by substring
  (`"usage"` and `"assistant"` for Claude, `token_count` / `turn_context` for Codex) before JSON decoding,
  into structs that hold only counts, ids, model and time.
- **Claude.**
  - Key: `message.id` + `requestId`. The last 512 keys per file are kept in `state`, so a duplicate across
    a scan boundary isn't counted twice.
  - Tokens: `input = input_tokens`, `cache_write = cache_creation_input_tokens`,
    `cache_read = cache_read_input_tokens`, `output = output_tokens`.
  - Bucket: the line's `timestamp` hour.
- **Codex.**
  - Per file, keep the last `total_token_usage` and the current model (from `turn_context`) in `state`.
    Add positive deltas of the totals field by field. Never sum `last_token_usage`, which can repeat.
  - Uncached input = `input_tokens − cached_input_tokens`.
  - `reasoning_output_tokens` is reported and assumed to be inside `output_tokens` unless
    `last_usage_includes_reasoning == false`. Verify on real data and note the result.
- **Account → subscription.** Claude `~/.claude` maps to the configured claude subscription with that
  `configDir`, and Codex `~/.codex` to the codex subscription with that `codexHome`. That subscription's ring
  scope becomes the bucket scope. With no match, use `account = "<provider>"` and scope `personal`.
- **Cost.** Claude: `input·in + cache_write·cw + cache_read·cr + output·out`. Codex: `(input − cached)·in +
  cached·cr + cache_write·cw + output·out`.
- **Cadence.** After each refresh, on a utility-priority task. The first backfill of about 670 MB runs in
  chunks of about 64 MB per step, yielding between steps. Measure and report its CPU time.

### 5.3 Usage backfill (worth having on day one)

- **Codex** rollouts hold `rate_limits` on every `token_count` event, so months of Codex weekly usage can be
  backfilled. Use the secondary/weekly window (the same one `RolloutSource` picks), thinned to one sample per
  5 min, marked `backfilled = 1`.
- **Claude** backfill from T3 `rate_limit_event`s is a stretch goal. It must reuse `T3LogSource`'s provenance
  rules.

### 5.4 Prices

- `Pricing` resolves a model's per-token rates in this order:
  1. `pricing` in the config (per million tokens): `{"<model>": {"input", "output", "cacheRead", "cacheWrite"}}`;
  2. a built-in table (§1, dated 23 Nov 2026, from LiteLLM);
  3. T3's cached LiteLLM document if the file exists (read-only; exact key, then `<provider>/<model>`).
- An unknown model is shown as "unpriced" tokens, never $0.
- `monthlyPrice` (USD, optional) per subscription lets the dashboard show API-equivalent value against what
  the plan costs. Live config suggestion: Claude Max 20x 200, Codex $100 100. Other prices are unknown; leave
  them unset.

### 5.5 Read API: the contract between storage and the UI (`Sources/RingBarCore/History.swift`)

```swift
public enum Scope: String, Codable, Sendable, CaseIterable { case personal, work }
public enum ScopeFilter: Sendable, Hashable { case personal, work, unified }   // unified = both
public struct UsagePoint: Sendable, Hashable { subscriptionID, at: Date, used: Double, windowStart: Date?,
    windowEnd: Date?, status: String?, attention: Double?, backfilled: Bool }
public struct TokenBucket: Sendable, Hashable { start: Date, provider: String, account: String, scope: Scope,
    model: String, input, output, cacheRead, cacheWrite, reasoning, requests: Int64 }
public struct WindowOutcome: Sendable, Hashable { subscriptionID, windowStart: Date, windowEnd: Date,
    finalUsed: Double, complete: Bool }   // last sample in each finished window
public enum TokenGranularity: Sendable { case hour, day }
public protocol HistoryReading: Sendable {
    func usage(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [UsagePoint]
    func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) async throws -> [TokenBucket]
    func windowOutcomes(_ filter: ScopeFilter, limit: Int) async throws -> [WindowOutcome]
}
```

`ScopeFilter` resolves to subscription ids through the config's rings. The dashboard prices tokens with
`Pricing`. `FixtureHistory: HistoryReading` (deterministic: 60 days, five subscriptions, tokens for Claude and
Codex models) serves snapshots, previews and UI work.

## 6. UI

### 6.1 Icon: contrast and indicators

Constraints:

- **Size.** 18 pt tall, 18 pt per ring.
- **Monochrome** still works, with indicators shown by shape only.
- **Used vs. left must read by shape, not only colour.** For example: the used part a thin track (≤ 1.25 pt),
  what's left a thick band (≥ 3 pt), and/or a contrasting keyline.
- **Brand colours are normalised per appearance.** Keep the hue; adjust lightness and chroma so a fill
  stands out on dark, light and mid-tone bars. A grey brand colour (Grok) must still read as a fill, not a
  track.
- **A remainder above 0 stays visible**, at least about 2 pt of arc, even at 1–8 %.
- **Indicator colours.** The over side (amber → red) and the burn side (green) must be distinguishable from
  each other and from every configured brand colour: CIEDE2000 ΔE ≥ 20, or a different shape. Today's
  orange wedge is too close to Claude.
- **Test backgrounds** for the snapshot sheet and for automated contrast checks:

  | Background | Colour |
  |---|---|
  | dark | `#1C1C1E` |
  | light | `#F2F2F7` |
  | JK's slate | `#6C83A4` |
  | light tint | `#C8D2E0` |
  | dark tint | `#2E3B52` |

- A test asserts minimum contrast between the fill and the track, and between the fill and each background,
  using rendered pixels.

### 6.2 Dropdown

- **Rows.** Ordered by attention (§2.4). Burn lines get a new green tone (`RowPresentation.Tone.opportunity`).
  Rows that aren't on the icon get the marker. `details` lines are shown.
- **New item:** "Open Dashboard…" (⌘D) above "Refresh Now".
- **The bar keeps its tick.** The fill and shade follow the icon's new visual language (burn shown as green).

### 6.3 Dashboard window (new target `RingBarDashboard`, SwiftUI + Swift Charts)

- **The window.** An `NSWindow` hosting SwiftUI, about 1000 × 700, resizable, remembers its frame. It opens
  from the menu, and RingBar stays a menu bar app with no Dock icon. If an activation policy switch is needed
  while the window is key, revert it on close.
- **Toolbar:**
  - a scope switch: **Personal · Work · Unified**;
  - a range: **24 h · 7 d · 30 d · 90 d · All**;
  - a short "Updated 2 min ago" note.
- **Sections** (Astra and Opus may rearrange; the content is the requirement):
  1. **Needs attention.** Cards for the current subscriptions, sorted by attention score, each with:
     - name, used and left, time to reset;
     - status in the new colours ("Room to burn" green, "Over pace" amber/red);
     - a small chart of this window's usage against the even-pace line;
     - the projected end-of-window result.
  2. **Usage history.** Used % over time per subscription, a step line per subscription. Window resets show as
     drops. Backfilled points look the same; a footnote says what was backfilled.
  3. **Tokens burnt.** Bars per hour (24 h) or per day (other ranges), stacked by provider or by model (a
     toggle). Total in the header.
  4. **Money burnt (API-equivalent).**
     - Cost per day, stacked by provider, with the range total.
     - With `monthlyPrice` set: "≈ $X of API value on a $Y/month plan (Z×)".
     - Unpriced tokens are listed.
  5. **How each window ended.** Per subscription, finished windows as small bars of final used %, which shows
     waste over time (the point of "burn it").
  6. **By model.** A table of model, provider, input, output, cache read, cache write, requests and cost,
     sorted by cost.
- **Empty states.** Work has no subscriptions on this Mac ("No work subscriptions in the config yet"), and the
  first minutes after install have no history.
- **Accessibility.** Charts carry accessibility labels; the scope and range controls work from the keyboard.

### 6.4 Screenshots

`RingBarSnapshots` renders:

- an icon sheet across the five backgrounds × states (over, far over, used up, burn, calm, stale, unknown,
  tiny remainder) × light and dark;
- the dropdown with five subscriptions ordered by attention;
- the dashboard in light and dark from `FixtureHistory`.

A `--live <config>` mode reads the real sources once (like `--dump`), reads the real history file and renders
the same pictures from real data.

Output folders: `screenshots/astra/` for Astra's pass, `screenshots/opus/` for Opus's, and
`screenshots/compare/` for side-by-side sheets.

## 7. Lanes (Codex does most of it)

All lanes branch from the contract commit on `attention-dashboard`. Each works in its own T3 worktree and
commits locally on its own branch. No push, no PR.

| Lane | Model | Owns (may edit) | Must not edit |
|---|---|---|---|
| **Core**: sources and attention | Sol 6.2, high | `CLISources.swift` (new), `AgySource.swift` (new), `ChildProcess.swift`, `T3LogSource.swift`, `Providers.swift`, `Config.swift`, `ConfigKeys.swift`, `ConfigStore.swift`, `Pace.swift`, `Attention.swift`, `SubscriptionState.swift`, `RowPresenter.swift`, `Formatting.swift`, `Models.swift`, `LaunchOptions.swift`, the attention/menu-order wiring in `AppDelegate.swift`, tests for these, README data-source/config sections, `docs/DESIGN.md` §§2–9 | renderer, colours, row views, history, dashboard |
| **History**: store, tokens, prices | Sol 6.2, high | `History.swift` (implementing the contract), `HistoryStore.swift`, `TokenScanner.swift`, `Pricing.swift`, `UsageBackfill.swift`, `Package.swift` (link sqlite3), a `HistoryRecorder` hook and `--history-stats` in the app, tests, README "History" section | sources, pace, renderer, dashboard UI |
| **UI v1** | Astra 6.2, high | `Package.swift` (new `RingBarDashboard` target), `Sources/RingBarDashboard/**`, `FixtureHistory.swift`, `Colors.swift`, `RingRenderer.swift`, `RingGeometry.swift`, `Sources/RingBarUI/**`, the "Open Dashboard…" item and window in `AppDelegate.swift`, `RingBarSnapshots`, `screenshots/astra/`, UI tests (geometry, contrast) | pace maths, sources, history store |
| **UI v2** (after v1) | Opus 5.5 | the same UI files, on its own branch | as v1 |
| **Ideas** (now, short) | Sol 6.2, image generation | `~/Developer/tmp/ringbar-concepts/` only | the repo |

- **Shared files.** `AppDelegate.swift` and `Package.swift` are edited by several lanes in different places.
  The lead merges them.
- **Contract commit (lead, done: 288 tests green).** Every lane compiles against the same names from the start:

  | Piece | Where |
  |---|---|
  | The burn side: `PaceStatus.burn` ("Room to burn"); `PaceResult.catchUp`, `burnPosition`, `burnOpacity`, `unusedAtReset`; `PaceSettings.burnFrom` and `burnStrongAt` | `Pace.swift` |
  | Score, icon selection with hysteresis and pinning, menu order | `Attention.swift` |
  | `RingConfig.scope`; `SubscriptionConfig.monthlyPrice` and `pinned`; `IconSettings.maxSegments` and `selection`; `HistorySettings`; `pricing: [String: ModelPrice]` | `Config.swift`, decoded, validated, listed in `ConfigKeys` |
  | `ReadingDetail` and `details` | `Models.swift` |
  | `ScopeFilter`, `UsagePoint`, `TokenBucket`, `WindowOutcome`, `TokenGranularity`, `HistoryReading` | `History.swift` |
  | `RowPresentation.Tone.opportunity`, `inIcon`, `burnPosition`, `burnOpacity`; the burn status and projection lines; details lines | `RowPresenter.swift` |
  | `SegmentModel.burnLevel` (0 = none, else 1 + quantized position) and `burnOpacity`, filled from state but **not drawn yet**; drawing it is UI work | `RingRenderer.swift` |
  | Icon selection per ring with remembered `shown` sets; menu rows in `Attention.menuOrder`; the `inIcon` flag | `AppDelegate.swift` |
  | Tests | `AttentionTests.swift` |

**Done-checks for every lane:**

- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` passes, with new tests for new
  behaviour, and each new guard is broken on purpose once to see its test fail;
- `./scripts/build-app.sh --dev` builds;
- no test reads real user data or runs a real CLI;
- the report lists commits, test counts, what was skipped and anything left open.

## 8. Review gates

1. **Plan:** Astra 6.2 (high), before the lanes start.
2. **Lanes:** the lead reads each lane's diff, runs the tests and merges into `attention-dashboard`.
3. **UI:** Astra's v1 screenshots → the lead's critique → Opus v2 (tweak, or a fresh build if v1 can't be
   saved) → comparison sheets. The better one is the default on the branch; the other stays on its branch
   for JK.
4. **Final:** Astra 6.2 and Sol 6.2 each review `main..attention-dashboard` independently, with Opus as the
   third reviewer. Findings are checked against the code before they're fixed. At most five rounds on any
   one item.

## 9. Safety rules (unchanged, plus the new ones)

- **Accounts.** Personal accounts only: `~/.claude`, `~/.codex`, and the vendor CLIs' own sign-ins. Never
  read, probe or path into `~/.claude-client*`, `~/.codex-client*` or any client provider; `PathGuard` stays in
  force everywhere, including the token scanner and the history path.
- **Credentials.** Never open tokens, Keychain items or credential files. The CLI sources rely on each
  vendor's CLI signing itself in. Never print or log secrets.
- **Writes.** No push, publish, merge to `main` or install. Don't touch `tools/ringbar`, the running
  RingBar or the live config. Live checks use the dev build (`me.jkdev.RingBar.dev`) with a scratch
  `--config` and a scratch `history.path`.
- **The history file** holds counts, times and model ids only, never paths, project names or text.

## 10. Timeline (Brisbane)

| When | What |
|---|---|
| 00:50–01:40 | plan; Astra plan review; ideas lane; contract commit |
| 01:40–04:30 | Core, History and UI v1 lanes in parallel |
| 04:30–05:30 | merge, live check with the dev build (five subscriptions, Antigravity, token backfill) |
| 05:30–07:30 | Opus UI v2 and comparison screenshots |
| 07:30–09:00 | final reviews and fixes; `STATUS.md`; screenshots for JK |

## 11. Plan review (Astra 6.2, 01:00) and what changed

Astra reviewed the plan at `b7668cf`: 4 blockers and 12 majors. Every finding was checked against the code. All
were accepted, some with a simpler fix. The ones marked *done* are in the contract fix commit; the rest are in the
lane briefs.

| # | Finding | Disposition |
|---|---|---|
| 1 | `agy` could start a billable turn before the reply guard runs | Core: a version gate (vetted 1.5.x), `--print-timeout 30s`, the reply guard, and a violation revokes the reading and stops spawning until the next reload |
| 2 | Path-hash cursors double count moved, archived or replaced logs | History: contributions get content identities (Claude per request, Codex per session stream), written in one transaction with the cursor |
| 3 | The ported CLI env passes the whole parent environment; T3's `try?` treats a malformed list as empty | Core: an allowlisted child environment, and a malformed T3 list refuses |
| 4 | The contract must build for every lane; ownership of shared files | *Done* (it builds, 292 tests). `LaunchArguments.swift` → History; `Celebrations.swift` re-arm on burn → done; `docs/config.jk-5.json` → Core |
| 5 | The incumbent bonus can cross tiers | *Done*: hysteresis applies within a tier only; tested |
| 6 | "Visible indicator" means different things in score and renderer; tiny remainders round to 0 | UI: every over, far-over or burn status draws a visible indicator; keep a positive-remainder bit and mark it with a small end mark, not a 2 pt minimum |
| 7 | Arithmetic edge cases; used up with no reset | *Done*: tier 3 for used up without a window; edge tests added |
| 8 | Test which four JK actually sees | *Done*: cold start, hysteresis and menu-order tests |
| 9 | Antigravity: the binding group can switch; unused groups have rolling resets | Core: an unused bucket with a reset about 7 days out is *pending* (no window); a group switch is a plan change (no hold, no reset celebration); every exhausted 5-hour bucket in any group is surfaced |
| 10 | Keeping 512 keys per file can't deduplicate Claude requests | History: a global digest of (account, message.id, requestId); the fuller record wins |
| 11 | Token categories and the plan-value comparison | History: disjoint categories, normalised once. UI: plan value prorated over the same period as the range |
| 12 | The cursor protocol | History: `fstat` high-water mark, device/inode check, newline checkpoint, discard-until-newline, content checkpoint, one coalesced worker, cold and warm measurements |
| 13 | Samples should be per five minutes | *Done*: one sample per subscription per five-minute UTC slot, `observedAt` kept separately, live replaces backfill, a stale flag |
| 14 | Scope and query contracts | *Done*: scope stored at collection; half-open ranges; ordering; `resolution` for long ranges; `coverage`; `WindowOutcome.Ending`. History: account mapping goes to the first enabled match, with a warning |
| 15 | Privacy and SQLite safety | History: 0700/0600 permissions, `-wal`/`-shm` included, an `application_id` identity check, a persisted-field whitelist, read-only modes never initialise or scan, symlink checks on directory descent |
| 16 | Live-check isolation | All lanes: scratch configs keep `bankedResets` off. *Done*: `Attention.iconSelection(for:…)` is the one path for the status item, `--dump` and snapshots |
