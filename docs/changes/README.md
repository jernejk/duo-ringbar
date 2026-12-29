# RingBar through time

| Date | What changed | Watch |
|---|---|---|
| [29 December 2026](2026-12-29/) | Early reset planning, model launches, Luna’s orbit, Burn, cache usage and subscription leverage | [Changes](https://github.com/user-attachments/assets/a5fe90c2-91e4-4ac1-b32b-d0d8d802e3c9) · [Animation gallery](https://github.com/user-attachments/assets/0be9fdfc-853b-4e50-bfbb-373bf832c84d) · [Tour](https://github.com/user-attachments/assets/d5f55512-10dc-438b-89a5-e34635059901) |
| [23 December 2026](2026-12-23/) | The weekly verdict, true reset history, five plans and the first lab scenes | [Before and after](2026-12-23-before-after.mp4) · [Tour](../tour.mp4) |

## Adding a change

Add a folder named `YYYY-MM-DD` and a short `README.md`. Put the latest date first in this index. Describe what changed, where to see it and what was checked. A small fix only needs the written note.

For visible changes, capture sample data in both builds at the same width. Attach media to the pull request and copy the resulting GitHub asset links to the dated page. Keep the old links so an earlier tour stays available after the main README changes. Include an animation reel only when the effects change.

## Recording a release

Run the earlier build with `--pages .lane/evidence/before Overview` before changing the dashboard. Use the current build for the remaining captures. Supply a local soundtrack as the final argument if desired, with permission to use it in public recordings. The recording tools require macOS, Metal and ffmpeg.

```sh
swift run RingBarSnapshots --pages .lane/evidence/after Overview Burn Tokens Cost Resets
mkdir -p .lane/evidence/release
swift run RingBarSnapshots --film changes .lane/evidence/release/changes.mp4
swift run RingBarSnapshots --film gallery .lane/evidence/release/gallery.mp4
swift run -c release RingBarSnapshots --film demo .lane/evidence/release/demo.mp4 docs/tour.mp4
```

`demo` and `tour` both record the 90-second, 60 fps tour. The last command reuses the original tour’s audio. Include its [music credit](../../THIRD_PARTY_NOTICES.md#tour-soundtrack) when publishing. The December recut also has sound effects timed to the clicks and transitions.

For a later layout, check the camera positions in `FilmTour.swift` and `FilmHighlights.swift`. Replace `.mp4` with `.png` and omit the audio argument to inspect a contact sheet before encoding.
