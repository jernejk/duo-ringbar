# Review 10: re-check of the review 09 fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 02:47 AEST, worktree at `469cf01`. Narrow scope: `ce58daf..469cf01`, which covers the two review 09 fixes, the banked-reset boundary tests and STATUS.
- **Method:** static review plus synthetic end-to-end probes. All 251 tests passed. Sol tried CRLF, small files, markers that cross 64 KB chunk boundaries, tails starting at a newline, blank and metadata footers, many short lines, and absolute paths with case changes, dots, repeated or trailing slashes and missing components.
- **Verdict:** "ship with fixes". Review 09's finding 1 is partly fixed, and finding 2 is partly fixed.

## Findings (Sol's words, condensed)

1. **Medium — arbitrary evidence text still hides personal events** (`FileIO.swift:166–181`). A personal rate-limit event, followed by a 100 KB assistant line and `INFO: example provider-instance: in conversation\n`, is ruled out on both polls. A CRLF footer naming another instance does the same. Fix: require evidence from a validated envelope's `providerSessionId`, not arbitrary text; otherwise stay inconclusive.
2. **Medium — relative config paths still bypass the written-spelling check** (`PathGuard.swift:47`, reached from `LaunchOptions.swift:24–26`). Foundation normalizes a relative path while building `URL(fileURLWithPath:)`, so `--config .codex-client/../cfg.json` loses `.codex-client` before `url.path` is checked. A probe loaded the outside config and wrote its monochrome key. Fix: check the expanded raw string before building the URL, for both the flag and the environment variable.
3. **Low — docs overstate limits.**
   - The README says readings over 100 % are ignored, but the policy accepts up to 101 %.
   - DESIGN §10 says only the config is written, but the banked-reset history and lock are written too.
   - STATUS gave 250 tests and an old review state.

Sol confirmed the banked boundary values are right. It noted two test nits: the 12-hour diagnostic said "first read" where it meant "second read", and the exact-gap test didn't check rejection just below the gap.

Sol found these safe:
- ordinary foreign-instance logs keep the cheap probe path;
- `hasWholeLine` doesn't rescan for every short line;
- foreign-instance events that contain the personal marker are still rejected;
- personal events from before the binding cutoff are still rejected.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Arbitrary text counts as evidence | **Fixed** in `36b49d6`. Evidence is now the envelope field `"providerSessionId":"provider-session:provider-instance:`. Conversation text can only contain it escaped (`\"providerSessionId\":…`), and a whole personal envelope always carries this instance's marker, which is checked first. Tests add Sol's conversation footer and an escaped-envelope CRLF footer to the footer cases; both fail with the old evidence |
| 1b | A genuine other-instance line at the end (CRLF) rules the file out | **Kept by design, documented.** A tail whose newest whole lines belong to another instance means the thread moved away. The cheap probe exists so a cold start doesn't spend its budget on other instances' logs; it trades away the older personal readings in such a thread. Appended personal events are still read. Test `aLogWhoseNewestLinesAreAnotherInstancesIsLeftToItsAppends` pins both halves, and DESIGN §4.1 states the trade |
| 2 | Relative spellings normalized away | **Fixed** in `36b49d6`. `PathGuard.userFileURL` makes typed paths absolute by joining strings, so the spelling survives; `--config` and `RINGBAR_CONFIG` use it. `touchesClientAccount` also checks `relativePath`, and a relative `codexBinary` is never launched. Tests: `typedPathsKeepTheirSpelling` (load refused, toggle refused, outside file untouched), the relative-URL case, and `aRelativeCodexBinaryIsNeverLaunched`, which uses a relative path that really reaches a planted binary. Live: `--config .codex-client-test-dir/../rel-ok.json` is refused, while plain relative paths and `RINGBAR_CONFIG=./…` still work |
| 3 | Docs overstate limits | **Fixed.** The README gives the real limits: over 101 %, a window that isn't a week or doesn't contain now, or a reading over 5 minutes old. DESIGN §10 lists the banked-reset files. STATUS is updated. The boundary test now rejects at the gap minus 1 s and its diagnostic says "second read" |

Every fix was broken on purpose; each time its test failed, then passed once the fix was restored. The suite is at 254 tests.
