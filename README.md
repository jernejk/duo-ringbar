# RingBar

One compact ring in the macOS menu bar for all of your AI subscriptions. It shows how much of each weekly (or monthly) allowance is left, and whether you are burning it faster than the window allows.

**v0.2** is the build meant to stay running. The pace, grace and icon defaults are settled in [docs/DECISIONS.md](docs/DECISIONS.md). Sources that need a credential or the network stay off, and unimplemented.

![RingBar in the menu bar](screenshots/extras/menubar-context-light.png)

## Reading the icon

![contact sheet](screenshots/contact-sheet.png)

- **One segment per subscription.** A ring holds 1–4 segments, split equally around an arc with a gap at the bottom. With the default two, Claude is the left half and Codex the right half.
- **The coloured fill is what is left.** It drains from the top of each segment as you use the allowance. An empty grey track means the allowance is used up.
- **The inner wedge is your pace:**

  | Wedge | Meaning |
  |---|---|
  | Clear | under or on pace (up to 3 points ahead) |
  | Faint yellow | slightly over |
  | Orange | over |
  | Red | far over: at this rate you run out with 25 % or more of the window left |

  The shade is continuous, not stepped.
- **Grey dashed segment:** no reliable reading. RingBar never shows invented numbers.
- **Dimmed segment:** the reading is older than 30 minutes. After 12 hours it turns grey.
- **Numbers only in the dropdown.** Click the ring for used and left percentages, how much of the window has elapsed, pace status with a projected run-out, reset time, and where the reading came from. Hovering the icon lists what is left and the pace, without the percentages. VoiceOver reads the same summary.

The personal ring, enlarged. Left half is Claude, right half is Codex. Under and on pace leave the inside clear. Over pace tints it; far over is red.

| | Light menu bar | Dark menu bar |
|---|---|---|
| Under pace | ![under, light](screenshots/icons/2seg/under-light-8x.png) | ![under, dark](screenshots/icons/2seg/under-dark-8x.png) |
| On pace | ![on, light](screenshots/icons/2seg/on-light-8x.png) | ![on, dark](screenshots/icons/2seg/on-dark-8x.png) |
| Over pace | ![over, light](screenshots/icons/2seg/over-light-8x.png) | ![over, dark](screenshots/icons/2seg/over-dark-8x.png) |
| Far over | ![far over, light](screenshots/icons/2seg/far-over-light-8x.png) | ![far over, dark](screenshots/icons/2seg/far-over-dark-8x.png) |

![dropdown](screenshots/dropdown-light.png)

## Run it

Requires macOS 15+ and Swift 6. `swift test` builds the core library with the Command Line Tools. `./scripts/build-app.sh` needs full Xcode: MacReactions uses SwiftUI `@State`, and that macro plugin ships with Xcode.app, not with the Command Line Tools alone.

```sh
./scripts/build-app.sh            # builds and ad-hoc signs build/RingBar.app
open build/RingBar.app            # menu bar only, no Dock icon
```

- **First run** writes a default config to `~/Library/Application Support/RingBar/config.json`. Banked resets, if you turn them on, also write `banked-resets.json` beside it.
- **Quit** from the dropdown (⌘Q).
- **Login items:** RingBar does not install a login item or launch agent. Add it under System Settings › General › Login Items if you want it at login.

| Command | What it does |
|---|---|
| `build/RingBar.app/Contents/MacOS/RingBar --dump` | Read the configured sources once and print what the dropdown would show; nothing is drawn |
| `… --demo` | Built-in demo rings; reads no sources |
| `… --config path/to/config.json` | Use another config file (also `RINGBAR_CONFIG`) |
| `swift test` | Run the Swift tests |
| `python3 -m unittest discover -s Tests/StatuslineTests` | Test the statusline tee |
| `python3 -m unittest discover -s Tests/PackagedTests` | Verify account isolation in the built app |
| `swift run -c release RingBarSnapshots screenshots` | Re-render every PNG in `screenshots/` |

## Data sources

The defaults need no credentials and no network. They read numbers that other tools on this Mac already wrote. RingBar gets the personal home directory from the current macOS account record. A custom config can select sources within that account.

While a usage-guard or statusline file is being written, the ring can keep its last valid reading. If a complete file withdraws that reading, RingBar switches to the freshest valid alternative or shows grey.

