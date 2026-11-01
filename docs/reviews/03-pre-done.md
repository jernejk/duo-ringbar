# Review 03: pre-delivery (whole codebase)

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 ~00:20 AEST, 151,955 tokens.
- **Scope:** all sources, tests, scripts, docs and two screenshots at commit `e423d4a`, plus the working tree. Sol did not run the app or the tests.
- **Verdict:** "ship with fixes". All 8 findings are addressed below; the suite is at 123 passing tests afterwards (10 regression tests added for this review; one duplicate placeholder test removed).

## Verbatim review

**Verdict: ship with fixes; do not deliver this revision unchanged.**  
Three major issues remain: config-file safety, T3 account provenance, and malformed timestamps that can crash the app.  
Most review 02 fixes are implemented correctly, and the inspected screenshots are legible.  
This was repository-only and read-only: no network, credential reads, app launch, or Swift test execution.

1. **Major — [ConfigStore.swift:75](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/ConfigStore.swift:75): config I/O bypasses the source-file protections.**  
   `contents(atPath:)` follows symlinks, reads without a size limit, and accepts non-regular files. A default `config.json` symlink targeting a credential file therefore opens credential bytes before decoding fails. A FIFO can hang startup or Reload Config on MainActor; a large file can exhaust memory. Writes check only the leaf symlink, so a symlinked parent can redirect creation or toggles into another application’s config.

   **Fix:** use bounded, non-following, regular-file reads; validate the complete config path for reads, creation, and replacement. Move potentially blocking config I/O off MainActor. Add leaf/parent symlink, oversized-file, and non-regular-file regressions.

2. **Major — [T3LogSource.swift:133](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/T3LogSource.swift:133): current settings do not establish historical event provenance.**  
   The source checks today’s instance binding, then accepts historical events containing that instance ID. If an instance previously used a client account and is switched to personal, its previous client reading becomes eligible immediately. Clearing retained state during revocation does not solve this: the next personal-bound scan can import the same historical event again.

   **Fix:** require account provenance tied to the event’s session. Until that evidence exists, disable `t3-logs` and use the personal usage-guard cache. Add a client→personal rebinding regression using the same instance ID.

3. **Major — [Providers.swift:34](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/Providers.swift:34): timestamp validation permits a process-terminating conversion.**  
   A usage-guard `observed_at` of `-1e308` passes validation: it is not future-dated, and a normal future reset passes the window checks. `StateBuilder` then formats its enormous age, and `DisplayFormatter.age` converts an out-of-range `Double` to `Int`, which traps. Observation times preceding their window start are also accepted and hidden by elapsed clamping.

   **Fix:** validate finite, supported timestamps and observation/window association before accepting readings. Make formatting conversions defensive. Test extreme negative timestamps and observations outside their windows.

4. **Minor — [AppDelegate.swift:250](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:250): the UI generation barrier is installed after suspension.**  
   Reload changes the local config and clears output immediately, but advances `minimumGeneration` only after `await coordinator.apply`. An already-queued old publication can land in that interval and repopulate the replacement UI. Reusing subscription IDs can briefly show old labels, colours, and readings under the new configuration.

   **Fix:** invalidate publications synchronously when reload starts, then accept only the acknowledged replacement generation. Serialize or coalesce overlapping reloads. Test an old publication delivered between local reload and actor acknowledgement.

5. **Minor — [AppDelegate.swift:135](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:135): image caching also suppresses accessibility updates.**  
   The render-model equality guard returns before updating the accessibility label. Pace can change from Under to On while remaining usage stays in the same quantized bucket and both states have no shade. VoiceOver then retains the previous status despite updated dropdown contents.

   **Fix:** update semantic accessibility text independently; keep only image creation and assignment behind the image-model guard.

6. **Minor — [FileIO.swift:228](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/FileIO.swift:228): the cursor cache’s limit is not enforced.**  
   `prune(keeping:limit:)` filters by eligible paths once the count exceeds 64, but retains every eligible cursor. With many recent files, successive polls can accumulate substantially more than 64 entries. The name implies a bound the implementation does not provide.

   **Fix:** enforce an actual eviction limit, preferably by recent use, and test more than 64 eligible files.

7. **Minor — [ConfigStore.swift:102](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/ConfigStore.swift:102): the monochrome patch does not locate the root JSON key.**  
   The regex patches the first textual `"monochrome": …` occurrence, including one inside an otherwise valid unknown extension object. The subsequent equality check usually prevents corruption, but the toggle fails on valid extensible configurations.

   **Fix:** identify the top-level property structurally. Add a nested-key regression while preserving the intended formatting behavior.

