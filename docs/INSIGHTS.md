# RingBar usage guide

Choose **Open Dashboard…** (⌘D) from the menu bar. Use the sidebar to move between views. The top bar keeps the profile and range in reach. Back preserves the profile on pages such as Limits even when a previously inspected limit has lost its star. [AvaCodeStats](https://github.com/jk-avanade/AvaCodeStats) inspired the usage and reset views.

## Overview

Overview answers "will it last?" before anything else.

- **The verdict** names the limit that runs out first, or says that everything lasts until its reset.
- **Pace** puts each limit on one scale. "19h over" means you have used what an even pace would have used 19 hours from now. "2d under" means you could stop for two days and be back on pace. The scale is time, so a 5-hour limit and a month compare fairly.
- **The week ahead** draws every limit's window with now, its reset and, if this rate holds, the moment it runs dry.
- **Who does the work** splits recorded tokens by lab. It counts the logs that Claude Code, Codex, the Antigravity, Copilot and Grok CLIs keep on this Mac, plus your cloud reports. Chats in a browser or a desktop app such as Grok Bot leave no token log.
- **Integrations** shows whether each source is recording, how old its last reading is and what to do if it isn't.

### If Codex resets early

The weekly row always uses the deadline from your account. When [Codex Reset](https://codex-reset.com/) or [Codex Resets](https://codex-resets.com/) reports a dated commitment, a second budget appears below it and in Burn detail. The link goes to the source post. Two trackers quoting the same post give one piece of evidence. A score describes the strength of the announcement. It gives no probability for your account. [OpenAI explains which resets may be discretionary](https://help.openai.com/en/articles/20001498-how-resets-work-in-codex).

Both budgets divide the same remaining allowance by the hours to each deadline. The multiplier compares those two rates. **Using** is the observed average since the window opened, shown once a forecast is possible. Each pace distance starts at the real opening of the window.

Expand **Plan for a miss**. The slider starts at what you can spend by the early deadline while keeping an even weekly pace. Drag it to try a heavier workload. The daily figure shows how much would remain per day until the scheduled reset if the announcement falls through. Short limits can still stop work, and automatic manual resets can still spend a credit.

Conflicting dates, an old or provisional reading, a reset already seen on this account or a passed deadline suppress the comparison. A failed connection can keep a signal for at most 45 minutes from the source timestamp. The plan never changes alerts, history, the menu ring or credit decisions.

### Reading tokens and cost

Total tokens include cache reads. The smaller uncached count includes fresh input, cache writes and output. Reasoning is already counted in output. The ring separates those inputs, reads and output. The hit rate uses input alone, so it can differ from the green segment.

The Cost ring splits estimated API value for priced records. **Without cache hits** reprices reads as fresh input. The centre shows the share of that estimate avoided through cache hits. The leverage summary in **Who does the work** opens Cost and uses the same plan fees, period and attribution. Its total divides combined value by combined prorated fees.

The Grok billing source reports one weekly percentage. It does not supply the You, Routines and Bot split. The Burn detail points you to Grok Bot usage for that view. Local CLI tokens cannot reconstruct it.

## Stars

Click ☆ next to any limit to follow it. The menu bar, Overview, Limits, Burn and Pace then show only starred limits. This also works for one limit inside an account, such as a per-model week. Until the first star, RingBar follows every weekly or longer headline limit. **Follow** on Overview lists all limits in one place and can go back to that default.

## Reading the dashboard

- **Limits** sorts exhausted quotas and early runouts first. The top panel highlights a projected runout, a reached limit or the next reset. The coloured bars show how much is left. The notch marks the balance you’d have at even pace. Choose **Attention** to show risks and missing data. Click a row or an entry in **Upcoming resets** to see its history. The timeline covers the entire profile.
- **Burn** plots the share used in each period. The detail view shows hourly or daily changes and earlier periods. A reset starts a new period. A drop at reset does not count as negative usage.
- **Pace** shows usage minus elapsed time in percentage points. At 60% used halfway through a week, the difference is +10 points. The sustainable budget is the remaining allowance divided by the time left. The rate is shown per day, hour or minute.
- **Cost** and **Tokens** show calls, uncached input, cache reads and writes, output, cache hit rate and model breakdowns. Reasoning is included in output. Choose a single source to isolate one account or resource. Group the chart by provider or model, then switch the table between **Accounts**, **Models** and **Days** (**Hours** for 24 h).
- **History** compares use over time with the configured subscription prices. Prices use your main currency (AUD by default). Models without a rate remain unpriced. Set custom rates in the [config](../README.md#config).

Forecasts use the average rate at the last observation. The default grace is three percentage points. Every forecast, including what goes unused and whether a limit will be close, waits for the configured share of the period to elapse and a fresh, confirmed reading. A stale reading, estimated reset, failed refresh or an unconfirmed drop pauses recommendations. New quota windows become active when the provider reports them. No forecast spends a reset credit.

**Alerts** are optional. Set warning and critical usage thresholds in **Settings**, or choose the 75% and 90% preset. Zero disables a threshold. Each enabled threshold can notify once per confirmed quota period. A separate switch covers far-over-pace readings.

**Manual resets** have their own expiration dates. **Limits → Manual resets** has a line for every subscription. Codex's optional `app-server` source, Antigravity's and Claude Code's `/usage` supply counts during their normal read when they have them; for the others the line says where to look. The menu counts down the last 24 hours and the Limits dashboard lists each known date in local time. A newer usage reading from a rollout leaves the credit deadlines intact. Choose **Settings → Alerts → Manual reset expiring soon** for a reminder during the last day, even if usage is low. Viewing deadlines and enabling reminders both leave reset spending off when it was off.

## Resets

RingBar reads resets off the usage it recorded, so the log reaches back to the first sample.
Late credit counts take their place in time, and changing the displayed range keeps each reset's cause the same. When either spending or expiry could explain a missing credit, the log says **Early reset**.

| Cause | How RingBar knows |
|---|---|
| On time | The window ended when the provider had said it would |
| Manual reset used | The allowance started over early, and between the counts around it the number of manual resets fell by more than expiries explain. Each credit pays for one reset |
| Reset for everyone | It started over early and an announcement was posted around that time |
| Surprise reset | It started over early, no manual reset was spent and nobody announced it. Where a lab has manual resets (Codex, Claude, Antigravity, Grok) that takes one count from before and one from after |
| Early reset | An early reset on one of those labs without the two counts, so it may have been a manual one |

- **Every window, as it really ran** draws each window from its start to its real end. The fill is what had been used by then, so unused allowance shows as empty space.
- **Handed back early** adds up what early resets returned. **Left when time was up** is the average unused share of weekly and longer windows that ran their full time.
- **Announcements** come from [tokenusage.dev](https://tokenusage.dev/resets), which watches public posts from the Codex and Antigravity teams. A new confirmed automatic reset asks for a reading. An unclassified post, forecast or credit announcement alone cannot explain an early reset.
- **From the labs** links to recent official releases and time-limited promotions. The first successful check for each lab is silent. RingBar groups models in the same check, limits automatic launch scenes to one per lab per day and ignores routine updates, benchmarks and permanent pricing claims. The play button previews a scene without changing your data. [Network settings and intervals](../README.md#data-sources) give the controls.
- **Notify when limits are reset early** (Settings → Alerts, on by default) says so even if you miss the [celebration](../README.md#celebrations). It stays quiet about a manual reset and about one whose cause isn't known.

## Subscription leverage

**Cost → Subscription leverage** divides the estimated API list value of local tokens by the fees for the same period. The bars compare each plan’s multiple with the largest multiple in view. A plan with no local logs still contributes its fee. A free plan contributes neither value nor fees. Filtering to a single source isolates that subscription. Cloud reports, other devices and models without prices can leave gaps. This comparison cannot establish actual savings.

**Theoretical API spend** is a very unstable estimate. RingBar multiplies the recorded increase in each weekly quota by its full-week benchmark, then adds the low and high values separately. For example, 40% of one week and 20% after a reset count as 60% of a full week. If the range starts midweek, its first reading is the baseline. Stale readings, short windows, repeat observations and recoveries from downward corrections do not add spend. Missing readings can hide usage, and the account meter may include cloud work or other devices. Only paid plans with a matching benchmark and usable readings contribute. This overlaps the local token estimate. Never add the two.

The **100% use** comparison assumes you consume a full weekly allowance every week and scales the weekly figures by 52/12. The December 2026 ranges use the middle half of accounts in [Wokey’s measurements](https://wokey.ai/coding-plan-comparison) for Claude and Codex Plus and Pro 200. Pro 100 uses the wider spread of conflicting studies collected by [Which Model HQ](https://whichmodelhq.com/guides/plan-multiples-compared). They are dated estimates, sensitive to model mix, caching and vendor changes. RingBar matches named tiers only. It does not infer a plan from a fee or count separate promotional API credits.

## Inspecting a chart

Hover over a Burn or Pace line to see the nearest recorded value and timestamp. Hover over a name to highlight that limit. Click the name to keep it highlighted, then click again to compare all limits. Click the chart or focus it using the keyboard and press **←** or **→** to move between values. The arrows follow the highlighted limit or the first available series. **Esc** clears the selection. Cost and Tokens support the same keys. VoiceOver users can adjust the focused chart to hear the date and values.

For a wide range, **Trend** keeps the first point after each break and the last fresh reading in each labelled interval. **Readings** shows the finer time slots. The chart labels both intervals. Five-minute slots are available through 30 days, 15-minute slots for 90 days and hourly slots for All. The line breaks at stale or missing slots, resets and large drops within a period. A dotted line bridges a stretch without readings, such as a night with the Mac asleep. It shows where usage picked up again, not a measured path. A single mark means only one reading was available. The tooltip reports recorded values. Curves are a visual aid. Selecting a trend leaves the totals and forecasts unchanged.

**Pace** uses percentage points (pp). The dashed line at 0 pp means even pace. In the table, **1× used** represents one full allowance in observed increases, which can span multiple resets.

## Keyboard

| Keys | What they do |
|---|---|
| ⌘1 to ⌘8 | Open the pages in the sidebar's order |
| ⌥⌘1 to ⌥⌘4 | Switch to Starred, Personal, Work or All |
| ⌘[ | Go back to where you were, including the profile, the limit and how far you had scrolled |
| ⌘R | Refresh now |
| ⌘, | Open Settings |
| ⌘W | Close the window |

## Motion and effects

Under **Settings → Motion and effects**, choose **Follow macOS**, **Always reduce** or **Full motion**, then **Save changes**. Full motion explicitly overrides the macOS Reduce Motion preference. Reduced motion keeps the charts, metric changes and menu rings still. Ring fills animate only when the same subscriptions remain in place and the balance changes by at least three percentage points. Low Power Mode also disables the menu animation. Each kind of [celebration](../README.md#celebrations) has its own effect: **Made for the lab** (the default), a plain one, or none. ▶ previews your choice before you save it, one lab after another. **Wait while an app is full screen** keeps them off your slides.

## Menu bar

In **Settings…** (⌘,), choose a profile and a display mode, check the preview, then **Save changes**.

| Display | Config value for `icon.style` | What appears |
|---|---|---|
| Segments | `segments` | A shared circular track for each configured ring |
| Concentric rings | `nested` | One track inside another |
| Side by side | `individual` | A separate ring for each selected subscription |
| Highest monthly price | `highestPrice` | The plan with the largest configured `monthlyPrice` in the selected profile |
| Furthest over pace | `mostUsed` | The confirmed limit with the greatest difference between usage and elapsed time |
| One subscription | `focus` | Your selection for this profile |

For multiple subscriptions, choose one to four slots and select by attention or position. Pinned subscriptions take priority. If no monthly prices are set, automatic selection applies. Monthly prices refer to subscription fees. They do not change with API activity.

## Profiles and history

The menu bar and the dashboard have independent profile selectors. **All** includes both Personal and Work. **Starred** shows the limits you follow, whatever their profile. In the config, `insights.tray` and `insights.dashboard` accept `starred`, `personal`, `work` or `unified` (All). A subscription defaults to its ring’s scope. Use **Settings → Subscriptions** to override it. Each usage report has its own profile.

Profile changes apply to new records. Previous records stay in the original profile. Profiles categorize data within the same local database. They do not switch CLI logins, import client accounts or isolate data by OS user. Copilot uses the active GitHub CLI account.

RingBar records observed quotas in five-minute slots. Token records come from Claude Code, Codex, supported Antigravity metadata, Copilot CLI usage events and the Grok CLI's session totals (`~/.grok/sessions/*/*/usage.json`). A quota percentage alone cannot establish a token count. Grok Bot’s weekly cache keeps its original timestamp. Open Grok Bot to give it a chance to refresh. A stretch without readings is never filled in with invented values: Burn bridges it with dots. Polls drift by a few seconds, so about once an hour one steps over a slot; two fresh readings with a single empty slot between them count as uninterrupted.

The dev build keeps config and history in `~/Library/Application Support/RingBar-dev/`. See [history and dashboard data](../README.md#history-and-dashboard-data) for storage options and command-line checks.

## Cloud reports

Open **Settings → Cloud reports → Add usage report…**. Pick the provider, name the report, choose a profile and save changes. A report can be disabled while keeping its history. Recording must be enabled. The initial sync requests up to 90 days. Later syncs run at most once every 30 minutes and revisit two days for late data. The last successful totals remain available if a sync fails.

### Azure Foundry

Use the full ARM resource ID of a `Microsoft.CognitiveServices/accounts` resource. The signed-in Azure CLI account needs permission to read its metrics. Add one report per account. The [Azure Monitor metrics](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/supported-metrics/microsoft-cognitiveservices-accounts-metrics) supply hourly input, output and requests by model. RingBar displays available estimated cost separately. Some models or resources have no cost metric, and a partial estimate may be below the invoice.

### OpenAI and Claude API usage

| Provider | Environment variable in the app process | Report |
|---|---|---|
| OpenAI | `OPENAI_ADMIN_KEY` or `OPENAI_ADMIN_API_KEY` | [Organization completions usage](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/completions) |
| Claude | `ANTHROPIC_ADMIN_KEY` or `ANTHROPIC_ADMIN_API_KEY` | [Organization usage analytics](https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api) |

These reports require organization admin credentials. Keep the credential in a trusted secret manager. Never put it into a label, the config file or the key ID field. If a trusted launcher supplies the environment to a shell, quit the dev copy and run the following from the repository in that environment. Finder launches do not inherit a terminal’s environment.

```sh
build/RingBar-dev.app/Contents/MacOS/RingBar
```

For one organization-wide report, leave **Key ID** empty. For separate reports, disable the organization-wide report for that provider and add one report per **public key ID**. Use the public identifier from the provider’s console. RingBar rejects duplicate enabled IDs and overlapping organization-wide and per-key reports.

An example entry in the top-level `reports` array follows. Replace the sample ID with the public identifier before enabling the report.

```json
{
  "id": "openai-work",
  "label": "OpenAI work",
  "scope": "work",
  "provider": "openai",
  "keyID": "key_example",
  "enabled": false
}
```

Local tool logs and organization reports can describe the same requests. The combined view adds selected sources, so use the account filter when checking a specific bill. API-equivalent value uses model list prices. It excludes discounts, invoice adjustments and products outside the tracked usage endpoints.
