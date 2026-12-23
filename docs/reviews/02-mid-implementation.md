# Review 02: mid-implementation (RingBarCore)

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 ~00:00 AEST, 148,129 tokens.
- **Scope:** `RingBarCore` and its 84 tests at commit `ffe65f5`. The AppKit app and snapshot tool were not written yet. Sol's sandbox blocked `swift test`, so the review was by reading.
- **Outcome:** all 14 findings addressed in code or design; 106 tests passing afterwards (22 regression tests added for these findings).

## Verbatim review

**Changes required before the UI lands.** The core architecture is appropriate, but the personal-account boundary is not yet enforced reliably.  
The main correctness risks are poisoned source caches, lost partial records, and refresh scheduling across reloads.  
Review baseline: `ffe65f5`, matching the requested core/test checkpoint; later working-tree and UI edits are excluded.  
`swift test --disable-automatic-resolution` was blocked by sandbox permissions before tests ran. I changed nothing and made no network or credential reads.

1. **blocker — [UsageGuardSource.swift:50](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/UsageGuardSource.swift:50): parent symlinks bypass the account boundary.**

   Containment is checked only when the **leaf** is a symlink. If `.claude/usage-guard` points into `.claude-client`, `state.json` appears regular and is read. Codex’s usage-guard source and Copilot also lack Claude-root validation. T3 similarly checks regular leaves without validating parent containment (`T3LogSource.swift:122,139`).

   An allowed leaf symlink can also point to `.claude/.credentials.json`: it stays inside the broad root, so credential bytes are opened before decoding fails. Its symlink size also bypasses the intended target-size limit.

   **Fix:** validate every source root and complete input path before every open, rejecting forbidden components before and after resolution. Restrict containment to the specific source tree, reject credential-file aliases, and use non-following opens plus `fstat` and bounded reads. Add synthetic tests for parent-directory escapes, forbidden-root symlinks, and credential aliases.

2. **major — [T3LogSource.swift:14](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/T3LogSource.swift:14): account-binding decoding fails open and decodes unnecessary environment values.**

   `try?` converts malformed `homePath` or environment dictionaries into absence. An invalid home-path type becomes the permitted empty default; one non-string environment value can discard the entire dictionary, including `CLAUDE_CONFIG_DIR`. Decoding `[String: String]` also materializes every environment value, potentially including credentials.

   **Fix:** decode only `CLAUDE_CONFIG_DIR` through a narrow environment struct. Distinguish absent fields from malformed fields, and disable the source when binding information is malformed. Test wrong field types and mixed-type dictionaries.

3. **major — [RolloutSource.swift:96](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RolloutSource.swift:96), [T3LogSource.swift:158](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/T3LogSource.swift:158): invalid events poison retained candidates.**

   Log sources retain the newest parseable candidate **before** `ReadingValidator` runs in `SourcedProvider`. A future-dated event or out-of-range fraction can replace a valid reading, then be rejected indefinitely by the provider. A future timestamp also advances the discovery floor, excluding ordinary files.

   `LineMatcher.latest` additionally chooses physical line order rather than the greatest valid observation timestamp.

   **Fix:** validate candidates during extraction, before updating cursor bests, retained readings, or discovery floors. Continue searching past invalid records and compare observation timestamps. Test valid→invalid→valid sequences within one file and across refreshes.

4. **major — [FileIO.swift:181](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/FileIO.swift:181): completing the first partial record loses it permanently.**

   When the initial file contains no newline, the cursor is saved at EOF with `offsetIsLineStart = false`. After the writer completes that record, incremental reading starts at the old EOF, omitting its prefix. The completed record cannot decode.

   The existing partial-line test has an earlier complete record, so it does not cover this case.

   **Fix:** retain the incomplete record’s starting offset when its beginning is known; distinguish a known partial record from an unknown cropped prefix. Test an initially partial first record, then append its remainder and newline.

5. **major — [FileIO.swift:119](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/FileIO.swift:119): truncation detection compares against the offset instead of the previous size.**

   A cursor with `size = 1000`, `offset = 600` survives truncation to 800 bytes. Changes before byte 600 are never reread. Same-size rewrites with changed mtime likewise take the append path, potentially reading zero bytes and retaining obsolete data.

   **Fix:** invalidate the cursor whenever size shrinks below its previous size. Treat unchanged-size/changed-mtime files as rewrites and rescan. Add tests where truncation remains above the saved offset and where content changes without changing length.

6. **major — [RefreshCoordinator.swift:67](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RefreshCoordinator.swift:67): reload can join the previous generation’s poll and postpone the replacement fetch.**

   `install` changes generation and clears state but leaves `pollTask` intact. The restarted loop joins that old task; its results are correctly discarded, but no new-generation fetch follows. With `lastPollAt == nil`, `nextWake` then schedules a full interval later.

   **Fix:** make in-flight poll ownership generation-aware. A replacement generation must fetch its own providers immediately. Ensure an old waiter cannot clear a newer task slot. Test reload during a deliberately suspended provider fetch.

