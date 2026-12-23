# RingBar: one ring, all subscriptions (overnight build brief)

Approved by JK at 10:39pm Sun 1 Nov 2026 (Brisbane, UTC+10) to build tonight, unsupervised.
Repo: `~/Developer/personal/pocs/duo-ringbar/` (local git, already initialised). Work only here.

## Goal

A macOS menu bar (status bar) app that replaces the separate CodexBar / ClaudeBar-style items
with ONE compact ring icon showing weekly subscription drain and, more importantly, whether each
subscription is burning over or under pace.

## Icon design (from JK)

- One hollow circular gauge (an arc with a small gap at the bottom, like a speedometer ring),
  at menu bar size (~18pt tall, render @1x/@2x/@3x crisply).
- The ring is split into equal segments, one per subscription, with a thin divider line
  between segments:
  - 1 sub = full arc; 2 = halves; 3 = thirds; 4 = quarters. Max 4 segments per ring.
  - Default ring "personal": LEFT half = Claude Max 20x (personal), RIGHT half = Codex/ChatGPT
    $100 (personal). Grok Bot may be added later as a third segment.
- Each segment is filled in its subscription's identifying colour, proportional to REMAINING
  weekly allowance, so it drains as usage rises (100% used = empty track).
- More subscriptions (e.g. work) go into additional rings drawn side by side in the same status
  item (or one status item per ring, configurable). Each ring holds 1–4 subscriptions.
- Pace shading lives in the hollow INNER area of each segment (the wedge/sector inside that
  segment's arc):
  - under pace or on pace: no colour (transparent)
  - approaching / slightly over pace: very subtle yellow
  - increasingly over pace: deepening orange
  - far too fast: red
  Make the gradient continuous (interpolated), not just 4 steps, with tunable thresholds in config.
- No percentages on the icon. Percentages and numbers only appear in the dropdown.
- Unknown / unreadable data: draw that segment grey (dashed or low-alpha track), no pace shade.
  Never invent numbers.
- Should look good in light and dark menu bars. Subscription colours are not template-able, so
  draw a proper NSImage (isTemplate = false) but pick track/divider colours that adapt to the
  menu bar appearance; also provide a "monochrome" option that renders as a template image.

## Pace maths

- Weekly window per subscription: `windowStart = reset - 7d`.
- `elapsed = clamp((now - windowStart) / 7d, 0, 1)`; `used` = fraction of weekly allowance used.
- `paceRatio = used / max(elapsed, epsilon)` (and/or `delta = used - elapsed`). Define overshoot
  sensibly near the window start (e.g. small absolute grace so 2% used after 1% elapsed is not red).
- Map overshoot to shade colour+alpha: <= on-pace → clear; then yellow (very low alpha) → orange →
  red at "far over" (default threshold e.g. projected to run out with >= 25% of the week left;
  document your chosen defaults and make them configurable).
- Show in dropdown: used %, remaining %, elapsed %, pace status (Under / On pace / Over / Far over),
  projected run-out time if over pace, and reset time in local time.
- Claude personal week resets Sunday 10:00 Brisbane time; prefer the reset time the source
  reports, fall back to config.

## Data sources (research first, then reuse approaches; read-only)

Research how these get weekly usage and reuse the approach (clean-room code in this repo):
- steipete/CodexBar (GitHub) — Claude and Codex providers. JK also has `/Applications/CodexBar.app`,
  `ClaudeBar.app`, `Claude Usage.app` installed; you may read their bundles/docs for ideas but do
  NOT quit, modify or replace them.
- Likely sources: Claude OAuth usage endpoint (`api.anthropic.com/api/oauth/usage`, token from
  the macOS Keychain "Claude Code-credentials" item or `~/.claude/.credentials.json`), Codex
  rate limits via the `codex` CLI app-server (`account/rateLimits/read`) or the `rate_limits`
  events in `~/.codex/sessions/**.jsonl`, and the existing local helper
  `~/.claude/skills/t3-code/scripts/t3-usage` (reads T3 provider logs, no tokens) for reference.
- HARD RULES on credentials:
  - Claude: ONLY JK's personal config `~/.claude`. NEVER read or use `~/.claude-client` (client account)
    or any Keychain item belonging to it.
  - Codex: ONLY `~/.codex` (personal). NEVER use `~/.codex-client` (client account).
  - Read-only. Never write tokens, refresh/rotate them, or store them in the repo, logs, tests or
    screenshots. Never print tokens. If an OAuth token is expired, mark the source unknown rather
    than refreshing it (unless the refresh is purely in-memory and does not write back — prefer not).
  - Poll gently (e.g. every 5 min, with backoff on 429).
- Provider protocol: `UsageProvider` with `fetch() async -> UsageSnapshot` (usedFraction?,
  resetsAt?, source, fetchedAt, error?). Include a `fixture`/`mock` provider for demos and tests.
- Grok Bot: add a stub provider that returns unknown, ready for later.

## Config

JSON at `~/Library/Application Support/RingBar/config.json` (create a default on first run;
also ship `config.example.json` in the repo). Example shape:

```json
{
  "rings": [
    { "id": "personal", "subscriptions": [
      { "id": "claude-personal", "provider": "claude", "label": "Claude Max 20x", "color": "#D97757", "position": 0, "configDir": "~/.claude", "resetFallback": "SUN 10:00 Australia/Brisbane" },
      { "id": "codex-personal", "provider": "codex", "label": "Codex $100", "color": "#10A37F", "position": 1, "codexHome": "~/.codex" }
    ]}
  ],
  "pace": { "graceFraction": 0.03, "yellowAt": 1.0, "orangeAt": 1.25, "redAt": 1.6 },
  "refreshSeconds": 300,
  "monochrome": false
}
```
Validate: max 4 subs per ring; reject configDir `~/.claude-client` and codexHome `~/.codex-client`.

## Engineering

- Swift 6 / SwiftUI, `MenuBarExtra` (or NSStatusItem if MenuBarExtra can't host a custom NSImage
  well), LSUIElement app (no Dock icon). macOS 15+.
- Structure as a Swift Package: `RingBarCore` library (models, pace + colour maths, config,
  providers, icon renderer using CoreGraphics so it works headless) + `RingBar` app target +
  `RingBarSnapshots` executable that renders icons to PNG. Add an Xcode project or `swift build`
  bundling script for a runnable `.app` if feasible.
- Unit tests (`swift test`) for: pace ratio, elapsed calc around reset boundaries and timezones
  (Sunday 10:00 Brisbane), colour interpolation thresholds, segment geometry for 1–4 segments,
  config validation (including the forbidden client dirs), unknown-data handling.
- Snapshot PNGs in `screenshots/`: every combination of 1/2/3/4 segments × under / on / over /
  far-over, light and dark menu bar backgrounds, rendered at menu bar size AND a 8x enlarged
  version; plus a contact sheet PNG; plus a screenshot (or rendered mock) of the dropdown.
- README.md (what it is, how to run, data sources, credential rules), and keep commits small.

## Rules for tonight

- Work through the night; commit locally as you go. Finish with DONE.md: what works, what
  doesn't, how JK runs it, data-source findings, screenshots list, open questions.
- Do NOT push, publish, create remotes, notarise, sign with distribution certs, or install login
  items / launch agents. Do not install the app into /Applications.
- Do not touch anything outside this repo except read-only usage reads described above
  (and build caches like ~/Library/Developer, SwiftPM caches).
- Do NOT quit, kill, reconfigure or replace JK's existing menu bar apps (CodexBar, ClaudeBar,
  Claude Usage, Bartender, etc.). Running your own RingBar build briefly to test is fine; quit
  only your own process afterwards.
