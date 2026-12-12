# Review 13: second whole-codebase bug hunt

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 03:06–03:10 AEST, worktree at `6589dd7`.
- **Focus:** areas the earlier reviews didn't concentrate on:
  - the refresh coordinator and state flow;
  - the AppKit layer and celebrations;
  - the Codex rollout reader;
  - formatting;
  - rendering.

  The T3 probe, PathGuard, config IO and the banked-reset state machine were out of scope after repeated reviews.
- **Method:** static review and throwaway probes; 46 focused tests passed; no product changes.
- **Result:** three bugs, none high severity.

## Findings (Sol's words, condensed)

1. **Medium — injected readings don't reschedule freshness or expiry wakes** (`RefreshCoordinator.swift:210`). The scheduler sleeps for 3,600 s after polling an unknown subscription. A banked-reset check then injects a valid reading whose window ends sooner. `inject()` publishes but leaves the sleep unchanged, so the icon keeps showing known usage after the window expires, and fresh → stale is delayed the same way. A probe confirmed it: after expiry the last published state was still fresh, while `states(now:)` returned unknown. Fix: reschedule after injection.
2. **Medium — fresh rollout events in older session folders are permanently excluded** (`RolloutSource.swift:85`). A long-running or resumed session appends to its original date folder. Once eight newer day folders exist, that folder is excluded before mtimes are checked, so the subscription stays stale or grey despite fresh, valid events. A nine-folder probe confirmed it. Fix: keep active files covered and widen or rotate discovery, choosing by file mtime.
3. **Low — dropdown times keep the launch-time zone after a system time zone change** (`AppDelegate.swift:36`, `Formatting.swift:7`). The stored formatter captured `TimeZone.current` at launch. A process-local probe printed `Mon 12:00` from the retained formatter where a new one printed the correct `Sun 18:00`. Fix: use an autoupdating zone, or recreate the formatter on zone changes.

Missing tests Sol suggested:
- scheduler integration with an injected earlier transition;
- discovery of an older active rollout;
- reload concurrency with out-of-order releases, plus one fetch per generation for concurrent refreshes.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Injection doesn't reschedule | **Fixed** in `bc69dd3`. `inject()` calls `reschedule()` after it changes accepted data, so the loop recomputes the earliest transition. Test `anInjectedReadingWakesTheRunningLoopForItsOwnExpiry` runs the real sleeping loop (refreshSeconds 3,600), injects a reading that resets in 0.5 s, and needs the sink to publish "reset at…" within the 5 s tolerance. It fails without the fix |
| 2 | Older active sessions missed | **Bounded, not removed**, in `bc69dd3`; restated in `414ff73` after [review 14](14-recheck-hunt-2.md). Discovery covers the 62 newest day folders (about two months, up from 8) and still picks files by mtime within the same 16-file / 8 MB budget. A session resumed from further back is a documented supported-history limit: it isn't read, though any newer session reports the same account-wide usage. Tests: a fresh event in the 12th-newest folder is read on two polls; the bound is checked on both sides (the 62nd-newest folder is read, the 63rd isn't); 620 files in 62 folders stay under a generous 2 s bound. On this Mac there are six day folders so far, all with plain `.jsonl` |
| 3 | Launch-time zone | **Fixed** in `bc69dd3`. `DisplayFormatter`'s default zone is `TimeZone.autoupdatingCurrent`. Rows are rebuilt each time the menu opens, so they pick up the new zone. Test `theDefaultFormatterFollowsTheSystemTimeZone` fails with `.current` |
| — | Reload concurrency test | **Added** in the next commit. Three generations: the first two are stuck in their fetches and the third reuses id `a`. The stuck fetches are released out of order, one carrying a newer and higher reading. Nothing published after the last reload changes, and five concurrent refreshes share one fetch. Removing the post-fetch generation guard fails it |
