# RingBar portable CLI

Extract the entire Windows x64 ZIP into a new folder. Open PowerShell in that folder. Keep `ringbar.exe` beside `ringcore.dll`.

```powershell
.\ringbar.exe doctor
.\ringbar.exe --version
.\ringbar.exe status --demo
```

No arguments runs discovery. It checks that RingBar can enter its Blood core and whether the personal T3 launcher is present. It opens no usage data and never checks sign-in. A missing bare `ringbar` command means PowerShell could not resolve that name. Use `.\ringbar.exe` from the extracted folder or the call operator and the full executable path from anywhere. On a Unix build use `./ringbar`.

## Check a personal source

Only use T3 if the entire selected local T3 profile is personal. Its usage command can include multiple accounts. A provider filter happens **after** the read and cannot exclude managed data. For a mixed or uncertain profile, skip T3 and choose an independently approved personal aggregate. Never save raw T3 output as a report.

```powershell
.\ringbar.exe status --t3
.\ringbar.exe providers --t3 --json
.\ringbar.exe limits --t3 --provider codex
.\ringbar.exe status --observations .\personal.json
.\ringbar.exe status --claude-statusline .\ringbar-statusline.json
```

Each line above is an alternative. `status` lists providers and windows. `providers` shows only the matrix. `limits --json` and `export limits` give the versioned aggregate contract for native shells. A successful read of a cache does not verify any subscription with its provider. Read [the provider guide](PROVIDERS.md) for exact authorization boundaries and missing-data states.

| Selection | Scope |
| --- | --- |
| `--t3` | Invokes the installed local `t3 usage limits` command for cached windows. No provider refresh or reset. |
| `--t3-file FILE` | Offline matching usage command response. For synthetic integration tests or an already approved, sanitized file only. |
| `--observations FILE` | Personal limits and explicit availability states in the restricted format below. |
| `--claude-statusline FILE` | Existing three-field RingBar weekly aggregate named `ringbar-statusline.json`. No full status-line input. |
| `--db FILE` | RingBar history v1. Selects personal rows before ranking limits or summing tokens. Uses the newest local sample per plan in the last 48 hours and ignores peer backfill. |
| `--bundle FILE` | One approved RingBar usage v1 export. Selects personal entries before choosing the newest limit per provider, account and quota. |
| `--demo` | Six labelled synthetic examples. No fallback to demo on failure. |

Without a selection, `status` and `providers` show discovery and `limits` fails with a source hint. An optional caller-supplied `RINGBAR_SOURCE=personal-t3` authorizes that process to default these three commands to an exclusively personal profile. Explicit input wins. Discovery and history never use this preference. RingBar does not write it. Keep this unset on shared or mixed profiles.

Only database and bundle rows marked with the exact scope `personal` are eligible. Missing or unknown scopes never contribute. Use only approved personal inputs. A filter cannot grant permission to open a file or profile.

Bundle and T3 timestamps must be absolute ISO dates and times in 2020–2099 with seconds, an optional fraction of up to nine digits, and `Z` or an explicit offset such as `+10:00`. Relative dates and invalid calendar days are rejected. Numeric observation fields in the personal format use Unix seconds.

## Read history from the macOS app

RingBar on macOS owns its integrations, data collection and history. The portable CLI can read an existing, explicitly selected RingBar v1 database on the same machine. It never launches the app, runs a collector or changes a subscription. From the repository root after the macOS build below, select your approved local database and choose a calendar day.

```sh
cli=build/portable/macos-arm64/ringbar
ringbar_db="$HOME/Library/Application Support/RingBar/history.sqlite"
day=2026-12-29
"$cli" tokens --db "$ringbar_db" --since "$day" --until "$day" --tz Australia/Brisbane
"$cli" export tokens --db "$ringbar_db" --provider openai --since "$day" --until "$day"
python3 -I Portable/tests/live_counts.py "$cli" --db "$ringbar_db" --day "$day"
```

The token report uses RingBar’s hourly buckets and, where present, its metered calls. Personal API reports retain their own provider names (`openai`, `anthropic` and `foundry`). The first two filters apply only to `tokens --db`, including `export tokens`. They leave the Codex and Claude subscription windows separate. Older aggregate schema validators should use the updated [v1 schema](aggregates-v1.schema.json) to recognize these two token providers.

The optional count check runs three read-only exports against the selected database. It prints coverage and window counts for recent limits, then group counts for the chosen day in UTC and Brisbane. Those day boundaries differ. Each result stands alone. A missing report stays empty. The check prints no balances, token values, provider names or account identifiers.

## Minimal personal input

This generated example illustrates the format. Its fixed timestamps will age. Use only the original observation time and a measured remaining percentage from an approved personal usage view. Omit an unknown reset. Omit an unknown measurement entirely.

