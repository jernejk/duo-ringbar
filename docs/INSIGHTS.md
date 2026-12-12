# RingBar usage guide

Choose **Open Dashboard…** (⌘D) from the menu bar. The tabs bring ideas from [AvaCodeStats](https://github.com/jernejk/AvaCodeStats) to RingBar’s native macOS dashboard.

## Reading the dashboard

- **Limits** sorts exhausted quotas and early runouts first. Click a quota or its entry in the reset tracker to open its history. **Needs attention** filters the list. The reset tracker always covers the selected profile.
- **Burn** plots the share used in each period. The detail view shows hourly or daily changes and earlier periods. A reset starts a new period. A drop at reset does not count as negative usage.
- **Pace** shows usage minus elapsed time in percentage points. At 60% used halfway through a week, the difference is +10 points. The sustainable budget is the remaining allowance divided by the time left. The rate is shown per day, hour or minute.
- **Cost** and **Tokens** show calls, uncached input, cache reads and writes, output, cache hit rate and model breakdowns. Reasoning is included in output. Choose a single source to isolate one account or resource.
- **History** compares use over time with the configured subscription prices. Prices are in USD. Models without a rate remain unpriced. Set custom rates in the [config](../README.md#config).

Forecasts use the average rate at the last observation. The default grace is three percentage points. RingBar waits through the start of a period before predicting a runout. A stale reading, estimated reset, failed refresh or an unconfirmed drop pauses recommendations. New quota windows become active when the provider reports them. No forecast spends a reset credit.

**Alerts** are optional. Set warning and critical usage thresholds in **Settings**, or choose the 75% and 90% preset. Zero disables a threshold. Each enabled threshold can notify once per confirmed quota period. A separate switch covers far-over-pace readings.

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

The menu bar and the dashboard have independent profile selectors. **All** includes both Personal and Work. In the config, `insights.tray` and `insights.dashboard` accept `personal`, `work` or `unified` (All). A subscription defaults to its ring’s scope. Use **Settings → Subscriptions** to override it. Each usage report has its own profile.

Profile changes apply to new records. Previous records stay in the original profile. Profiles categorize data within the same local database. They do not switch CLI logins, import client accounts or isolate data by OS user. Copilot uses the active GitHub CLI account.

RingBar records observed quotas in five-minute slots. Token records come from Claude Code, Codex, supported Antigravity metadata and Copilot CLI usage events. A quota percentage alone cannot establish a token count. Grok Bot’s weekly cache keeps its original timestamp. Open Grok Bot to give it a chance to refresh. A missing reading is shown as a gap.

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
