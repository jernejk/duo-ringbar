# RingBar through time

| Date | What changed | Watch |
|---|---|---|
| [29 December 2026](2026-12-29/) | Early reset planning, model launches, Burn, cache usage and subscription leverage | [Changes](https://github.com/user-attachments/assets/aba42a5b-f17c-4129-9df0-b16128b2421f) · [Animation gallery](https://github.com/user-attachments/assets/96a83f9a-7bdf-4833-a78d-203ef1b2f2b5) · [Tour](https://github.com/user-attachments/assets/e0d3216b-3f0d-4e1d-8151-15ece0f89fbb) |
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
