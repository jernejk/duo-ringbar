# Review 05: banked-reset fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 19:24–19:36 AEST, 146,445 tokens.
- **Scope:** the review 04 fixes, `97222ad..57c7c47`. Sol did not run the app, Codex or the tests. The working-directory fix in `dc170a2` landed while it ran.
- **Verdict:** "do not ship with auto mode enabled yet". Six of review 04's findings are confirmed fixed and four partly fixed; the seven new findings are 3 major and 4 minor. All are addressed below. The suite is at 181 passing tests afterwards: 10 regression tests were added, and each new guard was broken on purpose to confirm its test fails.

## Verbatim review

**Verdict: do not ship with auto mode enabled yet.**  
The account-wide locking, missing-history recovery, reading validation, and subprocess rewrite substantially improve safety.  
Reload revocation still stops short of the actual consume write, and the hold can begin counting before a request is submitted.  
This is a static review of `97222ad..57c7c47`; I read the tests but did not run tests, Codex, the app, or network calls.

| Review 04 finding | Status | Evidence |
|---|---|---|
| **1. Subscription-scoped protection** | **Fixed** | Fixed history location and exclusive `flock` in [BankedResets.swift:129](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:129); account-keyed loading at line 161. Duplicate accounts rejected in [Config.swift:293](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/Config.swift:293), with defensive deduplication in [AppDelegate.swift:203](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:203). |
| **2. Missing history restores spending permission** | **Fixed** | Only `ENOENT` becomes empty history; other read failures block operations: [BankedResets.swift:204](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:204). Missing account/hold creates and saves a full arming hold before proceeding: [BankedResets.swift:476](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:476). |
| **3. Reload does not revoke active automation** | **Partly fixed** | Old controllers are synchronously revoked in [AppDelegate.swift:190](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:190), with checks before reservation and `consume()`. Authorization is not checked when the subprocess finally writes the consume request. See NEW 1 and 5. |
| **4. Retry uses obsolete eligibility** | **Fixed for the identified retry path** | Settlement reads first, recognizes `redeemed`/`redeeming`, checks current automatic eligibility, and preserves the key and credit: [BankedResets.swift:493](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:493), [BankedResets.swift:264](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:264). Automatic evaluation does not resend manual attempts. |
| **5. Unvalidated app-server readings** | **Fixed** | Decoder invokes `ReadingValidator` in [CodexAppServer.swift:121](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:121). Automatic policy independently checks percentage, weekly duration, containment and freshness in [BankedResets.swift:252](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:252). Manual bypass is explicit consent. |
| **6. Cooldown starts at original attempt** | **Partly fixed** | Each reservation/retry replaces the hold; boot identity and monotonic accumulation prevent wall-clock jumps shortening that hold. However, its anchor precedes asynchronous submission, and delayed redemption does not extend it. See NEW 2. |
| **7. Hung exchange defeats watchdog** | **Fixed for the reported hang cases** | Nonblocking I/O, deadline/cancellation checks and direct-child exit detection in [ChildProcess.swift:97](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/ChildProcess.swift:97); group termination and bounded foreground reaping at line 76. The new fixtures cover ignored TERM, inherited stdout and cancellation. |
| **8. Perpetual confirmation polling** | **Fixed** | Pending confirmation clears on blocked decisions, notification and reservation: [BankedResets.swift:323](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:323), [BankedResets.swift:539](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:539). |
| **9. Reload retains celebration baseline** | **Fixed** | [AppDelegate.swift:426](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:426) calls `forgetBaselines()`, which clears detection memory while preserving suppression: [Celebrations.swift:32](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/Celebrations.swift:32). |
| **10. Unbounded celebration overlap** | **Partly fixed** | Refreshes select one event and normal playback uses a gate. Expiry permits another play without stopping the previous play, and an old completion can unlock its replacement. See NEW 6. |

### NEW findings

1. **Major — Revocation is disconnected from the actual consume submission.**  
   [BankedResets.swift:550](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:550), [CodexAppServer.swift:200](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:200), [CodexAppServer.swift:221](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:221).

   After `send()` checks `isRevoked`, `consume()` queues work, spawns the process and awaits initialization. Reload can revoke the controller anywhere in that interval. The exchange still writes `initialized + request`, because its `CancelFlag` tracks task cancellation, not controller revocation. Ordinary evaluation tasks are not cancelled by `rebuildBanked()`.

   This is a substantial window, not merely an instruction-level race. The existing regression revokes during the confirming **read**, before the final controller check; it does not cover revocation during consume initialization.

   **Concrete fix:** carry revocable authorization into the transport and serialize revocation against the final consume-request write. Once that write commits, treat the request as potentially spent. Add a fixture that pauses the consume handshake, revokes the controller, then resumes initialization and verifies no consume line was written.

