# Review 07: final verification of the review 06 fixes

- **Reviewer:** Sol 6.1 (`gpt-6.1-sol`, reasoning effort `high`) via the Codex CLI on JK's **personal** account (`CODEX_HOME=~/.codex`).
- **Run:** `codex exec -s read-only`, 2 Nov 2026 19:58–20:01 AEST, 88,933 tokens. Narrow scope: the three review 06 fixes and regressions in the same files.
- **Scope:** `7cf3402..34ef7a8`. Sol did not run the app, Codex or the tests.
- **Verdict:** "ship with fixes; keep auto mode disabled pending NEW 1". Two review 06 findings are confirmed fixed and one partly fixed; there is one new medium finding with very low likelihood. It is fixed below. The suite is at 185 passing tests afterwards, and the new guard fails its test when removed. No Sol pass has re-checked this last fix; that is JK's call.

## Verbatim review

**Verdict: ship with fixes; keep auto mode disabled pending NEW 1.**  
Legacy migration and consume-write serialization are fixed at `34ef7a8`.  
Redemption protection survives age and reboot, but can still be discarded without a final credit status.  
Static review only; the 184 passing tests and deliberate-break results remain author-reported. No other in-scope regression found.

| Review 06 finding | Status | Evidence (file:line) |
|---|---|---|
| 1. Abandoning `redeeming` | **Partly fixed** | [`BankedResets.swift:604`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:604) now keeps a currently reported `redeeming` attempt unresolved regardless of age or reboot. [`:585`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:585) spaces successful reconciliation reads by 120 seconds during the first hour, then 1,800 seconds; boot mismatch makes reconciliation immediately due. Missing/unknown subsequent status remains unsafe—see NEW 1. |
| 2. Earlier history fails decoding | **Fixed** | [`BankedResets.swift:86`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:86) preserves attempt identity, window and unfinished status; absent `sent` becomes unmeasurable rather than trusting `lastSentAt`. Legacy `firstAt` and `lastCheckAt` decode at [`:125`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:125) and [`:149`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:149). Unmeasurable timing prevents resend and restarts confirmation. |
| 3. Revocation races request write | **Fixed** | [`CodexAppServer.swift:59`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:59) holds the same mutex as `revoke()` around the actual write. [`ChildProcess.swift:120`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/ChildProcess.swift:120) requires the complete request to fit `PIPE_BUF`; [`:66`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/ChildProcess.swift:66) sets `O_NONBLOCK`. `EAGAIN` releases the permit before polling and rechecks it on retry. |

**NEW findings**

1. **Medium — A previously observed redemption can be forgotten on an incomplete status read.**  
   **Likelihood:** very low and conditional: requires missing/unknown follow-up status, unusually prolonged backend redemption, and a subsequently eligible weekly window. Repository evidence does not establish that normal Codex responses exhibit this sequence.

   **Location:** [`BankedResets.swift:600`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/BankedResets.swift:600).

   Observing `redeeming` does not persist that fact. A later successful read omitting the target credit—or its status—falls through to the age/retry-exhaustion branch at line 609 and finishes the attempt without a verified final state. Such snapshots are accepted by [`CodexAppServer.swift:143`](/Users/jk/Developer/personal/pocs/duo-ringbar/Sources/RingBarCore/CodexAppServer.swift:143). After the restarted cooldown, another automatic spend becomes possible while the earlier redemption might remain unresolved. This does **not** bypass the cooldown immediately.

   **Fix:** persist that `redeeming` was observed and retain unresolved protection through missing/unknown snapshots until a verified terminal state. Add coverage for `redeeming → missing/unknown → redeeming`, including store reload, followed by terminal settlement. The new test continuously supplies `redeeming`, so it misses this path.

**Must fix before enabling auto mode**

- Preserve previously observed `redeeming` protection across missing/unknown reconciliation status (NEW 1).

## Dispositions

| # | Finding | Disposition |
|---|---|---|
| 1 | A redemption once seen can be forgotten on a reply without the credit's status (medium, very low likelihood) | **Fixed.** Each attempt saves `redeemingSeen` the first time Codex reports its credit as `redeeming`. After that, a reply that omits the credit or gives an unknown status keeps the attempt unresolved. Only `redeemed`, or the credit back to `available`, settles it. Older history decodes the field as `false`. Test: `redeeming`, then a store reload and a reply without the credit 2 h later (the attempt stays open), then `redeemed` (settled as `alreadyRedeemed`, with no second send) |
