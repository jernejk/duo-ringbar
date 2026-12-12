# Review 16: the scheduler's revision invariant

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 03:30–03:34 AEST, worktree at `887c323`. Scope: `92dbb52`. This was round 4 on the scheduler item; anything still open after it is recorded rather than iterated.
- **Verdict:** "ship with fixes". **No product concurrency defect found.** Sol checked:
  - cancellation around a tick's completion;
  - loops sharing one poll;
  - reloads during a poll;
  - `stop()`;
  - cancellation before a loop's first tick.

  A cancelled tick can't mark a stale wake as current, a stale completion requests a recompute, and a stopped coordinator can't restart through this path. A probe confirmed that the dictionary's `didSet` fires for subscript writes, removals, whole assignments and no-op mutations; extra bumps are harmless, and both counters are harmless instrumentation.

## Findings (Sol's words, condensed)

1. **P2 — the regression test can miss the publication it waits for** (`RefreshFlowTests.swift:91`). The replacement loop can publish before the test captures its baseline after `inject`, and the test then waits for a publication that never comes, giving a false timeout. A probe confirmed the schedule. Fix: capture the count before injecting and wait for both publications.
2. **P3 — the settle test doesn't establish that settling began** (`RefreshFlowTests.swift:116–121`). Opening the gate doesn't acknowledge that the poll was accepted, so both samples could come too early and pass falsely. Fix: wait for the poll's publication before sampling.
3. **Wording:** "real changes" in DESIGN §3 is more precisely "accepted-reading mutations".

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Baseline captured too late | **Fixed** in the next commit. The baseline is taken before `inject`, and the test waits for at least two new publications: the injection's and the replacement loop's |
| 2 | Settle test may sample too early | **Fixed.** It waits until the slow poll's reading (45 % used) is published before sampling `loopStarts` |
| 3 | Wording | **Fixed.** DESIGN §3 says restarts are bounded by mutations of the accepted readings |

Both invariant mutations (disabling the stale check, or letting cancelled loops record their revision) still fail the regression test. The scheduler suites passed 5 of 5 runs, and the full suite (264 tests) passes.
