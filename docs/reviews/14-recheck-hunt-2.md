# Review 14: re-check of the second bug hunt's fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 03:16–03:19 AEST, worktree at `fc86377`. Scope: `6589dd7..fc86377`.
- **Method:** static review and synthetic probes; `swift build` and all 262 tests passed.
- **Verdict:** "ship with fixes".
  - **Injection scheduling:** partly fixed. The ordinary sleeping-loop case is fixed; an in-flight race remains.
  - **Older-folder discovery:** partly fixed. Coverage is wider, but the same exclusion applies beyond the bound.
  - **Autoupdating time zone:** complete. Both formatting methods follow the zone, and `StateBuilder` builds the same default formatter.

## Findings (Sol's words, condensed)

1. **Medium — injection during a poll can still lose an expiry wake** (`RefreshCoordinator.swift:223`). Injection cancels the loop that is awaiting a poll and starts another. Because `lastPollAt` is already set, the replacement sleeps using only the injected reading. If the outstanding poll then accepts a reading with an earlier expiry, the cancelled loop publishes it but can't schedule a wake. A gated-poll probe confirmed it: nine seconds after a two-second expiry, the published state was still fresh. Fix: have poll completion recompute the active loop's wake, or keep one scheduler owner across injection.
2. **Medium — 62 folders postpones the discovery failure** (`RolloutSource.swift:89`). A session whose original folder has 62 newer day folders is still excluded; a probe confirmed this across month and year boundaries. Fix: keep active files covered and discover older folders incrementally, or define this as a supported-history restriction. The review 13 "Fixed" overstates it.
3. **Low — the concurrency tests depend on scheduling delays** (`RefreshFlowTests.swift:149`). Under load, 50/100 ms sleeps don't guarantee that fetches have entered their gates or that late refreshes have joined. Fix: await explicit acknowledgements, and require a successful start-up before injecting.
4. **Low — the 250 ms cost assertion can fail under ordinary contention**, and the bound test only checked the negative side, which the old 8-folder code also passes.

Sol confirmed that injection caused no poll storm or duplicate fetch. Month and year ordering, the non-digit filter and symlink rejection remain sound.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Superseded poll loses a wake | **Fixed** in `414ff73`. A loop replaced while it polled restarts its replacement once after the poll lands, so the wake is recomputed with that poll's readings. It happens only after a real poll, so two quick loops can't keep restarting each other. Test `aPollThatLandsAfterAnInjectionStillGetsItsOwnWake`: a gated first poll, an injection mid-poll, then the poll lands a reading that resets in 2 s, and the published state must turn grey. It fails without the fix |
| 2 | 62 folders only postpones it | **Documented as a supported-history limit** in `414ff73` (code comment and DESIGN §4.1). A session resumed from more than about two months of day folders back isn't read. Codex readings are account-wide, so any newer session still gives the current usage. Review 13's disposition is corrected. The bound test checks both sides: the 62nd-newest folder is read and the 63rd isn't |
| 3 | Timing-dependent tests | **Fixed** in `414ff73`. Tests wait on events: `AckGate` reports arrivals, the coordinator counts polls that joined one in flight (`joinedPolls`), and the sleeping-loop test requires its first publish. The timing suites passed 5 of 5 runs |
| 4 | Tight cost assertion; one-sided bound test | **Fixed** in `414ff73`. The cost check is now a generous 2 s bound for pathological regressions only, and the bound is checked on both sides |
