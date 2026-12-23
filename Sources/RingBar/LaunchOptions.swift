import Foundation
import RingBarCore
import RingBarUI

struct LaunchOptions {
    var demo = false
    var dump = false
    var exerciseMenu = false
    var bankedCheck = false
    var historyStats = false
    var scanHistoryOnce = false
    var usageSync = UsageSyncArguments()
    var exerciseCelebration: String?
    var configURL: URL
    let home: URL

    /// Exits with status 2 and a usage line when the command line is malformed, before any config or source is touched.
    init(arguments: [String], home: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home
        let parsed: LaunchArguments
        switch LaunchArguments.parse(arguments, environment: environment) {
        case .success(let arguments):
            parsed = arguments
        case .failure(let error):
            FileHandle.standardError.write(Data("RingBar: \(error)\n\(LaunchArguments.usage)\n".utf8))
            exit(2)
        }
        demo = parsed.demo
        dump = parsed.dump
        exerciseMenu = parsed.exerciseMenu
        bankedCheck = parsed.bankedCheck
        historyStats = parsed.historyStats
        scanHistoryOnce = parsed.scanHistoryOnce
        usageSync = parsed.usageSync
        exerciseCelebration = parsed.exerciseCelebration
        if let path = parsed.configPath {
            configURL = PathGuard.userFileURL(path, home: home)
        } else {
            configURL = Bundle.main.bundleIdentifier == "me.jkdev.RingBar.dev"
                ? home.appendingPathComponent("Library/Application Support/RingBar-dev/config.json")
                : ConfigStore.defaultURL(home: home)
        }
    }
}

enum BankedCheck {
    static func complain(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    /// Returns the process exit status: 0 only when every enabled Codex subscription was read.
    @MainActor
    static func run(_ options: LaunchOptions) async -> Int32 {
        let loaded = ConfigStore(url: options.configURL, home: options.home).load(createIfMissing: false, lastGood: nil)
        for issue in loaded.issues { complain("config \(issue)") }
        let subs: [SubscriptionConfig]
        switch loaded.liveCheckSubscriptions {
        case .success(let found):
            subs = found
        case .failure(let refusal):
            complain(refusal.description)
            return 1
        }
        let formatter = DisplayFormatter()
        var failed = false
        for sub in subs {
            guard case .success(let codexHome) = PathGuard.validate(sub.codexHome ?? "~/.codex", as: .codex, home: options.home),
                  let binary = CodexAppServerClient.defaultBinary(home: options.home, configured: sub.bankedResets?.codexBinary) else {
                complain("\(sub.label): no usable codex home or binary")
                failed = true
                continue
            }
            print("\(sub.label): reading through \(binary.path) with CODEX_HOME=\(codexHome.path) (read-only)")
            do {
                let live = try await CodexAppServerClient(binary: binary, codexHome: codexHome, personalHome: options.home).read()
                if let w = live.weekly {
                    let reset = w.window.map { formatter.dayDateTime($0.end) } ?? "unknown"
                    print("  weekly: \(DisplayFormatter.percent(w.usedFraction)) used · resets \(reset) · plan \(live.plan ?? "?")")
                } else {
                    print("  weekly: \(live.weeklyProblem ?? "no weekly window in the reply")")
                }
                print("  banked resets: \(live.availableResets) available, \(live.credits.count) detailed")
                for credit in live.credits {
                    print("    · \(credit.status) · expires \(credit.expiresAt.map(formatter.dayDateTime) ?? "never")")
                }
            } catch {
                complain("  failed: \(error)")
                failed = true
            }
        }
        return failed ? 1 : 0
    }
}

enum Dump {
    static func format(_ d: Duration) -> String {
        let ms = Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
        return ms < 1 ? "\(Int((ms * 1_000).rounded())) µs" : String(format: "%.1f ms", ms)
    }

    @MainActor
    static func run(_ options: LaunchOptions) async {
        let loaded: LoadedConfig = options.demo
            ? LoadedConfig(config: .demo, issues: [], usingFallback: false, stamp: nil)
            : ConfigStore(url: options.configURL, home: options.home).load(createIfMissing: false, lastGood: nil)
        let config = loaded.config
        let env = RingBarEnvironment(home: options.home, probesCLI: !options.demo)
        let coordinator = RefreshCoordinator(config: config, env: env) { _ in }
        let clock = ContinuousClock()
        let started = clock.now
        await coordinator.refreshNow()
        let took = clock.now - started
        let now = env.clock()
        let states = await coordinator.states(now: now)
        let formatter = DisplayFormatter()

        print("RingBar dump · \(formatter.dayDateTime(now)) · config: \(options.demo ? "demo" : options.configURL.path) · refresh took \(Self.format(took))")
        for issue in loaded.issues { print("  \(issue)") }
        let rings = config.trayRings
        let selections = rings.map { Attention.iconSelection(for: $0, states: states, config: config, now: now, rates: options.demo ? nil : RateStore.shared.rates) }
        for (ring, selection) in zip(rings, selections) {
            let shown = Set(selection.map(\.id))
            print("[\(ring.displayLabel)] · icon shows: \(selection.map(\.id).joined(separator: " · "))")
            for state in Attention.ringStates(ring, states: states, config: config, now: now) {
                let inIcon = shown.contains(state.id)
                let row = RowPresenter.present(state, now: now, formatter: formatter, inIcon: inIcon)
                let score = String(format: "%.2f", Attention.score(state))
                let status = state.pace?.status.rawValue ?? (state.isCopilotOrgPool ? "Org pool" : state.isUnlimited ? "Unlimited" : "Unknown")
                let catchUp = state.pace.map { String(format: "%.2f×", $0.catchUp) } ?? "—"
                print("  \(row.title) — \(row.trailing)")
                print("      attention=\(score) · status=\(status) · catchUp=\(catchUp) · in icon=\(inIcon ? "yes" : "no")")
                for line in row.lines {
                    for part in line.text.split(separator: "\n") { print("      \(part)") }
                }
                if let diagnosis = state.diagnosis {
                    for (i, step) in diagnosis.steps.enumerated().dropFirst(2) { print("      Fix \(i + 1): \(step)") }
                    for detail in diagnosis.details { print("      · \(detail)") }
                }
            }
        }
        let model = RingRenderModel(states: selections, appearance: .dark, monochrome: config.monochrome, icon: config.icon)
        let renderClock = ContinuousClock()
        let renderTook = renderClock.measure {
            for _ in 0..<100 { for scale in [1.0, 2.0, 3.0] { _ = RingRenderer.render(model, scale: scale) } }
        }
        print("icon render (1×+2×+3×): \(Self.format(renderTook / 100)) per icon")
        print("icon segments: " + model.rings.map { ring in
            ring.map { "\($0.style.rawValue) remaining=\($0.remaining)/200 shade=\($0.shade)/50 opacity=\($0.opacity)/20 burnLevel=\($0.burnLevel) burnOpacity=\($0.burnOpacity)/20" }
                .joined(separator: " | ")
        }.joined(separator: "  ‖  "))
    }
}