8. **Minor — [docs/DESIGN.md:119](/Users/jk/Developer/personal/pocs/duo-ringbar/docs/DESIGN.md:119), [DONE.md:8](/Users/jk/Developer/personal/pocs/duo-ringbar/DONE.md:8): delivery claims exceed the current evidence.**  
   DESIGN claims detached fetch tasks and off-MainActor CoreGraphics rendering; the implementation uses actor/task-group fetches and synchronous rendering through the MainActor image factory. Logging uses `info`/`notice`, despite README/DESIGN saying debug-only. The draft DONE still contains measurement/review placeholders and reports 106 tests, while six presenter tests were added during this review. DESIGN marks final review dispositions complete before they exist.

   **Fix:** describe the actual execution model and logging, replace placeholders with measured evidence or explicit limitations, report the final test result, and mark review completion only after dispositions are saved.

**Areas inspected without additional findings:** pace/shade interpolation, projections, recurring reset boundaries, remaining-bar tick, stabilizer window rules, segment geometry, quantized rendering, 1×/2×/3× NSImage representations, MainActor placement of AppKit operations, KVO redraw equality guards, and menu row release on close. Review 02’s partial-record, truncation, malformed-binding, candidate-validation, and coordinator generation fixes are present. No shipped network, Keychain, token-refresh, or helper-process path was found.

The contact sheet and dark dropdown look clean; requested snapshot combinations are present. `git diff --check`, `sh -n scripts/build-app.sh`, and plist validation passed. Live menu relayout, sleep/wake behavior, idle CPU/RSS, and Swift test results were not independently verified.

### must fix before DONE.md

- Resolve findings **1–3**, with regression tests.
- Close the reload publication gap in **4**.
- Correct completion claims and record final build/test and performance evidence.
- Save this review with explicit dispositions; keep unverified live interactions clearly identified.
## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Config I/O bypasses the source-file protections (major) | **Fixed.** Config reads are `O_NOFOLLOW` + `O_NONBLOCK`, regular-file only and capped at 1 MB. A symlinked config is refused and the error is shown. Creation and the monochrome write refuse paths whose existing ancestors contain a symlink. All source reads gained `O_NONBLOCK` too, so a FIFO can't block. Tests: a config symlinked to a credential file, a symlinked parent (nothing written through it), an oversized file, and a FIFO (returns in under 1 s) |
| 2 | Current T3 settings don't prove historical event provenance (major) | **Changed per Sol's conservative option.** `t3-logs` is no longer a default source: the default Claude source is the usage-guard cache only, which is also JK's "only route to trust". When opted in, T3 events are trusted only if they are newer than the last change to `settings.json` (instance rebinding edits that file), plus the existing binding check. Test: an event before the settings change is ignored; one after is read |
| 3 | Absurd timestamps can trap in formatting (major) | **Fixed.** The validator rejects non-finite or pre-2020 observation times and readings that lie before their own window. `age`, `duration` and `percent` clamp before any `Int` conversion. Tests: `observed_at = -1e308` through the real usage-guard parser (unknown, no crash), an observation a day before its window, and formatter extremes (∞, NaN, ±1e300) |
| 4 | UI generation barrier installed after a suspension | **Fixed.** Reload sets the barrier synchronously (`minimumGeneration = .max`), so no publication is accepted until the coordinator acknowledges the new generation. Reloads are serialized with a token, and only the latest one lowers the barrier. No unit test: the app target has no test target. Covered by reasoning and the coordinator generation test |
| 5 | Accessibility text skipped when the image is unchanged | **Fixed.** The accessibility label and tooltip update on every render; only image creation sits behind the render-model guard |
| 6 | Cursor cache limit not enforced | **Fixed.** `prune` keeps at most `limit` cursors (default 256), the most recently modified first. Test with 300 cursors |
| 7 | Monochrome patch could hit a nested key | **Fixed.** A small structural scanner finds the `monochrome` key at depth 1 only, skipping strings and escapes. Test: a nested `extensions.monochrome` and an escaped `"monochrome"` inside a string stay untouched while the top-level key flips, and formatting is preserved |
| 8 | Claims exceed evidence (docs) | **Fixed.** DESIGN revision 4 describes the real execution model: task-group fetches off the coordinator actor, file IO in source actors, and icon rendering on the MainActor only when the key changes, measured at 83 µs for all three scales. README and DESIGN describe logging as notice-level config problems only. DONE.md placeholders are replaced with measured numbers and the final test count, and the checklist was ticked only after this file existed |