2. **Major — The hold can age before submission and while redemption remains unresolved.**  
   [BankedResets.swift:527](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:527), [BankedResets.swift:538](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:538), [CodexAppServer.swift:202](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:202).

   The hold starts before awaiting persistence and before dispatching the subprocess work. The transport deadline starts only after spawning. A sleep or scheduling delay before that point can consume hours of the hold before the request is actually sent. There is no renewed eligibility or timing check at submission.

   Separately, settlement leaves the original hold unchanged while a credit is `redeeming`, and when it later becomes `redeemed` ([BankedResets.swift:513](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:513)). Without a verified protocol guarantee bounding redemption time, that cannot establish 24 hours since the latest possible spend.

   **Concrete fix:** persist an unresolved-submission state whose hold does not age into permission for another credit. Establish a conservative anchor after completed transport/reconciliation, and retain that protection across crashes and failed final saves. Test a long pause between reservation and actual request submission, plus delayed `redeeming → redeemed`.

3. **Major — Wall-clock timing still weakens confirmation and can stall settlement for days.**  
   [BankedResets.swift:285](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:285), [BankedResets.swift:331](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:331), [BankedResets.swift:496](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:496).

   Confirmation still compares `Date` values. With an expired hold, a forward clock correction can make two low readings taken seconds apart satisfy the 90-second guard.

   A backward correction has the opposite availability problem: an unfinished attempt whose persisted `lastCheckAt` is now far in the future repeatedly returns at line 502. Automatic settlement—and ordinary evaluation behind it—can remain blocked until wall time catches up.

   **Concrete fix:** use boot-aware monotonic timing for confirmation, check spacing and retry lifetime too. Conservatively reseed confirmation across boots; do not interpret a future wall timestamp as an arbitrarily long throttle. Add forward/backward wall-jump tests with unchanged monotonic time.

4. **Minor — Exhausting retries prevents reconciliation of a successful final send.**  
   [BankedResets.swift:497](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:497).

   The retry-count/time check runs **before** reading credit status. If send three succeeds but its reply is lost, the next evaluation immediately finishes the attempt as “Codex never answered”; it never checks whether the credit is now redeemed. Subsequent normal reads do not reconcile that finished attempt.

   Also, the one-hour limit uses `lastSentAt`, so retries near minute 59 and minute 118 are permitted despite the documented one-hour attempt lifetime.

   **Concrete fix:** separate reconciliation eligibility from resend eligibility. Read status before terminal abandonment, prohibit further sends after the original attempt’s monotonic lifetime, and test a lost third reply followed by a redeemed credit.

5. **Minor — Controller identity checks become stale across awaits, and obsolete tasks can reinstall follow-ups.**  
   [AppDelegate.swift:255](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:255), [AppDelegate.swift:260](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:260), [AppDelegate.swift:235](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:235).

   `handleBanked()` computes `current` once, then suspends during `coordinator.inject()`. Reload can replace the controller during that suspension; later events still use the old Boolean. `inject()` itself has no expected-generation parameter, so queued injection can reach a replacement coordinator configuration.

   Independently, evaluation and follow-up callers schedule their returned follow-up without rechecking controller identity. An obsolete operation can therefore reinstall a timer after reload cancelled the old timers.

   **Concrete fix:** recheck identity after suspension and before scheduling; make coordinator injection conditional on the expected generation. Preserve the deliberate exception for announcing an already completed reset.

6. **Minor — The celebration fallback does not enforce one active play.**  
   [Celebrations.swift:73](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/Celebrations.swift:73), [Celebrations.swift:17](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/Celebrations.swift:17).

   After 30 seconds, `begin()` admits another play without stopping the old reaction. A delayed completion from the old play then calls unqualified `gate.end()`, releasing the gate while its replacement is active.

   This can occur after sleep or a stalled main thread: the checked-out MacReactions driver clamps animation advancement ([ScreenReactionOverlay.swift:124](/Users/jk/Developer/personal/pocs/duo-ringbar/.build/checkouts/mac-reactions/Sources/MacReactions/Core/ScreenReactionOverlay.swift:124)), so elapsed wall time does not prove playback finished. A forward wall-clock jump also expires this gate immediately.

   **Concrete fix:** retain the reaction token, associate completion with a play generation, and keep admission closed until the previous run has actually ended or been cleaned up. Use a monotonic watchdog. Test a late completion after a replacement starts.

