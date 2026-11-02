# Review 06: verification of the review 05 fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 19:46–19:53 AEST, 119,513 tokens. Scoped to issues that could cause a wrong spend, a persistently blocked spend, the wrong account, or a hang or leak.
- **Scope:** `57c7c47..7cf3402` plus `dc170a2`. Sol did not run the app, Codex or the tests.
- **Verdict:** "do not ship with auto mode enabled yet". Five review 05 findings are confirmed fixed and two partly fixed; the three new findings are 2 major and 1 minor. All are addressed below. The suite is at 184 passing tests afterwards: 3 regression tests were added, and each fix was broken on purpose to confirm its test fails.

## Verbatim review

**Verdict: do not ship with auto mode enabled yet.**  
Five Review 05 findings are fixed; revocation and unresolved-redemption handling remain partially fixed.  
The remaining safety issue permits new spending while an earlier redemption is still unresolved; upgrading existing history can also disable automation indefinitely.  
Static review of `7cf3402`, including `dc170a2`. No tests, app, Codex, or network calls run; 181 passing tests remains author-reported.

| Review 05 finding | Status | Evidence (file:line) |
|---|---|---|
| 1. Revocation disconnected from submission | **Partly fixed** | Authorization now runs after initialization, closing the substantial handshake gap. Check and write remain separate: [CodexAppServer.swift:230](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:230). See NEW 3. |
| 2. Hold ages before submission / unresolved redemption | **Partly fixed** | Hold restarts after transport and settlement: [BankedResets.swift:589](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:589), [BankedResets.swift:564](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:564). However, known `redeeming` can be abandoned. See NEW 1. |
| 3. Wall-clock confirmation and settlement timing | **Fixed** | Boot-aware monotonic confirmation at [BankedResets.swift:336](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:336); settlement spacing and attempt age at [BankedResets.swift:521](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:521). |
| 4. Final retry never reconciled / sliding retry lifetime | **Fixed** | Credit status is read before retry exhaustion; age uses the original `sent` reading: [BankedResets.swift:532](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:532). |
| 5. Stale controller identity and follow-ups | **Fixed for the reported paths** | Current-controller checks before rescheduling and per event: [AppDelegate.swift:238](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:238), [AppDelegate.swift:261](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:261). Injection checks subscription equality: [RefreshCoordinator.swift:212](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/RefreshCoordinator.swift:212). |
| 6. Celebration fallback permits overlap | **Fixed** | Replacement stops the retained reaction token; completion releases only its play ID: [Celebrations.swift:19](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/Celebrations.swift:19), [Core/Celebrations.swift:88](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/Celebrations.swift:88). |
| 7. Pruning erases weekly prohibition | **Fixed for the reported case** | Current-window and unfinished attempts survive trimming: [BankedResets.swift:615](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:615). |

`dc170a2` correctly passes the validated Codex home as the child working directory ([CodexAppServer.swift:202](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:202), [ChildProcess.swift:39](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/ChildProcess.swift:39)). This addresses the reported wrapper routing behavior; I did not inspect the external wrapper. I found no additional realistic process or descriptor leak in the inspected paths.

**NEW findings**

1. **Major — Known ongoing redemption becomes terminal without resolving it.**  
   **Likelihood:** low; requires unusually prolonged backend redemption. **Impact:** overlapping unresolved redemption and another irreversible spend.  
   **Location:** [BankedResets.swift:537](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:537).

   After 24 hours, a credit still explicitly reported as `redeeming` is marked finished. The restarted hold then expires independently of that credit. Once another weekly window is eligible, automation can spend again without reconciling the earlier redemption. If that earlier redemption completes later, the claimed cooldown from the latest possible redemption is not established. A reboot also makes its age infinite, immediately taking this abandonment branch.

   **Fix:** retain unresolved-spend protection separately from retry/display completion. Stop resending when appropriate, but continue reconciliation and restart the hold when redemption reaches a verified terminal state. Alternatively, establish a protocol guarantee that makes abandonment safe. Add coverage beyond the timeout and across reboot; the six-hour settlement test does not exercise either case.

2. **Major — The new persisted schema rejects valid previous history indefinitely.**  
   **Likelihood:** certain when upgrading a previous-format history containing an attempt or pending confirmation; absent on a clean history. **Impact:** automatic and manual spending remain disabled until intervention.  
   **Location:** [BankedResets.swift:71](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:71), [BankedResets.swift:85](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:85), [BankedResets.swift:215](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:215).

   `57c7c47` writes `lastSentAt` and `pending.firstAt`. This commit requires `sent` and `pending.first`, while retaining file version 2. Synthesized decoding therefore rejects previously valid records. Waiting through any cooldown cannot repair this.

   **Fix:** add a conservative legacy decoder/migration preserving attempt keys, credit IDs, weekly prohibitions and unresolved status. Reseed confirmation and treat unknown timing conservatively. Add fixtures written in the previous schema; do not silently discard spending history.

3. **Minor — Revocation is still not serialized with the request write.**  
   **Likelihood:** very low with the normal small request and empty pipe. **Impact:** a consume can commit after reload has revoked its controller.  
   **Location:** [CodexAppServer.swift:230](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:230).

   `authorize()` releases the revocation mutex before `session.write(request)`. Reload can revoke between those operations. The original substantial startup/handshake exposure is fixed; this remaining race is much narrower.

   **Fix:** serialize revocation with a bounded, nonblocking request commit under the same authority. If writing must wait, release the authority and reauthorize before retrying. Add a deterministic check-to-write barrier test.

**Must fix before enabling auto mode**

- Preserve protection while a credit remains `redeeming`, including across reboot.
- Migrate previous valid histories conservatively.
- Add the targeted regressions above. NEW 3 is a lower-priority residual race, not the basis for this verdict.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | A credit still `redeeming` is abandoned after 24 h or a reboot (major) | **Fixed.** `redeeming` never closes an attempt. It stays unresolved, so nothing new can be spent, until Codex reports a final state; the hold then restarts from that moment. Reconciliation reads slow from every 2 min to every 30 min after the first hour. The 24 h give-up is gone. Test: a credit stuck in `redeeming` at 30 h, at 55 h and after a reboot blocks a new spend in an eligible window, and the attempt stays open |
| 2 | The new schema rejects history written by `57c7c47` (major) | **Fixed.** Custom decoders read `lastSentAt`, `pending.firstAt` and `lastCheckAt`, turning them into unmeasurable readings that keep every key, credit, window and unfinished status. An unmeasurable reading restarts confirmation, makes reads due, and makes an unfinished attempt too old to resend; it is still reconciled and closed with the hold restarted. Test: a fixture in the earlier format loads, keeps its attempt, and is reconciled without a resend. There was no such file to migrate on this Mac: RingBar never ran with banked resets on, and `~/Library/Application Support/RingBar` doesn't exist |
| 3 | Revocation still not serialized with the request write (minor) | **Fixed.** `SendPermit` replaces the closure. The consume request is written inside `whileAllowed`, which holds the same lock `revoke()` takes, and the request must fit in `PIPE_BUF` (512 bytes) so the non-blocking write is all or nothing. On `EAGAIN` the lock is released while waiting and taken again before the next attempt. Tests: `revoke()` waits for a send in progress and later sends are refused; the real-process test still sees no consume line after a revoke mid-handshake |
