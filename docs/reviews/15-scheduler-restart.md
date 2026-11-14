# Review 15: the scheduler restart after a superseded poll

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 03:23–03:26 AEST, worktree at `6175b75`. Scope: `414ff73`.
- **Method:** static review and probes. All 11 focused scheduler, reload and coordinator tests passed, and a 31-loop probe produced a finite burst of restarts that settled.
- **Verdict:** "ship with fixes".

## Findings (Sol's words, condensed)

1. **P2 — restart suppression lacks a progress invariant** (`RefreshCoordinator.swift:65`, DESIGN §3). Suppose a cancelled loop A and an active loop B are both awaiting an overdue poll:
   - A can restart B;
   - the replacement C can start another due poll before B resumes, and B then cancels C;
   - if replacement D joins that poll before `performPoll` updates `lastPollAt`, C and D can repeat the sequence when it finishes.

   `polled` counts joins too, so the guard doesn't categorically prevent ping-pong across slow polls. Medium confidence, not confirmed by a probe. Fix: track which revision of the accepted readings the active loop scheduled, and restart only when it is out of date. Qualify the DESIGN claim until this holds.
2. **P2 — the regression test doesn't establish the replacement's stale wake** (`RefreshFlowTests.swift:90`). The test opens the poll gate right after `inject()` returns, so the replacement might first run after the poll was accepted, compute the right wake and pass without the fix. Removing the restart did fail the test in Sol's run. Fix: wait for a publication from the replacement while the poll is still gated.

Sol found every other path that changes `accepted` covered:
- `apply()` clears and reschedules;
- `accept()`'s callers are `performPoll()` and an untrusted `inject()`;
- both injection paths publish and reschedule;
- a poll's results are accepted before the awaiting tick computes its wake;
- `refreshNow()` reschedules, which covers menu and wake refreshes;
- old generations can't accept;
- after `stop()`, `loopTask == nil` prevents a restart;
- weak captures add no ownership cycle.

`joinedPolls` is harmless instrumentation.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | No progress invariant | **Fixed** in `92dbb52`. A revision counter bumps on every change to the accepted readings (a `didSet`). A tick in a loop that hasn't been cancelled records the revision its wake reflects. A loop replaced mid-tick calls `rescheduleIfStale()`, which restarts the running loop only if that revision is out of date. A restart therefore needs new readings, so restarts are bounded by real changes. DESIGN §3 says so. New test `restartsRacingASlowPollSettle`: 20 injections and 3 reloads race a slow poll, and once it lands the loop-start count (`loopStarts`, test instrumentation) stops changing |
| 2 | Test ordering | **Fixed** in `92dbb52`. The test now waits for the replacement loop's publication while the old poll is still gated, then lets the poll land. Disabling the stale check, or letting cancelled loops record their revision, fails it. The scheduler suites passed 5 of 5 runs |
