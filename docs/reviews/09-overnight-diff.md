# Review 09: the overnight diff

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`), delegated from T3 Code to its `codex` instance on JK's personal account.
- **Run:** 15 Nov 2026, about 02:41 AEST, in a separate worktree at `ce58daf`.
- **Scope:** `git diff 80d01a8..ce58daf`, which is 12 commits (the brief said 14). Sol also checked the fixes for its own bug hunt ([review 08](08-overnight-bug-hunt.md)).
- **Method:** static review plus throwaway probes; 240 tests, `swift build` and `RingBar --dump --demo` all passed. No product edits or commits.
- **Verdict:** "ship with fixes".

## Findings (Sol's words, condensed)

1. **Medium — long-line discovery remains partly broken** (`FileIO.swift:165`). The probe treats any complete line as evidence that a marker-free tail is irrelevant, even an empty line. A valid personal rate-limit event, followed by a 100 KB assistant line and `\n\n`, returns unavailable and caches an EOF cursor, hiding the event on later polls. Confirmed on two polls. Fix: keep probing back when complete lines are blank or have no identifiable provenance, scan when inconclusive, and extend the test with blank and metadata footers.
2. **Medium — the new path guard omits the original written spelling** (`PathGuard.swift:45`). `touchesClientAccount` standardizes before checking, so `…/.codex-client/../cfg.json` returns false and callers proceed with a path that names a forbidden folder. Sol notes this is a policy bypass, not access to a client-owned destination: normalization lands outside that folder. Fix: check `url.path` before standardizing, keep the other checks, and add tests for config IO and binary selection.
3. **Low — STATUS is stale at the reviewed head.** It says 236 tests and that the bug hunt is running.

**Bug-hunt fixes (review 08):**
- (1) missing config: fixed;
- (2) T3 cutoff and cache: fixed;
- (3) long last line: partly fixed (finding 1 above);
- (4) malformed lanes: fixed.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | A blank footer still hides a personal log | **Fixed** in `469cf01`. A tail is conclusive only if it holds a whole line that names an instance: `provider-instance:` present, this instance's id absent. Blank lines, footers and a tail inside one long line prove nothing. The probe keeps reading back up to 256 KB and scans the file if still unsure. `hasWholeLine` finds the first and last newline once, so it stays linear. Tests: `aBlankOrMetadataFooterAfterALongLineProvesNothing` (blank, metadata and triple-blank footers, two polls each) and a probe of a blank-only tail. Breaking the rule back to "any whole line" fails them |
| 2 | Written `..` spellings slip past the guard | **Fixed** in `469cf01`. `touchesClientAccount` checks the path as written, standardized, and with its existing part resolved, matching `PathGuard.validate`. Tests cover `.codex-client/../cfg.json` and `.Claude-Client/../x/../cfg.json`, for config load (refused), the toggle (`.clientAccount`) and `codexBinary` (`~/.codex-client/../.local/bin/codex` is a validation error and is never picked). Removing the written-spelling check fails three tests |
| 3 | STATUS stale | **Fixed** in `652095a` before the review reported, and updated again with this review |

A narrow Sol re-check of `ce58daf..469cf01` followed; see STATUS.md for its result.
