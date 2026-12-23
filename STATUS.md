# RingBar: every plan on record, and the answer first (night of 23 Dec 2026)

**Outcome.** RingBar now records all five plans, opens on your weekly pace and knows why each reset happened. It is installed in Applications. Everything is on `main` except sharing history between machines, which waits for a decision in [PR #5](https://github.com/jernejk/duo-ringbar/pull/5).

**[Before and after, 72 seconds](docs/changes/2026-12-23-before-after.mp4)** · **[The tour, 90 seconds](docs/tour.mp4)** (both use sample data)

| | Before (`f3a41b5`) | Now |
|---|---|---|
| Hours with a fresh reading | Copilot 99 %, Codex 88 %, Claude 36 %, Antigravity 34 %, Grok 5 % | All five are recorded at every poll. Grok's reading is marked old until the Grok CLI is signed in again |
| First numbers after a launch | 5.9 s, and never for Grok | 0.7 s for Claude, Codex and Grok, 1.2 s for Copilot, 5.4 s for Antigravity |
| The menu | Six lines per plan and no conclusion | A verdict, then two lines per plan |
| The dashboard opens on | A list of limits | Your pace in days, the week ahead and the state of every integration |
| Stretches without readings | Empty | Dots |
| Resets | Only the lines dropped | A log with each reset's cause, and the public announcements |
| Celebrations | Three effects, the same for every lab | Seven moments, each in the lab's own look |
| Grok's tokens | Not counted | Counted once per turn and model |
| Automated tests | 509 | 723 |

How the first two rows were measured:
- **Hours:** the recorded history of the two weeks before 23 Dec 02:20, 302 hours in which RingBar ran.
- **First numbers:** three launches of each build in turn, median, with the Mac under heavy load.

## Why readings were missing

1. **One failure switched a source off** until the config was reloaded. Antigravity had recorded nothing since 18 December. A failing source is now asked again within the hour, and at once after a wake.
2. **Claude's limits came from the twelve newest T3 logs only.** With many sessions running, the latest limit was often in another one. RingBar now reads up to 64 logs a poll and also asks Claude Code's own `/usage`, which costs no tokens.
3. **Grok's CLI had changed its command**, and a signed-out CLI looked the same as silence. RingBar now reads `grok usage --json`, says "signed out" and offers **Sign In**.
4. **Every reading waited for the slowest command.** Each account now shows up when its own answer is in.
5. **Nothing opened RingBar after a restart.** Settings → Menu bar has a switch for that now. It is off until you turn it on.

## What you asked for → what's there

| You asked for | What's there |
|---|---|
| A quick look at the current pace, by the week | The menu's top line and the new **Overview**: hours or days over or under pace, who runs out first, where there is room. ☆ picks the limits it follows |
| Dots where nothing was recorded | In every usage chart. They bridge a gap and claim nothing about the path |
| Track resets, and the news about them | **Resets** shows every window as it ran and logs each reset as on time, manual, early or announced for everyone. Announcements come from [tokenusage.dev](https://tokenusage.dev/resets) and can be switched off |
| Bigger celebrations | [Seven moments](README.md#celebrations), with the lab's marks in the confetti. "Tibo pressed the button" for an announced Codex reset, a ticket for a manual one, a calendar page for Copilot's month, and a face-palm when Copilot is out again |
| As good as AvaCodeStats, or better | Compared with its version of 23 Dec, 04:19. That led to the keyboard shortcuts, a real Back, Grok's tokens and the new films. AvaCodeStats is still the one that runs on Windows |
| One history for all machines | On its own branch, off by default: [PR #5](https://github.com/jernejk/duo-ringbar/pull/5) |
| Video, before and after | The two films above. `RingBarSnapshots --film tour` draws the tour from the app's real views, so it can be made again after a change |

## How it was checked

- **Another lab reviewed `main` four times** (Astra 6.3, high) and found 15, 20, 19 and 4 problems. All 58 are fixed, nearly all with a regression test. (The film counts the first three reviews.) A fifth, short check looked only at the last four fixes and found nothing that blocks. One of its three small points is fixed too; the other two need data the app doesn't produce.
- **The rule about links**, added after the outage described below, had three reviews of its own. The first found eight points and the second four, all fixed and tested. The second also led to RingBar’s own readers: they never read through a link, but 20 of 40 arrangements made them look at what is behind it. In a sandbox that kills whoever does that, none of them does any more, and neither does the check. The third found nothing that blocks. It left three limits that don’t concern this Mac: a contrived path through the data volume, a skill folder that may be opened but not listed, and a home folder that is itself reached through a link (Copilot’s, Antigravity’s and Grok’s own logs aren’t counted there).
- **On this Mac:** since the first install at 07:13, every poll has recorded all five plans. (Polls drift by a few seconds, so about once an hour one steps over a five-minute slot. The chart treats that as uninterrupted.)
- **Tokens:** Grok's total equals the sessions' own sums, and a second pass over the same logs changed nothing.
- **The real menu and dashboard** were driven on screen with `--exercise-menu` and `--exercise-celebration`.
- **Opening at login** was tested with a small app that is signed the same way: macOS adds it, keeps it when an update replaces the app, and removes it again.

Not checked:
- an early-reset notification from a real announcement, because none came during the night;
- the login switch in RingBar itself, because it changes your login items;
- the sharing script on a real Windows machine;
- the celebrations while a presentation app is really full screen.

## What went wrong: the Mac mini

**Installing RingBar on the Mac mini stopped its Docker services from 04:14 to 08:58.** RingBar had started Claude Code there for `/usage`. Claude Code reads every skill when it starts, and one of them is a link to the external drive. macOS asked for access in RingBar's name, on a locked screen. OrbStack's own request for the drive then waited behind that question until it was answered.

- RingBar on the mini has been stopped and switched off since 09:02.
- RingBar now reads such links first and doesn't start a command that would follow one to a protected place. Tests cover it, and it applies to Claude Code, Antigravity's CLI and Grok's. ([How](README.md#data-sources))
- A Mac nobody looks at doesn't need these commands. The hub's configuration will list file sources only.

## Still open

1. **Sign in to Grok** from RingBar's menu (**Sign In**) or with `grok login`.
2. **Turn on "Open RingBar at login"** in Settings → Menu bar.
3. **Decide on [PR #5](https://github.com/jernejk/duo-ringbar/pull/5)**, sharing between machines. The hub on the Mac mini is switched off (see above). Its next start needs someone at the mini's screen, in case macOS asks something. A laptop that may not use Tailscale can export a file instead.
4. **Copilot has no token count.** Its CLI logs no usage on this Mac, so only its limit is shown.

## Ideas, not built

- **Ask RingBar which lab has room.** `RingBar --advise` would answer in JSON, so T3 can route work to the plan that would otherwise go unused.
- **A Monday card:** last week per lab, with what was used, what went to waste and who hit zero.
- **A page for the phone,** served by the hub on the Mac mini.
- **AvaCodeStats sends its totals to the hub** itself, so the Windows laptop needs no script.

## Where things are

- The pages, the menu and how the numbers are calculated: [README](README.md) and the [usage guide](docs/INSIGHTS.md).
- Architecture and safety rules: [docs/DESIGN.md](docs/DESIGN.md).
- Earlier reports: [24–27 November](docs/status/2026-11-27-attention-dashboard.md), [14–15 November](docs/status/2026-11-15-overnight-polish.md), [1–2 November](DONE.md).
