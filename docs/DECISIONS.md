# RingBar v0.2 decisions

Settled for the build that stays in the menu bar. The questions are the ones left open at the end of the v0.1 overnight build ([DONE.md](../DONE.md)). Defaults below are what the app ships. Every one of them is still a config key, so a different taste does not need a code change.

## 1. Pace thresholds stay 1.0 / 1.15 / 4/3

| Stop | Value | Once the grace gate is open |
|---|---|---|
| Yellow | 1.0 | on the pace line; the tint has only just started |
| Orange | 1.15 | this rate runs out with about **13 %** of the window left |
| Red | 4/3 ≈ 1.3333 | this rate runs out with **25 %** of the window left |

The overnight brief's prose asked for red at "run out with 25 % or more of the week left". That is 4/3. The example JSON in the same brief used 1.25 and 1.6. 1.6 means red when 37.5 % of the week is still left, which is most of a normal heavy afternoon and would keep the ring red for days. Orange at 1.15 is the step before that: noticeable, and still early enough to change how the rest of the week is spent.

## 2. Grace stays 3 points

`graceFraction` is 0.03. Two jobs:

- The pace ratio uses `used / max(elapsed, 0.03)`, so the first ~5 hours of a week cannot blow up into red.
- A lead of up to 3 points (`used − elapsed`) stays "On pace" with a clear centre. The tint fades in over the next 3 points.

A 2-point lead at 8 % of the week was painting orange before this gate existed. One point is too tight for that noise. Ten points would hide a real overspend until late in the week: the orange threshold only means "13 % left" once the lead is past 6 points, which is already true from about 40 % of the window onward. Three and three is the middle that still matches the run-out meaning of the thresholds for most of the week.

## 3. The gap stays 60°, and segments drain from the top

`icon.gapDegrees` is 60 and `icon.fillAnchor` is `outer`.

Sixty degrees is wide enough to read as a gap at menu-bar size, and narrow enough that two segments still look like one ring. The contact sheet and `screenshots/extras/anchors-*.png` are the comparison. `clockwise` remains in config for anyone who wants each segment to empty in one direction. The default drains both halves from the top, so "how full" is the same kind of picture on the left and the right.

## 4. Claude stays fresh from a local file, not from OAuth

The OAuth usage endpoint stays unimplemented. It needs a credential, and extra calls to it are the thing the personal rules forbid.

The local option is an **opt-in** `statusline` source. It reads only `~/.claude/ringbar-statusline.json`. [`scripts/statusline-tee.py`](../scripts/statusline-tee.py) is the two-step hook a statusline script can call: it keeps `used_percentage` and `resets_at` for the seven-day window and drops the rest of Claude's payload. RingBar does not install the hook and does not write the file.

The default Claude source is still `usage-guard` alone. Adding the tee is:

```json
"sources": ["usage-guard", "statusline"]
```

A missing file leaves the segment on the usage-guard reading. A half-written file keeps the previous good copy until the replace finishes.

## 5. T3 logs stay opt-in

A line in `~/.t3` can be older than the current binding of `claudeAgent` to `~/.claude`. The reader already ignores events from before the last change to `settings.json`, which is the conservative rule, and it is also why turning the source on by default would either show nothing or trust history it cannot attribute. Opt in with `"sources": ["usage-guard", "t3-logs"]` when you are willing to vouch for that instance.

## 6. No work ring

The usage-guard cache contains client lanes. The decoder's struct has no fields for them, and `PathGuard` rejects `~/.claude-client*` and `~/.codex-client*`. A work ring would need its own allowlisted root and its own local cache, decided on purpose. v0.2 does not add one, and it does not start decoding those lanes "just in case".

## 7. Antigravity and Grok stay unimplemented

`agy /usage` and the `grok` billing call both mean spawning a CLI that may use its own credentials or the network. They were not verified here, and an all-day menu-bar app should not grow a new process on a timer in order to find out. Both subscriptions stay grey, with the reason in the dropdown. The usage-guard Antigravity lane is still ignored when it has quotas but no reading time.

## What v0.2 changed in behaviour besides the defaults

The defaults themselves did not move; v0.1 had already picked these numbers and left them as questions. The behaviour that did change:

- Log tails that grow by more than one read between polls are searched backwards through the gap, so a rate-limit line buried under a large tool result is not skipped for good.
- A finished JSON record with no trailing newline counts. A torn prefix does not, even when the prefix already contains the marker text.
- A usage-guard or statusline file caught mid-write keeps the last good copy. A finished file that simply has no reading does not.
- Deleting a rollout file keeps the last reading. A new file at the same path, including after a rename rotation, is read from scratch.
- Wake redraws the icon immediately, then reads files after five seconds. A weekly reset that passed while asleep greys the segment before the disk read.
- A reading more than two minutes ahead of the clock is hidden.
- The menu-bar tooltip and VoiceOver label say what is left and the pace. The dropdown says "N points ahead" in words, and a dimmed line explains the bar tick.
- Increase Contrast strengthens the track and the pace colours. Differentiate Without Color hatches the pace wedge.
