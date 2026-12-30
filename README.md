# RingBar

Track AI subscriptions, usage and costs from the macOS menu bar. Choose segments, concentric rings, side-by-side rings or one plan. See upcoming resets, spot limits that might run out early and compare Personal, Work or All.

https://github.com/user-attachments/assets/d5f55512-10dc-438b-89a5-e34635059901

[Watch the 90-second tour](https://github.com/user-attachments/assets/d5f55512-10dc-438b-89a5-e34635059901) · [All animations](https://github.com/user-attachments/assets/0be9fdfc-853b-4e50-bfbb-373bf832c84d) · [What changed on 29 December](https://github.com/user-attachments/assets/a5fe90c2-91e4-4ac1-b32b-d0d8d802e3c9) · [Change history](docs/changes/)

**Planning a heavy job?** Compare your scheduled Codex budget with a possible early reset, then try a higher spend to see what would remain if it falls through. The pace ring always follows the account reading. [How to read the comparison](docs/INSIGHTS.md#if-codex-resets-early)

See the menu bar in [light](screenshots/hero-light.png) and [dark](screenshots/hero-dark.png). All three films use sample data. The tour uses a shortened edit of [‘Electric Dreams’ by Scott Buckley](https://www.scottbuckley.com.au/library/electric-dreams/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

For command-line use, the [portable CLI preview](Portable/AGGREGATES.md) reads an approved local snapshot and reports which providers have fresh limits. The [Windows tray preview](Windows/RingBar/README.md) uses the same Blood core. Both work independently of the macOS app. [Provider coverage](Portable/PROVIDERS.md) explains the limits of cached readings.

## Reading the ring

The example below uses **Segments**. Open **Settings…** (⌘,) to change the layout, profile and plan selection. [Compare all six options](docs/INSIGHTS.md#menu-bar).

![What each part of the ring means](screenshots/legend-light.png)

- **Up to four segments per ring.** A ring can contain up to 12 subscriptions. The icon shows pinned subscriptions and then the highest attention scores, in config position order. The dropdown shows every subscription and marks rows that are outside the icon.
- **The coloured arc is what's left** of the allowance. It drains from the top. An empty grey track means the allowance is used up.
- **A small mark inside the ring shows pace.** Crimson means you might run out early; it turns solid when you are far over or used up. Lime means room to burn: plenty left and little time before the reset. Calm subscriptions have no mark. In monochrome, over pace is a solid mark and room to burn an outlined one.
- **Grey and dashed:** no reliable reading. RingBar never shows a guessed number.
- **Dimmed:** the reading is older than 30 minutes. After 12 hours it turns grey and dashed.
- **No numbers on the icon.** Click it for the percentages.

![The right half under, on, over and far over pace, stale, and without a reading](screenshots/pace-states-light.png)

| Inner mark | Status in the dropdown | When (defaults) |
|---|---|---|
| None | Under pace / On pace | Usage is close to the even pace, or there is still time to use the allowance |
| Lime | Room to burn | More than 3 points behind the even pace, with at least 1.5× the even rate needed to use the rest by the reset (full strength by 3×) |
| Soft crimson | Over pace | You are using it faster than the week: past 1.0× the even rate |
| Solid crimson | Far over | At this rate it runs out with 25 % or more of the week still to go (1.33×), or it is already used up |

Pace is judged at the moment of the reading. The icon ranks used-up subscriptions first, then subscriptions with an over-pace or room-to-burn indicator, then calm, unpaced and unknown subscriptions. Near-ties favour icons already on screen.

## The dropdown

![The dropdown with five subscriptions in attention order](screenshots/opus/dropdown-light.png)

<sub>Dark mode: [dropdown-dark.png](screenshots/opus/dropdown-dark.png). With ⌥ held: [dropdown-detail-dark.png](screenshots/opus/dropdown-detail-dark.png). Rows are in attention order: room to burn and over pace first, calm ones last. Claude's mark is faded because the icon shows four of the five.</sub>

The top line is the answer: which limit runs out before its reset, or that everything lasts. Switch between Starred, Personal, Work and All right there; the menu stays open.

Each subscription is two short lines:
- **What's left and how you're going:** the share left, then how many hours or days over or under an even pace you are, or when it runs out. The tick on the bar marks where an account exactly on pace would be.
- **When it resets**, in local time, plus another limit of the same account if it is about to stop you.

Hold **⌥** while opening the menu to see every detail: elapsed time, all other limits, the source and the age of the reading. Settings → Menu bar → Menu rows makes that the default. **Click a row** to open its page in the dashboard.

- **Order and membership:** rows are sorted by attention when the menu opens and don't move while it is open. A fainter logo marks a subscription the icon doesn't show.
- **Signed out?** The row says so and a **Sign In** item opens Terminal with the vendor's own login command, for the same account folder and the same command RingBar reads with.
- **After a reset** worth knowing about, a line under the header names it for 12 hours.

Config errors and warnings are listed at the top of the menu. Below the rows are Open Dashboard… (⌘D), Refresh Now (⌘R), Settings… (⌘,) and a More menu with Preview Celebration, Monochrome Icon and the config file. "Use a Banked … Reset…" appears only when banked resets are turned on and Codex has a credit.

## Dashboard

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://github.com/user-attachments/assets/89e8d07e-9343-485a-be40-df2c3ceb6607">
  <img src="https://github.com/user-attachments/assets/8c4e13e7-5875-455d-b358-8df62a485ea7" alt="Overview with a one-line verdict, each limit's days over or under pace, the week ahead and the state of every integration, from sample data">
</picture>

Choose **Open Dashboard…** (⌘D) in the menu or reopen the running app. Filter by Starred, Personal, Work or All and choose 24 hours, 7 days, 30 days, 90 days or the full history.

**Star the limits you plan around** (☆ next to any limit). The menu bar, Overview, Limits, Burn and Pace then follow just those. Until you star something, that's every weekly or longer limit.

- **Overview** opens first and answers one question: will it last? It has a one-line verdict, each limit's hours or days over or under pace, the week ahead with every projected runout and reset, which lab does the work, and whether every integration is recording.
- [**Limits**](screenshots/insights/Limits-light.png) highlights the most urgent quota, shows remaining balances against even pace and lists upcoming resets in local time.
- [**Burn**](https://github.com/user-attachments/assets/3168e93a-d018-4857-9714-88a6596b26f7) and [**Pace**](screenshots/insights/Pace-dark.png) let you switch between trends and readings. Click a legend entry to focus on a limit. Hover or use the arrow keys to inspect the chart. Select a row for [the current period and earlier outcomes](screenshots/insights/Detail-light.png).
- [**Cost**](https://github.com/user-attachments/assets/5ffd4224-5502-4791-8932-fd341375895f) and [**Tokens**](https://github.com/user-attachments/assets/072e61ba-cf04-4e74-b22f-720971d72502) break usage down by source, model and time. API-equivalent values are estimates. Foundry cost metrics are shown separately.
- [**History**](screenshots/insights/History-light.png) brings subscription trends, token activity, completed periods and model totals together.
- [**Resets**](https://github.com/user-attachments/assets/6f0aaa11-4119-40e0-a08f-c5bfff35561c) shows every window as it really ran and logs each reset with its cause: on time, a manual reset, early, or announced for everyone. It adds up what was handed back early and what was left unused, and lists the public announcements.
- [**Settings**](screenshots/insights/Settings-dark.png) controls the menu bar, plan prices, profiles, alerts, motion, appearance and usage reports.

**Keyboard:** ⌘1 to ⌘8 open the pages in the sidebar's order, ⌥⌘1 to ⌥⌘4 switch the profile, ⌘[ goes back to where you were, ⌘R refreshes, ⌘, opens Settings and ⌘W closes the window. In a chart, ← and → step through the values.

The preview, screenshots and tour use sample data. RingBar renders the rings and dropdown rows inside a simulated menu bar. See the [usage and setup guide](docs/INSIGHTS.md) for how the numbers are calculated and how to add Azure Foundry, OpenAI and Claude API reports.

## Install

1. Download the disk image from the [latest release](https://github.com/jernejk/duo-ringbar/releases/latest). It needs macOS 15 or later and is built for Apple silicon and Intel.
2. Open it and drag RingBar to Applications.
3. Open RingBar. It isn't notarized by Apple yet, so macOS blocks it the first time. If you trust it, go to **System Settings → Privacy & Security** and choose **Open Anyway**.

RingBar appears in the menu bar, not the Dock. A new setup lists Claude and Codex. Codex is read from its own logs; Claude stays grey until you [choose a source for it](#data-sources) in the config file.

## Build it

Requires macOS 15 or later and Xcode 27 (Swift 6). The Command Line Tools alone can't build it: the celebrations package uses SwiftUI macros that ship only with Xcode.

```sh
./scripts/build-app.sh            # release build, ad-hoc signed: build/RingBar.app
open build/RingBar.app            # menu bar only, no Dock icon
```

`./scripts/package.sh` makes an installer instead: `build/RingBar-<version>.dmg`, for Apple silicon and Intel, plus the Homebrew cask that goes with it. To open on other Macs without a warning it needs a Developer ID certificate and Apple's notarization; the script's first lines name the two settings. It publishes nothing.

- **First run** writes a default config to `~/Library/Application Support/RingBar/config.json`. If that file disappears later, RingBar keeps using the last good config and says so; reopen RingBar to recreate the defaults.
- **One copy at a time.** A second RingBar with the same bundle id prints which one is already running and quits. To try a build next to another RingBar, build it with `./scripts/build-app.sh --dev`. That gives you `build/RingBar-dev.app` with its own bundle ID and a separate config and history in `~/Library/Application Support/RingBar-dev/`. An explicit `--config` still works.
- **Quit** from the dropdown (⌘Q).
- **Open at login** is off until you turn it on in Settings → Menu bar (offered once RingBar is in Applications). Nothing is recorded while it isn't running. macOS lists it under System Settings › General › Login Items.

| Command | What it does |
|---|---|
| `build/RingBar.app/Contents/MacOS/RingBar --dump` | Reads the sources once and prints the subscription rows, attention scores and icon selection. Shows no UI and writes nothing |
| `… --demo` | Shows built-in demo rings and reads no sources; it can't be combined with `--banked-check` |
| `… --config path/to/config.json` | Uses another config file; `RINGBAR_CONFIG` does the same |
| `… --banked-check` | Asks Codex for the live banked-reset count. RingBar changes nothing, though Codex may refresh its own sign-in as it does whenever you run it. It exits non-zero if the config has errors or a read fails |
| `swift test` | Runs the Swift unit tests |
| `python3 -m unittest discover -s Tests/StatuslineTests` | Tests the optional Claude statusline script |
| `python3 -m unittest discover -s Tests/PackagedTests` | Tests the account boundary after building the app |
| `RINGBAR_SNAPSHOT_MOTION=1 swift run RingBarSnapshots .lane/motion` | Captures the native dashboard with standard and reduced motion. Set the variable to `preview` for a sample GIF |
| `swift run RingBarSnapshots --celebrations <folder> [out:copilot-style filters]` | Draws a contact sheet of every celebration scene; `--celebrations screenshots poster` re-renders the picture above |
| `swift run -c release RingBarSnapshots --film demo <file.mp4> docs/tour.mp4` | Draws the [60 fps tour](docs/changes/#recording-a-release) from the real views with sample data and the original audio. Requires `ffmpeg` |
| `swift run RingBarSnapshots screenshots` | Re-renders the README set in `screenshots/`; `--opus` and `--compare` render `screenshots/opus/` and the UI v1/v2 sheets in `screenshots/compare/` |

A malformed command line (an option missing its value, an unknown option, or `--dump` with `--banked-check`) prints the usage and exits with status 2 before anything is read. A value can't start with `-`, so pass a file named `-x.json` as `./-x.json`. `--banked-check` contacts only accounts named by a config that actually loaded: a missing file or one with errors stops it with status 1.

If `xcode-select` points at the Command Line Tools, `build-app.sh` switches to `/Applications/Xcode.app` by itself; for `swift test` and `swift run`, put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of the command.

## Data sources

Default usage sources read local files. RingBar also makes the following public requests without sending your account, prices or usage.

| Purpose | Public sources | When |
|---|---|---|
| Currency conversion | [RBA exchange rates](https://www.rba.gov.au/rss/rss-cb-exchange-rates.xml) | Once a day |
| Completed reset announcements | [tokenusage.dev](https://tokenusage.dev/resets) | Every 15 minutes for supported labs, with an extra check after an early reset |
| Possible early Codex reset | [codex-reset.com](https://codex-reset.com/) and [codex-resets.com](https://codex-resets.com/) | Every 15 minutes when Codex is enabled |
| Major releases | [OpenAI RSS](https://openai.com/news/rss.xml) and [Claude release notes](https://platform.claude.com/docs/en/release-notes/overview) | Every six hours for enabled labs. A failed lookup can retry after 15 minutes |

Under **Settings → Dashboard**, turn off **Look up reset announcements** to stop all three news lookups, or disable just **Model launches and limited offers**. Both are on by default. Selected temporary offers are bundled with an expiry and a link to their source. RingBar never applies a multiplier to a provider reading.

| Subscription | Sources | Notes |
|---|---|---|
| Claude (`~/.claude` only) | `usage-guard` (default): `~/.claude/usage-guard/state.json`, written by JK's `ai_usage.py` hooks, personal lane only<br>`statusline` (opt-in) reads `~/.claude/ringbar-statusline.json`<br>`t3-logs` (opt-in): `rate_limit_event`s in `~/.t3/userdata/logs/provider`<br>`claude-cli` (opt-in): Claude Code's own `/usage`, the only source that names the per-model weeks | The freshest valid reading wins, and limits only one source knows are merged in. T3 events must be newer than the settings file. An unlisted built-in `claudeAgent` uses `~/.claude` when no other Claude instance is listed. Listed instances must bind to `~/.claude`. Reset fallback: `SUN 10:00 Australia/Brisbane` |
| Codex (`~/.codex` only) | `rollouts`: `rate_limits` events in `~/.codex/sessions/…/rollout-*.jsonl`<br>`usage-guard`<br>`app-server` (opt-in) | The weekly window is the one with `window_minutes == 10080`. The Spark bucket is ignored |
| GitHub Copilot | `usage-guard`, `copilot-api` (opt-in) | Monthly window, resets 00:00 UTC on the 1st. It sits in the example config's disabled `extras` ring |
| Antigravity | `usage-guard`, `agy` (opt-in) | The cache has no reading time. The CLI shows the most-used active weekly group and details for additional quotas |
| SuperGrok | `grok-cache`, `grok-billing` (opt-in) | Grok Bot’s local billing cache retains its observation time. The CLI supplies current billing usage while it is signed in, and its session files supply tokens per turn |
| Muse | — | Shows grey until a read-only source is available |

Enable a CLI source by adding its ID to the subscription's `sources` list. Each command runs at most once every 15 minutes per account, also when two subscriptions read it or a setting changes. Only a fresh start of RingBar asks sooner. The vendor CLI uses its own sign-in. A failure backs off to about once an hour; waking the Mac, Refresh Now or a changed source setting asks again at once. A command you install or update later is found by itself. None of these commands runs a model turn. A reply that reports a turn, tokens or a cost pauses the source for a day, and restarting RingBar or reloading its config doesn't end that pause.

| Opt-in source | Command |
|---|---|
| `app-server` | `codex app-server --stdio` → `account/rateLimits/read`, with `CODEX_HOME` and the working directory set to the personal `~/.codex` |
| `copilot-api` | `gh api /copilot_internal/user` |
| `grok-billing` | `grok usage --json`, or `grok agent stdio` → `_x.ai/billing` on older versions |
| `agy` | `agy usage` from 1.6.2, `agy -p /usage --output-format json --print-timeout 30s` from 1.5 |
| `claude-cli` | `claude -p /usage --output-format json` in safe mode, without saving a session |

**Links in the vendors’ folders.** Claude Code, Antigravity’s CLI and Grok’s read their own folders whenever they start, and follow the links in them. If one leads to another drive, or to Desktop, Documents, Downloads, iCloud or another app’s files, macOS asks for access in RingBar’s name. Until somebody answers, other apps that need the same permission wait too. So RingBar reads the links first and doesn’t start such a command; the source says which link it is. Put a copy in its place, and the command runs again when its next call is due. A link into a client account’s folder counts too.

**On a Mac nobody looks at,** such as a server, leave the command sources out altogether. `t3-logs`, `rollouts`, `usage-guard`, `statusline` and `grok-cache` only read files.

The Claude `oauth` source is deferred. RingBar skips it with a config warning.

**Claude Code.** To refresh the weekly allowance from the statusline, add `"statusline"` to the Claude subscription’s `sources` and follow the instructions in [statusline-tee.py](scripts/statusline-tee.py). This optional script writes the allowance fields locally. RingBar leaves your shell scripts unchanged. Claude web and desktop usage appears once a configured source records it.

**Freshness.** RingBar keeps the last good reading during an incomplete write. When a finished usage-guard or statusline file drops a reading, RingBar switches to another valid source or shows grey. Codex logs activity on each turn, so an idle Codex dims after 30 minutes.

**No reading?** When Claude has no usable reading, the menu row, the Limits page and the Pace page say why (for example, no usable T3 limit event within `maxAgeMinutes`, a missing usage-guard cache, or a signed-out Claude Code) and list fixes in order, with Retry. Only then does RingBar run `claude --version` and `claude auth status --json` (read-only, automatically at most every 10 minutes per running app) and keep just the signed-in flag, sign-in method, plan type, expiry and version. Retry and Refresh Now recheck sign-in immediately if a reading is still missing. `RingBar --dump` prints the same diagnosis.

**Sleep and wake.** On wake, an expired ring turns grey before the next poll. RingBar waits five seconds for files to settle and discards results from pre-sleep polls. A reading more than two minutes ahead of the Mac’s clock stays hidden until the clock catches up.

### When a segment is grey

The dropdown row says why. The common cases:

| The row says | What it means |
|---|---|
| `usage-guard cache: not found at ~/.claude/usage-guard/state.json` | The usage-guard hooks haven't run on this Mac yet |
| `T3 settings are unreadable` | `t3-logs` refused an unreadable or malformed provider binding |
| `last reading is 13 h old` | Nothing has refreshed this subscription for longer than `maxAgeMinutes` |
| `reset at Sun 10:00; waiting for a fresh reading` | The window has ended and no reading from the new window has arrived yet |
| `no recent weekly rate-limit events` | Codex hasn't run within `maxAgeMinutes` |

## Credential rules (enforced in code)

- **Personal accounts only.** `configDir` must resolve to `~/.claude` and `codexHome` to `~/.codex`. RingBar uses the macOS account’s home directory and refuses symlinks at either root or `~/.t3`. Personal and Work are reporting profiles.
- **Client account folders are refused everywhere.** That covers any path component starting with `.claude-` (except `.claude-plugin`) or `.codex-client`, in any letter case, both as written and with symlinks resolved. It applies to the sources and their folders, `--config`/`RINGBAR_CONFIG`, and the `bankedResets.codexBinary` and `antigravity.binary` overrides. Aliases that resolve into client folders are refused too (`PathGuard`).
- **Usage data.** Local readers extract usage fields. The opt-in CLIs use their own sign-in and a short environment allowlist. Enabled OpenAI and Claude organization reports use admin credentials from RingBar’s environment. [Configure reports](docs/INSIGHTS.md#cloud-reports) with public IDs only.
- **Personal plans only.** A Codex or Grok account on a team, business or school plan shows no limit here, its sessions aren't counted, and its banked resets can't be used. Before spending, the sending Codex session must identify a known personal plan and confirm the chosen weekly window and available credit; Grok checks the figure's owners and active plan, leaving upgrade offers out.
- **Banked resets go through Codex.** The optional banked-reset feature (off by default) asks Codex's own app-server, with `CODEX_HOME` pinned to `~/.codex` and the working directory inside it. Codex handles its own sign-in; RingBar never reads a token.
- **What RingBar writes:** its config, [usage history](#history-and-dashboard-data), alert preferences and, only when banked resets are on, `~/Library/Application Support/RingBar/banked-resets.json` and its lock. Those two stay there whatever `--config` says. Each is a real, regular file, never written through a symlink.
- **Logging:** config problems, banked-reset failures and a second copy quitting, at notice level. Tokens are never logged.

## Config

Copy [`config.example.json`](config.example.json) and edit it. JK’s five-subscription setup for this build is in [`docs/config.jk-5.json`](docs/config.jk-5.json). Choose **Reload Config** after saving.

```json
{ "id": "codex-personal", "provider": "codex", "label": "Codex · ChatGPT Pro 100", "color": "#10A37F",
  "position": 1, "codexHome": "~/.codex", "sources": ["rollouts", "usage-guard"] }
```

**Rings and subscriptions**

| Key | Meaning |
|---|---|
| `rings[].id`, `label`, `enabled` | A ring holds 1–12 subscriptions. Disabled rings aren't shown but are still checked |
| `rings[].scope` | `personal` (default) or `work` for history and dashboard filtering |
| `subscriptions[].id`, `label`, `color` | `id` is unique across rings; `color` is `#RRGGBB` or `#RRGGBBAA` |
| `subscriptions[].provider` | `claude`, `codex`, `copilot`, `antigravity`, `grok`, `muse` or `fixture` |
| `subscriptions[].position` | Order within the ring. Segment 0 starts at the bottom left and runs clockwise |
| `subscriptions[].sources` | Which sources to read. The freshest valid reading wins, and list order breaks ties. A source this build doesn't have is skipped with a warning |
| `subscriptions[].monthlyPrice` | Optional monthly subscription cost in its billing currency |
| `subscriptions[].currency` | Billing code such as `AUD` or `USD`. Existing prices without a code remain USD |
| `insights.currency` | Main display currency, default `AUD`. New prices entered in Settings default to this currency |
| `subscriptions[].pinned` | Prefer this subscription when selecting icon segments |
| `antigravity.binary` | Optional absolute path to agy, with `~` expanded. Client account folders are refused |
| `configDir` / `codexHome` | Only `~/.claude` / `~/.codex` |
| `resetFallback` | Used when a source has no reset time, e.g. `"SUN 10:00 Australia/Brisbane"` or `"MONTH 1 00:00 UTC"` |
| `t3Instance` | The T3 provider instance for `t3-logs` (default `claudeAgent`) |

**Settings**

| Key | Default | Meaning |
|---|---|---|
| `pace.graceFraction` | 0.03 | A lead of up to 3 points never counts as over pace, and the shade fades in over the next 3 |
| `pace.onPaceFrom` | 0.9 | Below this rate the status is "Under pace" |
| `pace.yellowAt` / `orangeAt` / `redAt` | 1.0 / 1.15 / 1.3333 | Where the shade starts, turns orange and turns red (red means running out with 25 % of the window left) |
| `pace.burnFrom` / `burnStrongAt` | 1.5 / 3.0 | Catch-up rates where the Room to burn indicator begins and reaches full strength |
| `refreshSeconds` | 300 | Poll interval, 60–3600; doubled in Low Power Mode or a serious thermal state |
| `staleAfterMinutes` / `maxAgeMinutes` | 30 / 720 | Age at which a reading is dimmed / turned grey |
| `monochrome` | false | Template icon that follows the menu bar colour; also a dropdown toggle |
| `layout` | `combined` | `combined` puts all rings in one menu bar item; `separate` gives each ring its own |
| `icon.gapDegrees` / `icon.fillAnchor` | 60 / `outer` | Size of the bottom gap (20–120). `outer` drains each segment from the top; `clockwise` drains each one clockwise |
| `icon.style` | `segments` | `segments`, `nested`, `individual`, `highestPrice`, `mostUsed` or `focus` |
| `insights` | `{}` | Dashboard and tray profiles, per-subscription overrides, focus selections, alerts and appearance |
| `insights.starred` | — | IDs of the limits to follow, e.g. `["claude-personal", "codex-personal"]`. Without it, every weekly or longer limit |
| `insights.detailedMenu` | false | `true` shows every detail in the menu; ⌥ shows the other view |
| `insights.resetNews` / `insights.earlyReset` | true / true | Look up reset announcements / notify when limits are reset early |
| `insights.labNews` | true | Show model launches, selected features and temporary offers when reset news is enabled |
| `reports` | `[]` | Optional cloud usage reports. See [Cloud reports](docs/INSIGHTS.md#cloud-reports) |
| `icon.maxSegments` / `icon.selection` | 4 / `attention` | Display 1–4 segments per ring. `position` fills available slots in config order after pins |
| `history.enabled` / `history.path` | true / `~/Library/Application Support/RingBar/history.sqlite` | Enable usage history and optionally set its file location |
| `pricing` | `{}` | Per-model rate overrides in USD per million tokens, with `input`, `output`, `cacheRead` and `cacheWrite` rates |
| `celebrations` | on, all `lab` | One effect per moment. See [Celebrations](#celebrations) |

**Mistakes in the file**
- **Errors** (bad JSON, a wrong type, an unknown provider, more than 12 subscriptions in an enabled ring, a client account path…) are listed at the top of the dropdown with the line or key that's wrong. RingBar keeps running on the last good config, or on the built-in defaults, and never overwrites your file. Monochrome Icon is disabled until the errors are fixed.
- **Warnings** (a misspelt or unknown key, a skipped source, an unknown config version) are listed too, and the config is used. Keys starting with `_` or `$` count as comments.

## Celebrations

[Watch the gallery](https://github.com/user-attachments/assets/0be9fdfc-853b-4e50-bfbb-373bf832c84d) · [Try the effects in Settings](docs/INSIGHTS.md#motion-and-effects)

One look tells you which lab it was and what happened. Scenes play over everything, clicks go through them, and the confetti carries the lab's own marks.

![Twelve scenes: a cartoon engineer presses the button for Codex, Claude's critter presses its own, a manual reset ticket stamped USED, Copilot's calendar loses a page, Claude and Antigravity start a new week, Copilot does a face-palm, Claude's critter sleeps, and Codex leaves a terminal prompt. In the last row it rains code on Codex, Claude's critter holds an umbrella in a storm, and Copilot's month fills up too fast](screenshots/celebrations.png)

| What happened | Config key | What you see |
|---|---|---|
| A week started over on time | `weeklyReset` | The ring fills up again. Antigravity's confetti falls upwards, Grok's circles the ring first, and Claude's critter hops onto the card |
| A month started over (GitHub Copilot) | `monthlyReset` | The old month's last page falls off the calendar |
| 5 hours are back | `shortReset` | A small pill under the menu bar icon, and only when at least a quarter had been used |
| A new model ships | `modelLaunch` | Codex launches orbit together. Claude models arrive as a group of robots |
| A temporary increase starts | `usageBoost` | A small 2× badge under the menu bar |
| A selected feature ships | `feature` | A short sparkle by the menu bar |
| A manual reset was used | `bankedReset` | A ticket is stamped USED and the ring refills. The card counts the resets you have left |
| Limits started over early and nobody used a manual reset | `surpriseReset` | Codex: a cartoon engineer hits the big red button. The card says "Tibo pressed the button" when the reset was [announced](docs/INSIGHTS.md#resets). Claude's critter has a button of its own |
| Nothing left | `out` | The lab's light goes out. For GitHub Copilot, a face-palm: "Out again." |
| Using it too quickly | `overPace` | It rains across the whole screen, on each lab in its own way (below). A bar shows how far your use has run past the time gone by. **Far over pace** is a storm. You get each once, and again only after you have been back under pace, or on pace with a point to spare |

| Over pace on | Rain | Storm |
|---|---|---|
| Claude | The critter opens its umbrella | A gust turns the umbrella inside out and takes it away |
| Codex | It rains code, and the terminal types "slow down?" | "flood warning" |
| GitHub Copilot | Green squares fill the month faster than the days go by | The pilot can't watch |
| Antigravity | The clouds are on the floor and it rains upwards | The rain carries the card off with it |
| Grok | Nothing falls. A black hole draws it all in | The hole grows as it eats |


- **Early or manual?** Codex, Claude, Antigravity and Grok all have resets you can spend yourself, and in the numbers one looks just like a gift from the lab. RingBar asks for a fresh count and waits up to 90 seconds before it decides. It only names the cause when it has one count from before the reset and another from after, or when the lab announced the reset. Otherwise it says "early reset".
- **You don't miss one.** A reset that happened overnight plays when you're back, for up to 12 hours. Nothing plays on a locked or sleeping screen, or while an app is full screen, so none lands on your slides. The menu keeps the last reset as a line for 12 hours, and one that the lab gave you early also sends a notification.
- **Never a barrage.** One scene per account, at most three in a row, the rarest first. Nothing plays for stale data or for the first reading RingBar has ever seen.
- **Preview** every scene from the menu (**Preview Celebration**) or with ▶ in Settings → Motion and effects, where each moment can also be switched to a plain [MacReactions](https://github.com/GordonBeeming/mac-reactions) effect: `confetti`, `balloons`, `fireworks`, `rain`, `lasers`, `hearts`, `thumbsUp`, `thumbsDown` or `none`. The default is `lab`.
- **Motion** follows macOS. With Reduce Motion a scene is one still card with the same words. `waitForFullScreen: false` lets scenes play over full-screen apps.
- **Cost:** about 350 MB and 5% of one core for the 3–6 seconds a scene plays, then back to the idle footprint.
- **The artwork** is original: the engineer and the Copilot pilot are pixel art generated with Codex, the critter is drawn in code. The engineer is a generic cartoon, not a portrait.

## Manual resets

Most labs now hand out resets that you spend yourself. **One can expire days before your allowance starts over.** **Limits → Manual resets** has a line for every subscription: how many you hold and when they expire, or where to look when RingBar can't count them.

| Subscription | Where the count comes from |
|---|---|
| Codex | The optional `app-server` source |
| Antigravity | `agy usage`, when it lists banked resets |
| Claude | Claude Code's `/usage`, if it mentions held resets. Otherwise look under Settings › Usage in Claude, or run `/limit-reset` |
| Grok | Not readable. Look on grok.com under Settings › Usage |
| GitHub Copilot | No manual reset known |

The Antigravity and Claude counts are read from the shapes inside their CLIs (agy 1.6.3, Claude Code 2.1.345). They haven't been seen with a real reset on an account yet. RingBar shows "No count" until one is reported, never a guessed zero.

A count behaves the same whichever lab it is from. The menu shows it, and highlights the countdown and local deadline during the last 24 hours. For an optional reminder, choose **Settings → Alerts → Manual reset expiring soon**.

## Banked resets (Codex)

RingBar can also spend a reset for you, on Codex only. That is **off by default**. To allow RingBar to use a credit when your week is nearly gone, configure the Codex subscription as follows.

```json
"bankedResets": { "mode": "auto", "whenRemainingBelow": 0.03, "cooldownHours": 24, "minHoursToReset": 12 }
```

| Mode | What it does |
|---|---|
| `off` | Disables the reset controller and all spending. An enabled `app-server` source still reports expiry dates. |
| `notify` | Tells you (notification + dropdown) when a reset would be used; you use it from the menu |
| `auto` | Uses it for you, behind the guard rails below |

**Guard rails in `auto`** (all must pass):
1. **Two live confirmations.** A live read through Codex shows ≤ 3 % of the week left, and a second live read at least 90 s later confirms it, so a one-off reporting glitch spends nothing. A reading that looks wrong (more than 101 % used, a window that isn't a week long or doesn't contain the current time, or a reading more than 5 minutes old) is ignored, never treated as "nearly out".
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
- The dropdown shows the available credits separately from the weekly reset. If the reset controller is enabled, it also shows the policy, last use and any cooldown.
- **Manual use:** "Use a Banked Codex Reset…" asks for confirmation, then uses one. It ignores the wait but restarts it.
- **On success:** you get the [ticket scene](#celebrations) and a notification.
- **Check it yourself:** `RingBar --banked-check` prints the live banked-reset count. RingBar changes nothing; Codex may refresh its own sign-in.

## History and dashboard data

RingBar records a usage sample for each subscription with a fresh or stale reading, up to one per five-minute UTC slot. A live reading takes precedence over a backfilled sample. Codex rollouts can fill in earlier weekly usage. The token ledger reads personal Claude and Codex logs including archived Codex sessions, Grok's session files, supported Copilot and Antigravity usage events, and enabled cloud reports. It groups counts by account, model and hour. The dashboard groups days in the Mac's local time zone.

The data lives in a private SQLite database at `~/Library/Application Support/RingBar/history.sqlite` by default. Set `history.path` in the config to use another location. Five subscriptions produce about 60 MB of usage samples per year, plus the token ledger and its scan checkpoints. History is kept until you delete it. Set `"history": {"enabled": false}` to stop recording and scanning. While RingBar is quit, delete the database and any accompanying `-wal` and `-shm` files to clear it. A later scan with history enabled can rebuild available history from the logs.

RingBar stores times, counts, model identifiers, subscription IDs from your config and their scopes at collection. It leaves out log paths, project and working-directory names, raw request and session IDs, message text and credentials. It uses digests to recognise records and files it has already seen.

API-equivalent costs are calculated from the stored counts. RingBar uses config `pricing` overrides in USD per million tokens, its bundled LiteLLM rates dated 23 November 2026, then T3's existing local LiteLLM cache. When a rate lacks cache prices, cache writes use the input rate and cache reads use 10% of the input rate. Models without rates show up as unpriced.

**Currencies and subscription leverage.** In Settings → Subscriptions, search by name or code for your main currency and each bill’s original currency. Changing a billing code preserves the number you entered. The RBA table is cached locally and retried after 15 minutes on failure. A red asterisk marks USD amounts while the first sync is pending. Mixed-currency totals wait for conversion. Choose Refresh rates to retry immediately. All periods use the latest cached rate.

**Cost** compares the API list value of tokens recorded on this Mac against all paid plans in the selected profile, including plans without logs. Fees are prorated using 30.44 days per month. The estimate excludes cloud reports and unpriced tokens. Work on other devices may be missing. See [how to interpret the full-quota ranges](docs/INSIGHTS.md#subscription-leverage).

Run `RingBar --history-stats [--config <file>]` to read sample counts, recent token totals, costs and database size. Use `RingBar --scan-history-once [--config <file>]` to scan and exit without opening a UI.

## Accessibility

- The status item's VoiceOver label names each subscription, what is left, and the pace. The tooltip summarises the subscriptions currently drawn in the icon.
- Each dropdown row's label is its full text. Its help text and its tooltip say that the bar is what's left and the tick is an even pace.
- **Increase Contrast** strengthens tracks, unknown readings and pace indicators. **Differentiate Without Color** adds diagonal strokes to over-pace wedges and dropdown bars.
- Light and dark menu bars keep their own palettes. Monochrome is still the template-icon option.

## How it stays light

- **Native and simple.** Swift with AppKit `NSStatusItem` and `NSMenu`; the icon is drawn with CoreGraphics. The dashboard is a SwiftUI window created only when you open it. No webview or helper process. Opt-in CLI sources and banked-reset checks briefly run their vendor commands.
- **History stays incremental.** A five-minute heartbeat writes one row per subscription. The token scanner reads only bytes appended since its last pass. On an M5 Max, the first scan of about 820 MB of logs took 4.3 s (3.9 s of CPU, 61 MB peak); a pass over unchanged logs reads nothing. On 23 Dec 2026, 14 GB of logs took 10 minutes in the background of a very busy Mac, and the next pass 11 s.
- **One timer.** A single tolerant timer polls every 5 minutes and also wakes for freshness and reset transitions.
- **Small reads.** Log files get incremental, bounded tail reads.
- **Redraw on change.** The icon is redrawn only when its quantised look changes.
- **Measured** on an M5 Max:
  - 23 Dec 2026, five subscriptions with their CLI sources and history on: 19 MB physical footprint (29 MB peak) and 8.5 s of CPU in the first 26 minutes;
  - 24 Nov 2026, five subscriptions with history on: about 17 MB physical footprint (18 MB peak), and 0.14 s of CPU in the first five minutes;
  - 15 Nov: an icon render (1×, 2× and 3×) of about 0.1 ms.

  Earlier measurements are in [DONE.md](DONE.md).

## Development

| Path | Contents |
|---|---|
| `Sources/RingBarCore` | Models, pace and shade maths, config and validation, `PathGuard`, sources and providers, the refresh coordinator, and the CoreGraphics renderer. Headless |
| `Sources/RingBarUI` | The dropdown row and notice views, shared with the snapshot tool |
| `Sources/RingBarDashboard` | The SwiftUI + Swift Charts dashboard window, its model and `FixtureHistory` |
| `Sources/RingBarCelebrations` | The scenes: a clock-driven stage, the drawn critter and the two sprite sheets (cut with `scripts/cut-sprites.swift`) |
| `Sources/RingBar` | The app: status items, menu, reload, celebrations, banked resets, `--dump` |
| `Sources/RingBarSnapshots` | Renders `screenshots/` (`--opus`: the attention and dashboard set; `--compare`: the UI v1/v2 sheets; `--live <config> <dir>`: the same pictures from real data, to a folder outside the repo) |
| `Tests/RingBarCoreTests` | swift-testing suites. They cover pace and shade, windows and resets, freshness, the sources, config IO and validation, `PathGuard`, rendering, the dropdown text, celebrations and banked resets |

## Docs

- [Dated change history](docs/changes/) with recordings, screenshots and short written updates.

- [STATUS.md](STATUS.md): what changed on 23 December 2026, how it was checked and what is still open. Earlier reports are in [docs/status/](docs/status/).
- [docs/DECISIONS.md](docs/DECISIONS.md) explains the v0.2 pace, refresh and accessibility defaults.
- [docs/DESIGN.md](docs/DESIGN.md): architecture, pace maths, icon geometry, safety rules.
- [docs/PLAN-attention-dashboard.md](docs/PLAN-attention-dashboard.md): the 24 Nov plan for attention ranking, Antigravity, history and the dashboard, with the plan review's dispositions.
- [docs/RESEARCH.md](docs/RESEARCH.md): existing apps (Gordon Beeming's ClaudeBar and CodexBar, steipete CodexBar, Claude Usage), data sources, and what was installed on the first Mac.
- [docs/reviews/](docs/reviews/): Sol 6.1 reviews and what was done about each finding.
- [DONE.md](DONE.md): the first overnight build report (1–2 Nov 2026).
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md): credit to Gordon Beeming (MIT).

### Copilot organization pool

If GitHub confirms your Copilot account uses an organization credit pool and
does not have a personal budget, enable **Organization pool (no personal cap)**
for the Copilot subscription in RingBar’s dashboard Settings. In JSON the
equivalent per-subscription option is `"copilotOrgPool": true`. This is a local
display setting, not automatic account detection. It stops quota polling for
that lane; RingBar shows **Org pool**, not a made-up balance, pace, reset or
threshold alert. Existing capped Copilot subscriptions are unchanged. Turn it
off if your organization assigns you a personal budget. Check
[GitHub’s AI usage guidance](https://docs.github.com/en/copilot/how-tos/manage-and-track-spending/monitor-ai-usage)
for actual credits used. RingBar does not import those credits in this mode.