7. **major — [RefreshCoordinator.swift:72](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RefreshCoordinator.swift:72): manual refreshes do not reschedule an existing sleep.**

   The loop calculates its deadline once and sleeps. Refresh Now, menu refresh, or the delayed wake refresh can accept a reading whose expiry or freshness boundary precedes that deadline, but nothing interrupts the sleep. An expired segment can remain visible until the old poll deadline—well beyond the specified transition tolerance.

   **Fix:** signal the single scheduler whenever accepted state or poll timing changes, so it recomputes its deadline. Test a manual refresh introducing a window end ten seconds away while the loop is sleeping for several minutes.

8. **major — [SubscriptionState.swift:106](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/SubscriptionState.swift:106): ordinary stabilizer acceptance does not require the same window.**

   After the new-window and plan checks, any sufficiently small usage drop is accepted, even if the reset moves backwards or shifts outside the 300-second equivalence tolerance. Confirmation sequences likewise need not describe the trusted window.

   The exact ten-point boundary is also wrong: `>= dropThreshold` holds drops that DESIGN §6 explicitly accepts.

   **Fix:** require equivalent windows before ordinary acceptance or drop confirmation. Handle unmatched windows explicitly. Implement the documented inclusive acceptance boundary with appropriate numerical tolerance. Test backwards resets, intermediate reset shifts, and exactly ten percentage points.

9. **major — [UsageGuardSource.swift:74](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/UsageGuardSource.swift:74): missing-reset support is unreachable for normal weekly sources.**

   Usage-guard requires `resets_at`; T3 and rollout extraction also require their reset fields. Consequently, otherwise valid usage and observation timestamps are discarded before the configured fallback can run. Without a fallback, known usage becomes grey rather than showing fill without pace as DESIGN §6 specifies.

   **Fix:** extract a reading with `window = nil` when usage and observation time are valid but reset is absent. Let the provider apply the fallback. Test both fallback-present and fallback-absent paths through real source parsers.

10. **minor — [RefreshCoordinator.swift:162](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RefreshCoordinator.swift:162): source-error behavior contradicts revision 2.**

    Failed refreshes retain a normally rendered fresh reading, with the error stored separately. DESIGN §6 says source errors produce unknown/grey. `errorsKeepTheLastGoodReading` explicitly tests the contradictory behavior.

    **Fix:** implement the agreed unknown-on-error policy, or explicitly revise the design to distinguish transient read failures from revoked account provenance. Update the test to the chosen policy.

11. **minor — [RefreshCoordinator.swift:54](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RefreshCoordinator.swift:54): the weak scheduler capture still creates an indefinite retain cycle.**

    `guard let self` retains the coordinator throughout `runLoop`, including every sleep. The coordinator retains `loopTask`, so releasing its external owner does not release either object unless `stop()` was called. `stop()` also leaves an in-flight poll running.

    **Fix:** reacquire the coordinator for bounded work and release it before sleeping; define cancellation ownership for the poll too. Add lifecycle tests covering external-owner release, stop during fetch, and repeated start/stop.

12. **minor — [RecurringReset.swift:48](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RecurringReset.swift:48): the one-second adjustment crosses reset boundaries.**

    For an observation at Sunday `09:59:59.5`, the backward search starts at `10:00:00.5`. It can therefore select the upcoming `10:00` reset as the start, while the forward search selects that same reset as the end, yielding a zero-length window.

    **Fix:** resolve the preceding boundary relative to the original observation, handling exact matches explicitly. Test fractional instants immediately before, exactly at, and immediately after weekly and monthly resets.

13. **minor — [RingGeometry.swift:46](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RingGeometry.swift:46): odd-count centre segments fill from their edges, contrary to the design.**

    At three segments and 40% remaining, the centre segment fills `140→120` and `60→40`, leaving its centre empty. DESIGN §7 specifies a fill symmetric **about its centre**, which would be `110→70`. The geometry test currently enshrines the opposite behavior.

    **Fix:** render a centred contiguous span for the top-centred segment, or explicitly amend the agreed anchoring rule. Update the one- and three-segment tests and snapshots.

14. **minor — [Pace.swift:91](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/Pace.swift:91): zero grace permits projection from zero elapsed time.**

    Config permits `graceFraction = 0`. At zero elapsed and positive usage, projection passes its guard and reports run-out at the window start, despite there being no elapsed interval from which to estimate a rate.

    **Fix:** require strictly positive elapsed time independently of grace; otherwise return `.tooEarly`. Add a zero-grace/zero-elapsed test.

I found no additional defect in the checkpoint’s default pace denominator, continuous shade interpolation, observation-time pace calculation, remaining-bar tick, quantized rendering, or exact reset expiry. Provider tie-breaking follows source order. Source actors and task-group fetches keep file work off MainActor; cancellation exits the sleep loop, and I found no deadlock. Directory discovery avoids walking all historical rollout files, and log reads have bounded byte budgets. Actual idle CPU/RSS remains unverified.

