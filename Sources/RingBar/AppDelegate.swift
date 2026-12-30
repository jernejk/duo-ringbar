import AppKit
import os
import RingBarCelebrations
import RingBarCore
import RingBarUI
import RingBarDashboard

private let log = Logger(subsystem: "me.jkdev.RingBar", category: "app")

@MainActor
final class StatusItem {
    let item: NSStatusItem
    var ringIDs: [String]
    let menu = NSMenu()
    var lastModel: RingRenderModel?
    var displayedModel: RingRenderModel?
    var lastMembers: [[String]] = []
    var lastAccessibilityLabel: String?
    var sweep: Task<Void, Never>?
    deinit { sweep?.cancel() }
    var isDark = false
    var appearanceObservation: NSKeyValueObservation?
    var rowViews: [String: SubscriptionRowView] = [:]
    /// Per ring, the icon's last selection (for `Attention.iconSelection`'s hysteresis and the menu's "not in the menu
    /// bar" marker).
    var selection: [String: Attention.SelectionMemory] = [:]

    func isShown(_ id: String, ring: String) -> Bool { selection[ring]?.shown.contains(id) ?? true }
    var rowItems: [String: NSMenuItem] = [:]
    var header: GlanceHeaderView?

    init(ringIDs: [String]) {
        self.ringIDs = ringIDs
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageOnly
        item.button?.setAccessibilityHelp("Open the menu for allowance percentages, pace and reset times.")
        item.menu = menu
        isDark = item.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum Mode {
        case file(ConfigStore)
        case demo
    }

    let mode: Mode
    let env: RingBarEnvironment
    let formatter = DisplayFormatter()
    var loaded = LoadedConfig(config: RingBarConfig.builtInDefault, issues: [], usingFallback: true, stamp: nil)
    var lastGood: RingBarConfig?
    var coordinator: RefreshCoordinator?
    var output: CoordinatorOutput?
    var minimumGeneration = 0
    var reloadToken = 0
    var reloadTask: Task<Void, Never>?
    let historyRecorder: HistoryRecorder
    let resetNews: ResetNews
    let labNews: LabNews
    var latestSignal: ResetSignal?
    var latestUpdates: [LabUpdate] = []
    /// Public reset announcements, newest first.
    var announcements: [ResetPost] = []
    var heartbeat: Task<Void, Never>?
    var menuCountdown: Task<Void, Never>?
    var items: [StatusItem] = []
    var wakeObserver: NSObjectProtocol?
    var accessibilityObserver: NSObjectProtocol?
    var accessibility = AccessibilityStyle.standard
    var actionMessage: String?
    /// The open menu shows every detail line, by setting or because ⌥ was held.
    var detailedRows = false
    var detector = CelebrationDetector()
    /// Finds out whether an early Codex reset was a manual one.
    var confirming: Task<Void, Never>?
    /// The last reset worth a line in the menu.
    var lastReset: CelebrationEvent?
    var banked: [String: BankedResetController] = [:]
    var bankedSubscriptions: [String: SubscriptionConfig] = [:]
    var bankedSummaries: [String: BankedResetController.Summary] = [:]
    var bankedProblems: [String: String] = [:]
    var bankedStore: BankedResetStore?
    var followUps: [String: Task<Void, Never>] = [:]

    var dashboard: DashboardWindowController?
    private var mainMenu: MainMenu?

    let exerciseMenu: Bool
    private let launched = ProcessInfo.processInfo.systemUptime
    let exerciseCelebration: String?

    init(options: LaunchOptions) {
        env = RingBarEnvironment(home: options.home, probesCLI: !options.demo)
        historyRecorder = HistoryRecorder(home: options.home)
        resetNews = ResetNews(home: options.home)
        labNews = LabNews(home: options.home)
        mode = options.demo ? .demo : .file(ConfigStore(url: options.configURL, home: options.home))
        exerciseMenu = options.exerciseMenu
        exerciseCelebration = options.exerciseCelebration
        super.init()
    }

    var config: RingBarConfig { loaded.config }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
               .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            let path = other.bundleURL?.path ?? other.executableURL?.path ?? "pid \(other.processIdentifier)"
            log.notice("another RingBar is already running (\(path, privacy: .public)); exiting")
            FileHandle.standardError.write(Data("RingBar is already running from \(path); quit that one first.\n".utf8))
            NSApp.terminate(nil)
            return
        }
        loadConfig()
        rebuildBanked()
        accessibility = Self.currentAccessibility()
        buildItems()
        // Opening the menu can ask for a reading before the history has been read, so the coordinator itself waits for it.
        let seeding = Task { await seedDetector() }
        let coordinator = RefreshCoordinator(config: config, env: env, resetsCounted: seeding) { [weak self] output in
            Task { @MainActor in self?.receive(output) }
        }
        self.coordinator = coordinator
        let menu = MainMenu(dashboard: { [weak self] in self?.dashboard?.window?.isKeyWindow == true ? self?.dashboard?.model : nil },
                            settings: { [weak self] in self?.openSettings() }, refresh: { [weak self] in self?.refreshNow() })
        mainMenu = menu
        NSApp.mainMenu = menu.menu
        LabEffect.register()
        Celebrator.icon = { [weak self] in
            guard let window = self?.items.first?.item.button?.window, let screen = window.screen else { return nil }
            return (window.frame, screen.frame)
        }
        Task { await coordinator.start() }
        startHeartbeat()
        if case .file = mode {
            RateStore.shared.onUpdate = { [weak self] in
                guard let self else { return }
                for item in self.items { self.render(item) }
            }
            Task { await RateStore.shared.sync() }
            Task { await checkResetNews() }
            Task { await checkLabNews() }
        }
        if let effect = exerciseCelebration {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Celebrator.exercise(effect, settings: self.config.celebrations)
                    print("exercise-celebration: played \(effect)")
                    fflush(stdout)
                }
            }
        }
        if exerciseMenu {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                MainActor.assumeIsolated { self?.exerciseMenus() }
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let coordinator = self?.coordinator else { return }
                Task { await coordinator.systemDidWake() }
            }
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAccessibility() }
        }
    }

    static func currentAccessibility() -> AccessibilityStyle {
        AccessibilityStyle(
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            differentiateWithoutColor: NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor)
    }

    func applyAccessibility() {
        let next = Self.currentAccessibility()
        accessibility = next
        for si in items {
            render(si)
            for view in si.rowViews.values { view.needsDisplay = true }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openDashboard()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        heartbeat?.cancel()
        menuCountdown?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
        if let coordinator { Task { await coordinator.stop() } }
        Task { await historyRecorder.cancel() }
    }

    /// History is recorded only from a config that came from the user's file (valid now, or the last good one). The
    /// built-in defaults a broken config falls back to would otherwise start writing the default history file.
    var recordsHistory: Bool {
        guard case .file = mode, config.history.enabled else { return false }
        return !loaded.usingFallback || lastGood != nil
    }

    static var mayUseBankedResets: Bool { BankedResetBuildGate.allowed(bundleIdentifier: Bundle.main.bundleIdentifier) }

    /// Samples history every five minutes on a monotonic clock, independent of the poll interval (which can be up to an
    /// hour, is doubled in Low Power Mode, and follows the wall clock). States are re-derived at the heartbeat's time, so
    /// a reading that has gone stale is stored as stale; the recorder keeps one sample per five-minute slot.
    func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300), tolerance: .seconds(20)) } catch { return }
                guard let self else { return }
                if case .file = self.mode { Task { await RateStore.shared.sync() } }
                Task { await self.checkResetNews() }
                Task { await self.checkLabNews() }
                guard self.recordsHistory, self.output != nil, let coordinator = self.coordinator else { continue }
                // Capture the config before awaiting the states: a reload during the await must not apply the new
                // history file or scopes to readings taken under the old config.
                let now = self.env.clock()
                let config = self.config
                let token = self.reloadToken
                let states = await coordinator.states(now: now)
                guard !Task.isCancelled, token == self.reloadToken, self.recordsHistory else { continue }
                await self.historyRecorder.record(states: states, config: config, now: now) { [weak self] in
                    self?.tokensImported(token)
                }
                if token == self.reloadToken, self.dashboard?.window?.isVisible == true {
                    self.dashboard?.model.historyChanged()
                }
            }
        }
    }

    /// Looks for reset announcements about the labs in use. The reset itself usually lands within minutes of one, so a new
    /// announcement asks for a reading straight away instead of waiting for the next poll.
    func checkResetNews(urgent: Bool = false) async {
        guard case .file = mode, config.insights.resetNews != false else { return }
        let providers = Set(config.enabledRings.flatMap(\.subscriptions).map(\.provider))
        let fresh = await resetNews.refresh(providers, now: env.clock(), urgent: urgent)
        announcements = await resetNews.posts
        dashboard?.model.news = announcements
        if fresh.contains(where: \.reportsAutomaticReset) { refreshNow() }
    }

    func checkLabNews() async {
        guard case .file = mode, config.insights.resetNews != false else { return }
        let providers = Set(config.enabledRings.flatMap(\.subscriptions).map(\.provider))
        let fresh = await labNews.refresh(providers, now: env.clock(), releases: config.insights.labNews != false)
        let signal = await labNews.signal, updates = await labNews.updates
        guard config.insights.resetNews != false else { return }
        if signal != latestSignal {
            latestSignal = signal
            dashboard?.model.signal = signal
        }
        guard config.insights.labNews != false else { return }
        if updates != latestUpdates {
            latestUpdates = updates
            dashboard?.model.labUpdates = updates
        }
        let now = env.clock()
        let enabled = Set(config.enabledRings.flatMap(\.subscriptions).map(\.provider))
        celebrate(fresh.filter { enabled.contains($0.provider) && $0.visible(at: now) }.map { CelebrationEvent(update: $0, at: now) })
    }

    func loadConfig() {
        switch mode {
        case .demo:
            loaded = LoadedConfig(config: lastGood ?? .demo, issues: [], usingFallback: false, stamp: nil)
            lastGood = loaded.config
        case .file(let store):
            loaded = store.load(createIfMissing: true, lastGood: lastGood)
            if !loaded.usingFallback { lastGood = loaded.config }
            for issue in loaded.issues { log.notice("config \(issue.description, privacy: .public)") }
        }
    }

    func ringGroups(for config: RingBarConfig) -> [[String]] {
        let ids = config.trayRings.map(\.id)
        if ids.isEmpty { return [[]] }
        return config.layout == .combined ? [ids] : ids.map { [$0] }
    }

    func buildItems() {
        let groups = ringGroups(for: config)
        if groups.count == items.count {
            // Same number of icons: keep them, so changing the profile from an open menu doesn't close it.
            for (si, ids) in zip(items, groups) {
                si.ringIDs = ids
                si.selection = [:]
                si.lastModel = nil
                si.displayedModel = nil
                render(si)
            }
            return
        }
        for si in items { NSStatusBar.system.removeStatusItem(si.item) }
        items = groups.map { ids in
            let si = StatusItem(ringIDs: ids)
            si.menu.delegate = self
            si.appearanceObservation = si.item.button?.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self, weak si] button, _ in
                MainActor.assumeIsolated {
                    guard let self, let si else { return }
                    let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    guard dark != si.isDark else { return }
                    si.isDark = dark
                    self.render(si)
                }
            }
            return si
        }
        for si in items { render(si) }
    }

    func states(for ringID: String) -> [SubscriptionState] {
        guard let ring = config.trayRings.first(where: { $0.id == ringID }) else { return [] }
        return ring.orderedSubscriptions.map { sub in
            output?.states.first { $0.id == sub.id }
                ?? StateBuilder.build(sub, snapshot: nil, config: config, now: env.clock())
        }
    }

    /// The subscriptions one ring's icon draws: all of them up to `icon.maxSegments`, else the ones needing the most
    /// attention (or pinned), in position order. Remembers the choice for hysteresis.
    func iconStates(for ringID: String, in si: StatusItem) -> [SubscriptionState] {
        guard let ring = config.trayRings.first(where: { $0.id == ringID }) else { return [] }
        var memory = si.selection[ringID] ?? Attention.SelectionMemory()
        let chosen = memory.select(for: ring, states: output?.states ?? [], config: config, now: env.clock(), rates: RateStore.shared.rates)
        si.selection[ringID] = memory
        return chosen
    }

    func render(_ si: StatusItem) {
        var rings = si.ringIDs.map { iconStates(for: $0, in: si) }
        if rings.isEmpty {
            let empty = SubscriptionConfig(id: "empty", provider: .fixture, label: "No subscriptions", color: "#888888")
            rings = [[StateBuilder.build(empty, snapshot: nil, config: config, now: env.clock())]]
        }
        guard let button = si.item.button else { return }
        // A deadline can change the spoken label without changing a pixel.
        let label = StatusImageFactory.accessibilitySummary(si.ringIDs.flatMap(states(for:)))
        if label != si.lastAccessibilityLabel {
            button.setAccessibilityLabel(label)
            si.lastAccessibilityLabel = label
        }
        let tip = si.ringIDs.isEmpty ? "RingBar · No subscriptions in this profile" : StatusSummary.tooltip(rings.flatMap { $0 })
        if tip != button.toolTip { button.toolTip = tip }
        let model = RingRenderModel(states: rings, appearance: si.isDark ? .dark : .light,
                                    monochrome: config.monochrome, icon: config.icon, accessibility: accessibility)
        let members = rings.map { $0.map(\.id) }
        let reduce = config.celebrations.reducesMotion(system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let animate = !reduce && !ProcessInfo.processInfo.isLowPowerModeEnabled
        guard model != si.lastModel || members != si.lastMembers || !animate && si.sweep != nil else { return }
        si.sweep?.cancel()
        si.sweep = nil
        let frames = animate && members == si.lastMembers ? si.displayedModel.map { model.sweep(from: $0) } ?? [] : []
        si.lastModel = model
        si.lastMembers = members
        guard !frames.isEmpty else {
            si.displayedModel = model
            button.image = StatusImageFactory.image(for: model)
            return
        }
        si.sweep = Task { @MainActor [weak si] in
            var last: RingRenderModel?
            for frame in frames {
                guard !Task.isCancelled, let si else { return }
                if frame != last {
                    si.displayedModel = frame
                    si.item.button?.image = StatusImageFactory.image(for: frame)
                }
                last = frame
                if frame == model { break }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
            si?.sweep = nil
        }
    }

    func tokensImported(_ token: Int) {
        guard token == reloadToken, let dashboard, dashboard.window?.isVisible == true else { return }
        dashboard.model.historyChanged()
    }

    func receive(_ output: CoordinatorOutput) {
        guard output.generation >= minimumGeneration else { return }
        let completedPoll = !output.refreshing && (self.output?.refreshing == true || self.output?.polledAt != output.polledAt)
        self.output = output
        if recordsHistory {
            let config = config
            let now = env.clock()
            let token = reloadToken
            Task(priority: .utility) { [weak self, historyRecorder] in
                await historyRecorder.record(states: output.states, config: config, now: now) { [weak self] in
                    self?.tokensImported(token)
                }
                if let self, completedPoll, token == self.reloadToken, self.dashboard?.window?.isVisible == true {
                    self.dashboard?.model.historyChanged()
                }
            }
        }
        for si in items { render(si) }
        refreshOpenRows()
        if exerciseMenu {
            let read = output.states.filter { $0.used != nil }.map(\.id).sorted().joined(separator: " ")
            print("exercise-menu: \(String(format: "%.1f", ProcessInfo.processInfo.systemUptime - launched)) s after launch: \(read.isEmpty ? "no reading" : read)")
            fflush(stdout)
        }
        if case .file = mode, dashboard?.window?.isVisible == true {
            dashboard?.model.refreshing = output.refreshing
            dashboard?.model.update(states: output.states, config: config, now: env.clock())
        }
        let now = env.clock()
        celebrate(detector.events(for: allQuotas(now: now), now: now))
        if detector.isWaiting { confirmEarlyReset() }
        evaluateAlerts(output.states)
        evaluateBanked(output.states)
    }

    /// The last recorded readings, so a reset that happened while RingBar wasn't running is noticed at the next reading.
    /// Returns the subscriptions whose manual resets have been counted.
    func seedDetector() async -> Set<String> {
        guard recordsHistory else { return [] }
        let settings = config.history
        let history = ReadOnlyHistory(settings: settings, home: env.home)
        let marks = (try? await history.latestMarks(since: env.clock().addingTimeInterval(-35 * 86_400))) ?? [:]
        let credits = (try? await history.creditMarks()) ?? [:]
        let pace = (try? await history.paceArming(for: marks, now: env.clock())) ?? [:]
        // The settings can have been changed to another history in the meantime.
        guard config.history == settings else { return [] }
        detector.seed(marks, credits: credits, pace: pace)
        return Set(credits.keys)
    }

    /// An early reset was either paid for with a manual reset or given to everyone. A fresh count of the manual resets
    /// tells which. When none comes, it's only called early.
    func confirmEarlyReset() {
        guard confirming == nil, let coordinator else { return }
        confirming = Task { [weak self] in
            await coordinator.refreshNow(manual: true)
            try? await Task.sleep(for: .seconds(CelebrationDetector.patience))
            guard let self else { return }
            confirming = nil
            celebrate(detector.settle(now: env.clock()))
        }
    }

    func celebrate(_ events: [CelebrationEvent]) {
        guard !events.isEmpty else { return }
        Task { [weak self] in
            // Whoever pressed the button may have said so by now.
            if events.contains(where: \.early) { await self?.checkResetNews(urgent: true) }
            guard let self else { return }
            let told = events.map { event in
                var event = event
                event.explain(with: self.announcements)
                return event
            }
            if let reset = told.first(where: { $0.kind.isReset && !$0.short }) { lastReset = reset }
            if case .file = mode, config.insights.earlyReset != false {
                for event in told where event.kind == .surpriseReset {
                    Notifier.post(title: "\(event.provider.lab) limits were reset early", body: CelebrationCaption(event, now: env.clock(), formatter: formatter).detail)
                }
            }
            Celebrator.celebrate(told) { [weak self] in
                guard let config = self?.config else { return CelebrationSettings() }
                var choices = config.celebrations
                if config.insights.resetNews == false || config.insights.labNews == false {
                    choices.modelLaunch = "none"
                    choices.feature = "none"
                    choices.usageBoost = "none"
                }
                return choices
            }
        }
    }

    func evaluateAlerts(_ states: [SubscriptionState]) {
        if case .file(let file) = mode, !loaded.usingFallback {
            let key = "quotaAlerts." + file.url.path
            var marks = UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
            let notifications = QuotaAlerts.evaluate(QuotaInsight.expand(states, config: config, now: env.clock()),
                                                     settings: config.insights, marks: &marks)
            if !notifications.isEmpty {
                UserDefaults.standard.set(marks, forKey: key)
                for body in notifications { Notifier.post(title: "RingBar usage alert", body: body) }
            }
        }
    }

    func refreshOpenRows() {
        let now = env.clock()
        for si in items where !si.rowViews.isEmpty {
            si.header?.content = headerContent(now: now)
            for ringID in si.ringIDs {
                for state in states(for: ringID) {
                    guard let view = si.rowViews[state.id] else { continue }
                    let next = presentation(for: state, now: now, inIcon: si.isShown(state.id, ring: ringID))
                    guard next != view.presentation else { continue }
                    view.presentation = next
                    si.rowItems[state.id]?.setAccessibilityLabel(next.accessibilityLabel)
                }
            }
        }
    }

    /// Every limit of every enabled subscription, whatever the profile.
    func allQuotas(now: Date) -> [QuotaInsight] {
        let states = config.enabledRings.flatMap { Attention.ringStates($0, states: output?.states ?? [], config: config, now: now) }
        return QuotaInsight.expand(states, config: config, now: now)
    }

    func headerContent(now: Date) -> GlanceHeaderView.Content {
        let profile = config.insights.tray ?? .starred
        let ids = Set(config.visibleRings(profile).flatMap(\.subscriptions).map(\.id))
        let followed = allQuotas(now: now).filter { q in
            ids.contains(q.account) && (profile == .starred ? config.follows(q) : !q.short && q.state.snapshot?.windowPending != true)
        }
        return .init(profile: profile, summary: PaceSummary(followed.map(PaceOutlook.init), formatter: formatter))
    }

    func presentation(for state: SubscriptionState, now: Date, inIcon: Bool = true) -> RowPresentation {
        if !detailedRows {
            var extra: [RowPresentation.Line] = []
            if let problem = bankedProblems[state.id] { extra.append(.init(text: "Banked resets: \(problem)", tone: .warning)) }
            return RowPresenter.glance(state, config: config, now: now, formatter: formatter, extra: extra, inIcon: inIcon)
        }
        var extra = bankedSummaries[state.id].map {
            BankedResetPresenter.lines($0, formatter: formatter, balance: state.snapshot?.manualResets, now: now)
        } ?? []
        if config.insights.tray ?? .starred == .unified,
           config.visibleRings(.work).isEmpty == false,
           let ring = config.enabledRings.first(where: { $0.subscriptions.contains { $0.id == state.id } }),
           let sub = ring.subscriptions.first(where: { $0.id == state.id }) {
            extra.append(.init(text: config.scope(of: sub, in: ring).rawValue.capitalized, tone: .secondary))
        }
        if let problem = bankedProblems[state.id] { extra.append(.init(text: "Banked resets: \(problem)", tone: .warning)) }
        return RowPresenter.present(state, now: now, formatter: formatter, extra: extra, inIcon: inIcon)
    }

    func rebuildBanked() {
        banked.values.forEach { $0.revoke() }
        followUps.values.forEach { $0.cancel() }
        followUps = [:]
        banked = [:]
        bankedSubscriptions = [:]
        bankedSummaries = [:]
        bankedProblems = [:]
        guard case .file = mode, Self.mayUseBankedResets else { return }
        let subs = config.enabledRings.flatMap(\.orderedSubscriptions)
            .filter { $0.provider == .codex && ($0.bankedResets?.mode ?? .off) != .off }
        guard !subs.isEmpty else { return }
        let stateStore = bankedStore ?? BankedResetStore(url: BankedResetStore.defaultURL(home: env.home))
        bankedStore = stateStore
        var accounts: Set<String> = []
        for sub in subs {
            guard let settings = sub.bankedResets else { continue }
            guard case .success(let codexHome) = PathGuard.validate(sub.codexHome ?? "~/.codex", as: .codex, home: env.home) else {
                bankedProblems[sub.id] = "codexHome is not the personal ~/.codex"
                continue
            }
            guard accounts.insert(codexHome.path).inserted else {
                bankedProblems[sub.id] = "another subscription already handles this Codex account"
                continue
            }
            let home = env.home, configured = settings.codexBinary
            guard CodexAppServerClient.defaultBinary(home: home, configured: configured) != nil else {
                bankedProblems[sub.id] = "no codex binary found"
                continue
            }
            let client = CodexAppServerClient(locate: { CodexAppServerClient.defaultBinary(home: home, configured: configured) },
                                              codexHome: codexHome, personalHome: home)
            let controller = BankedResetController(subscriptionID: sub.id, account: codexHome.path, settings: settings,
                                                   client: client, store: stateStore)
            banked[sub.id] = controller
            bankedSubscriptions[sub.id] = sub
            Task {
                let summary = await controller.summary()
                if banked[sub.id] === controller { bankedSummaries[sub.id] = summary }
            }
        }
    }

    func evaluateBanked(_ states: [SubscriptionState]) {
        for (id, controller) in banked {
            // Nothing is ever spent on a first look at the files.
            guard let state = states.first(where: { $0.id == id }), !state.provisional else { continue }
            let cached = state.snapshot
            Task {
                let (events, followUp) = await controller.evaluate(cached: cached)
                await handleBanked(events, id: id, controller: controller)
                if let followUp, banked[id] === controller { scheduleFollowUp(id, after: followUp) }
            }
        }
    }

    func scheduleFollowUp(_ id: String, after delay: TimeInterval) {
        followUps[id]?.cancel()
        followUps[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, let controller = self.banked[id] else { return }
            let state = self.output?.states.first { $0.id == id }
            let (events, followUp) = await controller.evaluate(cached: state?.provisional == true ? nil : state?.snapshot)
            await self.handleBanked(events, id: id, controller: controller)
            if let followUp, self.banked[id] === controller { self.scheduleFollowUp(id, after: followUp) }
        }
    }

    func handleBanked(_ events: [BankedResetController.Event], id: String, controller: BankedResetController,
                      manual: Bool = false) async {
        let label = config.rings.flatMap(\.subscriptions).first { $0.id == id }?.label ?? "Codex"
        var left: Int?
        for event in events {
            if case .checked(let live, let after) = event { left = after ? live.availableResets : max(0, live.availableResets - 1) }
        }
        for event in events {
            switch event {
            case .checked(let live, let afterReset):
                if banked[id] === controller, let sub = bankedSubscriptions[id], let coordinator {
                    await coordinator.injectAccount(live, afterReset: afterReset, expecting: sub)
                }
            case .shouldUse(let remaining, let available):
                guard banked[id] === controller else { continue }
                Notifier.post(title: "\(label) is almost out",
                              body: "\(DisplayFormatter.percent(remaining)) left this week, \(available) banked reset\(available == 1 ? "" : "s") available. Use one from RingBar's menu.")
            case .used(let outcome, let manual):
                switch outcome {
                case .reset, .alreadyRedeemed:
                    let now = env.clock(), state = output?.states.first { $0.id == id }
                    detector.suppressReset(for: id, until: now.addingTimeInterval(900))
                    celebrate([CelebrationEvent(kind: .bankedReset, quotaID: id, subscriptionID: id, provider: .codex, at: now,
                                                window: .fixed(end: now.addingTimeInterval(7 * 86_400), length: 7 * 86_400),
                                                usedBefore: state?.used ?? 0, creditsLeft: left)])
                    Notifier.post(title: "Used a banked \(label) reset",
                                  body: manual ? "Your limits were reset." : "It was nearly out, so RingBar used one banked reset. Your limits were reset.")
                case .nothingToReset:
                    Notifier.post(title: "Banked reset not used", body: "Codex said there was nothing to reset.")
                case .noCredit:
                    Notifier.post(title: "No banked reset left", body: "Codex had no banked reset credit to use.")
                }
            case .failed(let message):
                log.notice("banked resets: \(message, privacy: .public)")
                if manual { Notifier.post(title: "Banked reset not used", body: message) }
            }
        }
        guard banked[id] === controller else { return }
        let summary = await controller.summary()
        guard banked[id] === controller else { return }
        bankedSummaries[id] = summary
        refreshOpenRows()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let si = items.first(where: { $0.menu === menu }) else { return }
        detailedRows = (config.insights.detailedMenu ?? false) != NSEvent.modifierFlags.contains(.option)
        fill(si)
    }

    /// Builds one status item's menu. Also called while the menu is open, when its profile changes.
    func fill(_ si: StatusItem) {
        let menu = si.menu
        menu.removeAllItems()
        si.rowViews = [:]
        si.rowItems = [:]
        si.header = nil
        menu.autoenablesItems = false

        for issue in loaded.issues {
            menu.addItem(notice((issue.isError ? "Config error: " : "Config: ") + issue.message,
                                tone: issue.isError ? .critical : .secondary))
        }
        if !loaded.issues.isEmpty { menu.addItem(.separator()) }

        let now = env.clock()
        let header = GlanceHeaderView(content: headerContent(now: now))
        header.onSelect = { [weak self, weak si] profile in
            guard let self, let si else { return }
            self.show(profile, in: si)
        }
        let headerItem = NSMenuItem()
        headerItem.view = header
        si.header = header
        menu.addItem(headerItem)
        var plated: [any MenuPlated] = [header]
        func note(_ text: String) {
            let item = notice(text, tone: .secondary)
            if let view = item.view as? any MenuPlated { plated.append(view) }
            menu.addItem(item)
        }
        if let reset = lastReset, now.timeIntervalSince(reset.at) < 12 * 3_600, now >= reset.at {
            let words = CelebrationCaption(reset, now: now, formatter: formatter)
            note("\(words.title), \(formatter.near(reset.at, now: now)) · \(words.detail)")
        }
        if si.ringIDs.isEmpty { note("No subscriptions in this profile. Assign one in Settings.") }
        for ringID in si.ringIDs {
            guard let ring = config.trayRings.first(where: { $0.id == ringID }) else { continue }
            if si.ringIDs.count > 1 {
                MenuPlate.join(plated)
                plated = []
                menu.addItem(.sectionHeader(title: ring.displayLabel))
            }
            for state in Attention.menuOrder(states(for: ringID), now: now) {
                let inIcon = si.isShown(state.id, ring: ringID)
                let view = SubscriptionRowView(presentation: presentation(for: state, now: now, inIcon: inIcon))
                view.toolTip = "The bar is what's left. The tick is where an even pace would be. Click for the details."
                    + (inIcon ? "" : " The logo is fainter because the menu bar icon has no room for this one.")
                let id = state.id
                view.onOpen = { [weak self] in DispatchQueue.main.async { self?.presentDashboard(at: id) } }
                let item = NSMenuItem()
                item.view = view
                item.setAccessibilityLabel(view.presentation.accessibilityLabel)
                item.setAccessibilityHelp("The bar is allowance left. The tick marks where the allowance would be at an even pace.")
                si.rowViews[state.id] = view
                si.rowItems[state.id] = item
                plated.append(view)
                menu.addItem(item)
            }
        }
        MenuPlate.join(plated)
        menu.addItem(.separator())
        if let message = actionMessage { menu.addItem(notice(message, tone: .warning)) }
        for state in si.ringIDs.flatMap(states(for:)) {
            guard case .file = mode, let signIn = state.needsSignIn else { continue }
            let item = action("Sign In to \(signIn.name)…", #selector(signIn(_:)))
            item.representedObject = state.id
            item.toolTip = "Runs “\(signIn.command)” in Terminal."
            menu.addItem(item)
        }
        for state in si.ringIDs.flatMap(states(for:)) where banked[state.id] != nil {
            let id = state.id
            guard availableResets(id, now: now) > 0 else { continue }
            let label = config.rings.flatMap(\.subscriptions).first { $0.id == id }?.label ?? "Codex"
            let use = action("Use a Banked \(label) Reset…", #selector(useBankedReset(_:)))
            use.representedObject = id
            menu.addItem(use)
        }
        menu.addItem(action("Open Dashboard…", #selector(openDashboard), key: "d"))
        menu.addItem(action("Refresh Now", #selector(refreshNow), key: "r"))
        menu.addItem(action("Settings…", #selector(openSettings), key: ","))
        let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        more.submenu = moreMenu()
        menu.addItem(more)
        menu.addItem(.separator())
        menu.addItem(action("Quit RingBar", #selector(quit), key: "q"))
    }

    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let rows = action("Show Every Detail", #selector(toggleDetailedMenu))
        rows.state = config.insights.detailedMenu == true ? .on : .off
        rows.toolTip = "Hold ⌥ while opening the menu to switch just once."
        menu.addItem(rows)
        let preview = NSMenuItem(title: "Preview Celebration", action: nil, keyEquivalent: "")
        let previews = NSMenu()
        var lab: ProviderKind?
        for (i, sample) in CelebrationEvent.samples(now: env.clock()).enumerated() {
            if sample.provider != lab { previews.addItem(.sectionHeader(title: sample.provider.lab)) }
            lab = sample.provider
            let effect = config.celebrations[sample.kind]
            let item = action(sample.title + (effect == CelebrationSettings.lab ? "" : " · \(effect)"), #selector(previewCelebration(_:)))
            item.tag = i
            previews.addItem(item)
        }
        preview.submenu = previews
        menu.addItem(preview)
        let mono = action("Monochrome Icon", #selector(toggleMonochrome))
        mono.state = config.monochrome ? .on : .off
        if case .file = mode, loaded.usingFallback {
            mono.isEnabled = false
            mono.toolTip = "Fix the config errors above first; RingBar is showing a fallback config."
        }
        menu.addItem(mono)
        let open = action("Open Config…", #selector(openConfig))
        if case .demo = mode { open.isEnabled = false }
        menu.addItem(open)
        menu.addItem(action("Reload Config", #selector(reloadConfig)))
        return menu
    }

    /// Shows another profile without closing the menu.
    func show(_ profile: ScopeFilter, in si: StatusItem) {
        var next = config
        next.insights.tray = profile
        if case .demo = mode {
            lastGood = next
            loadConfig()
            buildItems()
        } else if exerciseMenu {
            // A rehearsal leaves the settings file alone.
            loaded.config = next
            buildItems()
        } else {
            actionMessage = save(next)
        }
        fill(si)
    }

    /// Opens the vendor's own sign-in in Terminal. RingBar never sees what is typed there.
    @objc func signIn(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { signIn(to: id) }
    }

    func signIn(to subscription: String) {
        guard let sub = config.enabledRings.flatMap(\.subscriptions).first(where: { $0.id == subscription }),
              let signIn = SignIn.command(for: sub.provider) else { return }
        // Never suggest the bare command instead: a shell's own settings can lead it to another account.
        do {
            guard NSWorkspace.shared.open(try signIn.prepare(for: sub, home: env.home)) else {
                return Notifier.post(title: "Could not open the \(signIn.name) sign-in", body: "Terminal didn't open. Choose Sign In again from RingBar's menu.")
            }
        } catch {
            Notifier.post(title: "Could not open the \(signIn.name) sign-in", body: "\(error). Choose Sign In again from RingBar's menu once that is fixed.")
        }
    }

    @objc func toggleDetailedMenu() {
        var next = config
        next.insights.detailedMenu = config.insights.detailedMenu == true ? nil : true
        if let problem = save(next) { actionMessage = problem }
    }

    func notice(_ text: String, tone: RowPresentation.Tone) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = MenuNoticeView(text: text, tone: tone)
        item.isEnabled = false
        return item
    }

    func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard let coordinator else { return }
        Task { await coordinator.menuWillOpen() }
        // Update the countdown while the menu is open without polling a provider.
        menuCountdown?.cancel()
        menuCountdown = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.refreshOpenRows()
            }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuCountdown?.cancel()
        menuCountdown = nil
        guard let si = items.first(where: { $0.menu === menu }) else { return }
        si.rowViews = [:]
        si.rowItems = [:]
        si.header = nil
        menu.removeAllItems()
        actionMessage = nil
    }

    /// The dashboard reads the real history file read-only (the recorder owns writing), priced from the config, the
    /// built-in table and T3's cached rates. `--demo` shows the deterministic fixture instead and reads nothing.
    func dashboardSources() -> (history: any HistoryReading, price: (TokenBucket) -> Double?) {
        switch mode {
        case .demo:
            return (FixtureHistory(end: env.clock()), FixtureHistory.price)
        case .file:
            let pricing = Pricing(overrides: config.pricing, cacheHome: env.home)
            return (ReadOnlyHistory(settings: config.history, home: env.home), { pricing.cost(of: $0) })
        }
    }

    @objc func openDashboard() { presentDashboard(at: nil) }

    /// Opens the dashboard, on one limit's detail when a menu row was clicked.
    func presentDashboard(at quota: String?) {
        if dashboard?.window?.isVisible != true {
            let model: DashboardModel
            switch mode {
            case .demo:
                // One fixture supplies the history, config and states, so every id in the demo dashboard matches.
                let fixture = FixtureHistory(end: env.clock())
                model = DashboardModel(history: fixture, states: fixture.states, config: FixtureHistory.config,
                                       now: fixture.end, price: FixtureHistory.price)
                model.news = fixture.posts
                model.signal = fixture.signal
                model.labUpdates = fixture.updates
            case .file:
                let sources = dashboardSources()
                model = DashboardModel(history: sources.history, states: output?.states ?? [], config: config,
                                       now: env.clock(), price: sources.price)
                model.news = announcements
                model.signal = latestSignal
                model.labUpdates = latestUpdates
                model.refreshing = output?.refreshing == true
            }
            model.scope = config.insights.dashboard ?? .starred
            model.onSave = { [weak self] edited in self?.save(edited) }
            if case .file = mode {
                model.onRefresh = { [weak self] in self?.refreshNow() }
                model.onSignIn = { [weak self] in self?.signIn(to: $0) }
            }
            model.onPreview = { [weak self] in self?.preview($0, as: $1) }
            model.onReadLogin = { LoginItem.isOn }
            model.onOpenAtLogin = { LoginItem.set($0) }
            model.readLogin()
            dashboard = DashboardWindowController(model: model)
        }
        if let quota { dashboard?.model.reveal(quota) }
        dashboard?.present()
    }

    @objc func openSettings() {
        openDashboard()
        dashboard?.model.page = .settings
    }

    func save(_ edited: RingBarConfig) -> String? {
        if case .demo = mode { return "Demo settings are read-only." }
        guard case .file(let store) = mode, !loaded.usingFallback else { return "Fix the config first." }
        if let issue = ConfigValidator.validate(edited, home: env.home).first(where: \.isError) { return issue.message }
        switch store.saveSettings(edited, expected: loaded.stamp) {
        case .success:
            // Display-only edits must not start a fresh batch of CLI reads or disturb the reset controllers.
            if edited.insights.labNews != config.insights.labNews || edited.insights.resetNews != config.insights.resetNews {
                Task { await checkLabNews() }
            }
            if edited.refreshSeconds == config.refreshSeconds, edited.reports == config.reports,
               edited.insights.scopes == config.insights.scopes, edited.rings == config.rings {
                let previousGroups = ringGroups(for: config)
                loadConfig()
                evaluateAlerts(output?.states ?? [])
                if previousGroups != ringGroups(for: config) { buildItems() }
                else { for item in items { item.selection = [:]; render(item) } }
                if let dashboard, dashboard.window?.isVisible == true {
                    dashboard.model.update(states: output?.states ?? [], config: config, now: env.clock())
                }
            } else {
                applyReload()
            }
            return nil
        case .failure(let error):
            if error == .changedOnDisk || error == .missing { applyReload() }
            return error.description
        }
    }

    @objc func refreshNow() {
        guard let coordinator else { return }
        if case .file = mode { dashboard?.model.refreshing = true }
        Task { await coordinator.refreshNow(manual: true) }
    }

    @objc func toggleMonochrome() {
        switch mode {
        case .demo:
            var c = config
            c.monochrome.toggle()
            lastGood = c
            applyReload()
        case .file(let store):
            switch store.setMonochrome(!config.monochrome, expected: loaded.stamp) {
            case .success:
                applyReload()
            case .failure(let error):
                actionMessage = error.description
                if error == .changedOnDisk || error == .missing { applyReload() }
            }
        }
    }

    @objc func previewCelebration(_ sender: NSMenuItem) {
        let samples = CelebrationEvent.samples(now: env.clock())
        guard samples.indices.contains(sender.tag) else { return }
        preview(samples[sender.tag], as: config.celebrations[samples[sender.tag].kind])
    }

    func preview(_ sample: CelebrationEvent, as effect: String) {
        Celebrator.play(sample, as: effect == "none" ? CelebrationSettings.lab : effect, settings: config.celebrations)
    }

    func availableResets(_ id: String, now: Date) -> Int {
        if let balance = output?.states.first(where: { $0.id == id })?.snapshot?.manualResets {
            return balance.active(at: now)?.count ?? 0
        }
        guard let summary = bankedSummaries[id], (summary.soonestExpiry ?? .distantFuture) > now else { return 0 }
        return summary.available ?? 0
    }

    @objc func useBankedReset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let controller = banked[id] else { return }
        let label = config.rings.flatMap(\.subscriptions).first { $0.id == id }?.label ?? "Codex"
        let available = availableResets(id, now: env.clock())
        guard available > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "Use a banked \(label) reset now?"
        alert.informativeText = "This spends one of your \(available) banked reset\(available == 1 ? "" : "s") and resets your current Codex limits. It can't be undone."
        alert.addButton(withTitle: "Use Reset")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            let events = await controller.useNow()
            await handleBanked(events, id: id, controller: controller, manual: true)
        }
    }

    @objc func openConfig() {
        guard case .file(let store) = mode, !PathGuard.touchesClientAccount(store.url) else { return }
        NSWorkspace.shared.open(store.url)
    }

    @objc func reloadConfig() { applyReload() }

    func applyReload() {
        let previousGroups = ringGroups(for: config)
        loadConfig()
        if !recordsHistory { Task { await historyRecorder.cancel() } }
        if case .file = mode, let dashboard, dashboard.window?.isVisible == true {
            // The open dashboard follows the reloaded config's history file and prices.
            let sources = dashboardSources()
            dashboard.model.rebind(history: sources.history, price: sources.price, config: config)
        }
        rebuildBanked()
        detector.forgetBaselines()
        output = nil
        if ringGroups(for: config) != previousGroups {
            buildItems()
        } else {
            for si in items {
                si.lastModel = nil
                si.displayedModel = nil
                render(si)
            }
        }
        guard let coordinator else { return }
        let config = config
        reloadToken += 1
        Task { await checkLabNews() }
        let token = reloadToken
        minimumGeneration = .max
        let previous = reloadTask
        reloadTask = Task {
            await previous?.value
            let generation = await coordinator.apply(config: config)
            guard token == reloadToken else { return }
            minimumGeneration = generation
            await coordinator.refreshNow()
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}
