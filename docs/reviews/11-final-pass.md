# Review 11: final pass on the review 10 fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 02:54–02:57 AEST, worktree at `40123ad`. Scope: `72c2d7b..40123ad`, which is commit `36b49d6` plus its records.
- **Method:** static review and synthetic probes; `swift build` and all 254 tests passed. In an isolated copy Sol reverted the fixes and confirmed the new tests failed. Path probes covered symlinks plus `..`, dangling links, loops, empty strings, spaces, `~user/` and `file://` spellings. No further path bypass, crash or trust of a foreign event was found.
- **Verdict:** "ship with fixes". Fix 1 (probe evidence) is partly complete, fix 2 (path spellings) is complete, and the docs were not accurate.

## Findings (Sol's words, condensed)

1. **Medium — an exact-field metadata footer still hides personal readings** (`FileIO.swift:168`, `T3LogSource.swift:125`). A valid personal event, then a 100 KB personal assistant line, then the footer `INFO: example {"providerSessionId":"provider-session:provider-instance:other:thread:x"}` is ruled out on both polls. The substring proves neither a genuine envelope nor a top-level field, and this goes beyond the documented moved-thread trade-off because no genuine foreign event is present. Fix: validate the whole candidate line as a T3 envelope and inspect its top-level session field.
2. **Low — the banked-reset file location is documented wrongly** (DESIGN §10, README). With `--config /tmp/custom/config.json`, the history and lock stay in `~/Library/Application Support/RingBar`, because `AppDelegate` always uses `BankedResetStore.defaultURL`.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Substring evidence can be faked by a footer | **Fixed.** The substring is now only a prefilter. A whole line counts as evidence only if `T3Envelope.isOtherInstance` accepts it: a `[ISO8601] TAG: {json}` line whose top-level `providerSessionId` starts `provider-session:provider-instance:` and isn't this instance. Footers, conversation text, nested fields, bad timestamps and broken JSON prove nothing. Tests add Sol's footer, a bad-timestamp look-alike and a nested field to the footer cases (two polls each), plus an eight-row table for `isOtherInstance`. Making `confirm` always true, or dropping the timestamp check, fails them |
| 2 | Wrong banked-file location in the docs | **Fixed.** README and DESIGN §10 now give the fixed `~/Library/Application Support/RingBar` location, whatever `--config` says |

This was the fifth round of review on the T3 probe heuristic, after reviews 08, 09 and 10 and this one. By JK's rule (stop after five rounds on one item), any further finding on it goes to STATUS as open rather than into another round.