**Top fixes before the UI lands**

- Close source-path and T3-binding gaps.
- Validate before caching; repair partial-record and truncation handling.
- Make reloads and scheduler deadlines respond correctly to concurrent refreshes.
- Enforce stabilizer window identity and missing-reset behavior.
- Add suspended-provider, lifecycle, and reader-boundary regression tests, then rerun the full suite.
## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Parent symlinks bypass the account boundary (blocker) | **Fixed.** `PathGuard.isCanonical`: each fixed input (usage-guard `state.json`, T3 `settings.json`, T3 logs folder, `sessions/`) must resolve to exactly its canonical path under the allowed root, with forbidden components checked on both spellings. Leaves are `lstat`-checked; reads are `open(O_NOFOLLOW)` + `fstat` (regular only) + bounded `pread`. Tests: usage-guard folder symlinked into `~/.claude-client`, `state.json` aliased to `.credentials.json`, symlinked T3 log folder, `sessions/` symlinked into `~/.codex-client` |
| 2 | T3 binding decoding fails open | **Fixed.** Strict synthesized decoding: a wrong `homePath`/`config` type throws, and the source returns `revoked`. Only `CLAUDE_CONFIG_DIR` is decoded from `env`/`environment` (other keys, of any type, are ignored). Tests for each malformed shape, plus mixed-type env values that must not break a valid binding |
| 3 | Invalid events poison retained candidates; physical order | **Fixed** (validation): `ReadingValidator` runs inside extraction, before cursor bests, retained readings or discovery floors change. Test: valid → future-dated → valid in one file across refreshes. **Kept** (physical order): rollout and T3 event files are append-only per session/thread, so the last valid line is the newest. Across files and refreshes the newest `observedAt` still wins |
| 4 | First partial record lost | **Fixed.** A tail with no newline that starts at byte 0 keeps offset 0 as a known line start. Test: a partial first record, completed later |
| 5 | Truncation compared with the offset | **Fixed.** A cursor is invalid if the size shrinks below the previous size, or the size is unchanged but the mtime changed. Tests: truncation above the saved offset; same-size rewrite |
| 6 | Reload joins the old generation's poll | **Fixed.** In-flight polls carry their generation and an id: a new generation never joins an old poll, and an old waiter cannot clear a newer slot. Test: reload while a gated provider is suspended; the new config's state lands immediately and the old result is discarded |
| 7 | Manual refresh doesn't reschedule the sleep | **Fixed.** `refreshNow()` (used by Refresh Now, menu-open and wake) restarts the scheduler loop, which recomputes the earliest poll or transition deadline |
| 8 | Stabilizer accepts without window identity; 10-point boundary | **Fixed.** Ordinary acceptance needs the same window (ends within 300 s). Backwards resets and partial shifts need 3 confirmations. Exactly 10 points is accepted (inclusive, with ε). Tests for each |
| 9 | Missing-reset path unreachable | **Fixed.** All three parsers emit readings without a window when the reset is absent; the provider applies `resetFallback`, otherwise usage shows without pace. Test through the real usage-guard parser, with and without a fallback |
| 10 | Error policy contradicts revision 2 | **Design changed (revision 3, §6).** Transient errors keep the last good reading, which still ages to stale or unknown; the row says "Last refresh: …". A failed account binding is not transient: the source returns `revoked`, and the coordinator drops a reading that came from it. Test added |
| 11 | Loop retain cycle; stop leaves the poll running | **Fixed.** The loop re-acquires `self` weakly per tick and holds nothing while sleeping; `stop()` and `deinit` cancel the loop, the wake task and the in-flight poll. Test: a started coordinator is freed when its owner releases it |
| 12 | Reset boundary ±1 s | **Fixed.** The window start is the occurrence before the window end, so exact matches resolve correctly. Tests at 09:59:59.5, 10:00:00 and 10:00:00.5 Brisbane, and at a fractional instant before a monthly reset |
| 13 | Odd-count centre segment fills from its edges | **Design wording changed (revision 3, §7); behaviour kept.** "Each segment empties from its highest point first": side segments drain from their top end, and a top-centred segment (including a single-subscription ring) drains from its centre, matching both sides of the U. Tests and snapshots already show this |
| 14 | Zero grace allows a projection from zero elapsed | **Fixed.** A projection needs `elapsed > 0` independently of grace. Test with grace 0 |

**Also changed while acting on this review** (from the live data, not from Sol):
- The grace gained a second role, a **lead gate**: "Over" needs a lead beyond 3 points, and the tint fades in over the next 3. Early in the week a 1–2 point lead showed a visible tint while labelled "On pace"; label and tint now switch together (tested).
- Dark-mode shade alpha was raised (orange 0.55, red 0.9) because orange at 0.35 looked brown on a dark bar.
