import Foundation
import RingBarCore
import RingBarUI

struct LaunchOptions {
    var demo = false
    var dump = false
    var exerciseMenu = false
    var bankedCheck = false
    var exerciseCelebration: String?
    var configURL: URL
    let home = FileManager.default.homeDirectoryForCurrentUser

    /// Exits with status 2 and a usage line when the command line is malformed, before any config or source is touched.
    init(arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) {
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
        exerciseCelebration = parsed.exerciseCelebration
        if let path = parsed.configPath {
            configURL = PathGuard.userFileURL(path, home: home)
        } else {
            configURL = ConfigStore.defaultURL(home: home)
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
        // A config with errors would fall back to the defaults; never talk to an account the file didn't ask for.
        guard loaded.errors.isEmpty else {
            complain("not checking: fix the config errors above first")
            return 1
        }
        let formatter = DisplayFormatter()
        let subs = loaded.config.enabledRings.flatMap(\.orderedSubscriptions).filter { $0.provider == .codex }
        if subs.isEmpty {
            complain("no enabled codex subscriptions")
            return 1
        }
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
                let live = try await CodexAppServerClient(binary: binary, codexHome: codexHome).read()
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
        let env = RingBarEnvironment(home: options.home)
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
        for ring in config.enabledRings {
            print("[\(ring.displayLabel)]")
            for sub in ring.orderedSubscriptions {
                guard let state = states.first(where: { $0.id == sub.id }) else { continue }
                let row = RowPresenter.present(state, now: now, formatter: formatter)
                print("  \(row.title) — \(row.trailing)")
                for line in row.lines { print("      \(line.text)") }
            }
        }
        let model = RingRenderModel(states: config.enabledRings.map { ring in
            ring.orderedSubscriptions.compactMap { sub in states.first { $0.id == sub.id } }
        }, appearance: .dark, monochrome: config.monochrome, icon: config.icon)
        let renderClock = ContinuousClock()
        let renderTook = renderClock.measure {
            for _ in 0..<100 { for scale in [1.0, 2.0, 3.0] { _ = RingRenderer.render(model, scale: scale) } }
        }
        print("icon render (1×+2×+3×): \(Self.format(renderTook / 100)) per icon")
        print("icon segments: " + model.rings.map { ring in
            ring.map { "\($0.style.rawValue) remaining=\($0.remaining)/200 shade=\($0.shade)/50 opacity=\($0.opacity)/20" }
                .joined(separator: " | ")
        }.joined(separator: "  ‖  "))
    }
}