- Xcode 27.2 auto-updated and may need first-launch setup (`sudo xcodebuild -runFirstLaunch`).
  If an admin password or any prompt blocks you, do NOT wait on it: document it in DONE.md and
  continue with what doesn't need it (SwiftPM `swift build` / `swift test`, CoreGraphics snapshot
  rendering).
- No sudo. No secrets in git. No messages, posts or purchases.

## Addendum from JK (10:41pm Sun 1 Nov 2026) — takes priority over anything above it conflicts with

1. Model: this thread runs Claude Opus 5.5 (`claude-opus-5-5`) at max reasoning effort.
2. Design first, before coding. Research existing implementations on the web: steipete/CodexBar,
   Claude usage menu bar apps (ClaudeBar, Claude Usage, etc.), and ESPECIALLY Gordon Beeming's
   usage menu bar app (search GitHub / his blog for "Gordon Beeming" usage menu bar). JK thinks
   Gordon's is very good and could be the basis (check its licence before reusing code; credit it).
   Compare approaches (data sources, architecture, refresh model, CPU/memory, UX) and write
   `docs/RESEARCH.md`, then a design doc `docs/DESIGN.md` before implementation.
3. Performance and efficiency are top priority: native, low CPU and memory, idle-friendly (timers
   with tolerance, no busy polling, render icon only on change). Swift preferred. No Electron, no
   webviews. Rust only if clearly better. Explain the choice in DESIGN.md, with measured idle
   CPU/RSS of your build in DONE.md if you can run it.
4. Reviews: have Sol 6.1 (OpenAI) review the design and the code at checkpoints (at least: after
   DESIGN.md, mid-implementation, and before DONE.md), via the Codex CLI on JK's PERSONAL account
   only (`CODEX_HOME=~/.codex`; never `~/.codex-client`). Run it read-only/non-interactive (e.g.
   `codex exec` with a read-only sandbox), pick the Sol 6.1 model id from `codex` model listing.
   Save each review to `docs/reviews/NN-<topic>.md`, act on the findings, and note what you
   changed or deliberately didn't.
5. Providers (pluggable, one per subscription type): Codex/ChatGPT, Claude, GitHub Copilot,
   Google Antigravity, and Grok Bot / Muse if there is any feasible usage source (fine if not).
   Also look (read-only) at JK's Mac for other AI subscriptions he already tracks, e.g. in the
   configs/preferences of his existing menu bar apps (CodexBar, ClaudeBar, Claude Usage), and list
   suggestions in RESEARCH.md. Any provider without a reliable usage source shows as unknown/grey,
   never made-up numbers. Never use `~/.claude-client`. Never print or commit tokens.
