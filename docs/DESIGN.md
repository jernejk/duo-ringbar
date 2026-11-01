# RingBar design

Status: draft for review, 2 Nov 2026 00:15 AEST. Read [RESEARCH.md](RESEARCH.md) first; this document assumes its findings.

## 1. Goals and non-goals

**Goals**
- One compact ring icon in the menu bar showing, per subscription:
  - how much of the weekly (or monthly) allowance is **left** (the arc fill), and
  - whether it is burning **over pace** (a shade inside the ring).
- Replaces the one-icon-per-provider apps (Gordon's ClaudeBar and CodexBar, steipete CodexBar, Claude Usage).
- Numbers live only in the dropdown.
- **Efficiency first:** near-zero idle CPU, a small resident set, no wakeups beyond one tolerant timer, and the icon redrawn only when it would look different.
- **Read-only and honest:**
  - Personal accounts only.
  - Never refresh, write or log a token.
  - Never call a usage endpoint by default.
  - Unknown data is grey; nothing is invented.

**Non-goals for v1:** notifications, celebrations, history charts, launch at login, auto-update, App Store sandboxing, a settings window (the JSON config is the settings UI).

## 2. Technology choice

**Swift 6 + AppKit (`NSStatusItem`, `NSMenu`) + CoreGraphics**, as a SwiftPM package. No SwiftUI in the running app, and no Electron, webviews or Rust.

| Option | Verdict | Why |
|---|---|---|
| SwiftUI `MenuBarExtra` (Gordon's choice) | rejected | It gives one scene per item, so a configurable number of ring items needs one `MenuBarExtra(isInserted:)` per possible ring. The `.window` dropdown keeps a SwiftUI graph and window around. Label updates go through view re-evaluation. Gordon's apps sit at 52–63 MB RSS |
| AppKit `NSStatusItem` + `NSMenu` | **chosen** | Any number of items at runtime. `button.image` is set only when the render key changes. The menu is built on open and dropped on close. A pure AppKit status item app typically idles far below 30 MB (to be measured, see §11) |
| Rust (objc2 / tray-icon) | rejected | It calls the same AppKit underneath, so there is no runtime gain, and it has worse ergonomics for `NSMenu` custom views. JK prefers Swift |
| Electron or webview | excluded by the brief | — |

**Package layout**

| Target | Kind | Depends on | Contents |
|---|---|---|---|
| `RingBarCore` | library, Foundation + CoreGraphics + ImageIO only (no AppKit) | — | Models, pace and colour maths, config and validation, path guard, providers and sources, stabilizer, refresh coordinator, ring geometry and CoreGraphics renderer. Headless, so tests and snapshots run without a window server |
| `RingBarUI` | library | `RingBarCore`, AppKit | Menu row views and the menu builder; shared by the app and the snapshot tool so the dropdown mock *is* the real row drawing code |
| `RingBar` | executable | `RingBarUI` | `NSApplication` with `.accessory` policy, status items, menu delegate, wake/appearance observers |
| `RingBarSnapshots` | executable | `RingBarUI` | Renders every icon combination, the contact sheet and the dropdown mock to `screenshots/` |
| `RingBarCoreTests` | tests (swift-testing) | `RingBarCore` | — |

`scripts/build-app.sh` assembles `build/RingBar.app` (`LSUIElement`, ad-hoc signature, not installed anywhere).

## 3. Architecture and data flow

```
            ┌───────────────────── RingBar (main actor) ─────────────────────┐
            │ AppDelegate ─ StatusController (1 status item per ring, or 1   │
            │               combined) ─ MenuBuilder (on open) ─ RowViews     │
            └───────────▲────────────────────────────────────────┬───────────┘
                        │ [SubscriptionState] + render key       │ refresh triggers
                        │                                        ▼ (timer, menu open, wake,
            ┌───────────┴──────── RefreshCoordinator (actor) ───────────────┐  config reload)
            │ per subscription: Provider → [Source] → freshest valid read   │
            │ → Stabilizer → UsageSnapshot → SubscriptionState (pace/shade) │
            └───────────────────────────────────────────────────────────────┘
   Sources (read-only):
     usage-guard cache   ~/.claude/usage-guard/state.json (personal lanes only)
     t3-logs             ~/.t3/userdata/logs/provider/events.*.log (instance claudeAgent)
     rollouts            ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl (newest day folders)
     oauth*              api.anthropic.com/api/oauth/usage via /usr/bin/security token
     app-server*         `codex app-server` with CODEX_HOME=~/.codex
     copilot-api*        api.github.com/copilot_internal/user
     fixture             values from config (demo, tests, snapshots)
   * = opt-in network source, off by default
```

### Provider and snapshot types (RingBarCore)

```swift
public protocol UsageProvider: Sendable {
    var subscriptionID: String { get }
    func fetch() async -> UsageSnapshot
}

public struct UsageSnapshot: Sendable, Equatable {
    public var usedFraction: Double?       // 0...1 of the window allowance; nil = unknown
    public var resetsAt: Date?
    public var windowLength: WindowLength  // .seconds(604_800) or .calendarMonth(utc)
    public var source: String              // "usage-guard cache", "Codex rollouts", ...
    public var observedAt: Date?           // when the underlying reading was taken
    public var fetchedAt: Date             // when RingBar read it
    public var plan: String?
    public var error: String?              // human text, never contains secrets
}
```

The brief's minimum fields (`usedFraction?`, `resetsAt?`, `source`, `fetchedAt`, `error?`) are present. Three are added:
- **`observedAt`**, because a cached reading's age is what decides freshness.
- **`windowLength`**, because Copilot is monthly and Codex reports its own window.
- **`plan`**, shown in the dropdown.

**Providers:** one per subscription type (`claude`, `codex`, `copilot`, `antigravity`, `grok`, `muse`, `fixture`).
- Each holds an ordered list of `UsageSource`s, each `fetch() async -> SourceReading?`.
- The provider queries its enabled sources and takes the **freshest valid reading**: highest `observedAt`, window not yet reset.
- It does not stop at the first source that answers, because several of them are caches of different age.
- `grok` and `muse` are stubs that return unknown with a reason. Antigravity's only zero-network source has no timestamp, so it reports unknown until the `agy` source exists (§12).

### Refresh model (efficiency rules)

1. **One timer.** The coordinator loops on `Task.sleep(for: .seconds(refreshSeconds), tolerance: .seconds(refreshSeconds / 5))`.
   - The default is 300 s with 60 s tolerance, so the OS can coalesce the wakeup.
   - The interval doubles when Low Power Mode is on or `thermalState` is serious or above.
2. **Triggers:**
   - **Menu open**, if the last refresh is older than 60 s. The menu shows cached state immediately and updates rows in place.
   - **Wake** (`NSWorkspace.didWakeNotification`), after a 5 s delay.
   - **Config reload.** There are no file-system watchers in v1, because weekly numbers move about 1 % per 1.7 h at pace, so a 5 min cadence loses nothing.
3. **Dedupe.** At most one fetch in flight per subscription; concurrent triggers join it.
4. **Per-source minimum interval and backoff.**
   - File sources: none needed. They skip work when `(size, mtime)` is unchanged since the last parse.
   - Network sources: a minimum of 15 min; exponential backoff on failure (×2 up to 6 h); honour `Retry-After` on 429; and a 401/403 marks the source "needs sign-in in its own app" until the config changes.
5. **Bounded file reads.**
   - **Rollouts:** walk only `sessions/<newest year>/<newest month>/<newest 3 day folders>`. Sort those files by mtime and read the **tail** (512 KB, up to 4 MB) of the newest 4, scanning backwards for `"rate_limits"`.
   - **T3 logs:** skip files whose mtime predates the best reading so far, then read the 1 MB tails of the newest 3.
   - **usage-guard:** one 9 KB JSON decoded into a struct that only has personal-lane fields.
6. **Render only on change.**
   - `SubscriptionState` is reduced to a `RingRenderKey` with these parts:
     - remaining quantised to 1/200;
     - shade position quantised to 1/50;
     - state (known, stale or unknown) and colour;
     - appearance, monochrome flag, layout and icon geometry.
   - The image is rebuilt and assigned only when the key changes.
7. **Appearance.**
   - KVO on each `statusItem.button.effectiveAppearance` maps to `isDark`.
   - The image is re-rendered only when `isDark` actually flips. This avoids the KVO feedback loop that pinned Claude Usage at 100 % CPU.
8. **No animation, no 1 Hz tick.** Relative times ("in 6d 11h", "2 min ago") are computed when the menu is built, and recomputed only if a refresh lands while it is open.
9. **The menu is built in `menuNeedsUpdate(_:)`** and its row views are released on `menuDidClose(_:)`.

## 4. Data sources in detail

All paths are expanded from `~` and checked by `PathGuard` (§9) before use.

| Source id | Provider(s) | Reads | Maps to |
|---|---|---|---|
| `usage-guard` | claude, codex, copilot, antigravity | `~/.claude/usage-guard/state.json`, keys `claude`, `codex`, `copilot`, `copilot_fetched_at`, `antigravity` only | claude/codex: `seven_day.pct/100`, `seven_day.resets_at`, `observed_at`. copilot: `pct/100`, `resets_at`, `copilot_fetched_at`, `plan`. antigravity: no timestamp, so unknown |
| `t3-logs` | claude | `events.*.log` lines containing both `"rate_limit_event"` and `provider-instance:<instance>:thread` (default instance `claudeAgent`) | `event.payload.rate_limit_info.unifiedWindows.seven_day.{utilization, resetsAt}`; `observedAt` = the line's `[ISO]` timestamp |
| `rollouts` | codex | `<codexHome>/sessions/...rollout-*.jsonl`, `token_count` events | `payload.rate_limits` where `limit_id` is `"codex"` or absent; the window with `window_minutes == 10080` (`primary` or `secondary`). `used_percent/100`, `resets_at` (epoch), `plan_type`; `observedAt` = event `timestamp` |
| `oauth` (opt-in) | claude | `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w` → `claudeAiOauth.accessToken` and `expiresAt` | `GET /api/oauth/usage` with `anthropic-beta: oauth-2025-04-20` and `User-Agent: RingBar/<v>`. Use `seven_day.{utilization, resets_at}`, else `limits[]` with `kind == "weekly_all"`. An expired token gives unknown and is never refreshed. Only allowed when `configDir` resolves to `~/.claude` |
| `app-server` (opt-in) | codex | Spawns `<codexBinary> app-server` (binary from config, default `/opt/homebrew/bin/codex`, resolved once) with env `CODEX_HOME=<codexHome>` | `initialize` → `initialized` → `account/rateLimits/read`; bucket `codex`, window with `windowDurationMins == 10080`; 15 s watchdog |
| `copilot-api` (opt-in) | copilot | Token from `~/.local/share/opencode/auth.json` (`github-copilot`) or `~/.config/github-copilot/apps.json` | `GET /copilot_internal/user` → `premium_interactions.percent_remaining`, `quota_reset_date` |
| `fixture` | fixture | Config values | Demo, tests, snapshots |

Default enabled sources:
- claude: `["usage-guard", "t3-logs"]`
- codex: `["rollouts", "usage-guard"]`
- copilot: `["usage-guard"]`
- antigravity: `["usage-guard"]`
- grok and muse: none

## 5. Pace maths

For a subscription with reading `used` (0–1) at `observedAt`, reset `R` and window length `L`:

```
windowStart = R − L                       (calendar month for monthly windows)
elapsed(t)  = clamp((t − windowStart) / L, 0, 1)
e           = elapsed(observedAt)          pace is judged at the moment of the reading
u'          = max(0, used − grace)         absolute grace, default grace = 0.03
ratio       = u' / max(e, 1e-6)            = paceRatio
delta       = used − e                     shown in the dropdown as "+5 pts ahead"
```

Choices:
- **Pace is judged at `observedAt`, not `now`.** A stale reading is a lower bound on usage. Comparing it with today's elapsed time would drift toward "under pace" while the data ages. Staleness is shown separately (§6).
- **Grace subtracts 3 points of usage.** 2 % used after 1 % elapsed gives `ratio 0`, so it is clear. 10 % used after 5 % elapsed gives `0.07 / 0.05 = 1.4`, which reads far over (a 2× burn). Late in the week the grace is still worth only 3 points, which keeps "just over the line" quiet.
- **Status labels:**

  | Label | Ratio range |
  |---|---|
  | Under pace | `ratio < onPaceFrom` (default 0.9) |
  | On pace | up to `yellowAt` (1.0) |
  | Over pace | up to `redAt` |
  | Far over | `ratio ≥ redAt` |

- **Default thresholds:**

  | Setting | Value | Meaning |
  |---|---|---|
  | `yellowAt` | 1.0 | first shade above the pace line |
  | `orangeAt` | 1.15 | would run out with ~13 % of the window left |
  | `redAt` | 1.333 | would run out with **25 %** of the window left, the brief's "far over" definition |

  PROMPT.md's example JSON used `orangeAt 1.25, redAt 1.6`; 1.6 means running out with 37.5 % left. The brief's prose asks for 25 %, so the prose wins and the defaults are documented and configurable.
- **Projected run-out**, shown only when `used / e > 1`: `runOutAt = windowStart + L · e / used`, shown if before `R` as "runs out ~Thu 14:20, 1d 20h before reset". It uses the raw rate, without grace.
- **Window not started or just reset** (`e ≈ 0`): the ratio is 0 while `used ≤ grace`, otherwise very large. A real early burst shows red, which is intended.
- **Reset fallback** is used when a source gives no reset time.
  - Parse `"SUN 10:00 Australia/Brisbane"`: weekday, local time, IANA zone. The next occurrence after `observedAt` comes from `Calendar.nextDate(... matchingPolicy: .nextTimePreservingSmallerComponents)`, so DST gaps resolve forward.
  - Monthly: `"MONTH 1 00:00 UTC"`.
- **Reset already passed** (`now ≥ R`): the reading belongs to a finished window, so the segment is unknown ("reset at 10:00, waiting for a fresh reading").
  - The reset time is rounded to the nearest minute for window maths and display. Claude reports `09:59:59.936` in one source and `10:00:00` in another.

### Shade colour (continuous)

`p = ratio`:
- **Shade off:** if `p ≤ yellowAt`, the shade is clear.
- **Hue:** piecewise-linear in sRGB from yellow (at `yellowAt`) through orange (at `orangeAt`) to red (at and beyond `redAt`).
- **Alpha:** piecewise-linear `0` at `yellowAt` → `0.45` at `orangeAt` → `0.85` at `redAt`, then flat. Just over the line, the shade is a very faint yellow, and it deepens continuously.

| Colour | Dark menu bar | Light menu bar (darker, for contrast on light) |
|---|---|---|
| Yellow | `#FFD60A` | `#D9A400` |
| Orange | `#FF9F0A` | `#EB7A00` |
| Red | `#FF453A` | `#D92D20` |

**Monochrome:** the same alpha ramp in black, on a template image.

## 6. Freshness and the stabilizer

**Freshness bands**
- **Fresh:** `age = now − observedAt ≤ staleAfterMinutes` (default 30). Drawn normally.
- **Stale:** up to `maxAgeMinutes` (default 720). The fill is drawn at 55 % alpha, the shade at 60 % of its alpha, and the dropdown says "stale · 3 h old".
- **Older than `maxAgeMinutes`, or no `observedAt`:** unknown (grey).

**Stabilizer** (adapted from Gordon's codex-bar `UsageSnapshotStabilizer`, MIT; credited in `THIRD_PARTY_NOTICES.md`)
- **Held:** a reading whose `used` dropped ≥ 10 points below the last accepted one, while its reset did not move forward by at least half a window. The previous accepted reading stays on screen.
- **Accepted when:**
  - three consecutive readings with distinct `observedAt` agree (resets within 300 s), or
  - the reset advances, or
  - the plan changes.
- **Scope:** state is per subscription, in memory only.

## 7. Icon

```
          ╭─── seg 0 ───╮╭─── seg 1 ───╮        2 segments, gap 60° at the bottom.
        ╱ ███████████████│██████       ╲       Fill = remaining, anchored at the
       │ ██  ░pace░░░░░░ │ ░░░░░░  ░░░  │      outer (bottom) end of each side.
       │ ██  ░wedge░░░░░ │ ░░░░░░  ░░   │      Inner wedge per segment = pace shade.
        ╲ ███           │          ███ ╱       Divider = clear radial line.
          ╲██         ╱   ╲         ██╱
              (gap at the bottom)
```

**Geometry** (points; one ring is an 18 × 18 pt canvas)
- Outer radius 8.0, ring width 2.5, so the inner radius is 5.5.
- The pace wedge runs from the centre to `inner − 0.6`.
- Gap: 60° centred at the bottom (`icon.gapDegrees`, 20–120). Sweep = 300°.
- Segment `i` of `N` (1–4) spans `sweep/N`, ordered **clockwise from the bottom-left end** in `position` order. With two segments, seg 0 (Claude) is the left half and seg 1 (Codex) the right half.
- **Dividers:** `N − 1` radial lines, 1.0 pt wide, drawn with the `.clear` blend mode across the ring and the wedge area. The divider is literally the menu bar background, so it adapts to any wallpaper or appearance.
- **Track:** the full segment arc in a track colour (dark: white α 0.22; light: black α 0.16).
- **Fill:** `remaining × span` of the segment, in the subscription colour, butt caps.
  - Anchoring (`icon.fillAnchor`):
    - **`outer` (default):** left-side segments anchor at their bottom-left end, right-side segments at their bottom-right end, and a top-centred segment (odd `N`) is symmetric about its centre. Each side drains away from the top, like two levels falling.
    - **`clockwise`:** every segment fills clockwise from its start.
- **Unknown:** a dashed track (dash 1.4, gap 1.1 along the mid-radius; dark: white α 0.45, light: black α 0.38), with no fill and no wedge.
- **Stale:** fill α 0.55 and wedge α × 0.6.
- **Several rings:** side by side with 3 pt spacing in one status item (`layout: "combined"`), or one status item per ring (`layout: "separate"`).

**Rendering**
- `RingRenderer.render(rings:style:scale:) -> CGImage` draws in device pixels with CoreGraphics.
- The app wraps the 1×, 2× and 3× images as `NSBitmapImageRep`s of one 18 pt-high `NSImage`. `isTemplate = monochrome`.
- Colour mode uses an explicit appearance (`isDark`), because subscription colours cannot be template-tinted.

## 8. Dropdown

The menu is built on open: one section per ring, with a header row showing the ring label.

Each subscription is a custom AppKit row view (`RingBarUI.SubscriptionRowView`), about 300 × 66 pt:

```
● Claude Max 20x                                   9% used
  ▕█████████████████████████████░░░░░│░░░░░░░░▏   ← remaining bar, │ = elapsed (pace) tick,
  91% left · 8% of week elapsed · Under pace          background tinted with the pace shade
  Resets Sun 8 Nov 10:00 (in 6d 11h) · usage-guard cache, 2 min ago
```

- **Over pace:** the third line reads "Over pace (+6 pts) · runs out ~Thu 14:20, 1d 20h before reset".
- **Unknown:** "No reliable reading — <reason>", in secondary text colour.
- **Config errors** appear above all rings as a red row: "Config error: … (showing last good config)".
- **Footer:** Refresh Now (⌘R) · Monochrome Icon (toggle, saved to config) · Open Config… · Reload Config · Quit RingBar (⌘Q).
- **Accessibility:** each row's accessibility label is the full sentence. The status item label summarises remaining and pace per subscription; the icon itself shows no numbers.

## 9. Config

The file is `~/Library/Application Support/RingBar/config.json`. A default is written on first run, and it is the only file RingBar ever writes.

The repo ships `config.example.json`. The default ring is `personal`: Claude Max 20x (`#D97757`, position 0) and Codex $100 (`#10A37F`, position 1).

```json
{
  "version": 1,
  "rings": [{ "id": "personal", "label": "Personal", "enabled": true, "subscriptions": [
    { "id": "claude-personal", "provider": "claude", "label": "Claude Max 20x", "color": "#D97757",
      "position": 0, "configDir": "~/.claude", "resetFallback": "SUN 10:00 Australia/Brisbane",
      "sources": ["usage-guard", "t3-logs"] },
    { "id": "codex-personal", "provider": "codex", "label": "Codex $100", "color": "#10A37F",
      "position": 1, "codexHome": "~/.codex", "sources": ["rollouts", "usage-guard"] } ] }],
  "pace": { "graceFraction": 0.03, "onPaceFrom": 0.9, "yellowAt": 1.0, "orangeAt": 1.15, "redAt": 1.333 },
  "refreshSeconds": 300, "staleAfterMinutes": 30, "maxAgeMinutes": 720,
  "monochrome": false, "layout": "combined",
  "icon": { "gapDegrees": 60, "fillAnchor": "outer" }
}
```

**Validation** (errors reject the file and keep the last good config; warnings are shown in the menu)
- At least one enabled ring. Ring ids are unique, subscription ids are unique globally, and each enabled ring has **1–4** subscriptions.
- Positions are unique within a ring (missing positions use array order).
- `provider` is known; `sources` must be valid for that provider.
- `color` is `#RRGGBB` or `#RRGGBBAA`.
- `refreshSeconds` must be 60–3600, `graceFraction` 0–0.5, and `0 < onPaceFrom ≤ yellowAt < orangeAt < redAt`.
- `resetFallback` must parse.
- **Forbidden directories** (`PathGuard`): any `configDir`, `codexHome` or other path field is expanded, standardised and symlink-resolved, then **rejected** if any component starts with `.claude-asf` or equals `.codex-client`.
  - This covers `~/.claude-asf`, `~/.claude-asf-2…4`, trailing slashes, `..` tricks and symlinks to them.
  - `PathGuard` runs again inside each source before any file is opened (defence in depth).

## 10. Credentials and safety

- **Default sources** open no credential at all.
- **Opt-in network sources** hold a token only in a local variable for one request. They never log it, put it in an error string, cache it, or write it anywhere.
  - On 401/403 or an expired token, the source reports "needs sign-in in Claude Code / Codex / opencode".
  - It never refreshes and never writes a token.
- **Subprocesses** (`security`, `codex app-server`) run with fixed absolute binary paths, an explicit environment (`CODEX_HOME` set from the validated config, never inherited) and a watchdog. Their stderr is discarded.
- **Logs** use `os.Logger` at debug level, with public/private markers. They never contain file contents, response bodies or tokens.
- **T3 log lines** are filtered by substring before JSON parsing, and only the rate-limit fields are decoded.
- **What RingBar writes:** its own config directory only. Nothing goes to `~/.claude`, `~/.codex`, `~/.t3` or any Keychain item.

## 11. Testing, snapshots, measurements

**Unit tests** (swift-testing, `swift test`)
- **Pace:** ratio, grace, labels and run-out.
- **Elapsed calculation** across reset boundaries:
  - Sunday 09:59 and 10:00:01 Brisbane;
  - sub-second jitter;
  - DST in `Australia/Sydney` for the fallback.
- **Shade interpolation** at and between thresholds.
- **Segment geometry** for 1–4 segments: angles, order, dividers, outer/clockwise anchoring.
- **Config validation**, including every forbidden-path form.
- **Unknown, stale and expired handling.**
- **Stabilizer.**
- **Source parsers** against fixtures shaped like the real formats seen tonight (no real tokens or user data in fixtures).

**Snapshots** (`swift run RingBarSnapshots`)
- `screenshots/icons/<N>seg/<state>-<appearance>-{1x,2x,3x,8x}.png` for N 1–4 × under/on/over/far-over × light/dark, on a menu-bar-coloured strip.
- Extras: unknown, stale, monochrome, two combined rings.
- `screenshots/contact-sheet.png`.
- `screenshots/dropdown-{light,dark}.png`, rendered from the real `RingBarUI` row views. A live screenshot needs a Screen Recording permission prompt, which is out of bounds overnight.

**Measurement**
- Run `build/RingBar.app` with the real default config.
- Sample `ps -o rss,time` over 10+ minutes idle and report RSS and the CPU-seconds delta. Targets: **< 25 MB RSS, < 0.05 % average CPU**.
- Quit only RingBar's own process.

## 12. Open questions and risks

1. **Claude freshness** depends on JK's agents (the usage-guard hooks) or T3 turns. Claude.ai web and desktop usage is invisible until JK enables `oauth`, which is gated by his "no extra calls" rule.
   - Possible remedy: a statusline tee or a usage-guard field for "last seen by any client". It is not done tonight because it would edit `~/.claude`.
2. **Antigravity** is unknown until an `agy -p "/usage" --output-format json` source is added. That source is first-party and read-only, but it spawns a process, so it would be opt-in at ≥ 15 min.
3. **Grok** stays a stub. The `grok agent stdio` → `_x.ai/billing` source is identified but untested.
4. **Pace defaults** differ from PROMPT.md's example JSON (1.15/1.333 vs 1.25/1.6); JK to confirm.
5. **`fillAnchor: outer` and the 60° gap** are taste calls; the snapshots show both anchors for comparison.
6. **Copilot's monthly window** in the same ring as weekly windows: the pace maths is identical, and the dropdown labels the window ("8% of month elapsed").
