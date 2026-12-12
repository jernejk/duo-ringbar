# Review 17: third bug hunt (UI, command line and README)

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 03:35–03:38 AEST, worktree at `9bf0d85`.
- **Focus:** code no earlier review concentrated on:
  - the dropdown views and panel renderer;
  - `LaunchOptions` and the `--dump` / `--banked-check` paths;
  - app-side celebrations and notifications;
  - `ConfigKeys` and colours;
  - the build script and `Info.plist`;
  - the README as a whole against the code.
- **Method:** static review, six throwaway probes, all 264 tests and `--dump --demo`. No GUI and no `--banked-check` were run.
- **Result:** six bugs (three medium, three low) and eight README mismatches.

## Findings (Sol's words, condensed)

1. **Medium — missing option values silently select unintended configs** (`LaunchOptions.swift:23`). `--config --dump` uses `--dump` as the file name and also enables dump mode. A trailing `--config` silently uses `RINGBAR_CONFIG` or the default config, so a malformed command can read the default personal sources instead of an intended synthetic config.
2. **Medium — BankedCheck hides config failures, contacts fallback subscriptions and always exits 0** (`LaunchOptions.swift:34`, `main.swift:8`). An invalid explicit config selects the built-in Codex subscription and can launch Codex without explaining the fallback. Transport failures only print `failed:`, and `--banked-check --demo` does live work.
3. **Medium — foreground notifications have no presentation handler** (`Celebrations.swift:59`, `AppDelegate.swift:417`). The manual reset confirmation activates RingBar; while it stays in the foreground, the result banner isn't presented without a `UNUserNotificationCenterDelegate`. That hides manual failures in particular.
4. **Low — exhausted usage can lose the red warning** (`Pace.swift:95`). At 100 % used and 98 % elapsed the status is Far over and the projection is used up, but the grace gate gives zero shade.
5. **Low — unlimited plans announce invented percentages** (`StatusImageFactory.swift:23`, `RowPresenter.swift:80`). VoiceOver says "100% left, pace unknown" and the heading says "0% used".
6. **Low — dropdown drawing discards a colour's alpha** (`SubscriptionRowView.swift:66, 113`). `#FF000000` stays fully visible in the dropdown while the icon honours it.

**README mismatches:**
- red for exhausted usage (point 4);
- `--dump` "draws nothing", though it renders offscreen for its benchmark;
- `--dump` omits banked-reset lines;
- "read-only" and "without changing anything" for `--banked-check`, though Codex may refresh its credentials;
- demo isolation with `--banked-check`;
- the four-subscription limit applies only to enabled rings;
- Preview Celebration offers the three events' configured effects, not every effect;
- "no helper process" needs to mention the banked-reset app-server.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Loose argument parsing | **Fixed** in `d89624d`. Parsing moved to `RingBarCore.LaunchArguments`. An option missing its value (or given a flag as its value), an unknown `--option`, `--dump` with `--banked-check`, or `--demo` with `--banked-check` prints the usage and exits 2 before anything is read. AppKit's single-dash arguments pass through, and `--config` wins over `RINGBAR_CONFIG`. Tests: `LaunchArgumentsTests`. Checked live: every bad form exits 2 |
| 2 | BankedCheck fallback and exit status | **Fixed** in `d89624d`. A config with errors is refused before any client is made (exit 1). Problems go to stderr, a failed read exits 1, no Codex subscription exits 1, and `--demo` can't be combined (point 1). Checked live: a broken config exits 1 without contacting Codex |
| 3 | No foreground presentation | **Fixed** in `d89624d`. `Notifier` installs a retained `ForegroundPresenter` delegate before posting, returning banner, list and sound. **Not verified live:** the screen was locked |
| 4 | Used up loses red | **Fixed** in `d89624d`. `Pace.evaluate` gives a used-up reading full red (position 1, opacity 1) whatever the grace. Test `usedUpLateInTheWindowIsStillRed` |
| 5 | Unlimited percentages | **Fixed** in `d89624d`. The dropdown heading says "Unlimited", and VoiceOver says "<name>: unlimited". The summary moved into `RowPresenter.accessibilitySummary`, so it's tested (`unlimitedPlansShowNoAllowancePercentages`, `theAccessibilitySummaryCoversEveryState`) |
| 6 | Colour alpha in the dropdown | **Fixed** in `d89624d`. The dot and bar multiply the configured alpha by their freshness opacity. Not unit-tested: the row view is in the UI target |
| — | README mismatches | **Fixed** in `d89624d`, all eight |

Breaking each core fix on purpose (used-up red, unlimited text and summary, flag-shaped values, conflicting modes) fails its test. The README screenshots are byte-identical after these changes.
