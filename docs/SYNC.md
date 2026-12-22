# Share usage history

Sync is optional and off by default. Removing the `sync` section stops network sharing after Reload Config.
The Mac mini is the hub. Every other Mac pushes its own changed hour totals, then pulls the hub's changes every five
minutes, after wake, and after Refresh Now. Failed attempts back off from ten minutes to one hour. The hub never pushes
to another server. File import and export work without a sync section.

## What moves

Bundles contain a randomly generated machine id and a user-chosen display name, OS/app names, provider/model/account/
quota ids, Personal or Work scope, timestamps, allowance fractions and token/request counts. They contain no prompts,
project names, file paths, session/request ids, emails, vendor access tokens or keys. Machine names use short ASCII
words, for example `MacBook Pro` or `Windows laptop`; they are not taken from the computer's hostname or user name.
Public identifiers pass RingBar's identifier whitelist, with email and path forms refused. The Windows script never
selects session ids, event ids, metric display names or plans from AvaCodeStats.

Token rows replace that machine's earlier total for the same UTC hour, provider, account, scope and model. Retrying a
push or reimporting a file does not add the totals twice. The bundle's `sentAt` orders replacements; keep machine
clocks accurate. Hub relays preserve the original machine id and row update time. A machine ignores its own relayed rows.
The first Mac push sends all token hours and the last 35 days of limits. Later pushes send changed snapshots. Exports
include all locally retained limits unless `--days` narrows the range. Imported peer readings are never reexported as
local readings. Cloud report estimates are not part of this format: they cover the whole account already, so they stay on
the Mac that has them configured.

Only readings that were fresh when they were stored are shared, with the time they were taken. A machine that is signed out
keeps repeating its last reading; passed on as a new one, it would look like a reset on the other machines. A client also
notices when the hub starts over with an empty database, and then sends everything again.

Limits fill gaps only: a live local sample wins, including a live sample within ten minutes in the same window. Peer
points are stored as backfill with source `peer`. Account mapping first tries the same subscription id, then
`sync.accounts["provider:account"]`, then the only enabled plan with that provider in the same scope. Ambiguous mappings
are retained for relay but do not fill a local chart. `quota` is `main` for the headline subscription or the suffix in
`subscription:quota` for an additional quota. Numbers below zero, allowance fractions above 2, unknown providers/scopes,
invalid identifiers, and observations before 2024 or more than a day ahead are rejected per row. Window ends may be
up to 45 days after their start, since monthly windows naturally end in the future. Incorrect format/version rejects
the whole bundle. Counts are bounded to one trillion per category per hour to leave arithmetic headroom.

The count of manual resets isn't shared either: each Mac that is signed in to Codex counts them itself. A Mac that only has
another machine's readings can tell that a reset came early, but not that a manual one paid for it.

## Mac mini hub

**On a Mac nobody looks at, use only sources that read files:** `t3-logs`, `rollouts`, `usage-guard`, `statusline` and
`grok-cache`. Leave out `claude-cli`, `agy`, `grok-billing`, `app-server` and `copilot-api`. For those RingBar starts the
vendor's command, and macOS may then ask for a permission in RingBar's name. While such a question waits on a locked screen,
every other app that needs the same permission waits too: on 23 December 2026 that stopped Docker on the mini from 04:14 to
08:58. RingBar has since checked the vendors' folders for links to other drives before it starts a command, but it can't
foresee everything macOS may ask. The other Macs send their own readings of the same plans, so the hub loses little.

**Start it for the first time with someone at the unlocked screen**, also after an update, and answer what macOS asks.

Keep the normal subscriptions and history settings in a valid RingBar config. Add:

```json
"sync": {
  "role": "hub",
  "port": 8474,
  "name": "Mac mini",
  "accounts": { "codex:default": "codex-personal" }
}
```

Start RingBar normally, or run its executable with `--hub` for a headless service. There is no menu bar icon in headless
mode. Stop it with Control-C or SIGTERM. Do not run the normal app and headless hub on the same port at the same time.
Headless mode continues the configured local usage polling and history recording. With `t3-logs` and `rollouts` the mini
still fills a sleeping laptop's gaps whenever something runs on it.
RingBar creates a 32-byte random base64url key in `~/Library/Application Support/RingBar/sync-key`, mode 0600, on the first
hub start. The development app uses `RingBar-dev`. `keyFile` can point to another absolute file; config never contains
the key itself. Key files must be owned regular files without symlinks or hard links and have mode 0600 on macOS.

The listener binds only IPv4 loopback (`127.0.0.1`). Put it behind Tailscale Serve, on the mini:

```sh
tailscale serve --bg --https=8475 http://127.0.0.1:8474
```

**The two ports must differ.** Tailscale Serve holds its port on the tailnet address, and macOS then refuses the same
number to RingBar, even on loopback. With one number for both, the hub works until its first restart and then can't
listen any more. RingBar keeps trying, and says so in the menu and on the Machines panel (Tokens and Cost).

Use the HTTPS tailnet name and port reported by Tailscale. Tailscale supplies TLS and tailnet access; the bearer key is
still required on every endpoint, including health. Restrict access with your tailnet policy. RingBar does not configure
Tailscale, install a service or create a login item. The HTTP server closes each connection, limits headers to 16 KiB,
bodies to 8 MiB, concurrent connections to 16 and request lifetimes to 15 seconds. Bad keys get a delayed 401.

