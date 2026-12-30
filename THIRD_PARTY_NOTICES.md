# Third-party notices

RingBar links one third-party package: **MacReactions** by Gordon Beeming (https://github.com/GordonBeeming/mac-reactions, MIT, pinned to 0.1.0), which plays the celebration effects.

The rest of RingBar is written from scratch, but some of its design is adapted from Gordon Beeming's open-source menu bar apps, which are MIT-licensed from v0.7 onward:

- **ClaudeBar** — https://github.com/GordonBeeming/claude-bar
- **CodexBar** — https://github.com/GordonBeeming/codex-bar

What is adapted:
- **The usage stabilizer** (`Stabilizer` in `Sources/RingBarCore/SubscriptionState.swift`). It holds a sudden usage drop until it repeats across three readings, and accepts a window reset or plan change immediately. Adapted from CodexBar's `UsageSnapshotStabilizer`.
- **Pace as a fraction of the window elapsed,** with the window start derived from the reset time.
- **A composed menu bar image** that is a template image only in the neutral case.
- **Minute-rounded reset strings.**

No source files, assets or logos were copied from those repositories.

```
MIT License

Copyright (c) 2026 Gordon Beeming

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Other references (ideas only, no code): steipete/CodexBar (MIT) and hamed-elfayome/Claude-Usage-Tracker (MIT). Details in [docs/RESEARCH.md](docs/RESEARCH.md).

## Lab logos

`Sources/RingBarCore/BrandMark.swift` contains the path data of seven monochrome marks (OpenAI, Codex, Claude, GitHub Copilot, Grok, Antigravity and Gemini) from [LobeHub Icons](https://github.com/lobehub/lobe-icons), `@lobehub/icons-static-svg` 1.107.0, MIT, Copyright (c) 2023 LobeHub. The marks are trademarks of their owners. RingBar uses them only to show which service a limit belongs to, and is not affiliated with or endorsed by any of them.

## Celebration artwork

`tibo.png` and `copilot.png` in `Sources/RingBarCelebrations/Resources` were generated for RingBar with Codex's image tool on 23 December 2026, then keyed and cut with `scripts/cut-sprites.swift`. The engineer is a generic cartoon and not a likeness of a real person. The pilot is RingBar's own take on GitHub Copilot's helmet and goggles; it is not GitHub's artwork. The orange critter and its button are drawn in code.

## Tour soundtrack

[“Electric Dreams” by Scott Buckley](https://www.scottbuckley.com.au/library/electric-dreams/) is licensed under [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/). The [RingBar tour](docs/tour.mp4) uses excerpts of the recording, edited with fades, adjusted for loudness and synchronised to the picture. The 29 December recut reuses that edit and adds [CC0](https://creativecommons.org/publicdomain/zero/1.0/) effects for the pointer, transitions and celebrations.

When publishing the video, include this credit in its description.

> 'Electric Dreams' by Scott Buckley - released under CC-BY 4.0. www.scottbuckley.com.au

## Optional portable CLI and Windows tray preview

These targets use separate build tools from the macOS menu bar app. No toolchains, third-party packages, runtime binaries or provider artwork are vendored in their source directories.

- [Blood 0.0.26](https://github.com/anomalyco/blood/blob/v0.0.26/LICENSE) supplies the compiler and runtime. The Windows build copies its license, third-party notices and Unicode notice from the supplied distribution.
- The Windows build uses [LLVM-MinGW](https://github.com/mstorsjo/llvm-mingw/blob/master/LICENSE.txt) and its UCRT target. The LLVM license file is copied from that distribution. Check the applicable [MinGW-w64 component terms](https://github.com/mingw-w64/mingw-w64/blob/master/COPYING) and the linked runtime objects before redistributing compiled artifacts.
- The Windows shell uses .NET 10, [WPF](https://github.com/dotnet/wpf/blob/main/LICENSE.TXT) and Windows Forms. Its self-contained build stages the runtime packs' license and notice files. See the [runtime license](https://github.com/dotnet/runtime/blob/main/LICENSE.TXT).
- The CLI uses [SQLite](https://sqlite.org/copyright.html) provided by the platform. The optional [T3 usage CLI](https://github.com/pingdotgg/t3code/blob/main/apps/server/src/cli/usage.ts) runs separately. Neither program is bundled here.
