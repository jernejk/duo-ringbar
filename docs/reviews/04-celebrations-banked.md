# Review 04: celebrations and banked resets

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 18:47–18:53 AEST, 126,052 tokens.
- **Scope:** the celebrations and banked-reset work in commits `e9c939b` and `97222ad`, plus edits that landed while the review ran. Sol did not run the app, Codex or the tests.
- **Verdict:** "do not ship with auto mode enabled". All 10 findings are addressed below. The suite is at 171 passing tests afterwards: 21 regression tests were added for this review, and each new guard was checked by breaking it on purpose and watching its test fail.

## Verbatim review

**Verdict: do not ship with auto mode enabled.**  
The current code does not guarantee “at most one credit per day” across state loss, subscription changes, or delayed retries.  
Celebrations are close, with smaller trigger and resource-control issues.  
This is a static, read-only review of the latest files, including edits that arrived during review; I did not run tests, Codex, or the app.

1. **Blocker — Spending protection is scoped to a subscription label, not the account.**  
   [BankedResets.swift:73](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:73), [AppDelegate.swift:212](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:212)  
   The operation lock and attempt history use `subscriptionID`. Config validation allows multiple differently named Codex subscriptions pointing to the same personal home. Each gets independent cooldown and window protection. If usage incorrectly remains low after one reset, another subscription can spend the next credit that day. Renaming a subscription also abandons its history. Separate processes have separate in-memory locks.  
   **Fix:** make reservations, cooldown, and window history account-wide and independent of subscription IDs/config location. Use an interprocess lock around reading and reserving that state; reject duplicate automation for the same account.

2. **Blocker — Missing state silently restores permission to spend.**  
   [BankedResets.swift:50](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:50)  
   A missing file—or any `lstat` failure—becomes an empty, **trusted** history. Delete or lose the state file after a successful spend, restart, and two low readings can spend another credit immediately. A valid JSON object missing this subscription has the same effect. Preserving corrupt files now fixes corruption recovery, but does not fix loss.  
   **Fix:** distinguish explicit first-time arming from unexpected history loss. Unexpected loss must disable automatic spending until recovery, or impose a conservative full cooldown. Do not recommend deleting history as an immediate recovery mechanism.

3. **Major — Reloading to off/notify does not revoke an active auto operation.**  
   [AppDelegate.swift:190](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:190), [BankedResets.swift:253](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:253)  
   `rebuildBanked()` cancels follow-up tasks and replaces controllers, but ordinary evaluation tasks are untracked. An old controller suspended in `client.read()` retains immutable `.auto` settings and can subsequently submit a consume after the user disabled automation. Cancelling a follow-up already performing a read also does not stop consumption. The new shared store lock prevents overlapping same-ID operations, but does not revoke authorization.  
   **Fix:** maintain current authorization/generation in the shared spending authority. Invalidate it during reload and check it immediately before submitting every consume. Reject obsolete events and summaries as well.

4. **Major — A retry can make its first actual spend using obsolete eligibility.**  
   [BankedResets.swift:235](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:235)  
   Unfinished auto attempts retry before any live read. If the original request never reached Codex, and usage subsequently recovers or someone resets the account elsewhere, the retry can become a new spend despite the account no longer meeting the trigger. Idempotency deduplicates requests already processed; it does not validate current eligibility.  
   **Fix:** obtain a fresh reading before retransmission and recheck the threshold, window, natural-reset distance, credit eligibility, and current authorization. Preserve the original key and credit ID. Reconcile uncertain results conservatively when eligibility has disappeared.

5. **Major — Live app-server readings bypass the existing validity checks.**  
   [CodexAppServer.swift:111](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:111), [BankedResets.swift:131](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:131)  
   The decoder constructs `SourceReading` without `ReadingValidator`. The spending policy only requires a future window end, sufficient distance, and low remaining usage. For example, a repeated malformed percentage of `9999` becomes zero remaining; a reset timestamp years ahead is also accepted. Those readings can authorize spending and enter the UI through `inject()`.  
   **Fix:** validate app-server readings before returning them and enforce spending invariants at the controller boundary. Reject implausible usage and windows that do not contain the observation time; never convert malformed data into eligibility.