## Mac client

Transfer a copy of the mini's `sync-key` using a trusted, private file-transfer method to the client's RingBar support
folder, such as Taildrop between your own devices (`tailscale file cp <key file> <device>:`). Set its mode to 0600. Do not
paste the key into config, shell history, a command argument or a report. Add:

```json
"sync": {
  "role": "client",
  "url": "https://your-mini.your-tailnet.ts.net:8475",
  "name": "MacBook Pro",
  "accounts": { "codex:default": "codex-personal" }
}
```

Reload Config. HTTPS is required except for `http://127.0.0.1` or `http://localhost`, which are useful for local testing.
URLs with user information, query strings, fragments or a base path are refused. Redirects are not followed.

```sh
RingBar --sync-once
RingBar --sync-status
```

`--sync-once` prints accepted limits/token hours and rejected rows across the push and pull. `--sync-status` reads
history without starting a listener or contacting anything. It lists machine ids, row/token totals and last receipt.
The dashboard's Tokens and Cost pages show All machines, This Mac and peer filters once a peer exists. The Machines
panel shows each machine's token total, share and last receipt for the selected scope and range. Shares include all
machines even when a single machine is selected.

## Windows with Tailscale

The standard-library script requires Python 3.10+ and can run with `uv run`. Its default database is
`%LOCALAPPDATA%\AvaCodeStats\usage.db`; override with `--database`. It opens SQLite read-only and maps each account's
`profile` in the neighbouring `settings.json` to Work or Personal. Override that file with `--settings`.

Copy the hub key privately to `%LOCALAPPDATA%\RingBar\sync-key` and restrict the folder/file ACL to your Windows account.
The script can also read `RINGBAR_SYNC_KEY` from its environment, but never prints it. In PowerShell:

```powershell
uv run scripts/windows/push_usage.py --dry-run
uv run scripts/windows/push_usage.py --url https://your-mini.your-tailnet.ts.net:8475 --name "Windows home"
```

`--key-file` selects another key location. `sync-state.json` beside it keeps the generated machine id and last successful
send time; `--state-file` can override this. Keep that state file to preserve machine identity. Dry runs neither need
the key nor write state. The script resends complete hourly token aggregates and 35 days of limit readings, in batches
of at most 5,000 rows. This handles AvaCodeStats correcting an old event without a modification timestamp. Identical
rows are cheap no-ops on the hub. Use an existing scheduler if recurring uploads are wanted; nothing is installed.

Provider ids map from `github-copilot`, `claude-code`, `codex`, `antigravity` and `grok-bot`. Weekly Claude, weekly Codex,
Copilot premium interactions and Grok weekly quotas map to `main`; extra metrics retain their id. Copilot's local-only
`~local` account maps to the only configured Copilot account, or `default` when ambiguous. Cache writes combine
AvaCodeStats' five-minute and one-hour cache categories.

## Windows without Tailscale / offline transfer

This is the way for a work laptop that may not run Tailscale. Writing the file uses no network and needs no key. Don't
install Tailscale there to reach the hub, and don't open the hub to the internet instead. The file holds totals per hour
with the model and account name, and readings of the limits: no prompts, no file names and no keys. Check first that you
may take such numbers off that laptop.

```powershell
uv run scripts/windows/push_usage.py --out usage.json --name "Windows work"
```

Copy the file privately to a Mac and run:

```sh
RingBar --import-usage /absolute/path/usage.json
```

Importing on the mini makes those original Windows machine rows available to clients. Importing on a client makes
them visible there only: clients push their own data, so import on the hub when sharing with all machines is wanted.
File export needs no key. A Mac can export its own rows too:

```sh
RingBar --export-usage /absolute/path/usage.json --days 35
```

Exports are regular 0600 files on macOS, and refuse to overwrite an existing path unless `--force` is supplied. Windows
exports also refuse overwrite without `--force`; use Windows ACLs for confidentiality. A file is one bundle, limited to
8 MiB and 50,000 rows. Narrow large exports with `--days`. Uploaded batches are limited to 5,000 rows.

## Stop sharing or delete a peer

Remove `sync` and Reload Config on a Mac, stop the headless process, or stop scheduling the Windows script. To remove
the Tailscale exposure separately, use Tailscale's Serve controls. To revoke the shared key, stop the hub and replace
its key file, then privately redistribute the replacement to the clients you still trust. Restart the hub afterward.

Find a peer's id with `RingBar --sync-status`, then:

```sh
RingBar --forget-machine win-example-id
```

This deletes its stored token hours, raw limit readings and machine entry in that database. It never removes local
live readings. Stop the peer's uploads first or a later upload/import can restore it. Repeat removal on every Mac that
already pulled those rows; deletion is deliberately local and does not grant a client remote-delete authority.

Sync uses new `CREATE TABLE IF NOT EXISTS` tables, without changing the existing schema version. Older read-only
databases still open. Local ledger and live samples remain authoritative; no vendor credentials or Keychain items
are involved. No real account data is needed by the automated tests.