7. **Minor — Pruning attempts can erase the current weekly-window prohibition.**  
   [BankedResets.swift:312](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:312), [BankedResets.swift:581](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:581).

   The weekly guard depends entirely on the last ten attempt records. Enough manual attempts can evict an earlier automatic attempt from the same still-current window. Those attempts need not consume credits: terminal `nothingToReset` responses also create records. After the latest hold expires, automatic spending is again allowed in that window.

   **Concrete fix:** retain weekly prohibition records independently of the bounded display history, expiring them when their windows end. Test pruning with terminal manual attempts following an automatic attempt.

The following inspected areas otherwise look sound:

- **Store and actor exclusion:** acquisition precedes fresh loading; the lock remains held across client awaits and final persistence. I found no normal return path leaking it. Failed saves block sending, and a later successful load clears the problem state rather than permanently wedging it. Cached summaries do not authorize spending.
- **ChildProcess:** pipe cleanup on spawn failure, descriptor inheritance controls, process-group setup, partial writes, read/write EINTR and EAGAIN handling, deadline polling, cancellation and bounded foreground cleanup. `WNOWAIT` preserves the child PID before group signalling; I found no competing reaper in this repository. Ordinary wrappers that exec or wait for children retain these protections; independently detached process groups are outside them.
- **AppKit isolation:** UI operations and the dependency’s completion callback are MainActor-isolated. The remaining wiring problem is logical generation handling across awaits, described above.

### Must fix before enabling auto mode

- Close the transport-level revocation gap.
- Make the hold conservative across delayed submission, unresolved redemption and recovery.
- Replace wall-clock duration guards for confirmation and settlement.
- Preserve weekly protection independently of pruned attempt history.
- Add targeted regressions for these cases. The reported 171 passing tests and guard-mutation checks do not cover these execution schedules.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Revocation disconnected from the actual consume submission (major) | **Fixed.** `BankedResetClient.consume` takes an `authorize` closure. The transport writes `initialized`, asks for authorization, and only then writes the consume request; a refusal throws `revoked` and the attempt is recorded as "not sent". The controller passes its revocation flag, so a reload during process start-up or the handshake stops the request. Once written, the request counts as possibly spent. Tests: a real fake-`codex` process with a slow `initialize` is revoked mid-handshake and its log never shows the consume method; a controller revoked from inside the consume call sends nothing |
| 2 | The hold can age before submission and while redemption is unresolved (major) | **Fixed.** The hold restarts at reservation, again when the exchange ends (success or transport error), and whenever an unconfirmed attempt is settled (`redeemed`, "not sent again", "unconfirmed"). While an attempt is unfinished nothing new is spent, and a crash leaves the unfinished attempt on disk to be reconciled. Tests: a 10 h pause inside the consume call still gives a full 24 h after the call ends; a credit stuck in `redeeming` for 6 h holds for 24 h from when it settles |
| 3 | Wall-clock timing weakens confirmation and can stall settlement (major) | **Fixed.** Pending confirmations, the last check, and each attempt's first send are stored as `SpendClock.Reading`s. Confirmation spacing, read spacing, the retry throttle and attempt lifetime use monotonic time within one boot. An unmeasurable interval (another boot) restarts confirmation and counts as due for reads. Tests: a 1 h forward wall jump between readings 5 s apart doesn't confirm; a 6 h backward jump doesn't stall the retry |
| 4 | Exhausting retries prevents reconciliation of a successful final send (minor) | **Fixed.** Settlement reads first and closes only after checking the credit's status. The attempt lifetime runs from the first send, not the latest one. Tests: a lost third reply followed by a `redeemed` credit settles as `alreadyRedeemed`; no third send at minute 118 |
| 5 | Controller identity checks go stale across awaits; obsolete tasks reinstall follow-ups (minor) | **Fixed.** `handleBanked` rechecks `banked[id] === controller` at each event and after each await. `inject` takes the `SubscriptionConfig` the controller was built from and drops the reading unless the coordinator's current subscription is identical. Follow-ups are scheduled only if the controller is still current. Test: a coordinator rejects an injection meant for a changed subscription and accepts the matching one. The app-side rechecks are covered by inspection, because the app target has no test target |
| 6 | The celebration fallback doesn't enforce one active play (minor) | **Fixed.** `CelebrationGate` hands out play ids. A completion releases only its own play, and the 30 s fallback (`systemUptime`, monotonic) returns `replace`, so the Celebrator stops the stuck reaction by its token before starting the next. Test: overlap is skipped, a stuck play is replaced, and a late completion of the old play can't release the new one |
| 7 | Pruning attempts can erase the weekly-window prohibition (minor) | **Fixed.** Trimming to 10 attempts always keeps unfinished attempts and attempts whose window hasn't ended. Test: ten manual attempts after an automatic one in the same window still block a second automatic attempt there |
