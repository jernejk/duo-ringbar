# Review 12: last round on the T3 probe and the build script

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 02:59–03:02 AEST, worktree at `e4cd390`. Scope: `40123ad..e4cd390`, which is the build-script change `372702f`, the T3 probe evidence change `964f8ee`, and their docs.
- **Method:** static review and synthetic probes; `swift build` and all 255 tests passed. In temporary copies, bypassing the confirmation or the timestamp check failed the new tests.
  - **Build script:** `sh -n` passed, as did isolated checks for each case: the Command Line Tools selected, an existing override, another toolchain, Xcode missing, and `xcode-select` failing.
  - **Probe cost:** input is still bounded to 256 KB per file; a candidate-heavy 4 MB check took about 0.09 s.
  - **Trust:** extraction still validates the personal session independently, so no foreign event can be trusted.
- **Verdict:** "ship with fixes".

## Findings (Sol's words, condensed)

1. **Medium — timestamped footers still hide personal readings** (`T3LogSource.swift:70`). The check looks for `{` anywhere after `]` without validating `TAG:`. So `[2026-11-01T12:11:00.000Z] example {"providerSessionId":"provider-session:provider-instance:other:thread:x"}`, after a 100 KB line, hides an earlier personal reading on both polls. Fix: validate the whole envelope prefix and add this footer to the regressions.
2. **Low — DESIGN says other instances' T3 lines are never decoded** (DESIGN:377). The probe now decodes their top-level session field. Fix: say that only that field is decoded, for probing, and their usage and conversation fields are not.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | A tagless timestamped footer counts as evidence | **Fixed** in `1045315`. Evidence now needs the exact shape `[ISO8601] TAG: {json}`: one space, a tag of 1–16 word characters, then `: {`, before the top-level `providerSessionId` is decoded. All 18,255 lines in this Mac's T3 logs have that shape, with tag `NTIVE`; only tags and counts were examined. Tests: Sol's footer joins the footer cases (two polls), and the `isOtherInstance` table gains missing-tag, no-space, extra-word, double-space, over-long-tag and truncated shapes. Loosening the prefix again fails them. **Not cross-reviewed:** this was the fifth review round on the probe, so by JK's rule the fix is recorded rather than sent for a sixth |
| 2 | Decoding claim too strong | **Fixed** in `1045315`. DESIGN §10 and the README now say that, of another instance's T3 lines, only the top-level session id is read, to skip that log |