6. **Major — Cooldown measures the original attempt time, not the latest possible spend time.**  
   [BankedResets.swift:148](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:148), [BankedResets.swift:333](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:333)  
   An attempt recorded at 00:00 can first succeed on a retry at 00:55. The cooldown still expires at 00:00 the next day, permitting another spend roughly 23 hours later if reporting remains wrong and the reported window changes. Forward wall-clock jumps can shorten it further.  
   **Fix:** persist a conservative cooldown deadline based on the latest submission/possible redemption time, extending it before retries. Use monotonic elapsed time within a process and disable spending on unresolved clock discontinuities across restarts.

7. **Major — The 20-second watchdog does not bound a hung exchange.**  
   [CodexAppServer.swift:220](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:220), [CodexAppServer.swift:239](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:239)  
   The watchdog only sends SIGTERM. If the child ignores it, `availableData` remains blocked and execution never reaches the deferred SIGKILL. A descendant retaining stdout can likewise prevent EOF after the direct child exits. The controller’s operation lock then remains held indefinitely. Cancellation does not unblock the exchange.  
   **Fix:** use deadline-aware, nonblocking pipe reads; independently escalate termination to SIGKILL; handle inherited pipe writers; and make cancellation close/unblock I/O and reap the child. Add fixtures that ignore SIGTERM and retain stdout in a descendant.

8. **Minor — Completed notification/manual flows can leave perpetual confirmation polling.**  
   [BankedResets.swift:117](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:117), [BankedResets.swift:166](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:166)  
   Notify mode leaves `pending` set after notifying. Manual use also preserves an existing pending confirmation. Once its age exceeds 90 seconds, it bypasses the normal read interval and keeps scheduling roughly 95-second app-server checks, including during cooldown. The new cooldown test starts from an auto consume, which clears pending, so misses this.  
   **Fix:** clear pending after notification/manual reservation and whenever cooldown or the window limit blocks action.

9. **Minor — Reload does not reseed celebration detection.**  
   [AppDelegate.swift:406](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/AppDelegate.swift:406)  
   The detector survives reload while coordinator readings are cleared. The first replacement reading can therefore trigger rain or fireworks against the previous baseline, contrary to §14’s explicit reload rule.  
   **Fix:** reset/reseed detector baselines during reload, preserving any necessary banked-reset suppression separately. Add a reload integration regression.

10. **Minor — Celebration playback has no concurrency bound.**  
    [Celebrations.swift:15](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBar/Celebrations.swift:15)  
    MacReactions plays are additive. RingBar discards their tokens and starts every event/preview immediately. Simultaneous subscription transitions or repeated previews can stack particle runs across all displays. Idle teardown is present, but does not bound active resource use.  
    **Fix:** coalesce simultaneous events and cap active plays using the completion callback, with a bounded or empty queue.

The following inspected areas are sound within those limits: personal-home validation and explicit `CODEX_HOME` replacement; removal of inherited `CODEX_ACCOUNT`; binary-resolution order; newline buffering, response-ID filtering, and the 8 MiB buffer cap; pre-call attempt persistence and reuse of the same key/credit ID on automatic retries; stale-hint handling and periodic checks without local readings; MainActor isolation of AppKit calls; celebration latching and stale-reading suppression; exact MacReactions 0.1.0 pinning, Reduce Motion forwarding, and dependency overlay teardown. Upstream protocol compatibility and the reported memory measurements remain unverified.

**Must fix before enabling auto mode**

