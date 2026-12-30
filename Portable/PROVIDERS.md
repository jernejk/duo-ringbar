# What a RingBar subscription check means

RingBar reads a selected local snapshot. It has no direct provider sign-in or live verification in this build. A usage window is one quota period. Multiple windows can belong to the same subscription. No command here can enumerate all paid plans.

## How to interpret the matrix

| Status | Meaning and action |
| --- | --- |
| available | At least one fresh measured window and no known gap for that provider. There may be other subscriptions outside this source. |
| stale | Only old, expired or ended windows are known. Check the provider's own usage page. A scheduled end does not establish a renewal. |
| partial | Fresh and unavailable windows coexist, or the source supplied invalid rows for this provider. Inspect the window counts. |
| missing | The source reported no usable measurement. No conclusion about authentication, entitlement or balance is possible. |
| notConfigured | No source was selected, or an explicit personal aggregate reported no configuration. |
| notAuthenticated | A personal aggregate explicitly reported that state. RingBar never infers it from an absent window or a generic error. |
| unsupported | This source cannot supply this provider, or the source explicitly reported it. The separate direct verification field is unsupported for every provider. |
| error | An approved personal input explicitly reported a failed read. Whole-source failures exit 1 with a redacted diagnostic. |

[The T3 usage command](https://github.com/pingdotgg/t3code/blob/main/apps/server/src/cli/usage.ts) reports cached accounts and windows. [T3's aggregation](https://github.com/pingdotgg/t3code/blob/main/packages/shared/src/usageLimits.ts) already consolidates native accounts. RingBar uses the reported checked time, never the command launch time, for freshness. It excludes additional quota feeds that could mirror accounts. It counts notices without printing or parsing arbitrary text. These omissions make the source partial. Individual provider states are based on attributable windows only.

On Windows, `doctor` looks for the installed personal `.t3\bin\t3.cmd` launcher. It never executes T3. If unavailable, check the existing installation and run the launcher's `usage limits --help` locally. If installed but failing, check that the matching local desktop is running and that its CLI supports cached usage. No fallback profile is attempted. The current command has no personal-account filter. Use `--t3` only on a profile containing exclusively personal sources. Never share the raw result. A provider filter cannot protect a mixed profile.

## Official read paths and prerequisites

The following are manual checks or candidates for a later, separately authorized adapter. Use a personal account that is already authorized. If it is not signed in, stop and complete the vendor's own sign-in separately before attempting a check. Never paste credentials into RingBar. No login, token creation, role change, user setting or provider request is performed by this preview.

| Provider | What RingBar can use now | Official usage check or next authorization |
| --- | --- | --- |
| Codex | Cached T3 windows when present, or a measured personal observation | In [Codex CLI](https://developers.openai.com/codex/cli/slash-commands/), check the active personal account with `/status` and open `/usage`. The documented [App Server](https://developers.openai.com/codex/app-server/) exposes `account/rateLimits/read` for a ChatGPT sign-in. A future adapter would initialize a local stdio client, read just the windows and exit without a turn, refresh or reset request. A separate API key balance would not establish ChatGPT capacity. |
| Claude | Cached T3 or the existing weekly file produced by RingBar's opt-in status-line tee. Select one. | Use [`/usage`](https://code.claude.com/docs/en/commands) in Claude Code with a personal plan. The [status-line contract](https://code.claude.com/docs/en/statusline) can expose five-hour and weekly usage. The existing tee retains only weekly percentage, observation and reset. Do not submit the full status line or enable a hook for this check. |
| GitHub Copilot | Approved personal observations, or a source that actually supplies Copilot windows | Open [personal AI credit usage](https://docs.github.com/en/copilot/how-tos/manage-and-track-spending/monitor-ai-usage). For an individually purchased plan, the documented [billing endpoint](https://docs.github.com/en/rest/billing/usage#get-billing-ai-credit-usage-report-for-a-user) is `GET /users/{username}/settings/billing/ai_credit/usage` with user Plan read permission. Obtain separate personal authorization before integrating. It reports billed usage, which alone gives no remaining percentage. No internal Copilot endpoint or organization query. |
| Grok | Personal measured window when supplied | View [Grok usage](https://docs.grok.com/x-subscription/usage-limits) on the personal dashboard or view `/usage` in the [official terminal](https://docs.grok.com/build/modes-and-commands). Do not purchase credits or change billing. Some plans share a pool across products. Avoid adding a second view of Cursor usage. |
| Gemini | Personal measured window when supplied | In an already authorized personal [Gemini CLI](https://geminicli.com/docs/get-started/), use `/stats model`. Only a reported quota belongs here. Session token counts and model capacity do not establish remaining subscription limits. |
| Microsoft Foundry | Explicit status or comparable personal observation only | [Foundry quotas](https://learn.microsoft.com/en-us/azure/foundry/openai/how-to/quota) are scoped to Azure subscription, region and model. Only use a separately approved personal subscription with existing Cognitive Services Usages Reader permission at subscription scope. Review quota in the portal. Allocated throughput is not a consumer subscription balance. No tenant discovery or role changes. |
| Antigravity, Cursor, OpenCode, Pi, Muse | Only measured windows supplied by an approved source | No verified direct reader in this build. Inspect the personal product's own usage view. No entitlement is inferred from a local executable or a model label. |

RingBar never opens session logs or browser storage, attaches to other machines, reads credential files, sends a model request or refreshes a provider as part of these checks. T3 and provider usage views may themselves contain private details. Keep any approved observations local and exclude identifiers and free text.
