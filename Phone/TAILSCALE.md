# One Mac mini for the phone

The mini holds the latest snapshot for each computer. A laptop can sleep between uploads. Its observations keep their original times and eventually turn stale. The phone reads only from the mini, even when the selected computer is a laptop. Open **Usage** for seven days of local token counts per machine. Open **Servers** to switch back from samples.

This is a single-owner option for the PWA. It runs independently of the desktop history service. It writes no desktop database and offers no desktop history import. Machines that can open the private site can see the same data. Keep historical backfill, export, conflict resolution and desktop replication in the separate history-sync project.

## Private server

1. Copy `public/`, `server/`, `package.json` and `package-lock.json` to a private directory on the mini. The foreground service runs on Node 24 or later with no package install. Keep the directory owned by the service user, mode 0700.
2. Save a private settings file outside the public directory, mode 0600. Replace every example value below. Use the exact HTTPS origin, including the external port, without a trailing slash. Use the hexadecimal SHA-256 of the owner's exact Tailscale login, with no newline, for `owner`. This is an identifier comparison. [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) authenticates the user. Choose the device addresses from your tailnet inventory and include both address families when available.

```json
{
  "origin": "https://mini.example.ts.net:8478",
  "port": 8645,
  "owner": "<64 lowercase hex characters>",
  "readers": ["100.64.0.2", "100.64.0.3"],
  "machines": {
    "macbook-pro": { "name": "MacBook Pro", "addresses": ["100.64.0.3"] },
    "desktop": { "name": "Desktop", "addresses": ["100.64.0.4"] }
  }
}
```

3. Run `node server/start-tailnet.js /absolute/private/settings.json`. Choose a free loopback port and a separate free Tailscale HTTPS port. Check existing Serve and Funnel configuration before adding a route. For the example ports use `tailscale serve --bg --https=8478 http://127.0.0.1:8645`. Keep Funnel disabled on this port. Only trusted local processes should run on the mini. The service trusts the loopback Serve proxy to set the host, HTTPS protocol, account and last forwarded client address. Do not insert another proxy or expose the listener on the LAN.
4. Use an existing login or service manager to start the process after a reboot. A per-user LaunchAgent requires a signed-in user. Check that the mini remains awake and connected. Keep the mini and its clock available. A network outage leaves the last successful snapshot on the server.
5. Open the configured origin on an approved reader. On iPhone use Safari’s **Share → Add to Home Screen** and **Open as Web App**. The private variant selects the first configured machine at first launch. The interface never receives a provider credential, sync key or server token. Browser requests use the same origin and require a custom header. A phone listed only as a reader cannot publish.

## Publishers

On each approved computer, copy [send.py](send.py) and place the matching standalone RingBar CLI and its notices in a sibling `bin/` folder. Keep the Windows DLL beside `ringbar.exe`. The sender uses Python 3.9 or later, the CLI's status v1 format with absolute observation times, and read-only SQLite. A Mac uses the default RingBar history. On Windows the default is AvaCodeStats in LocalAppData. Use `--cli` or `--database` for other local paths.

```sh
python3 -I send.py --dry-run
python3 -I send.py --origin https://mini.example.ts.net:8478
```

The dry run reports counts only. Schedule the second command every five minutes while signed in, using absolute paths. A missed interval is harmless. The next snapshot contains all recent hourly totals. The sender connects directly to the selected HTTPS origin and follows no redirects. Only run it on a machine whose usage you may share. Its snapshot covers **all local scopes** in that database. Leave a work machine outside the service until you have permission and an approved network or export path.

## Data and alerts

The sender makes a `PUT /phone/snapshot` with a JSON object containing `capturedAt` in Unix seconds, the v1 `status` from the CLI, and `hours` pairs of UTC hour start and token count. Counts sum input, output, cache reads and cache writes. Reasoning is part of output. Each publication covers the current hour and the previous 192 hours. It includes plan identifiers and readings. It excludes prompts, paths, raw events, session IDs, model-level token detail and credentials.

The server selects the machine from the authenticated device address. It accepts only recent, complete snapshots and atomically replaces that machine's private file. Replays of the same snapshot succeed without recounting tokens. Older uploads cannot roll the data back. Separate machines may observe the same allowance. The UI keeps their percentages separate. Day boundaries are computed from hourly buckets in the phone's time zone. A day with zero recorded tokens may reflect a gap in collection. An upload made before today's start cannot report today's total.

The phone polls every minute while visible. Without a push subscription, it applies the [shared rules](README.md#status-and-reset-evidence) locally. These snapshots support observed resets, transitions into excessive burn, zero balances and custom thresholds. They contain no provider announcement feed. A scheduled date alone never triggers a reset.

## Background notifications on one iPhone

The mini can deliver Web Push as each new upload arrives. It also checks persisted snapshots after a restart. Keep the mini awake and the service running. The first reading of a plan establishes a baseline. Sleeping publishers cannot send fresh measurements. Changes that happen entirely between uploads can be missed.

1. In the service directory, install the pinned production dependencies. Generate the signing key **once** alongside the private settings file. The example assumes the settings file is in the service directory. The command refuses to overwrite an existing key.

```sh
npm ci --omit=dev --ignore-scripts
node --input-type=module <<'JS'
import { writeFileSync } from 'node:fs';
import { generateVAPIDKeys } from 'web-push';
writeFileSync('phone-vapid.json', JSON.stringify(generateVAPIDKeys()), { mode: 0o600, flag: 'wx' });
JS
```

2. Add `"push": { "enabled": true, "addresses": ["100.64.0.2"] }` to the private settings, using only the designated iPhone's Tailscale addresses. Each address must also appear in `readers`. Use both IPv4 and IPv6 when available. Restart the service. The mini uses the configured HTTPS origin for VAPID identification and needs outbound HTTPS to Apple's push service. This does not require another inbound listener.
3. With Tailscale connected, launch from the [iPhone Home Screen](https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/). In **Alerts**, tap **Enable server push** and choose **Allow**. A successful registration sends one confirmation. **Server push on** means Apple accepted the confirmation. Check the Lock Screen, Focus and notification settings on the device to verify display. Alert text can include a machine name, plan and threshold.
4. **Alert rules** updates the mini while subscribed. **Turn off server push** removes the server subscription, cursors and recent activity and unsubscribes the local worker. Other readers can still see the machine data. Only the designated phone can see or change its push registration and history.

The mini stores the subscription, rules, per-machine comparison state and up to 50 recent changes in `phone-push.json` alongside the signing key. Keep both files private, outside the web root and out of source control. Keep the signing key stable across upgrades. To revoke a lost phone, stop the service, remove the push block and that phone's reader addresses, delete the subscription file and restart. Replacing the configured phone, owner, origin or signing key requires a new opt-in. An expired endpoint stops receiving notifications.

## Stop or change the installation

Stop the publishing job on the source first. To revoke a device, remove its addresses from the private configuration and restart the service. To erase the saved reading, stop the service and remove that machine's `<slug>.snapshot.json` file. Stop the mini's phone service and use `tailscale serve --https=8478 off` with the port reserved for this app to remove only that route. Retire the Home Screen icon separately. None of these steps require changing the desktop history service.
