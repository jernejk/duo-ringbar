# RingBar for iPhone

Open **Rings** to see which plan may run out first. Switch machines at the top. Tap an arc, percentage or reset row for its observation time and forecast. The three rings follow the first three plans in server order. **Next resets** lists every plan, including ones without a deadline.

<p>
  <img src="screenshots/rings.png" width="31%" alt="Three sample plan rings on Mac mini and a warning for Copilot">
  <img src="screenshots/plan.png" width="31%" alt="Codex with 76 percent remaining and 66 percent projected at reset">
  <img src="screenshots/rules.png" width="31%" alt="Notification switches and remaining thresholds">
</p>

These are phone-width WebKit captures with sample data. All code, test inputs and images for the phone live here. The app needs no Mac GUI, T3 session or history-sync checkout.

## Try the sample

From this directory with Node 24 or later, run `node server/start.js` and open [the loopback sample](http://127.0.0.1:8787/). No package install is needed for this path. Use `PORT` to change the port. The listener always binds to `127.0.0.1`.

* **Mac mini** has three fresh readings. **MacBook Pro** includes stale, missing, expired and pending readings. Refresh resets the sample clock.
* Open **Alerts → Alert rules**, choose percentages and tap **Save rules**. **Preview alerts** runs two synthetic observations through the same rules as the monitor. It never prompts for permission or sends anything.
* The default server only serves the web app. It has no machine configuration, polling job or push sender. A first visit to the sample makes no API calls.

For an iPhone, serve this app at the root of a dedicated private HTTPS origin with a certificate the phone trusts. Keep the Node listener and CLI on loopback behind a private reverse proxy. Forward the original method, path, Origin and authentication headers only on the intended routes. Disable access logging of credentials, cookies and request bodies. Do not serve the repository, server configuration, state file or exports as static files.

In Safari use **Share → Add to Home Screen**, enable **Open as Web App** if offered, then tap **Add**. Launch from the new icon before connecting. See [Apple’s Home Screen instructions](https://support.apple.com/en-au/guide/iphone/iph42ab2f3a7/ios). The app shell, icons and samples work offline after the service worker installs. A disconnected live view marks the last successful check. A cold offline launch has no saved live balances. Bump the shell cache version in `public/worker.js` with each release and close old windows to activate the update.

## Choose how to get readings

| Connection | Where the data comes from | When alerts can arrive |
| --- | --- | --- |
| Direct | A path such as `/mini/v1/status` on the app’s own HTTPS origin | In the visible app |
| [Mac mini over Tailscale](TAILSCALE.md) | Each computer publishes local readings and token totals. The mini checks incoming snapshots. | In the visible app, or through [opt-in iPhone Web Push](TAILSCALE.md#background-notifications-on-one-iphone) even when closed |
| Phone hub, push off | A private monitor reads configured status endpoints or exported JSON files | In the visible app |
| Phone hub, push on | An always-on server checks its machines once a minute with an active subscription | Through Web Push even when the app is closed, subject to delivery and OS settings |

### Direct status servers

Use **Servers → Add server** for each machine. Enter a label, a base such as `/` or `/mini` and that server’s status bearer token. A full URL with exactly the same origin also works. The app appends `/v1/status`. A reverse proxy can map each approved path to a different machine. A path may contain letters, digits, underscores, hyphens and slashes. The `/phone` prefix belongs to the hub.

Only the label and path survive a reload. Reconnect with the corresponding token. A new path requires a new entry. Requests omit cookies, block [redirects](https://developer.mozilla.org/en-US/docs/Web/API/Request/redirect), and reject other origins, URL credentials, queries and fragments. Failed authentication clears the in-memory token and reading. A transient failure retains the last known reading with a warning. Use the edit button next to a server to reconnect or remove it.

Connected machines are checked while RingBar is visible, including machines outside the current selection. Checks run on connection, every minute, on return to the foreground and on manual refresh. Foreground alerts go to the activity list and an in-app banner. The browser stores names, paths, selection and rules locally. The service worker only caches the packaged shell. Tokens, subscriptions and API responses are excluded from its cache.

### Phone hub

Use this option for an always-on machine with the data. A laptop can sleep if the server already has its last timestamped export. The hub cannot produce new measurements from a sleeping source.

1. Run `npm ci --omit=dev` in this directory on the intended server. Copy [hub.example.json](hub.example.json) into a private writable directory outside the web root. Point `RINGBAR_PHONE_CONFIG` at that copy. Set `origin` to the exact external HTTPS origin without a trailing slash.
2. Give each machine a unique stable slug and name. For an endpoint, set `url` to a fixed HTTPS or HTTP loopback URL ending in `/v1/status`. Set `tokenEnv` to the name of the environment variable holding that machine’s bearer token. Redirects are refused. The browser can select a configured slug and cannot choose an upstream destination.
3. Alternatively, set `statusFile` to an absolute path to a private v1 export on the server. Publish it atomically. Every numeric balance must have an absolute `observedAt`. File timestamps are ignored. Arranging export or synchronization is separate from this app. Remove any unused example entries.
4. Supply a separate high-entropy `RINGBAR_PHONE_TOKEN` of at least 32 printable non-space ASCII characters through the server’s secret manager. Run one `npm start` process. Route the app root and `/phone/` on the same private origin to this process. Keep CORS disabled. The optional direct API routes remain independent.
5. In **Servers → Connect phone hub**, enter the phone token once. The hub exchanges it for a random 30-day [Secure, HttpOnly, SameSite=Strict cookie](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Set-Cookie) scoped to `/phone/`. The machine list and its readings require a session. **Disconnect this phone** removes that session and disables its push registration.

This is a single-owner service. Every paired device sees every configured machine. Pair up to 16 sessions, each with independent push rules. Treat `phone-state.json` alongside the private config as sensitive. It contains session hashes, expiry, push endpoints and keys, rules, prior readings for comparison, event IDs and up to 50 recent monitor alerts per device. It is written with mode 0600. Keep the directory private. To revoke all devices, stop the process, remove this state file, rotate the phone token and restart. Rotating the token alone leaves existing sessions valid.

### Lock screen delivery

Web Push is disabled by default. To enable it on a deliberately configured server, provision a persistent VAPID key pair using the [Web Push library](https://github.com/web-push-libs/web-push). Keep its private key only in `RINGBAR_VAPID_PRIVATE_KEY`. Replace the example’s `push` object with the following fields, substituting a real contact and public key at setup time.

```json
{
  "enabled": true,
  "subject": "mailto:operator@example.com",
  "publicKey": "<base64url VAPID public key>"
}
```

Launch the installed app, sign in to the hub and tap **Alerts → Enable server push**. This is the only permission prompt. [WebKit documents Home Screen Web Push on iOS 16.4 and later](https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/). A server needs outbound access to the notification service. The receiver accepts Apple push subdomains, Google FCM and Mozilla’s push service. The sender uses `web-push` for encryption and VAPID. The worker shows a visible notification for each push and opens Alerts on a tap. [Apple’s Web Push guide](https://developer.apple.com/documentation/usernotifications/sending-web-push-notifications-in-web-apps-and-browsers) describes the protocol and delivery limits.

The hub checks each configured machine once per minute while subscribed. It records decisions before sending, groups simultaneous changes on one machine, and sets a 15-minute delivery lifetime. The Lock Screen may display the machine name, plan and alert text. The hub keeps recent activity across restarts. Failed sends are flagged without retrying the same observation. HTTP 404/410 retires the subscription. Session expiry also stops delivery. A missed poll can miss short-lived changes. The monitor never sends for `source: "demo"`.

## Status and reset evidence

`GET /v1/status` is the boundary with the CLI. The phone reads the default rate and displays the supplied forecast. [1×](tests/status-1.json) and [2×](tests/status-2.json) are unmodified synthetic reference responses. `version` is 1, `source` is `demo`, `ringbar`, `ava` or `bundle`, and `rate` is a positive number. Each plan has a stable unique `id`, `state`, nullable `pace`, fractions `remaining` and `projectedAtReset` or null, and `runoutSeconds` from observation or null. Optional `observedAt` and `resetAt` are Unix seconds. `ageSeconds` is relative to the response. Unknown values stay unknown. Older responses can display a runout interval even when its wall-clock time is unavailable.

The phone dims old readings after 30 minutes, retires them after 12 hours and hides spent windows at their reset time. It respects a server’s earlier stale, expired, missing or reset state. Foreground and monitor checks share [the same rule implementation](public/rules.js). A first sample establishes a baseline per machine. Repeated and older observations, guesses, missing timestamps and stale balances cannot fire usage alerts.

| Rule | Evidence |
| --- | --- |
| Reset announced | New `announcement` event from a provider feed |
| Reset observed | New `reset` event, or a later fresh observation past the old deadline with a new future deadline |
| Burning too fast | Transition into `over` or `farOver`. RingBar’s `burn` means room to spend more. |
| Nothing left | Positive balance reaches exactly zero |
| Custom thresholds | Downward crossings of up to eight whole percentages from 1 to 99, grouped per plan and rearmed above the threshold |

A scheduled time, a larger balance, a forecast or the CLI’s pending `state: "reset"` alone never confirms a reset. For early resets and announcements, an upstream producer must supply an optional top-level `events` array, or the hub can read an absolute `eventsFile` on that machine’s configuration. The latter is a JSON array on the hub, for example

```json
[
  { "id": "news-1", "kind": "announcement", "planId": "codex", "occurredAt": 1800000000, "resetAt": 1800010000 },
  { "id": "window-2", "kind": "reset", "planId": "codex", "occurredAt": 1800010020 }
]
```

Use stable event IDs, a real publication or confirmation time in `occurredAt`, and an optional target `resetAt`. Retain a rolling feed of at most 128 events per machine across both inputs. The first poll seeds deduplication. Subsequent polls skip future events until due and ignore events more than a day old. The app does not scrape providers or infer announcements from the status-only API. The feed producer and export pipeline are outside this directory.

## Future Swift app and widgets

Keep the server as the owner of provider credentials and of continuous monitoring. A Swift client can decode the same v1 fixtures with `Codable`, use `URLSession` with the same origin and redirect policy, and keep connection secrets in [Keychain](https://developer.apple.com/documentation/security/keychain-services). Treat an observation’s machine and plan IDs as a pair. Use the transition cases in [the rule tests](tests/rules.test.js) for parity.

A SwiftUI app could publish a small dated balance snapshot to an App Group. A [WidgetKit timeline](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date) can schedule stale and reset states, show the observation age and deep-link to a plan. Keep secrets out of the widget snapshot. Add an authenticated native device registration and APNs sender alongside Web Push, sharing the same monitor decisions. Native app, widgets and native push are future work.

## Verification

From this directory in a disposable Linux environment with Node 24 and OpenSSL, run

```sh
npm ci
npx playwright install --with-deps chromium webkit
npm test
python3 -IB tests/test_send.py
npm run test:phone
```

Tests bind only to ephemeral loopback ports and use sample data, synthetic tokens, mock subscriptions and a recording sender. The pairing test creates and removes a temporary self-signed loopback certificate. Browser checks cover 320, 375, 390 and 430 pixel widths in both engines, landscape, larger text, offline reopen, server isolation, rules, stale readings across wake and selected axe accessibility checks. Inspect the WebKit captures in `evidence/`. [The original brand marks](../Sources/RingBarCore/BrandMark.swift) are reused under the MIT notice in [marks.js](public/marks.js).

**Physical iPhone checks still required**

1. On an authorized private test origin, install from Safari, launch standalone and verify the icon, status bar, notch, Home indicator, rotation, larger text, VoiceOver and the software keyboard in both sheets.
2. Check reconnection after switching networks, lock and wake across a reset, offline relaunch, two machines including one older file, and explicit sign-out. Confirm direct tokens disappear after relaunch.
3. Only with approval for real push, pair a test device with a staging hub. Check denied permission, opt-in, a locked phone, Focus, tap-to-open, all five alert types, duplicate suppression after restart, unsubscribe and expiry. Keep any notification payloads synthetic. Browser automation does not verify Apple delivery.
