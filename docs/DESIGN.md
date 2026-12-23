# RingBar design

Revision 5, 15 Nov 2026 (overnight polish; see [STATUS.md](../STATUS.md)). Revision 4 (2 Nov 2026) incorporated Sol 6.1's design review ([reviews/01-design.md](reviews/01-design.md)), mid-implementation review ([reviews/02-mid-implementation.md](reviews/02-mid-implementation.md)) and pre-delivery review ([reviews/03-pre-done.md](reviews/03-pre-done.md)), and builds on [RESEARCH.md](RESEARCH.md).

## 1. Goals and non-goals

**Goals**
- One compact ring icon in the menu bar showing, per subscription:
  - how much of the weekly (or monthly) allowance is **left** (the arc fill), and
  - whether it is burning **over pace** (a shade inside the ring).
- Replaces the one-icon-per-provider apps (Gordon's ClaudeBar and CodexBar, steipete CodexBar, Claude Usage).
- Numbers live only in the dropdown.
- **Efficiency first:** near-zero idle CPU, a small resident set, no wakeups beyond one tolerant scheduler, and the icon redrawn only when it would look different.
- **Read-only and honest:**
  - Personal accounts only.
  - No credential is opened by any source shipped tonight.
  - Opt-in vendor CLIs call their read-only usage endpoints with their own sign-ins.
  - Unknown data is grey; nothing is invented.

**Non-goals for v0.1:** notifications, celebrations, history, launch at login, auto-update, sandboxing, a settings window (the JSON config is the settings UI), and every credential-bearing source (§4, deferred).

## 2. Technology choice

**Swift 6 + AppKit (`NSStatusItem`, `NSMenu`) + CoreGraphics**, as a SwiftPM package targeting **macOS 15**. No SwiftUI in the running app, and no Electron, webviews or Rust.

| Option | Verdict | Why |
|---|---|---|
| SwiftUI `MenuBarExtra` (Gordon's choice) | rejected | It gives one scene per item, so a configurable number of ring items needs one `MenuBarExtra(isInserted:)` per possible ring. The `.window` dropdown keeps a SwiftUI graph and window around. Gordon's apps measure 52–63 MB RSS here |
| AppKit `NSStatusItem` + `NSMenu` | **chosen** | Any number of items at runtime. `button.image` is set only when the render key changes. The menu is built on open and its views dropped on close. Memory is a hypothesis until measured (§11) |
| Rust (objc2 / tray-icon) | rejected | It calls the same AppKit underneath, so there is no runtime gain, and it has worse ergonomics for custom menu views. JK prefers Swift |
| Electron or webview | excluded by the brief | — |

**Package layout**

| Target | Kind | Depends on | Contents |
|---|---|---|---|
| `RingBarCore` | library, Foundation + CoreGraphics + ImageIO, no AppKit | — | Models, windows, pace and shade maths, config and validation, `PathGuard`, sources and providers, stabilizer, refresh coordinator, render model, ring geometry and CoreGraphics renderer. Headless |
| `RingBarUI` | library | `RingBarCore`, AppKit | Menu row view and menu content model, shared by the app and the snapshot tool so the dropdown mock *is* the real row drawing code |
| `RingBar` | executable | `RingBarUI` | `NSApplication` with `.accessory` policy, status items, menu delegate, wake and appearance observers |
| `RingBarSnapshots` | executable | `RingBarUI` | Renders every icon combination, the contact sheet and the dropdown mock to `screenshots/` |
| `RingBarCoreTests` | tests (swift-testing) | `RingBarCore` | — |

`scripts/build-app.sh` assembles `build/RingBar.app` (`LSUIElement`, ad-hoc signature, never installed or registered as a login item).

## 3. Architecture, data flow and concurrency

```
 MainActor ── AppDelegate · StatusController (1 item per ring, or 1 combined) · MenuController (built on open)
     ▲  publishes [SubscriptionState] + per-item RenderModel           │ triggers: menu open, wake, reload, quit
     │                                                                 ▼
 RefreshCoordinator (actor) ── one scheduler loop ── per subscription: Provider ─▶ Sources ─▶ candidate readings
     │  validate ─▶ freshest valid ─▶ never older than accepted ─▶ Stabilizer ─▶ accepted reading
     └▶ SubscriptionState(now) recomputed on every wake (freshness, expiry, pace)

 Local sources (read-only):
   usage-guard  ~/.claude/usage-guard/state.json — personal lanes claude, codex, copilot, antigravity only
   t3-logs      ~/.t3/userdata/logs/provider/events.*.log — opt-in; only if T3 settings bind the instance to ~/.claude
   statusline   ~/.claude/ringbar-statusline.json — opt-in; written by scripts/statusline-tee.py, never by RingBar
   rollouts     ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl — newest date folders across month/year boundaries
   fixture      values from config (demo, tests, snapshots)
```

Grok history corrections validate the whole finished turn before replacing any model rows, and keep its original account and profile even when the model changes. A zero correction removes the turn; rejected evidence keeps the earlier rows and leaves the file eligible for another scan.

### Types (`RingBarCore`)

```swift
public protocol UsageProvider: Sendable {
    var subscriptionID: String { get }
    func fetch() async -> UsageSnapshot
}

public struct UsageWindow: Sendable, Hashable { public var start: Date; public var end: Date }

public struct UsageSnapshot: Sendable, Equatable {
    public var usedFraction: Double?   // 0... of the allowance (may exceed 1 on overage); nil = unknown
    public var resetsAt: Date?         // = window.end when known
    public var window: UsageWindow?    // resolved start/end; nil when the reset is unknown
    public var source: String          // "usage-guard cache", "T3 logs", "Codex rollouts", ...
    public var observedAt: Date?       // when the underlying reading was taken (never fetchedAt or mtime)
    public var fetchedAt: Date
    public var plan: String?
    public var note: String?           // e.g. "unlimited", "search budget reached"
    public var error: String?          // human text, never contains secrets
}
```

The brief's minimum fields (`usedFraction?`, `resetsAt?`, `source`, `fetchedAt`, `error?`) are all present. Four are added:
- `window`, because Copilot is a calendar month and Codex reports its own length.
- `observedAt`, because freshness is about the reading, not the fetch.
- `plan` and `note`, for the dropdown.

**Providers:** one per subscription type (`claude`, `codex`, `copilot`, `antigravity`, `grok`, `muse`, `fixture`).
- Each runs its enabled sources and returns the freshest **valid** reading.
- Grok has an opt-in billing source. Muse returns unknown. The Antigravity cache returns unknown because it has no reading timestamp.

### Valid-reading invariants

A reading is a candidate only if all of these hold:
- `observedAt` exists and `observedAt ≤ now + 120 s`.
- `usedFraction` is finite and within `0…2`. The ring clamps to `0…1`; Copilot overage can exceed 1.
- The window is plausible: duration between 1 h and 45 d, and `end > observedAt − 60 s`.

Selection rules:
- **Highest `observedAt` wins.** On a tie, the source listed first in config wins.
- **No regression.** A candidate older than the accepted reading of the same window is ignored.
- **No substitutes.** `fetchedAt` and file mtimes are never used as `observedAt`.

### Refresh scheduler and efficiency rules

1. **One loop in the coordinator.** It sleeps until the earliest of:
   - the next poll (`refreshSeconds`, default 300, tolerance `min(20 %, 60 s)`; doubled in Low Power Mode or at a serious thermal state);
   - the next **state transition** of any subscription: fresh→stale, stale→unknown, or window end, with 5 s tolerance.
   Waking for a transition recomputes state and renders without re-reading files. Anything that changes the accepted readings outside the loop's own tick restarts the loop so it recomputes its wake: Refresh Now, menu-open and wake refreshes, Reload, a banked-reset live reading injected by `inject()`, and a poll that lands in a loop replaced while it was polling. For that last case a revision counter bumps whenever the accepted readings change, each tick of a live loop records the revision its wake reflects, and a replaced loop restarts the running one only if that revision is out of date. A restart therefore needs a mutation of the accepted readings, so restarts are bounded by those mutations and loops can't ping-pong. The sleep is `try await Task.sleep(for:tolerance:)` in a `do/catch` that **exits the loop on cancellation**.
2. **Triggers:**
   - **Menu open:** refresh if the last poll is older than 60 s. The menu shows cached state at once and updates in place.
   - **Wake:** after 5 s.
   - **Reload Config.** A subscription whose account, sources and age limit didn't change keeps its provider, with its reading and its back-off. Changing a colour asks no vendor again. The wait between calls belongs to the command and the account it answers for (`PauseLedger.throttle`), so a provider that has to be made again, and a second subscription of the same account, share the running call, its answer and the count of manual resets. A command that was failing is asked again, because the change may be the fix.
   There are no file-system watchers.
3. **Dedupe across actor reentrancy.** `inFlight[subscriptionID]` holds the `Task` and is assigned **before** the first `await`; concurrent triggers await the same task.
   - Every result carries the config **generation** it started under. Results from an older generation are dropped.
   - **A slow command holds nobody up.** Each account's answer is accepted when it arrives, and while a poll runs, news is published every 0.4 s. An account that has nothing to show yet first reads its files alone (`UsageProvider.glance`). That first look is only shown (`SubscriptionState.provisional`): history, alerts, celebrations and banked resets skip it, and the whole answer counts as the first reading. A first look belongs to its poll: cancellation or replacement discards it, and a newer injected reading clears it. If a file is gone by then and had something newer to say, its reading stays, unless the source was withdrawn. After a launch the first readings show within a second; before, everything waited for the slowest command.
   - Fetches run as utility-priority task-group children of the coordinator actor, and file IO happens inside the source actors. The MainActor publishes, drives AppKit, and renders the icon (measured under a millisecond, and only when the render key changes).
4. **Bounded, incremental file reading** (§4.1). Unchanged files (same inode, size and mtime) are not re-read, and their last parsed candidate is reused. Growing files are read from the retained offset of the last complete line.
5. **Render only on change.** `SubscriptionState`s are reduced to a bounded, quantised `RingRenderModel` (Hashable):
   - remaining to 1/200, with the shade position clamped to 0…1 then quantised to 1/50;
   - freshness, colours, appearance, monochrome flag and geometry.
   The renderer draws **only** from that model. An image is rebuilt and assigned only when `(model, scale)` differs from the last one assigned to that status item.
6. **Appearance.** KVO on each status button's `effectiveAppearance` maps to `isDark`. The image is re-rendered only when `isDark` flips. This avoids the KVO feedback loop that pinned Claude Usage at 100 % CPU. Observers are removed when status items are rebuilt.
7. **No animation and no 1 Hz tick.** Relative times are computed when the menu opens, or when a refresh lands while it is open.
8. **Menu lifetime.** The menu is built in `menuNeedsUpdate(_:)` and its row views are released in `menuDidClose(_:)`.

## 4. Data sources

### 4.0 PathGuard: an allowlist, not a denylist

- **Claude:** `configDir` must resolve to exactly `~/.claude`.
- **Codex:** `codexHome` must resolve to exactly `~/.codex`.
- **Both spellings are checked.** Before and after symlink resolution, the path is rejected if any component starts with `.claude-` (except `.claude-plugin`, which every plugin has) or `.codex-client`, in any letter case (APFS is case-insensitive, so `.Codex-Client` is the same folder). Names are compared by Unicode case folding, because APFS also takes `ſ` for `s` and three more characters for ASCII letters. Every Unicode character was tried against the names RingBar looks out for on 23 Dec 2026, and the two agree on all of them.
- **Every other path RingBar is given is checked too.** `PathGuard.touchesClientAccount` tests a path as written (so `.codex-client/../x` counts; typed paths are made absolute as strings, because Foundation normalizes relative ones), standardized, and with the symlinks of its existing part resolved, so it also covers files that don't exist yet. The config file (`--config`, `RINGBAR_CONFIG`) is never read, created or written inside a client account folder, and `bankedResets.codexBinary` can't point into one (a validation error; such a binary is never launched).
- **Fixed inputs are canonical.** Every fixed input must resolve to *exactly* its canonical location under the allowed root: usage-guard `state.json`, the T3 `settings.json`, the T3 logs folder and `sessions/`. A symlinked parent or leaf (e.g. `~/.claude/usage-guard → ~/.claude-client/…`, or `state.json → .credentials.json`) is refused, and nothing looks behind it: `FileStat.lstat(_:under:)` stops at the first link on the way. The URLs of these places are made with `isDirectory:`, because `appendingPathComponent` asks the file system if it isn't told.
- **Leaf files.** Every discovered file and folder is checked with `lstat`, and symlinks are skipped. Reads use `open(O_NOFOLLOW)`, `fstat` (regular file only) and bounded `pread`.
- **Other writes.** The reset-news cache, the list of paused sources and the sign-in script go through `FileWrite`: it opens each folder below the home folder without following links, writes a draft and renames it into place, so a link planted anywhere on the way stops the write.
- **Config writes.** RingBar's own writes refuse to follow a symlinked config file.
- **Defence in depth.** `PathGuard` runs in config validation **and** again inside each source before opening anything.

### 4.1 Sources shipped tonight

| Source id | Provider(s) | Reads | Maps to |
|---|---|---|---|
| `usage-guard` | claude, codex, copilot, antigravity | `~/.claude/usage-guard/state.json` (≈9 KB), decoded into a struct that **only has** the keys `claude`, `codex`, `copilot`, `copilot_fetched_at`, `antigravity`. Each lane decodes on its own, so a malformed lane can't make the others unreadable | **claude/codex:** `seven_day{pct, resets_at}` and `observed_at`; the window is `[resets_at − 7 d, resets_at]`. **copilot:** `pct`, `resets_at` (1st of the month, 00:00 UTC), `copilot_fetched_at`, `plan` and `unlimited`; the window is the calendar month in UTC. **antigravity:** no timestamp, so unknown ("cache has no reading time") |
| `t3-logs` (opt-in since review 03) | claude | `events.*.log` in `~/.t3/userdata/logs/provider`. Only events newer than the last change to `settings.json` are trusted (when that cutoff moves, the reader's cached candidates are dropped and every candidate is checked against it again), and only if `~/.t3/userdata/settings.json` binds the instance to personal `~/.claude` under the rules in §4.2 | **Candidate lines:** both substrings `"rate_limit_event"` and `provider-instance:<instance>:thread:`, ≤ 16 KB. **Validation:** the full envelope is decoded and checked: `[ISO8601] TAG: {json}`; `provider == "claudeAgent"`; `kind == "protocol"`; `providerSessionId` starts with `provider-session:provider-instance:<instance>:thread:`; `event.payload.type == "rate_limit_event"`. **Reading:** `rate_limit_info.unifiedWindows.seven_day{utilization 0–1, resetsAt epoch}`; `observedAt` is the line timestamp |
| `rollouts` | codex | `~/.codex/sessions/<y>/<m>/<d>/rollout-*.jsonl` | **Candidate lines:** containing `"rate_limits"`, ≤ 64 KB. **Validation:** `type == "event_msg"`, `payload.type == "token_count"`, and `payload.rate_limits` is an object whose `limit_id` is `"codex"` or absent (Spark buckets are skipped). **Reading:** the window with `window_minutes == 10080`, whether in `primary` or `secondary` (on `prolite` it is `primary`). The window is `[resets_at − window_minutes, resets_at]`; `observedAt` is the event `timestamp`; `plan_type` is the plan |
| `statusline` (opt-in) | claude | `~/.claude/ringbar-statusline.json`, at most 64 KB. Fields: `observed_at`, `used_percent` (0–100), `resets_at`. Epoch seconds, epoch milliseconds or ISO-8601. A torn file keeps the last good copy; a symlink is refused | The weekly window is `[resets_at − 7 d, resets_at]`. Missing file: the other configured sources stand. Not in the default source list |
| `fixture` | fixture | config | Demo, tests, snapshots |

**T3 probe.** On first sight of a log, the T3 source reads only its last 64 KB. If no `provider-instance:<instance>:thread:` line is there, it records a cursor at EOF and moves on, under its own budget of 64 files and 4 MB. Most busy logs belong to other instances, and personal Claude threads emit a `rate_limit_event` only at the start of each user turn. Without the probe, a cold start spent its whole budget on irrelevant files. Appended bytes are still scanned later, so a thread moved onto the personal instance is noticed. Only a whole line in the exact T3 event shape (`[ISO8601] TAG: {json}`, TAG 1–16 word characters; every line in this Mac's logs on 15 Nov 2026 was `NTIVE`) whose top-level `providerSessionId` names another instance proves a file belongs to someone else; blank lines, footers, conversation text, look-alikes and a tail inside one long line prove nothing. A log whose last 64 KB are another instance's (a thread moved away) is left to its appends, so its older readings for this instance aren't searched. Such a tail is extended backwards in 64 KB steps (up to 256 KB), and if it is still inconclusive the file is scanned (revision 5).

**Missing resets.** A missing reset field yields a reading without a window. The provider applies `resetFallback` if configured; otherwise usage shows without pace.

**Validation at extraction.** Every candidate line passes `ReadingValidator` before it can become a file's or a source's retained best. A future-dated or out-of-range event can neither win nor move the discovery floor.

**Reading budgets and rules (rollouts and T3 logs)**

| Rule | Rollouts | T3 logs |
|---|---|---|
| Which files | Newest day folders by date, walking years → months → days across boundaries, up to the 62 newest (about two months; until revision 5 it was 8). A resumed or long-running session keeps appending to the folder of the day it started, so files are chosen by mtime, not by folder. That is a supported-history limit: a session resumed from further back isn't read, though any newer session reports the same account-wide usage | All `events.*.log`, sorted by mtime |
| Skip | Files older than `maxAge` | Files older than `maxAge` or than the accepted reading |
| Per refresh, first read | Up to 16 files and 8 MB | Up to 12 files and 8 MB |
| Per file, first read | Tail of 512 KB, extended backwards in 512 KB steps up to 4 MB until a valid event is found; the partial first line is discarded | Tail of 1 MB, extended up to 4 MB in the same way |
| Later reads | Only bytes appended after the retained offset (offset = end of the last complete line). If the file grew by more than the tail budget, the new tail is searched first and any gap before it is walked backwards, including across later polls, until a newer record is found or the gap is exhausted. The gap is not marked done unread | Same |
| Replaced or truncated file | Re-read from scratch when the inode changes, the size shrinks below the previous size, or the size is unchanged but the mtime changed | Same |
| UTF-8 | Lines split at `\n` bytes before decoding, so a cut never lands mid-sequence | Same |
| Retained | The best candidate per file, for unchanged files | Same |

When a budget stops the search, the snapshot says "search budget reached" rather than "no usage".

### 4.2 Opt-in CLI sources

| Source | Read |
|---|---|
| `app-server` | `codex app-server --stdio` → `account/rateLimits/read`; extracts the weekly Codex pool |
| `copilot-api` | `gh api /copilot_internal/user`; extracts the premium-interactions quota and UTC calendar month |
| `grok-billing` | `grok agent stdio` → `_x.ai/billing`; extracts the billing-period bounds and percent used |
| `agy` | `agy usage --output-format json` from 1.6.2, `agy -p /usage --output-format json --print-timeout 30s` from 1.5; extracts grouped weekly and five-hour quotas |
| `claude-cli` | `claude -p /usage --output-format json` in safe mode; extracts the five-hour session, the week and the per-model weeks |

All five are opt-in and throttled to one usage request per 900 seconds and account. The runner supplies a limited environment: the identity and locale allowlist, `TMPDIR`, a minimal `PATH`, `NO_COLOR=1` and `TERM=dumb`. It checks the resolved executable and working directory against `PathGuard`. The command is looked up again for every call, so an update that replaces it or a later installation needs no restart. Codex uses the personal `~/.codex` for both `CODEX_HOME` and the working directory.

Antigravity updates itself, so its version is checked before every call: major version 1 with minor 5 or later. The command must report `SUCCESS`, command name `usage`, zero turns and zero tokens. A reply that shows a turn or tokens revokes the last reading and pauses the source for a day; a timeout or a reply that can't be verified only backs off. The most-used active weekly bucket supplies the headline. Its group name is the plan, so a group switch re-baselines the window. A full weekly bucket resetting within 30 minutes of seven days away is pending. An all-pending reply shows full allowance with no window. A group's detail line highlights any exhausted five-hour or weekly quota and its reset time.

**Links.** macOS counts what a command reads as RingBar's reading, so a file in a protected place makes it ask for access in RingBar's name. While that question is open, tccd holds back every other app's request for the same permission. On 23 Dec 2026 that stopped OrbStack, and with it Docker, on a Mac whose screen was locked, for 4 h 44 min. Which files the commands read was measured the same day by running them in a sandbox that kills whatever touches a folder:

| Command | Follows links in |
|---|---|
| `claude -p /usage` 2.1.345, also with `--safe-mode` | `~/.claude`: `skills`, `agents`, `commands`, the settings and more, four levels down. No option prevents it: without skills there is no `/usage` |
| `agy usage` | `~/.gemini`, `~/.agents` |
| `grok usage --json` | `~/.agents`, `~/.claude/skills` |
| `codex app-server`, `gh api`, `claude --version`, `claude auth status` | none seen in ten runs or more (`gh`: one) |

`agy` and `grok` read them in the background, in some runs and not in others. `ProtectedLink` therefore resolves the links in those folders before each start, as text, and stops before the first protected place without looking at it. A folder given only by its number (`/.vol/…`) counts as one, because the text doesn't say which folder that is. A drive is known by its place in `/Volumes`; one that somebody mounted elsewhere isn't recognised. If it finds one, the command isn't started and no back-off begins; the next call that is due looks again. A link into a client account's folder is refused the same way, unread. Claude's data folders (`projects`, `sessions` and four more) are left out, because the command doesn't look through them, unless a link such as `skills → .` makes them skills. Running the commands in a sandbox that forbids those places wouldn't be a safe replacement: macOS evaluates [its own policy before the process's](https://bdash.net.nz/posts/sandboxing-on-macos/), so it might still ask.

T3 may omit its built-in `claudeAgent` instance. RingBar binds it to the personal `~/.claude` only when no other Claude-driver instance is listed. Present malformed lists or entries revoke the source, as do invalid settings on a listed Claude instance.

Claude `oauth` remains deferred. It would require direct credential access and additional usage endpoint requests.

## 5. Windows and pace maths

### 5.1 Windows are concrete intervals

Every reading resolves to `window = [start, end]` with `duration = end − start` in seconds.

| Kind | Rule |
|---|---|
| Fixed-length (Claude 7 d, Codex `window_minutes`) | `start = end − length`, an exact number of seconds, so DST is irrelevant |
| Calendar month (Copilot) | `start` = the 1st 00:00 UTC of the month before `end`, which gives February 28/29 days |
| Recurring local fallback (`resetFallback`, used only when a source has no reset time) | E.g. `"SUN 10:00 Australia/Brisbane"` or `"MONTH 1 00:00 UTC"`. `end` = the next matching local time after `observedAt`; `start` = the previous matching local time. **Calendar-week policy:** on a DST change week the duration is the real 167 or 169 h. A nonexistent local time resolves forward (`.nextTimePreservingSmallerComponents`); a repeated one takes the first occurrence. Brisbane has no DST, so JK's Claude fallback is always 168 h |

Validity rules:
- Expiry uses the **exact** instant: when `now ≥ end`, the reading is expired and the segment becomes unknown ("reset at 10:00, waiting for a fresh reading").
- Display strings round to the minute.
- Two readings describe the same window if their ends are within 300 s; Claude reports `09:59:59.936` in one source and `10:00:00` in another.

### 5.2 Ratio, labels, shade

With `u = used`, `e = elapsed(observedAt) = clamp((observedAt − start)/duration, 0, 1)` and `g = graceFraction` (default 0.03):

```
ratio = u / max(e, g)
```

- **The ratio is the raw burn rate once `e ≥ g`.** After the first 3 % of the window (~5 h of a week), `ratio` equals `used/elapsed`, so the thresholds keep their run-out meaning exactly. Before that, the denominator floor damps early bursts, and **usage at or below 3 % of the allowance can never shade**. That is the brief's absolute grace: 2 % after 1 % elapsed gives 0.67, which is clear.
- **Pace is judged at the reading.** A stale reading is a lower bound on usage; comparing it with today's elapsed time would drift toward "under". Staleness is shown separately (§6).

**Grace has two roles** (`g = graceFraction`):
1. **Denominator floor.** The ratio uses `max(elapsed, g)`, so early bursts aren't amplified.
2. **Lead gate.** A subscription is only *Over* once its lead `used − elapsed` exceeds `g` (3 points). The tint fades in with `smoothstep((lead − g)/g)` over the next 3 points.

Label and tint therefore switch together, and a 1–3 point lead reads "On pace (+2 pts ahead)" with no colour. The gate is fully open once a threshold implies a lead of 6 points or more: red from about 18 % of the window, orange from about 40 %. From those points the thresholds keep their exact run-out meaning. v0.2 keeps these defaults; the reason is in [DECISIONS.md](DECISIONS.md).

| Label | Rule | Default |
|---|---|---|
| Room to burn | `e − u > g`, `catchUp ≥ burnFrom` and `e < 1` | `burnFrom = 1.5` |
| Under pace | `ratio < onPaceFrom` without Room to burn | 0.9 |
| On pace | otherwise, unless Over or Far over applies; shows "(+N pts ahead)" when the lead is within the grace | — |
| Over pace | lead > `g` and `ratio > yellowAt` | — |
| Far over | lead > `g` and `ratio ≥ redAt`, or `u ≥ 1` while the window is open ("used up as of the reading") | — |

| Threshold | Default | Meaning (once the gate is open) |
|---|---|---|
| `yellowAt` | 1.0 | the pace line |
| `orangeAt` | 1.15 | would run out with 13 % of the window left |
| `redAt` | 4/3 (1.3333) | would run out with **25 %** left, the brief's "far over" |

PROMPT.md's example JSON had 1.25 and 1.6; 1.6 means 37.5 % left, so the prose wins (open question in DONE.md).

**Shade** (continuous; `p = ratio`)
- **Hue:** piecewise-linear sRGB from yellow (at `yellowAt`) through orange (at `orangeAt`) to red (at `redAt` and beyond).
- **Alpha:** `orangeAlpha · smoothstep(yellowAt, orangeAt, p)` up to `orangeAt`, then linear to `redAlpha` at `redAt`, then flat. The result is multiplied by the lead gate above.
- **Per-appearance stops:**

  | Appearance | `orangeAlpha` | `redAlpha` | Why |
  |---|---|---|---|
  | Light | 0.35 | 0.85 | — |
  | Dark | 0.55 | 0.9 | a weaker orange turns muddy brown on a dark bar |

- **Monochrome:** the light alpha stops in black, on a template image.

| Colour | Dark menu bar | Light menu bar |
|---|---|---|
| Yellow | `#FFD60A` | `#D9A400` |
| Orange | `#FF9F0A` | `#EB7A00` |
| Red | `#FF453A` | `#D92D20` |

### 5.3 Room to burn and projections

The catch-up multiple is `(1 − u) / max(1 − e, 1e-6)` for `u < 1`, and zero when used up. It measures the rate needed to finish the allowance relative to the even pace. The burn indicator fades in over the next grace band using `smoothstep((e − u − g) / g)`. Its position scales logarithmically from `burnFrom` (1.5) to `burnStrongAt` (3.0).

For Room to burn, once `e ≥ g`, the row projects `max(0, 1 − u / e)` unused at reset. A detailed row can read “Room to burn · 5× pace to use it all” and “At this rate ~72% goes unused.” The short row says the same as time: “4.3 days under pace · ~72% unused.”

**Run-out projection**
- **Shown only for Over and Far over.** It uses the **raw** rate and needs `e > 0` and `e ≥ g`; otherwise it reads "too early to project".
- **Formula:** `runOutAt = start + duration · e / u`, shown when `runOutAt < end` as "runs out ~Thu 14:20 · 1d 20h before reset".
- **Used up:** `u ≥ 1` shows "used up as of the reading".
- **Stale readings:** the projection says "at the reading's rate". If `runOutAt` has already passed, it reads "projected run-out ~Tue 09:10 has passed (reading 3 h old)".

## 6. Freshness, missing data, stabilizer

**Freshness bands**
- **Fresh:** `age = now − observedAt ≤ staleAfterMinutes` (default 30). Drawn normally.
- **Stale:** up to `maxAgeMinutes` (default 720). The fill is drawn at 55 % alpha, the shade at 60 % of its alpha, and the dropdown says "stale · 3 h old" with "elapsed **at reading**".
- **Unknown (grey):** older than that, no `observedAt`, or an expired window. The dropdown carries the reason.
- **Errors:** a transient source error (file missing mid-replace, unreadable JSON) keeps the last good reading, which still ages through the bands above; the row adds "Last refresh: …".
- **Revocation:** a source whose *account binding* fails returns `revoked`. That happens when the T3 instance is no longer bound to `~/.claude`, or the binding is malformed. Its retained data is dropped, and the coordinator drops an accepted reading that came from that source.
- **Shared plans** (`SharedPlan`, since 23 Dec 2026): a Codex reply or rollout line on a team, business, enterprise or education plan gives no reading and no credits, and the controller refuses to spend on one, by hand as well. `GrokOwner` does the same for all four Grok formats: the usage reply, the billing reply, Grok Bot's cache and the session files. A part that is marked as a team's is left out; a personal limit next to it still counts. When only a team's is left, RingBar doesn't ask for it in another way.
- **CLI failures** (since 23 Dec 2026) never switch a source off until the next reload. They back off from 15 minutes to about an hour; a wake or a manual refresh asks again at once. Only a reply that reports a model turn, tokens or a cost revokes the source, for a day. Every reply is checked for that before anything else is read from it, also what a failed command prints. The pause is kept in `~/Library/Application Support/RingBar/paused/<source>.json`, so a reload, a relaunch or another build doesn't end it. Each source has its own file, so two that stop at the same moment can't undo each other. Both streams of the first call count as evidence of work; a non-blocking lock next to the pause file covers the check, call and pause write, and an older pause cannot shorten a newer one. Reload carries newer controller facts into the shared source cache, unchanged credit counts retain known unexpired dates, and a manual refresh that joined a poll follows up on skipped calls within the 60-second spacing rule.
- **A reading past the age limit** stays visible as a floor ("at least 50% used") while its own window is still open, since usage can't fall within one.

**Missing reset:** if there is no reset time and no `resetFallback`, the fill is shown (usage is known) with no pace shade; the dropdown says "reset time unknown".

**Unlimited** (Copilot `unlimited: true`): a full fill, no shade, note "unlimited".

**Stabilizer** (adapted from Gordon Beeming's codex-bar `UsageSnapshotStabilizer`, MIT, credited in `THIRD_PARTY_NOTICES.md`), per subscription, in memory:
- **Inputs:** let `T` be the accepted reading and `N` a new candidate with `N.observedAt > T.observedAt`. Repeated observations never count.
- **New window:** `N.end − T.end ≥ duration / 2` (the reset moved forward by at least half a window). Accept immediately.
- **Plan change:** accept immediately.
- **Same window** (ends within 300 s) and `N.used ≥ T.used − 0.10` (inclusive): accept.
- **Needs confirmation**: a drop of more than 10 points in the same window, **or** any window that differs from `T`'s by more than 300 s without advancing by half a duration (a backwards reset, or a partial shift):
  - It is held, and `T` stays displayed with a note "holding a drop to N % (k/3)".
  - It joins the pending sequence `P` if `P` has the same window and `|N.used − P.last.used| ≤ 0.03`; otherwise `P` restarts at `N`.
  - When `P` reaches 3 distinct observations, its newest reading is accepted.
- **Expiry wins:** if `T`'s window ends, `T` stops being displayed regardless of the hold.

## 7. Icon

**Selection.** A ring can contain up to 12 subscriptions. The icon shows up to `icon.maxSegments` (1–4, default 4). Pinned subscriptions fill slots first. In `attention` mode, the remaining slots go to used-up subscriptions, then those with visible pace indicators, calm readings, unpaced readings and unknowns. Within a tier, a segment shown last time gets a 0.15 score bonus. In `position` mode, config position fills those slots. Both modes draw the chosen subscriptions in config position order. `--dump` uses this same selection without a previous icon.


```
         ╭──── seg 0 ────╮╭──── seg 1 ────╮      2 segments, 60° gap at the bottom.
       ╱ █████████████████│████████        ╲     Fill = remaining, anchored at each side's
      │ ██   ░ pace ░░░░░ │ ░░░░░░░    ░░░  │    bottom (outer) end, so both drain toward
      │ ██   ░ wedge ░░░░ │ ░░░░░░░    ░░   │    the bottom like two falling levels.
       ╲ ███             │             ███ ╱     Inner wedge per segment = pace shade.
         ╲██           ╱   ╲           ██╱       Divider = cleared radial line.
```

**Geometry** (points; one ring is an 18 × 18 pt canvas)
- Outer radius 8.0, ring width 2.5, **stroke-centre radius 6.75**, inner radius 5.5. The pace wedge runs from the centre to radius 4.9.
- Gap: 60° centred at the bottom (`icon.gapDegrees`, 20–120). Sweep = `360° − gap`.
- Segment `i` of `N` (1–4): segments are ordered by `position`, which is normalised to `0…N−1`. Segment `i` spans clockwise from `θ₀ − i·sweep/N` to `θ₀ − (i+1)·sweep/N`, where `θ₀ = 270° − gap/2` (the bottom-left end, measured counter-clockwise from +x). With two segments, seg 0 (Claude) is the left half and seg 1 (Codex) the right half.
- **Dividers:** `N − 1` radial strips, 1.0 pt wide, cleared with the `.clear` blend mode through the ring and the wedge, so the divider is the actual menu bar background.
- **Track:** the full segment arc (dark: white α 0.22; light: black α 0.16).
- **Fill:** `clamp(remaining) × span`, in the subscription colour, butt caps.
  - Anchoring (`icon.fillAnchor`):
    - **`outer` (default):** each segment **empties from its highest point first**, like liquid. A side segment anchors at its lower end. A segment centred on top (`N` odd, including a single-subscription ring) keeps two equal pieces at its two ends and empties from its centre, so a one-segment ring drains from the top on both sides.
    - **`clockwise`:** every segment fills clockwise from its start.
  - Tiny fills (1 % of a quarter segment ≈ 0.09 pt) are allowed to be invisible; no minimum is invented.
- **Unknown:** a dashed track (dash 1.4, gap 1.1 along the stroke centre; dark: white α 0.45, light: black α 0.38), with no fill and no wedge.
- **Stale:** fill α 0.55 and wedge α × 0.6.
- **Several rings:** side by side with 3 pt spacing in one item (`layout: "combined"`, default), or one item per ring (`"separate"`).

**Rendering**
- `RingRenderer.render(model:scale:) -> CGImage` draws in device pixels with CoreGraphics. The app calls it on the MainActor, only when the render key changes; `--dump` prints the measured cost.
- The app wraps the 1×, 2× and 3× images as `NSBitmapImageRep`s in one 18 pt-high `NSImage`, with `isTemplate = monochrome`.
- Colour mode uses the explicit `isDark` appearance.

## 8. Dropdown

The menu is built on open with one section per ring. Rows sort by attention tier, score fraction bucketed in tenths, then config position. Open rows update in place.

Each subscription is one custom AppKit row (`RingBarUI.SubscriptionRowView`), 320 pt wide, with a measured height:

```
● Claude Max 20x                                        9% used
  ▕██████████████████████████████░░░│░░░▏    remaining bar; │ = expected remaining (1 − elapsed)
  91% left · 8% of week elapsed · Under pace
  Resets Sun 8 Nov 10:00 · in 6d 11h
  usage-guard cache · 2 min ago
```

- **Bar tick:** the remaining bar's tick sits at **`1 − elapsed`**, the remaining fraction an on-pace account would have. Fill short of the tick means over pace. The bar background takes the pace shade.
- **Over / Far over:** the status line reads "Over pace (+6 pts ahead)", and the projection has its own line: "Runs out ~Thu 14:20, 1d 20h before reset" ("Used up as of the reading", "Projected run-out ~Tue 09:10 has passed" or "Too early in the window to project a run-out" when those apply). One combined line wrapped mid-phrase in the 320 pt row.
- **Stale:** "… of week elapsed at reading", and "· 3 h old (stale)".
- **Unknown:** "No reliable reading — <reason>", in secondary colour.
- **Config errors and warnings** appear above the rings as wrapped rows as wide as the subscription rows: "Config error: …; using built-in defaults" or "…; using the last good config". Monochrome Icon is disabled while a fallback config is in use.
- **Footer:** Refresh Now (⌘R) · Monochrome Icon (✓) · Open Config… · Reload Config · Quit RingBar (⌘Q).
- **Accessibility:** each row's accessibility label is its full text. The status item's label lists remaining and pace per subscription.

### 8.1 Keyboard and the way back (added 23 Dec 2026)

RingBar has no visible main menu, but macOS still looks for shortcuts in `NSApp.mainMenu`. Without one, ⌘C and ⌘V don't work in a Settings field and ⌘W doesn't close the dashboard. `RingBarDashboard.MainMenu` supplies it. Its dashboard actions are off unless the dashboard has the keyboard.

`DashboardModel.place` is the page, profile, limit and account on screen. The view reports each change of place, whoever made it, and the model keeps the last 50 with their scroll offsets. Back restores all of it. A click, a shortcut and a link in the menu therefore share one trail.

## 9. Config

**Location:** `~/Library/Application Support/RingBar/config.json`. A default is written on first run if absent. Apart from the banked-reset history (§15), it is the only file RingBar writes. A file that disappears after a good load is not recreated: RingBar keeps the last good config and reports the missing file, so a deleted or half-saved file never silently replaces the settings in use. `--config <path>` (or `RINGBAR_CONFIG`) overrides the location for testing, and `--demo` uses built-in fixture rings and reads no sources.

The repo ships `config.example.json`, which includes a disabled `extras` ring.

```json
{
  "version": 1,
  "rings": [{ "id": "personal", "label": "Personal", "enabled": true, "subscriptions": [
    { "id": "claude-personal", "provider": "claude", "label": "Claude Max 20x", "color": "#D97757",
      "position": 0, "configDir": "~/.claude", "resetFallback": "SUN 10:00 Australia/Brisbane",
      "sources": ["usage-guard"] },
    { "id": "codex-personal", "provider": "codex", "label": "Codex $100", "color": "#10A37F",
      "position": 1, "codexHome": "~/.codex", "sources": ["rollouts", "usage-guard"] } ] }],
  "pace": { "graceFraction": 0.03, "onPaceFrom": 0.9, "yellowAt": 1.0, "orangeAt": 1.15, "redAt": 1.3333 },
  "refreshSeconds": 300, "staleAfterMinutes": 30, "maxAgeMinutes": 720,
  "monochrome": false, "layout": "combined",
  "icon": { "gapDegrees": 60, "fillAnchor": "outer" }
}
```

**Validation.** Errors reject the file. If a last good config exists it is kept; otherwise the **built-in default** is used in memory and the file is not overwritten. Warnings are listed in the menu.

| Area | Rules |
|---|---|
| Rings | At least one enabled ring; unique ring ids; subscription ids unique globally; **1–12** subscriptions per enabled ring; positions unique (missing positions use array order) |
| Providers and sources | Known provider. A source id this build can't use (deferred, unknown, or valid only for another provider) is a **warning** and is skipped, so a config written for another RingBar build keeps its rings; a subscription left with no usable source gets its own warning. (Until revision 5 these were errors that discarded the whole file.) |
| Values | `color` is `#RRGGBB` or `#RRGGBBAA`; every number finite |
| Ranges | `refreshSeconds` 60–3600; `graceFraction` 0–0.5; `0 < onPaceFrom ≤ yellowAt < orangeAt < redAt ≤ 10`; `1 ≤ staleAfterMinutes < maxAgeMinutes ≤ 10080`; `gapDegrees` 20–120 |
| Strings | `resetFallback` must parse; `t3Instance` must match `[A-Za-z0-9_-]+` |
| Paths | Checked by `PathGuard` (§4.0), including `bankedResets.codexBinary`, `antigravity.binary` and the config file's own location |

**Unknown keys** (a misspelt `"monochorme"`, `rings[0].subscriptions[1].colour`) are warnings naming the key's path; keys starting with `_` or `$` are treated as comments. A test keeps the list of known keys equal to what the config types encode.

**Load errors** say what is wrong: a symlink, not a regular file, over 1 MB, unreadable, empty, or a JSON syntax error with its line and column. An unknown choice lists the valid values, a type error names the expected type, and a missing key names where it was expected.

**Monochrome toggle (the only write to the config).**
1. Re-read the file. If it no longer parses, has validation errors (RingBar is then showing a fallback, so the flip would change nothing visible), or changed since load (size, mtime), reload instead of writing.
2. Patch only the `monochrome` key of the parsed JSON object.
3. Write atomically, and never through a symlink.

## 10. Credentials and safety

- **No credential reads tonight.** RingBar uses the vendors’ own CLI sign-ins for opt-in network queries. Local usage sources open only their validated log and cache files.
- **What is read:** usage percentages, reset times, plan names and timestamps, decoded through structs that contain nothing else. The usage-guard file's client lanes and conversation content are never decoded. Of another T3 instance's log lines, only the top-level `providerSessionId` is decoded, so the probe can rule that log out (§4.1); their usage and conversation are never read.
- **Logs** use `os.Logger`: config problems at notice level and nothing else. They never contain file contents or tokens.
- **What RingBar writes:** its own config file (§9) and, only when banked resets are on, `banked-resets.json` and `banked-resets.lock` in `~/Library/Application Support/RingBar`, at that fixed place whatever `--config` says (§15). Nothing goes to `~/.claude`, `~/.codex`, `~/.t3` or any Keychain item. There are no launch agents, and no login item unless "Open RingBar at login" is switched on (`SMAppService.mainApp`, only for a copy in Applications).

## 11. Testing, snapshots, measurements

**Unit tests** (swift-testing, `swift test`)
- **Pace:** ratio, the denominator floor, labels, thresholds, the shade's continuity and endpoints, and projection policy (too early, used up, past projection).
- **Windows:**
  - fixed, monthly (including February), and the recurring fallback;
  - Sunday 09:59 and 10:00:01 Brisbane;
  - the Sydney DST week (167 h);
  - exact expiry vs display rounding.
- **Geometry** for 1–4 segments: angles, order, anchors and dividers.
- **Bar tick** at 20 % and 80 % elapsed.
- **Config validation:** every rule, plus forbidden and non-allowlisted paths (trailing slash, `..`, symlinks in both directions).
- **Freshness bands, future timestamps, no-regression rule, stabilizer sequences.**
- **Source parsers** against synthetic fixtures in the real formats: a client lane present but ignored; a spoofed `rate_limit_event` substring in a conversation line; a split last line; a Spark bucket; a month boundary; a truncated file.

**Snapshots** (`swift run RingBarSnapshots`)
- `screenshots/icons/<N>seg/<state>-<appearance>-{1x,2x,3x,8x}.png`: N 1–4 × under/on/over/far-over × light/dark, on a menu-bar strip.
- Extras:
  - independent remaining values (0, 1, 50, 99, 100 %);
  - mixed states (unknown, stale, pace) within one ring;
  - monochrome;
  - `clockwise` vs `outer` anchoring;
  - two combined rings.
- `screenshots/contact-sheet.png`.
- `screenshots/dropdown-{light,dark}.png`, from the real row views. A live screenshot needs a Screen Recording prompt, which is out of bounds overnight.
- README images (revision 5): `hero-{light,dark}.png` (the ring in a menu bar with system items and its dropdown open), `legend-{light,dark}.png` (an annotated ring) and `pace-states-{light,dark}.png` (one half in each state). They use a coherent demo week (Wed 4 Nov 2026 22:00 Brisbane) with real source names.

**Measurement**
- Launch `build/RingBar.app` with a **repo-local test config** (`--config`, which writes nothing under `~/Library`) pointing at the real default sources.
- Sample `ps -o rss,time` at start, 1 min and 10+ min idle, and include a menu-open and a Reload Config.
- Report RSS and CPU-seconds deltas. Targets: < 25 MB RSS and < 0.05 % average CPU, both hypotheses until measured.
- Quit only RingBar's own pid.

## 12. Delivery checklist (from PROMPT.md)

- [x] `swift build`, `swift test` green (123 tests).
- [x] `RingBarSnapshots` PNGs, contact sheet and dropdown mock (153 PNGs).
- [x] `build/RingBar.app` runs (macOS 15+, no Dock icon); the live menu was exercised with `--exercise-menu`.
- [x] Measured idle CPU and footprint (DONE.md).
- [x] `config.example.json`.
- [x] README (what, run, data sources, credential rules).
- [x] `THIRD_PARTY_NOTICES.md` (Gordon Beeming MIT).
- [x] Sol reviews `01-design`, `02-mid-implementation`, `03-pre-done`, each with dispositions.
- [x] DONE.md: works / doesn't, how to run, data-source findings, screenshots list, open questions.
- [x] Local commits only; no push, remotes, notarisation, login items, `/Applications` installs or sudo.

## 13. Decisions that were open, and what is still unresolved

Resolved in v0.2. The write-up is [DECISIONS.md](DECISIONS.md).

1. **Pace.** Yellow 1.0, orange 1.15, red 4/3. The example JSON's 1.25 / 1.6 was rejected because red would mean 37.5 % of the week still left.
2. **Grace.** 0.03, as both the denominator floor and the 3-point lead gate.
3. **Icon.** 60° gap, `outer` anchor.
4. **Claude freshness.** Opt-in local statusline file. OAuth stays unimplemented.
5. **T3 logs** stay opt-in.
6. **Profiles.** Personal and Work group subscriptions for reporting. Local readers stay within the macOS account’s allowed roots.
7. **Antigravity and Grok** support optional usage sources. See the current [provider list](../README.md#data-sources) and [dashboard guide](INSIGHTS.md).

**Still true:** Copilot's monthly window sits beside weekly windows; the dropdown says "of month elapsed". Claude.ai web usage is invisible until some local file on this Mac records it.

## 14. Celebrations (added 2 Nov 2026 at JK's request)

Full-screen, click-through reactions like Gordon Beeming's apps. They use his MIT **MacReactions** package, pinned to `0.1.0` and credited in `THIRD_PARTY_NOTICES.md`.
- **Windows:** SpriteKit windows at screen-saver level, created on the first play and closed when idle.
- **Cost:** nothing while no effect runs. Reduce Motion follows the system setting by default.

**Reworked 23 Dec 2026:** every moment has its own scene, and every scene belongs to a lab. The README lists them.

**Triggers** (decided in `RingBarCore.CelebrationDetector` from two consecutive readings of one limit, with `ResetLog`'s rules, so a celebration and the Resets page never disagree):

| Kind | Rule |
|---|---|
| `weeklyReset`, `monthlyReset` | The window ended when it was due. Reported up to 12 hours late |
| `shortReset` | The same for a window of a day or less, within 30 minutes, and only if at least 25% had been used |
| `surpriseReset` | The allowance started over before it was due, and no manual reset paid for it or an announcement explains it |
| `bankedReset` | An early reset that a manual reset paid for, or RingBar's own successful consume (its effect on the next reading is not announced again for 15 min) |
| `out` | 99.5% or more used. Said once, re-armed by a reset or by falling below 97.5% |
| `overPace` | Status crosses into Over or Far over. Said once more, as `far`, if it goes on to Far over. Both re-arm only after the limit is back under pace, or on pace at least 1 point behind the line, or in a new window. Not for windows of a day or less |

**Early or manual?** The numbers look the same. When an account's manual resets are being counted, an early reset is held back until a count newer than the reset arrives (the app asks for one), or 90 s have passed. `credit_counts` keeps every count (about one per 15 minutes, some 2 MB a year). Repeats are joined in time order when they are read, so a count that arrives late rebuilds the intervals on both sides of it; sparse replies keep the expiries known before them. Rows that builds from the morning of 23 Dec 2026 had joined (`seen` later than `at`) stand for a count at both ends. `ResetLog.attribute` matches over whole credit intervals before cutting the requested range, preserving subscription ids that contain colons: different limits starting together can share a credit, two drops of one limit cannot, and a known reset time must fit the spend interval. A fall inside a window has no known time, so its two readings must share some time with the spend interval, and with those of another limit to count as one reset. Before and after take two separate counts. A count may be up to 5 s off its reading, or a quarter of the time between the two readings if that is shorter.

This holds for every lab in `ProviderKind.hasManualResets`. Claude's and Antigravity's manual resets refill the allowance and leave the window where it was, so they show as a fall inside one window. The count belongs to the account: `QuotaInsight` carries it on every limit, because Antigravity shows its model groups and no line of its own. Both `/usage` replies leave the resets out when there are none, which older versions do too. So a reply has one of three results (`ManualResetReport`): a count, nothing about resets, or something unreadable. Nothing means none only after the account has shown a count, which `ThrottledReading` remembers across a config reload and the recorded counts bring back after a restart. After something unreadable the last count stands, with the time it was made.

When there is no count from both sides, or the difference may be a lapse, nothing is claimed: the event is a plain weekly reset with an `ahead`, the card and the log say "early reset", and no notification is sent. An announcement around that time settles it.

**Rules**
- A window that ends within ten minutes of its due time (or 0.2 % of its length, if that is longer) ended on time; anything before that is early.
- A fall that the next readings take back within the hour (or a tenth of the window, if that is shorter) was a misreading and leaves no trace in the log.
- Stale or unknown readings never trigger anything. The first reading of a limit only sets the baseline. After a restart the baseline is the last recorded reading, so a reset that happened in between is still noticed; what was already empty stays quiet. What had been said about the pace of a window that is still open is worked out again from its recorded readings (`HistoryStore.paceArming`), by the same rules, so a restart neither repeats a storm nor misses that rain became one. The coordinator reads nothing until the history has been read, also when the menu is opened first.
- Per refresh there is one event per account: the rarest kind, a storm before rain, then the longest window. A surprise that restarts the week and the 5 hours is one surprise.
- `CelebrationQueue` holds at most three, rarest first, and a later event about a limit replaces an earlier one. They wait for a locked, sleeping or full-screen Mac for up to 12 hours from the event itself (5-hour resets: 30 minutes); expired scenes leave before the cap applies.
- `CelebrationGate` tracks plays by id. MacReactions' completion releases only its own play. After 30 s of uptime a stuck play is stopped before the next one starts.

**Scenes** (`RingBarCelebrations`) are one MacReactions effect, `lab`. The overlay keeps its SpriteKit scenes paused and steps them from one clock, so every movement is a function of time and never an `SKAction`. The same code draws exact frames off screen for the contact sheets, the README picture and the tour. A scene ends itself; the effect's 8 s only cover a scene that forgets to. Nothing a scene schedules holds on to its stage, so a finished scene is released.

**Config:** one key per kind plus `enabled`, `intensity`, `reduceMotion` and `waitForFullScreen`.
- Effects: `lab` (default), `confetti`, `balloons`, `fireworks`, `rain`, `lasers`, `hearts`, `thumbsUp`, `thumbsDown`, `none`. A config that names the old defaults keeps them.
- `--exercise-celebration out:copilot` plays one scene at launch. In a list, such as `out:copilot,weeklyReset:claude`, the first plays like a preview and the others arrive as real events meanwhile.

## 15. Banked resets (Codex; added 2 Nov 2026 at JK's request)

Codex accounts can hold **banked rate-limit reset credits**. JK wants RingBar to spend one automatically when the weekly allowance is almost gone, with a cooldown so a reporting bug can never burn more than one a day.

**API.** Codex's own app-server is used, so RingBar never reads, refreshes or stores a token. Codex may refresh its own tokens while answering, exactly as when JK runs `codex`.
- **Read:** `account/rateLimits/read` → `rateLimits` (weekly window `{usedPercent, windowDurationMins: 10080, resetsAt}`) + `rateLimitResetCredits {availableCount, credits[{id, status, expiresAt, …}]}`.
- **Consume:** `account/rateLimitResetCredit/consume` with `{idempotencyKey, creditId?}` → `reset | nothingToReset | noCredit | alreadyRedeemed`. The idempotency key makes a retry of the same attempt safe.
- **Process:** spawned per operation (`<codex> app-server --stdio`, newline-delimited JSON, `initialize` → `initialized` → request) with `CODEX_HOME` set to the validated `~/.codex`, never inherited.
  - **Hard deadline (20 s):** the child runs in its own process group and is read with non-blocking `poll`. At the deadline, on task cancellation, or when the direct child exits without answering, RingBar closes the pipes, sends SIGTERM to the group, sends SIGKILL after 1 s, and reaps the child. A child that ignores SIGTERM, or a descendant that keeps stdout open, can't stall it.
  - **No inherited descriptors:** `POSIX_SPAWN_CLOEXEC_DEFAULT`, so the child never holds the history lock.
  - **Working directory:** the validated `~/.codex`. JK's `codex` wrapper sends a client review workspace to the client account before it looks at `CODEX_HOME`, so an inherited working directory could otherwise select `~/.codex-client`.
- **Binary:** `~/.local/bin/codex` (JK's account-routing wrapper; personal when `CODEX_HOME` is explicit), else `/opt/homebrew/bin/codex`, or `bankedResets.codexBinary`.
- **Validation:** app-server readings go through `ReadingValidator`. A rejected weekly reading becomes "no weekly reading" with the reason attached, never a low one.

**Config** (per Codex subscription):

```json
"bankedResets": { "mode": "off", "whenRemainingBelow": 0.03, "cooldownHours": 24, "minHoursToReset": 12, "checkEveryHours": 6 }
```

**Modes**

| Mode | Behaviour |
|---|---|
| `off` (default) | Disables banked-reset checks and spending |
| `notify` | Checks and tells JK when a reset would be used; he uses it from the menu |
| `auto` | Uses it automatically, behind the guard rails below |

**Automatic use, step by step.** Each step must pass.
1. **Cheap hint:** the latest accepted reading (any source, window not reset) shows `remaining ≤ whenRemainingBelow`. An exhausted Codex writes no new rollouts, so stale hints count.
2. **Live read:** at most every 10 min while the hint holds and an action is possible. It must pass the spending invariants (`BankedResetPolicy.spendProblem`):
   - 0–101 % used;
   - a one-week window that contains the current time;
   - observed within 5 min.

   It must also show weekly remaining ≤ threshold, `availableCount > 0`, and a natural reset more than `minHoursToReset` away.
3. **Second live read:** at least 90 s later by the monotonic clock, in the same window and still under the threshold. This filters transient reporting glitches. After a reboot the confirmation starts over.
4. **Hold and window limits:**
   - **Hold:** no automatic spend until the account's hold has run for `cooldownHours` (default 24; JK's "not again within a day"). It restarts when an attempt is reserved, again when its exchange with Codex ends (the request may land any time before then), and again when an unconfirmed attempt is settled. This covers first tries, retries and manual use.
   - **Arming:** a hold also starts when an account's history is first created, and again if the history file or the account's record goes missing. Lost history therefore never grants permission to spend.
   - **What counts as time:** only monotonic time within one boot (`CLOCK_MONOTONIC`, which includes sleep, plus `kern.bootsessionuuid`). Changing the wall clock never shortens the hold, and time while the Mac is off does not count. The anchor is saved at least every 10 min while a hold runs.
   - **Window:** at most one attempt per weekly window. The attempt record and the restarted hold are written **before** the call, so a crash cannot repeat it. History is trimmed to 10 attempts, but attempts whose window hasn't ended are always kept.
5. **Consume:** the available credit that expires soonest (as Codex's TUI picks), with a new UUID idempotency key.
   - `alreadyRedeemed` counts as success; `nothingToReset` and `noCredit` are recorded and shown.

**Unconfirmed attempts.** A send that failed in transport stays unfinished, and nothing new is spent while it is. Settling it always starts with a fresh live read, so a lost reply to a send that worked is still found. Reads run at most every 2 min during the attempt's first hour and every 30 min after that, by the monotonic clock.
- **Credit `redeemed`:** the earlier send worked. It is recorded as `alreadyRedeemed`, with the usual celebration and notification.
- **Credit `redeeming`:** wait, however long it takes and across reboots. The attempt stays unresolved, so nothing new can be spent until Codex reports a final state. Once `redeeming` has been seen it is saved on the attempt, and only `redeemed`, or the credit back to `available`, settles it. A reply that leaves the credit out proves nothing.
- **Too old to resend:** after 3 sends, or an hour after the *first* send (monotonic, so a reboot ends it), the attempt is closed as "unconfirmed".
- **Otherwise:** resend with the **same** key and credit, but only if the attempt is still eligible: same window, still under the threshold, natural reset far enough away, a credit available, and the controller not revoked. If it isn't, the attempt is recorded as "not sent again" and closed.
- **Who resends:** only `auto` resends automatic attempts. Manual attempts are resent only when JK clicks again.
- **Closing restarts the hold**, so the next automatic spend is at least `cooldownHours` after the last moment the old request could have landed.

**Afterwards**
- **On success:** confetti, a macOS notification, and an immediate refresh.
- **Manual use** ("Use a banked reset…" in the dropdown, with a confirmation dialog) is explicit consent. It skips the threshold, `minHoursToReset` and the hold, keeps the idempotency rules, and restarts the hold. Failures are reported as a notification.
- **Notification permission** is requested the first time something needs to be said.
- **Periodic read:** when the mode is not `off`, the banked count is refreshed every `checkEveryHours` (default 6) for the dropdown line "Banked resets: 2 available · auto at ≤3% left".

**State and authority**
- **History file:** `~/Library/Application Support/RingBar/banked-resets.json`, at a fixed path whatever `--config` says.
  - One record per Codex account, keyed by the resolved `CODEX_HOME`, so renaming a subscription loses nothing.
  - It holds the hold, the last check, the pending confirmation and the last 10 attempts with their keys and outcomes.
  - Written atomically, never through a symlink.
- **Locking:** every operation holds an in-process flag plus a non-blocking exclusive `flock` on `banked-resets.lock`, from reading the history until the result is saved. Two RingBar processes, or a controller and its replacement, can never act at once; the loser skips that check.
- **One owner per account:** config validation rejects two Codex subscriptions with banked resets on for the same `codexHome`, and the app builds at most one controller per account.
- **Unreadable history:** never rewritten. Nothing is spent, manual use included, until JK fixes it; the dropdown says so. Removing the file restarts the full hold rather than restoring permission.
- **Reload revocation:** a reload revokes the old controllers synchronously.
  - A revoked controller refuses to start or reserve.
  - The transport writes the consume request while holding the controller's `SendPermit`, the lock `revoke()` takes. The request line fits in `PIPE_BUF`, so the non-blocking pipe write is all or nothing. A request is therefore either written whole under a valid permit, and counts as possibly spent, or not written at all. Revoking during process start-up or the handshake stops it.
  - Events from a replaced controller don't touch the UI, except a reset that really happened, which is still announced. The app rechecks the controller after every await.
  - Live readings are injected only into a subscription identical to the one the controller was built for.
  - Only the current controller can schedule follow-ups.
- **Timing:** confirmation spacing, read spacing, retry throttling and attempt lifetime use `CLOCK_MONOTONIC` within one boot. Wall time is used only to compare with Codex's own timestamps, such as window ends.
- **Older history:** records written before the monotonic fields existed still load. Their missing readings are treated as unmeasurable: confirmation starts over, reads are due, and an unfinished attempt is too old to resend but is still reconciled.

**Other providers:** RingBar spends resets on Codex only. Claude (`/limit-reset`) and Antigravity (`ClaimBankedQuotaReset`, from the CLI's usage panel) have them since December 2026, but no documented command that spends one without a person at the prompt. Grok's "limit reset credits" are reachable only through grok.com's browser-key gRPC, which is too fragile. The controller is written against a `BankedResetClient` protocol so another provider can plug in.
