# RingBar for Windows

The WPF tray shell is a local preview. Open **RingBar.Desktop.exe** to choose a source. The app reads nothing from any provider at launch. It keeps the selection in memory until you switch sources or quit. Escape and the close button hide the popup. Click the tray icon to reopen it. Quit removes the icon.

| Choice | Input | What happens |
| --- | --- | --- |
| Local snapshot | One approved personal [limits v1 JSON document](../../Portable/limits.md) on a fixed local drive | Reads only that file. This works without any usage tracker or T3 installed. |
| Personal T3 | Optional pinned RingBar reader and an existing personal-only T3 desktop | After explicit confirmation, requests cached limits through the reader. The application never requests a reset, signs in or refreshes a provider. |
| Explore with sample data | Generated readings | Runs offline with a visible demo label. |

**Do not select T3 on a mixed profile.** Its account list may include managed accounts. There is no verified personal-account filter. The reader consumes the public [T3 usage limits format](https://github.com/pingdotgg/t3code/blob/main/apps/server/src/cli/usage.ts) and returns masked aggregate rows. The shell accepts only the restricted v1 profile. No raw T3 files, transcripts, usage databases or synchronization bundles are valid snapshot inputs.

The snapshot clock and each observed time are local. Each row shows the measured balance, its freshness and a forecast when the core permits it. The progress bar shows the measured balance. A deadline does not prove that usage reset. The popup rechecks a successful local source on reopening, on Refresh and once a minute while visible. On failure, previous rows become stale and forecasts disappear. The clock keeps aging those rows once a minute, hiding expired balances. To retry a failed read, click Refresh or reopen the popup. A source change clears the prior report before loading the next one. History is unavailable in this build.

Explicit switches are `--demo`, `--snapshot FILE.json` and `--personal-t3`. The latter is an explicit assertion that the local T3 profile is entirely personal. Normal launch always shows the picker. No background service, settings write, autostart or global installer is needed.

## Local build and checks

Use Blood 0.0.26, LLVM-MinGW x64 UCRT, a .NET 10 SDK and Python 3.11 or newer. Run from the repository root. Use a fresh output directory. The build uses a NuGet cache in `build/dotnet` or the directory supplied with `--cache`. An existing cache is required with `--offline`. Without that switch, restoring the .NET runtime packs may use NuGet.

```powershell
python -I -B Windows/RingBar/build.py --blood $bloodRoot --llvm $llvmBin --out build/ringbar-local --with-cli --offline
python -I -B Windows/RingBar/verify.py build/ringbar-local/RingBar
```

Use `--with-cli` to compile the [portable CLI](../../Portable/AGGREGATES.md) and the popup together. This runs the offline CLI suite, makes a portable archive and pins the resulting executable and DLL in the app at compile time. Both processes use identical copies of ringcore.dll. The shell only requests cached limits via the explicit T3 switch. File mode works without the reader.

The verifier starts only its own test instances. Close an existing instance of this new shell before running the verifier. It checks the picker and back navigation, demo, source isolation, failed and empty reads, stale forecasts, unlimited windows, invalid fields and version rejection. When a reader is present, it converts an invented T3 response via the reader's offline `--t3-file` switch and checks the resulting snapshot in the actual popup. It also launches the T3 entry point with an isolated synthetic home, a generated launcher and a failing launcher. The tests never query a real profile. Optional `--captures DIRECTORY` saves only the chooser and generated demo.

This is an unsigned development build. See the [third-party notices](../../THIRD_PARTY_NOTICES.md).