```json
{"format":"ringbar-observations","version":1,"rows":[
  {"provider":"codex","status":"observed","window":"weekly","remainingPercent":72,"observedAt":1780000000,"resetAt":1780100000},
  {"provider":"gemini","status":"observed","window":"session","remainingPercent":0,"observedAt":1780000000},
  {"provider":"foundry","status":"notConfigured"}
]}
```

At most one row per provider and window, with `session`, `daily`, `weekly`, `monthly` or `other`. Use integer Unix seconds and 0–100 percentages. Instead of observed rows a provider may have one explicit `notConfigured`, `notAuthenticated`, `unsupported` or `error` state. No labels, identifiers, free text, paths or secrets. Repeated windows, conflicting states and extra fields fail closed. Never infer a quota from spending, token counts or a model's context size.

## Machine contract

- `status --json` and `providers --json` return `ringbar-providers` v1. `mode` is `discovery`, `synthetic`, `localFile` or `localCache`. `liveVerified` is always false. Provider rows include fresh, stale, reset, expired, missing and skipped window counts. Zero windows does not mean zero balance. `status` also includes `plans`. Their display keys and account ordinals are temporary. Never join reports by these fields.
- `export limits` keeps [aggregates v1](aggregates-v1.schema.json) stable. Native apps accept the [personal subset](limits-v1.schema.json) at 1× without a provider filter. Personal observations and the weekly aggregate normalize to source `ringbar`. Only observed rows go to the limits export. Explicit gaps mark it partial. Use `providers` for their reasons. The app can open an approved local export. Keep real data on its original device.
- Each observation ages independently. Balances are fractions. Unknown values are null. After 30 minutes or a collector hold, projections disappear. After 12 hours or a scheduled boundary the old balance is hidden. A passed boundary does not confirm a reset. A projection uses `--rate 0.5..4` from observation time. No window duration means no projection.
- `tokens` requires an explicit local database or T3 summary. `cost` uses explicit T3 API-equivalent estimates only. Both support `--since` and `--until` inclusive, up to 366 days. UTC is the default. Local databases also support Australia/Brisbane. Missing totals stay null. Reasoning is included in output tokens. Do not sum overlapping reports or sources.
- In token and cost exports, `account` and `sourceIndex` are temporary ordinals within the report. T3 history can distinguish local sources without identifying accounts. Keep nulls when attribution is unavailable. The local database has no verified scan clock, so `readAt` is null and `freshness` is unknown. Unpriced records count towards coverage. A fully unpriced estimate has null `costUsd`.
- Exit 0 means a report or successful discovery. Check coverage, timestamps, notices and skipped counts. Exit 1 means a source or core failure with a redacted error on stderr and no partial stdout. Exit 2 means invalid arguments. No error falls through to a different source.

## Building from source

The CLI uses the same Blood module as the Windows app. The C++17 host handles input, SQLite and the clock. The macOS menu bar app remains a separate Swift product. No existing app bundle or installer is changed.

For an arm64 macOS development build use Blood 0.0.26, Xcode with the macOS 15 SDK or newer and system SQLite 3.38+. Run the following from the repository root. The build script accepts separate `core` and `link` phases for a cross-compiled library and native final link. The tests require Python 3.10 or newer and use generated inputs only.

```sh
sh Portable/build.sh macos-arm64
cli=build/portable/macos-arm64/ringbar
"$cli" doctor
python3 -I Portable/tests/verify.py "$cli"
python3 -I Portable/tests/aggregates.py "$cli"
python3 -I Portable/tests/providers.py "$cli"
```

## Portable packaging and optional PATH plan

The ZIP contains the x64 executable, matching Blood DLL, SHA-256 inventory, notices, contracts, guides and offline tests. It uses Windows system SQLite 3.38 or newer. Check the ZIP digest against the supplied build digest and verify extracted files against `SHA256SUMS`. The manifest checks integrity, not publisher identity. The preview is unsigned.

A future opt-in, per-user installation could stage a versioned folder under LocalAppData, verify hashes and `doctor`, then place a small launcher in a stable user bin directory. Only with approval, check for a name collision with `Get-Command ringbar -All`, add that directory to the user PATH once, reopen the terminal and verify the resolved executable and version. Roll back the launcher to the previous verified folder and remove only the entry added by that installer. This preview makes none of those changes.

From the source checkout, build offline with Blood 0.0.26 and LLVM-MinGW UCRT x64. Supply each tool's distribution root and a new ZIP path. The package step runs Blood check, lint, VM tests and the synthetic CLI suites in sequence.

```powershell
python -I -B Portable/windows.py --blood $bloodRoot --llvm $llvmRoot --out build/cli --package build/RingBar-CLI.zip
```
