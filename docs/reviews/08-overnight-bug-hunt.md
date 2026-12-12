# Review 08: whole-codebase bug hunt (overnight polish)

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`), delegated from T3 Code to its `codex` instance on JK's personal account.
- **Run:** 15 Nov 2026, about 01:05–02:40 AEST (the Mac idle-slept for part of it), in a separate worktree at `80d01a8`.
- **Scope:** all sources and tests, with the banked-reset files given only a light pass after seven earlier reviews. Sol was told what the lead had already found so it wouldn't repeat it.
- **Method:** static review plus four throwaway reproduction probes and 70 existing tests. No product changes, commits or app runs.
- **Verdict:** four findings (three medium, one low), each confirmed by a probe.

## Findings (Sol's words, condensed)

1. **Medium — a missing config silently discards the last good settings** (`ConfigStore.swift:69`). After a custom config has loaded, the file is deleted or briefly absent when Reload Config runs. `load(createIfMissing: true, lastGood: custom)` writes the built-in defaults, accepts them with no warning, and replaces the custom rings and settings. With `createIfMissing: false` the missing-file branch also ignores `lastGood`. Fix: create defaults only on a first run with no last good config; otherwise keep `lastGood` and report the missing file.
2. **Medium — T3's cached readings bypass a changed binding cutoff** (`T3LogSource.swift:175`). The source caches a 12:00 reading. It then finds settings modified at 12:30 while the log's mtime is 12:45 from later non-usage output. `bindingProblem()` clears `retained` but not the reader's cached `best`, and the scan returns the 12:00 reading without the extraction filter's `observedAt >= boundSince` check. Fix: apply the cutoff to every returned candidate and invalidate cached reader results when the binding changes.
3. **Medium — a long personal log line hides a valid reading indefinitely** (`T3LogSource.swift:166`). On a cold start, a personal log holds a valid recent event followed by one 100 KB output line whose instance marker is outside the final 64 KB. The probe decides the file is irrelevant and saves an EOF cursor, and later polls never search the earlier event. Fix: treat an absent marker in an incomplete tail line as inconclusive; search an earlier bounded chunk.
4. **Low — malformed unrelated usage-guard lanes suppress valid readings** (`UsageGuardSource.swift:61`). A valid Claude reading next to `"copilot":{"pct":"unknown"}` makes every lane "unreadable", because each source decodes the whole state. Fix: decode only the requested lane or isolate failures per lane.

Sol's most valuable missing tests:
- missing config after a custom load;
- T3 binding changes after the caches are filled;
- T3 discovery behind long lines;
- malformed unrelated lanes;
- coordinator retention across stale, max-age and window boundaries;
- quantised shade visibility around the grace and colour thresholds.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Missing config discards the last good settings | **Fixed** in `f503622`. A file that vanishes after a good load keeps the last good config, with an error naming the missing file and "reopen RingBar to start again from the defaults". Defaults are written only on a first run. The monochrome toggle reports `.missing`, and the app reloads on it. Test `aFileThatDisappearsKeepsTheLastGoodConfig` covers creation on and off, no file recreated, and a first run still creating the defaults. Lead's note: this reversed a test the lead had added earlier that night (`aDeletedFileIsRecreatedOnReloadWithTheDefaults`), which locked in the behaviour Sol flagged |
| 2 | Cached T3 readings bypass a moved cutoff | **Fixed** in `f503622`, twice over. When the cutoff moves, the reader is reset; every candidate, cached or not, is checked against the cutoff. Test `aMovedBindingCutoffAlsoDropsCachedReadings` follows Sol's scenario, then confirms a newer event is still read. It fails with both guards removed. Each guard alone is enough for this scenario |
| 3 | A long last line hides a personal log | **Fixed** in `f503622`. Only a tail holding a whole line is conclusive. The probe extends backwards in 64 KB steps up to 256 KB, and an inconclusive file is scanned. An empty log still gets a cursor. Tests: `aLongLastLineDoesNotHideAPersonalLog` (two polls), `otherInstancesEndingInALongLineAreStillSkippedOnceAWholeLineIsSeen` (including a 400 KB single line and an empty file) and `anEmptyLogIsWatchedForAppends` |
| 4 | Malformed lanes suppress valid readings | **Already fixed** in `c64da85`, earlier the same night, after Sol's snapshot. Each lane decodes on its own. Test `aMalformedLaneDoesNotBlankTheOthers` |
| — | Missing tests: coordinator retention across boundaries | Covered by `aBrokenCacheKeepsTheLastReadingWhichThenAgesOut` (fresh → stale with the error shown → grey at 12 h + 1 s), `aResetWithoutAFreshReadingGoesGreyAtTheExactInstant` and `freshnessBandsMeetExactlyAtTheirLimits` |
| — | Missing tests: quantised shade near the thresholds | **Not changed.** For about the first 0.3 points past the grace, the quantised icon model rounds the faint start of the tint to nothing, while the dropdown already says "Over pace". At that point the tint's alpha is under 1 %, so it is invisible either way; the dropdown bar uses the unquantised value |

All four fixes were also checked by breaking each guard on purpose: every regression test failed, then passed once the guard was restored.