| Subscription | Default sources | Notes |
|---|---|---|
| Claude (`~/.claude` only) | `usage-guard`: `~/.claude/usage-guard/state.json`, written by JK's `ai_usage.py` hooks (personal lane only)<br>Opt-in `statusline`: `~/.claude/ringbar-statusline.json`, written by [`scripts/statusline-tee.py`](scripts/statusline-tee.py) from Claude Code's statusline. Off unless listed in `sources`<br>Opt-in `t3-logs`: `rate_limit_event`s in `~/.t3/userdata/logs/provider`. Only used if T3's `claudeAgent` instance is bound to `~/.claude`, and only events newer than that binding are trusted | The freshest valid reading wins. Reset fallback: `SUN 10:00 Australia/Brisbane`. T3 stays opt-in: a historical line cannot prove which account wrote it |
| Codex (`~/.codex` only) | `rollouts`: `rate_limits` events in `~/.codex/sessions/…/rollout-*.jsonl`<br>`usage-guard` | Weekly window found by `window_minutes == 10080`; the Spark bucket is ignored |
| GitHub Copilot | `usage-guard` (monthly window, resets 00:00 UTC on the 1st) | In the example config's disabled `extras` ring |
| Antigravity | `usage-guard` | Shows grey: the cache has no reading time, so its numbers can't be trusted |
| Grok, Muse | none yet | Stubs that show grey; see docs/DESIGN.md §4.2 |

