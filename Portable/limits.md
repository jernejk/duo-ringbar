# One limits contract for RingBar

The portable [Blood module](core/limits.blood) owns whether a reading, its balance and its forecast can be shown. Hosts supply a clock and map enum values. Native controls own formatting, layout, accessibility, file selection and tray lifetime. A reader can be an independent process. Adding a reader does not create a new set of feature rules.

## Input

The [JSON Schema](limits-v1.schema.json) restricts the universal `ringbar-aggregates` limits report to unfiltered 1× results. A local producer can emit this format directly. No other application or database is required. Treat the contents as private. Only open personally approved files. No extra fields, free-form labels, identifiers, paths or raw provider responses. The optional positive `account` number is a temporary display ordinal. Never use it to join reports. Keep rows in order, including repeated windows, and replace the whole report on each successful load. No totals across overlapping sources.

For example, a complete document with no recorded windows is

```json
{"format":"ringbar-aggregates","version":1,"kind":"limits","source":"ringbar","generatedAt":1798761600,
 "provider":null,"rate":1,"coverage":"missing","rejected":0,"rows":[]}
```

All times are Unix seconds. `generatedAt` is the snapshot clock. `observedAt` is the source measurement. The caller supplies the current clock on each evaluation. The stored age field is descriptive. Never use the file modification time or the time the file was opened as a new measurement.

## ABI

Use the generated C header with the matching library. Register the calling thread, call `rb_limit_view_v1(state, remaining, projected, observed, deadline, now, failed, &answer)`, immediately read the trap code and leave the same thread. Require return 1 and trap 0. The result uses the existing 32-byte Answer layout. The [Windows binding](../Windows/RingBar/Aggregates.cs) and [CLI](cli/main.cpp) both use this entry point.

| Field | Contract |
| --- | --- |
| State | 0 missing, 1 fresh, 2 stale, 3 window ended, 4 expired |
| Remaining | 0–1 fraction, −1 absent, −2 explicit unlimited for this function only |
| Projection | 0–1 fraction or −1 absent. The function can suppress an existing estimate. It never invents one. |
| Observation and deadline | Unix seconds, −1 absent. A passed boundary hides the old balance. |
| Failed | 1 when displaying a previous snapshot after a read error, otherwise 0 |

Missing observations and future observations cannot establish current usage. An old export ages even without its producer. Preserve upstream holds and suppress stale forecasts. Current limit evaluation shares its age thresholds with the existing Blood snapshot ABI. Keep token totals, subscription charges and API-equivalent cost out of the limits report.

## Provider coverage

The CLI also calls `rb_provider_status_v1` from [the same module](core/providers.blood) for each provider. The inputs are counts of fresh, old, missing and skipped windows and an explicit source indication. A missing reading never establishes a sign-in failure. See [provider coverage](PROVIDERS.md) for the output vocabulary. The Swift app and its release packaging remain independent of this preview.
