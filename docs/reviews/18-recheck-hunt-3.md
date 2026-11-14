# Review 18: re-check of the third bug hunt's fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via T3's `codex` instance, JK's personal account.
- **Run:** 15 Nov 2026, about 03:43–03:47 AEST, worktree at `299bd76`. Scope: `d89624d` and its records.
- **Method:** static review, CLI probes and a synthetic loader probe; `swift build` and all 272 tests passed. No account check was run.
- **Verdict:** "ship with fixes". The six fixes look sound within these checks:
  - parsing happens before any config or source is touched;
  - `--exercise-celebration` gets the same value checks;
  - broken JSON exits 1, with diagnostics on stderr and nothing on stdout;
  - the notification delegate is retained, stateless and Swift 6-clean, but not verified live;
  - used-up red changes shading only: status, projection, celebrations and the over-pace latch are unchanged;
  - no other user-facing percentage for unlimited plans exists;
  - the colour alpha is applied correctly.

## Findings (Sol's words, condensed)

1. **Medium — a missing config still selects an unintended account** (`LaunchOptions.swift:46`). The check looked only at `loaded.errors`. `--banked-check --config /tmp/typo.json`, with no such file, gives a warning and the built-in defaults, so execution heads toward the default Codex account. A synthetic loader probe confirmed it. Fix: refuse fallback configs before resolving account paths or building clients, and test a nonexistent explicit config. Review 17 and STATUS need qualifying.
2. **Low — undocumented filename restriction** (`LaunchArguments.swift:25`). `--config -x.json` now exits 2, while `./-x.json` works. Fix: document the workaround, or support an assignment syntax.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Missing config reaches the default account | **Fixed** in the next commit. `LoadedConfig.liveCheckSubscriptions` refuses any fallback (a missing file or errors) and an empty set, and `BankedCheck` uses it. Test `onlyAConfigThatLoadedMayNameAccountsToContact` covers a missing file, a file with errors, a good file and a Claude-only file; letting fallbacks through fails it. Checked live: a missing `--config` file exits 1 with "not checking: the config didn't load…", and Codex isn't started |
| 2 | Filename restriction | **Documented** in the README: pass `./-x.json` |

With this round the third hunt's fixes have had their re-check; no further rounds were run before the night's wrap-up.