Network and credential sources are still not implemented. v0.2 keeps them that way:
- the Claude OAuth endpoint;
- the Codex app-server, as a usage source (banked resets, off by default, already go through Codex's own process);
- the Copilot API;
- `agy /usage`;
- Grok billing.

Each of those needs a credential or a process that may use one. Designs stay in [docs/DESIGN.md §4.2](docs/DESIGN.md). Antigravity and Grok stay grey. There is no work ring: ASF lanes in the usage-guard cache are never decoded.

**Freshness.** With only the usage-guard cache, Claude moves when an agent hook runs. To keep the segment fresh while Claude Code is open, opt in to the statusline tee (local file, no network). Add `"statusline"` to that subscription's `sources`, and call the tee from `~/.claude/statusline-command.sh` as the script's header describes. RingBar never edits `~/.claude` itself.

**While the Mac sleeps.** The ring is redrawn as soon as the machine wakes, so a week that reset overnight goes grey immediately, and files are read a few seconds later. A clock step of more than two minutes behind a reading hides that segment until the clock catches up, instead of painting it as fresh.

## Credential rules (enforced in code)

- **Personal accounts only.** `configDir` must resolve to the actual `~/.claude` directory and `codexHome` to the actual `~/.codex` directory. RingBar refuses a symlink in place of either root or `~/.t3`. It also rejects `.claude-asf*` and `.codex-client*` in both written and resolved paths. The statusline tee skips writes when `HOME` points away from the signed-in user’s home directory.
- **Nothing sensitive is opened.** No usage source opens a token, Keychain item or network connection. Files are read with `O_NOFOLLOW` and bounded reads, and decoded into structs that contain only usage fields, so ASF lanes and conversation text are never decoded.
- **Banked resets go through Codex.** The optional banked-reset feature (off by default) asks Codex's own app-server, with `CODEX_HOME` pinned to `~/.codex`. Codex handles its own sign-in; RingBar never reads a token.
- **What RingBar writes:** its own config, and `banked-resets.json` when banked resets are turned on. Both are real files under Application Support, never through a symlink. Nothing is written under `~/.claude`, `~/.codex` or `~/.t3`. The statusline tee is a separate script you run yourself.
- **Logging:** only config problems, at notice level.

## Celebrations

Full-screen, click-through effects like Gordon Beeming's apps, played by his MIT [MacReactions](https://github.com/GordonBeeming/mac-reactions) package.

| When | Default effect | Notes |
|---|---|---|
| A subscription's week resets | fireworks | Detected from a fresh reading in a new window |
| A subscription crosses into over pace | rain | Fires once, then re-arms after you're back under pace (or a point behind the line) |
| RingBar uses a banked reset | confetti | — |

- **No replays:** nothing plays for the first reading after launch or a config reload, or for stale data.
- **One at a time:** if several things happen together, one effect plays.
- **Reduce Motion** follows the system setting.
- **Preview:** the dropdown's **Preview Celebration** menu plays each effect.
- **Config:** change or turn effects off in `celebrations` (`confetti`, `balloons`, `fireworks`, `rain`, `lasers`, `hearts`, `thumbsUp`, `thumbsDown`, `none`).
- **Cost:** an effect briefly uses a lot of memory while it plays (about 400 MB for 3–5 s across two displays here) and returns to the ~20 MB idle footprint when it ends.

## Banked resets (Codex)

Codex accounts can hold banked reset credits. RingBar can use one for you when your week is nearly gone. It is **off by default**; turn it on per Codex subscription:

```json
"bankedResets": { "mode": "auto", "whenRemainingBelow": 0.03, "cooldownHours": 24, "minHoursToReset": 12 }
```

| Mode | What it does |
|---|---|
| `off` | No account calls at all |
| `notify` | Tells you (notification + dropdown) when a reset would be used; you use it from the menu |
| `auto` | Uses it for you, behind the guard rails below |

**Guard rails in `auto`** (all must pass):
1. **Two live confirmations.** A live read through Codex shows ≤ 3 % of the week left, and a second live read at least 90 s later confirms it, so a one-off reporting glitch spends nothing. A reading that looks wrong (over 100 % used, or a window that doesn't contain the current time) is ignored, never treated as "nearly out".
2. **Credits and timing.** At least one banked reset is available, and the week doesn't reset on its own within `minHoursToReset` (12 h).
3. **At most one per day.** After any banked reset (automatic, manual or a retry), automatic use waits `cooldownHours` (24 h), and there is at most one attempt per weekly window. The wait counts only time the Mac is on (sleep counts, shut down doesn't), so changing the clock can't shorten it. The attempt is saved **before** Codex is asked, so even a crash can't repeat it.
4. **A day's wait when switched on.** Auto mode also waits one cooldown after its history is first created, and again if the history goes missing, so lost history never means "spend now".
5. **Never twice.** The credit that expires soonest is used. Before retrying after a timeout, RingBar checks again. If the credit was already used, that counts as done. If you're no longer low or the week has changed, it doesn't send again. A resend reuses the same idempotency key.

**One account, one owner**
- Only one subscription per Codex account can turn banked resets on; the config is rejected otherwise.
- The history lives in `~/Library/Application Support/RingBar/banked-resets.json`, one record per Codex account, with a lock so two RingBar processes can't both act.
- If that file becomes unreadable, nothing is spent until you fix it. Deleting it starts a fresh 24 h wait.
- Switching to `off` or `notify` and reloading stops any automatic use already in progress.

**What you see**
- **Status:** the dropdown shows "Banked resets: 3 available · auto-use at ≤3% left", the last use, and "No automatic use before …" while auto mode is waiting.
- **Manual use:** "Use a Banked Codex Reset…" asks for confirmation, then uses one. It ignores the wait but restarts it.
- **On success:** you get confetti and a notification.
- **Check it yourself:** `RingBar --banked-check` prints the live banked-reset count without changing anything.

## Config

Copy [`config.example.json`](config.example.json) and edit it. Rings hold 1–4 subscriptions; `layout` is `combined` (one status item) or `separate` (one per ring).

| Key | Default | Meaning |
|---|---|---|
| `pace.graceFraction` | 0.03 | Leads up to 3 points never count as over pace, and the ratio's denominator never drops below 3 % of the window |
| `pace.onPaceFrom` | 0.9 | Below this ratio the label is "Under pace" |
| `pace.yellowAt` / `orangeAt` / `redAt` | 1.0 / 1.15 / 1.3333 | Where the shade starts, turns orange (~13 % of the window left), and turns red (run out with 25 % of the window left). Why these, and not 1.25 / 1.6: [docs/DECISIONS.md](docs/DECISIONS.md) |
| `refreshSeconds` | 300 | Poll interval; doubled in Low Power Mode or a serious thermal state |
| `staleAfterMinutes` / `maxAgeMinutes` | 30 / 720 | Age at which a reading is dimmed / turned grey |
| `monochrome` | false | Template icon that follows the menu bar colour; also a dropdown toggle |
| `icon.gapDegrees` / `icon.fillAnchor` | 60 / `outer` | Size of the bottom gap; `outer` drains from the top, `clockwise` drains each segment clockwise |

Errors in the file are listed at the top of the dropdown, and RingBar keeps running on the last good config (or built-in defaults).

## Accessibility

- The status item's VoiceOver label names each subscription, what is left, and the pace. The tooltip is the same summary, one subscription per line.
- Each dropdown row's label is its full text. A dimmed line under the rows says the fill is allowance left and the tick is on pace.
- **Increase Contrast** uses stronger track, unknown and pace colours in both appearances. **Differentiate Without Color** adds diagonal strokes in the pace wedge and on the dropdown bar, so over-pace is not carried by hue alone.
- Light and dark menu bars keep their own palettes. Monochrome is still the template-icon option.

## How it stays light

- Native Swift with AppKit `NSStatusItem` and `NSMenu`. The icon is drawn with CoreGraphics.
- No SwiftUI scene, webview or helper process.
- One timer with tolerance, which also wakes for freshness and reset transitions.
- Incremental, bounded tail reads of the log files.
- The icon is redrawn only when its quantised look changes.
- Measured idle numbers are in [DONE.md](DONE.md).

## Docs

- [docs/RESEARCH.md](docs/RESEARCH.md): existing apps (Gordon Beeming's ClaudeBar and CodexBar, steipete CodexBar, Claude Usage), data sources, and what is installed on this Mac.
- [docs/DECISIONS.md](docs/DECISIONS.md): the v0.2 answers to the questions left open in v0.1.
- [docs/DESIGN.md](docs/DESIGN.md): architecture, pace maths, icon geometry, safety rules.
- [docs/reviews/](docs/reviews/): Sol 6.1 reviews and what was done about each finding.
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md): credit to Gordon Beeming (MIT).
