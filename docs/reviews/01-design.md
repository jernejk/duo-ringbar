# Review 01: design (before any code)

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`; wrapper route confirmed `personal`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 ~00:30 AEST, 63,620 tokens.
- **Scope:** PROMPT.md, docs/RESEARCH.md, docs/DESIGN.md (revision 1, commit `1451421`). Read-only; no network; no credentials.
- **Outcome:** DESIGN.md revision 2 addresses every finding; dispositions follow the verbatim review.

## Verbatim review

**I would not implement this design unchanged.** The architecture is suitable, but credential safety and several correctness rules need tightening first.  
The most visible defects are misleading pace labels, inconsistent projection semantics, and a reversed dropdown pace marker.  
The bounded file readers and stabilizer also need clearer rules to avoid hiding valid readings or retaining misleading ones.  
I read the three requested files in order, stayed within the repository, made no network calls, and changed nothing. External claims in RESEARCH.md remain unverified by this review.

1. **Blocker — DESIGN §§4, 10: Codex app-server contradicts the credential guarantee.**

   RESEARCH.md explicitly says Codex owns authentication and **may refresh it**. Launching `account/rateLimits/read` with a personal `CODEX_HOME` and a watchdog does not prevent authentication refresh or writes to that home. DESIGN’s promise that nothing writes to `~/.codex` is therefore unsupported.

   **Change:** defer app-server tonight. Enable it later only with verified evidence of a mode that prevents refresh and credential writes. Making an auth file read-only would not establish that remote token rotation cannot happen.

2. **Blocker — DESIGN §9: PathGuard implements a denylist where the brief requires a personal-root allowlist.**

   The brief permits only `~/.claude` and `~/.codex`. The proposed validation also permits `/Volumes/WorkAccount` or any differently named account directory. Resolving symlinks *before* checking forbidden components can additionally erase a forbidden spelling: `~/.codex-client` pointing to `/Volumes/WorkAccount` would resolve to a path with no forbidden component.

   **Change:** require the approved personal roots, reject forbidden components in both the original and resolved paths, and explicitly validate discovered leaf files before opening them. Reject symlinks escaping the allowed source tree. Apply equivalent containment to config writes so a symlink cannot redirect a toggle into another file.

3. **Major — DESIGN §§3–4: T3 instance names and substring matches do not establish personal-account provenance.**

   `claudeAgent` identifies an instance, but the design supplies no invariant that it always represents JK’s personal account. Substring matching is suitable as a cheap prefilter; it cannot be the final check that the line belongs to that instance and is the intended event.

   **Change:** parse and validate the structured instance identity, event type, and payload location. Require an established personal-account binding for the configured instance; otherwise disable this source and explain why. Do not accept a matching string embedded elsewhere in a log line.

4. **Major — DESIGN §5: subtracting grace corrupts labels and the advertised threshold meanings.**

   With `used = 10%`, `elapsed = 10%`, the adjusted ratio is `(0.10 − 0.03)/0.10 = 0.70`: **Under pace**, despite exactly matching pace. The dropdown’s own `9% used / 8% elapsed` example becomes `0.75`, also Under pace.

   Likewise, `68% used / 50% elapsed` projects exhaustion with **26.47% of the week left**, but its adjusted ratio is only `1.30`, below red.

   **Change:** retain a raw ratio for rate semantics and projections. Define an explicit neutral band for labels, and apply grace separately to warning onset or opacity. The chosen `1.15` and approximately `4/3` thresholds are reasonable readings of the brief; their documented run-out meanings apply to the **raw** ratio. Document any grace exception.

5. **Major — DESIGN §5: projection rules disagree with status and omit important boundary states.**

   At `51% used / 50% elapsed`, the adjusted ratio is `0.96`—On pace—yet the raw projection says exhaustion **3.29 hours before reset**. The design says both “shown only when raw ratio > 1” and “shown if over pace.”

   At `5% elapsed / 80% used`, projected exhaustion is 2.1 hours after observation. Three hours later, the still-displayable stale sample would describe a future event that has already passed.

   **Change:** specify one display policy. Guard zero elapsed; show “too early to project” where appropriate; distinguish “exhausted as of reading” at 100%; and label past projections as historical, conditional estimates. State that elapsed and projected pace refer to the observation time.

6. **Major — DESIGN §5: calendar windows need actual start/end instants, not an abstract `L`.**

   A calendar month cannot directly serve as the numeric denominator in the given formula. February 2027 has 28 days: at 15 February 00:00 UTC, elapsed is `14/28 = 50%`, not `14/30`.

   Weekly fallback also needs a DST policy. Sydney’s Sunday 10:00 interval spanning the October 2026 DST transition is **167 hours**. Subtracting 168 hours puts the start at 09:00, making the actual 10:00 calendar start already approximately **0.595% elapsed**.

   **Change:** resolve every window into `start`, `end`, and `durationSeconds`. Preserve fixed 604,800-second semantics for fixed-duration windows. Explicitly decide whether recurring local-time fallbacks use calendar weeks. Specify the calendar, zone, and repeated-time policy.

7. **Minor — DESIGN §5: minute rounding must not change window validity.**

   A real reset at `10:00:29` rounds to `10:00`, incorrectly making the segment unknown at `10:00:10`, nineteen seconds early. Rounding in the other direction can retain an expired window.

   **Change:** retain the original instant for elapsed calculations and expiry. Round display strings, and use a separate tolerance when comparing source reset times for equivalent windows.

8. **Major — DESIGN §8: the remaining bar’s pace tick is reversed.**

   The bar shows remaining allowance, but the tick shows elapsed time. At 20% elapsed, an on-pace account has **80% remaining**; the marker belongs at 80%, not 20%. Only halfway through the window do those coordinates coincide.

   **Change:** use `1 − elapsed(observedAt)` for a remaining bar, or switch to a used bar with an elapsed tick. Test the marker at 20% and 80% elapsed.

9. **Major — DESIGN §3: the rollout search can miss a recent valid reading.**

   Searching only the newest year/month fails across boundaries. At 00:05 on 1 November, a reading from 23:55 on 31 October remains fresh, but is excluded once November contains a day folder.

   Four newer rollouts without the relevant weekly bucket can also hide a fifth file containing a valid reading. T3’s newest-three-file limit has the same limitation.

   **Change:** traverse eligible date folders across month/year boundaries. Search within explicit byte, file-count, and age budgets; retain the last valid observation when newer files contain no applicable event. Report a search-budget limitation distinctly from “no usage exists.”

10. **Major — DESIGN §§3–4: bounded reads need a complete parsing and memory contract.**

    Tail boundaries can split JSON lines or UTF-8 sequences. A large event can begin before the tail, and a matching rollout line can contain unrelated conversation data. “512 KB, up to 4 MB” does not specify expansion or stopping rules.

    **Change:** seek before reading, discard incomplete leading records, impose per-record and total budgets, and validate the complete event envelope. Cache file identity as well as size/mtime, handling replacement and truncation. Preserve parsed candidates when files are unchanged. Prefer retained offsets for growing files rather than repeatedly decoding megabytes of unchanged log content.

11. **Major — DESIGN §6: stabilizer acceptance is underspecified and internally inconsistent.**

    “Three readings agree” only defines reset agreement. Readings of 20%, 65%, and 10%, all with the same reset, must not confirm a coherent drop from 80%.

    The hold rule requires a reset advance of half a window, but the acceptance rule merely says “the reset advances.” A one-minute adjustment could therefore bypass the hold.

    **Change:** define usage agreement tolerance, coherent candidate sequences, equivalent reset windows, and a consistent reset-advance threshold. Never count repeated cached observations as new confirmations. Preserve the held sample’s original timestamp, disclose the hold, and let expiry override it.

12. **Major — DESIGN §§3, 5–6: state expiration must run even when source files do not change.**

    Unchanged metadata should skip parsing, not freshness and reset evaluation. A poll just before 10:00 followed by a 300-second sleep with 60-second tolerance can leave an expired window displayed for almost six minutes.

    **Change:** derive display state from retained observations on every relevant trigger. Use one scheduler for the earliest poll, freshness boundary, maximum-age boundary, or reset. Give reset deadlines appropriate tolerance; do not introduce a ticking animation.

13. **Major — DESIGN §3: the Swift concurrency contract needs to be explicit.**

    An actor is reentrant across `await`. Two triggers can start duplicate work unless the shared task is stored before suspension. Results from an old config can arrive after reload and overwrite replacement state. A cancelled sleep handled with `try?` inside an unconditional loop can become a busy loop.

    **Change:** specify stored per-subscription tasks, config-generation checks, cancellation ownership, and cancellation-exiting sleep loops. Keep file parsing and CoreGraphics work off MainActor; `async` alone does not establish that boundary. MainActor should publish results and operate AppKit objects.

14. **Major — DESIGN §§3–4, 6: “valid reading” needs enforceable invariants.**

    Freshest-wins is sensible only after validation. A future `observedAt` currently produces negative age, wins selection, and qualifies as fresh. A mismatched observation/reset pair can be hidden by elapsed clamping. An unlimited Copilot quota also needs an explicit interpretation.

    **Change:** reject implausible future timestamps, invalid fractions, incompatible buckets, and inconsistent window associations. Never substitute `fetchedAt` or file mtime for observation time. Define missing-reset and unlimited states, deterministic tie-breaking, and prevent older observations from replacing newer accepted ones within the same window.

15. **Minor — DESIGN §§7, 11: geometry is plausible, but small-size acceptance needs stronger coverage.**

    At four segments, 1% remaining occupies only about **0.088 pt** of arc length—visually indistinguishable from empty at 1×. Uniform under/on/over snapshots will not expose that or demonstrate mixed segment states.

    **Change:** add independent remaining values of 0%, 1%, 50%, 99%, and 100%, plus mixed unknown/stale/pace states. Explicitly define anchor endpoints for each segment count and normalized position order. Draw the 8 pt outer radius using a **6.75 pt stroke-centre radius**. Accept tiny-fill ambiguity rather than inventing a minimum visible allowance.

16. **Minor — DESIGN §3: quantization must govern both the cache key and drawing.**

    If the key uses quantized values but rendering uses raw values, identical keys can correspond to different images. If “shade position” means an unclamped ratio, extreme early bursts can repeatedly invalidate the cache despite already-saturated red shading.

    **Change:** construct a bounded, quantized render model, then derive both the key and pixels from it. Include the applicable scale and appearance, record the key before assigning the image, and invalidate observers when status items are replaced.

17. **Minor — DESIGN §§3, 9: config and source-recovery behavior have gaps.**

    Validation omits finite numeric values, freshness ordering, and some documented geometry limits. First launch has no “last good config.” Saving the monochrome toggle could overwrite external edits. Authentication failure remains latched until “config changes,” although signing in does not change RingBar config.

    **Change:** specify complete range checks, an in-memory default for invalid first-launch config, and atomic conflict-aware saves. Define whether Reload Config clears source failures even when contents are unchanged; keep minimum intervals and backoff effective during recovery.

18. **Minor — DESIGN §8: the proposed row width cannot reliably hold its contents.**

    Reset time, countdown, source, and age on one line will exceed approximately 300 pt. The projection line can also overflow. A stale row’s unqualified “8% of week elapsed” can be mistaken for current elapsed time.

    **Change:** separate source/age from reset/projection, permit measured wrapping or increase row height, and label stale elapsed values “at reading.” Check actual-size dropdown renders and accessibility traversal, including footer actions.

19. **Minor — DESIGN §11: completion criteria omit required work and useful performance checks.**

    The design does not carry forward the addendum’s saved mid-implementation and final Sol reviews, findings dispositions, README, DONE.md, or explicit macOS 15 deployment target. Ten-minute RSS/CPU sampling also leaves cold discovery, growing logs, reloads, and cancellation largely untested.

    **Change:** add a concise completion checklist with those deliverables and focused lifecycle/resource checks. Use a repository-local test config for overnight launches. Treat AppKit memory estimates as hypotheses until measured. Defer optional credential-bearing sources so tonight’s effort goes into correctness and evidence.

I found **no mathematical discontinuity** in the proposed piecewise sRGB colour and alpha interpolation. I also found no conceptual defect in equal `300°/N` segmentation, the two-subscription left/right ordering, `.clear` dividers, combined/separate ring layouts, or the template-image approach to monochrome. The tolerant sleep, absence of animation/webviews, observation-time pace calculation, and honest unknown stubs are sound choices. Actual 18 pt light/dark/monochrome legibility still requires the planned renders.

**Top five changes before coding**

- Defer credential-based sources; enforce personal-root and source-identity boundaries.
- Separate raw pace, grace, labels, and projection semantics; correct the remaining-bar tick.
- Define concrete window intervals, precise expiry, and validated observation timestamps.
- Specify bounded cross-boundary readers, stabilizer agreement, and cancellation-safe refresh coordination.
- Add mixed-state actual-size snapshots and an explicit review, measurement, and delivery checklist.
## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Codex app-server may refresh credentials (blocker) | **Changed.** Every credential-bearing source is deferred: Codex app-server, Claude `oauth`, `copilot-api`, `agy`, Grok billing. DESIGN §4.2 records each design for a supervised session. Tonight's sources open no credential at all |
| 2 | PathGuard should be an allowlist (blocker) | **Changed.** `configDir` must resolve to exactly `~/.claude` and `codexHome` to exactly `~/.codex`. Forbidden components are checked before **and** after symlink resolution, discovered leaf files must stay inside their source tree, and config writes refuse symlinks (§4.0) |
| 3 | T3 instance name does not prove a personal account | **Changed.** The source reads `~/.t3/userdata/settings.json`: `providerInstances.<instance>` must have driver `claudeAgent` and a `config.homePath` that is empty or resolves to `~/.claude`, otherwise the source is disabled with a reason. On this Mac `claudeAgent` has `displayName "JK"` and an empty `homePath`, while `claudeAgent_client` has `~/.claude-client`. Lines are substring-prefiltered only; the full envelope (`provider`, `kind`, `providerSessionId` prefix, `event.payload.type`) is validated after decoding |
| 4 | Grace subtraction corrupts labels and threshold meanings | **Changed.** `ratio = used / max(elapsed, grace)`. Once 3 % of the window has passed this is the raw burn rate, so `redAt = 4/3` again means "runs out with 25 % left". Grace is now a denominator floor, which keeps the brief's absolute-grace property: ≤ 3 % of allowance never shades. Sol's examples now read correctly: 10 %/10 % gives 1.0 (On pace); 68 %/50 % gives 1.36 (Far over) |
| 5 | Projection and status disagree; boundary states | **Changed.** One policy: a projection appears only for Over and Far over, uses the raw rate, needs elapsed ≥ grace (else "too early to project"), says "used up as of the reading" at ≥ 100 %, labels stale projections "at the reading's rate", and labels past run-outs as such (§5.2) |
| 6 | Calendar windows need start/end instants; DST | **Changed.** Every reading resolves to `UsageWindow(start, end)`. Fixed windows use exact seconds, Copilot uses the real calendar month in UTC (28-day February), and recurring local fallbacks use a calendar-week policy (167/169 h on DST weeks) with explicit resolution of nonexistent and repeated times (§5.1) |
| 7 | Minute rounding must not change validity | **Changed.** Expiry uses the exact instant; only display strings round; window equivalence uses a 300 s tolerance |
| 8 | Remaining bar's pace tick is reversed | **Changed.** The tick sits at `1 − elapsed`, with unit tests at 20 % and 80 % elapsed |
| 9 | Rollout and T3 search misses readings across boundaries | **Changed.** Date folders are walked across month and year boundaries (newest 8 day folders), with explicit file, byte and age budgets. The last valid observation is retained, and "search budget reached" is reported separately from "no usage" |
| 10 | Bounded reads need a parsing and memory contract | **Changed.** Leading partial lines are discarded; candidates are capped at 64 KB (rollouts) and 16 KB (T3); the full envelope is validated; files are cached by inode, size and mtime, with truncation and replacement detected; growing files are read from a retained offset (§4.1) |
| 11 | Stabilizer under-specified | **Changed.** Full rules in §6: usage agreement (±3 pts), same window (ends within 300 s), new window = reset advanced by ≥ half the duration, 3 distinct observations, repeats never counted, hold disclosed in the menu, expiry overrides |
| 12 | State expiry must run without file changes | **Changed.** One scheduler sleeps until the earliest of the next poll and the next freshness/max-age/window-end transition (5 s tolerance for transitions). Each wake recomputes state from retained readings |
| 13 | Swift concurrency contract | **Changed.** In-flight tasks are stored before the first `await`; config-generation checks discard late results; the sleep loop exits on cancellation; fetches run in `Task.detached(.utility)`; the MainActor only publishes and drives AppKit (§3) |
| 14 | "Valid reading" invariants | **Changed.** Future timestamps (> now + 120 s), non-finite or out-of-range fractions and implausible windows are rejected; `fetchedAt`/mtime are never substituted for `observedAt`; newest wins with deterministic tie-break by source order; there is a no-regression rule; missing-reset and unlimited states are defined (§3, §6) |
| 15 | Geometry acceptance at small sizes | **Changed.** Snapshots add independent 0/1/50/99/100 % fills, mixed states and both anchors; anchor endpoints are defined per N; the stroke-centre radius is 6.75. Tiny-fill ambiguity is accepted (no invented minimum) |
| 16 | Quantisation must govern key and drawing | **Changed.** A bounded, quantised `RingRenderModel` feeds both the cache key and the renderer; the shade position is clamped before quantisation |
| 17 | Config and recovery gaps | **Changed.** Range checks are finite and complete (freshness ordering, geometry); first-launch invalid config uses an in-memory default without overwriting; the monochrome toggle is a conflict-aware single-key patch with an atomic, no-symlink write. Source failure latching is moot tonight because there are no network sources |
| 18 | Row width overflow; stale elapsed label | **Changed.** Rows are 320 pt with measured height; reset, projection and source/age are on separate lines; stale rows say "elapsed at reading" |
| 19 | Completion checklist; lifecycle checks; repo-local test config | **Changed.** DESIGN §12 checklist; measurement includes menu-open and reload; overnight launches use `--config` with a repo-local file so nothing is written under `~/Library`. The AppKit memory estimate is labelled a hypothesis |

**Deliberately unchanged**
- **Swift/AppKit and the zero-network default.** Sol endorsed both.
- **`.clear`-blend dividers, the left/right order and the observation-time pace judgement.** Endorsed as sound.