- Account-wide, interprocess spending protection and safe state-loss recovery.
- Reload revocation, fresh retry eligibility, validated live readings, and conservative cooldown timing.
- A hard process deadline with cancellation and reliable cleanup.
- Regression coverage for these failure paths; the reported passing suite does not establish these guarantees.

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | Spending protection scoped to a subscription label, not the account (blocker) | **Fixed.** History, hold and window limits are keyed by the resolved `CODEX_HOME`. They live at a fixed path, `~/Library/Application Support/RingBar/banked-resets.json`, whatever `--config` says. Every operation holds an in-process flag plus a non-blocking `flock` on `banked-resets.lock` from reading the history until the result is saved. Config validation rejects two Codex subscriptions with banked resets on for the same account, and the app builds one controller per account. Tests: a renamed subscription on the same account can't spend inside the hold; a second store instance holding the lock blocks evaluation and manual use; two subscriptions on one account fail validation |
| 2 | Missing state silently restores permission to spend (blocker) | **Fixed, using Sol's "full cooldown" option.** A missing file, or a file without this account's record, creates a history whose first entry is a full hold. First-time arming and unexpected loss are treated alike: auto mode waits one cooldown before any automatic spend. `lstat` failures other than "no such file" make the history unreadable, and unreadable history is never rewritten and spends nothing. The message no longer offers deletion as a fix; it says removing the file restarts the full hold. Tests: deleting the file after a spend blocks the next spend for 24 h; a file with only another account holds; a fresh install arms a hold before its first spend |
| 3 | Reload to off/notify does not revoke an active auto operation (major) | **Fixed.** `rebuildBanked()` revokes every old controller synchronously (a `Mutex` flag) before replacing it. A revoked controller refuses to start, refuses to reserve, and checks again immediately before each send. The app ignores events and summaries from a replaced controller, except a reset that really happened, which is still announced. Test: revoking while the confirming read is in flight sends nothing, and later evaluation and manual use are refused |
| 4 | A retry can spend on obsolete eligibility (major) | **Fixed.** Settling an unfinished attempt always starts with a fresh live read. A credit already `redeemed` is recorded as `alreadyRedeemed` without resending; `redeeming` waits. Otherwise the attempt is resent with the same key and credit only if it is still eligible: same window, still under the threshold, natural reset far enough away, a credit available, not revoked. If not, it is closed as "not sent again". Tests: recovered usage drops the retry; a redeemed credit settles without a resend; a still-eligible retry reuses the key and credit |
| 5 | Live app-server readings bypass the validity checks (major) | **Fixed.** The decoder runs `ReadingValidator` and turns a rejected weekly reading into "no reading" with the reason attached. The controller boundary enforces spending invariants (`spendProblem`): 0–101 % used, a one-week window containing the current time, observed within 5 min. Tests: `usedPercent: 9999` and a reset years ahead are rejected and never decide to consume; a fake client reporting 150 % never spends |
| 6 | Cooldown measured from the original attempt, not the latest send (major) | **Fixed.** The cooldown is now a persisted hold that every send restarts before the request goes out: first try, retry or manual use. It counts only monotonic time within one boot (`CLOCK_MONOTONIC` + `kern.bootsessionuuid`), so a forward clock jump never shortens it and time powered off doesn't count. The anchor is saved at least every 10 min while a hold runs. Tests: a retry at 55 min pushes the next allowed spend past 24 h after the retry; a 30 h forward wall-clock jump still holds; 20 h powered off doesn't count |
| 7 | The 20 s watchdog doesn't bound a hung exchange (major) | **Fixed.** The client now uses `posix_spawn` with its own process group and `POSIX_SPAWN_CLOEXEC_DEFAULT`, non-blocking pipes read with `poll` in 200 ms slices against a monotonic deadline, and `F_SETNOSIGPIPE`. At the deadline, on task cancellation, or when the direct child exits without answering, it closes the pipes, sends SIGTERM to the group and then SIGKILL, and reaps with a bounded wait and a background fallback. Tests with real child processes: a server that ignores SIGTERM is gone within the deadline plus about 1 s; a descendant holding stdout returns `closed` quickly and is killed; cancelling the task returns `cancelled`. A live read-only `--banked-check` against JK's Codex took 1.45 s and left no app-server process behind |
| 8 | Completed notify/manual flows can leave perpetual confirmation polling (minor) | **Fixed.** `pending` is cleared when notifying, when reserving any spend (manual included), and whenever the hold, the window limit or "already notified" blocks action. Tests: notify mode makes no further reads after notifying; manual use clears a pending confirmation |
| 9 | Reload does not reseed celebration detection (minor) | **Fixed.** `applyReload()` calls `CelebrationDetector.forgetBaselines()`, which keeps banked-reset suppression. Test at the detector level: after a reseed the first reading only seeds, and suppression still holds. The app target has no test target, so the reload call itself is covered by inspection |
| 10 | Celebration playback has no concurrency bound (minor) | **Fixed.** Each refresh plays at most its first event, and `CelebrationGate` drops a new play while one is running. The gate is released by MacReactions' completion, or after 30 s if a completion never arrives. Test: the gate's overlap, release and stuck-completion cases |
