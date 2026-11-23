import AppKit
import os
import RingBarCore
import RingBarUI

private let log = Logger(subsystem: "me.jkdev.RingBar", category: "app")

@MainActor
final class StatusItem {
    let item: NSStatusItem
    let ringIDs: [String]
    let menu = NSMenu()
    var lastModel: RingRenderModel?
    var isDark = false
    var appearanceObservation: NSKeyValueObservation?
    var rowViews: [String: SubscriptionRowView] = [:]
    var rowItems: [String: NSMenuItem] = [:]

    init(ringIDs: [String]) {
        self.ringIDs = ringIDs
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageOnly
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
    var items: [StatusItem] = []
    var wakeObserver: NSObjectProtocol?
    var accessibilityObserver: NSObjectProtocol?
    var accessibility = AccessibilityStyle.standard
    var actionMessage: String?
    var detector = CelebrationDetector()
    var banked: [String: BankedResetController] = [:]
    var bankedSubscriptions: [String: SubscriptionConfig] = [:]
    var bankedSummaries: [String: BankedResetController.Summary] = [:]
    var bankedProblems: [String: String] = [:]
    var bankedStore: BankedResetStore?
    var followUps: [String: Task<Void, Never>] = [:]

    let exerciseMenu: Bool
    let exerciseCelebration: String?

    init(options: LaunchOptions) {
        env = RingBarEnvironment(home: options.home)
        mode = options.demo ? .demo : .file(ConfigStore(url: options.configURL, home: options.home))
        exerciseMenu = options.exerciseMenu
        exerciseCelebration = options.exerciseCelebration
        super.init()
    }

    var config: RingBarConfig { loaded.config }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            log.info("another RingBar is already running; exiting")
            NSApp.terminate(nil)
            return
        }
        loadConfig()
        rebuildBanked()
        accessibility = Self.currentAccessibility()
        buildItems()
        let coordinator = RefreshCoordinator(config: config, env: env) { [weak self] output in
            Task { @MainActor in self?.receive(output) }
        }
        self.coordinator = coordinator
        Task { await coordinator.start() }
        if let effect = exerciseCelebration {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Celebrator.play(effect, settings: self.config.celebrations)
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
        guard next != accessibility else { return }
        accessibility = next
        for si in items {
            si.lastModel = nil
            render(si)
            for view in si.rowViews.values { view.needsDisplay = true }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
        if let coordinator { Task { await coordinator.stop() } }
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
        let ids = config.enabledRings.map(\.id)
        return config.layout == .combined ? [ids] : ids.map { [$0] }
    }

    func buildItems() {
        for si in items { NSStatusBar.system.removeStatusItem(si.item) }
        items = ringGroups(for: config).map { ids in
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
        guard let ring = config.rings.first(where: { $0.id == ringID }) else { return [] }
        return ring.orderedSubscriptions.map { sub in
            output?.states.first { $0.id == sub.id }
                ?? StateBuilder.build(sub, snapshot: nil, config: config, now: env.clock())
        }
    }

    func render(_ si: StatusItem) {
        let rings = si.ringIDs.map(states(for:))
        guard let button = si.item.button else { return }
        let summary = rings.flatMap { $0 }
        button.setAccessibilityLabel(StatusSummary.voiceOver(summary))
        button.setAccessibilityHelp("Shows how much of each subscription is left. Percentages, pace and reset time are in the menu.")
        button.toolTip = StatusSummary.tooltip(summary)
        let model = RingRenderModel(states: rings, appearance: si.isDark ? .dark : .light,
                                    monochrome: config.monochrome, icon: config.icon, accessibility: accessibility)
        guard model != si.lastModel else { return }
        si.lastModel = model
        button.image = StatusImageFactory.image(for: model)
    }

    func receive(_ output: CoordinatorOutput) {
        guard output.generation >= minimumGeneration else { return }
        self.output = output
        for si in items { render(si) }
        refreshOpenRows()
        if let event = detector.events(for: output.states, now: env.clock()).first, config.celebrations.enabled {
            Celebrator.play(Celebrator.effect(for: event.kind, in: config.celebrations), settings: config.celebrations)
        }
        evaluateBanked(output.states)
    }

    func refreshOpenRows() {
        let now = env.clock()
        for si in items where !si.rowViews.isEmpty {
            for state in si.ringIDs.flatMap(states(for:)) {
                guard let view = si.rowViews[state.id] else { continue }
                view.presentation = presentation(for: state, now: now)
                si.rowItems[state.id]?.setAccessibilityLabel(view.presentation.accessibilityLabel)
            }
        }
    }

    func presentation(for state: SubscriptionState, now: Date) -> RowPresentation {
        var extra = bankedSummaries[state.id].map { BankedResetPresenter.lines($0, formatter: formatter) } ?? []
        if let problem = bankedProblems[state.id] { extra.append(.init(text: "Banked resets: \(problem)", tone: .warning)) }
        return RowPresenter.present(state, now: now, formatter: formatter, extra: extra)
    }

    func rebuildBanked() {
        banked.values.forEach { $0.revoke() }
        followUps.values.forEach { $0.cancel() }
        followUps = [:]
        banked = [:]
        bankedSubscriptions = [:]
        bankedSummaries = [:]
        bankedProblems = [:]
        guard case .file = mode else { return }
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
            guard let binary = CodexAppServerClient.defaultBinary(home: env.home, configured: settings.codexBinary) else {
                bankedProblems[sub.id] = "no codex binary found"
                continue
            }
            let controller = BankedResetController(subscriptionID: sub.id, account: codexHome.path, settings: settings,
                                                   client: CodexAppServerClient(binary: binary, codexHome: codexHome, personalHome: env.home),
                                                   store: stateStore)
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
            let cached = states.first { $0.id == id }?.snapshot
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
            let cached = self.output?.states.first { $0.id == id }?.snapshot
            let (events, followUp) = await controller.evaluate(cached: cached)
            await self.handleBanked(events, id: id, controller: controller)
            if let followUp, self.banked[id] === controller { self.scheduleFollowUp(id, after: followUp) }
        }
    }

    func handleBanked(_ events: [BankedResetController.Event], id: String, controller: BankedResetController,
                      manual: Bool = false) async {
        let label = config.rings.flatMap(\.subscriptions).first { $0.id == id }?.label ?? "Codex"
        for event in events {
            switch event {
            case .checked(let live, let afterReset):
                if banked[id] === controller, let sub = bankedSubscriptions[id], let reading = live.weekly, let coordinator {
                    await coordinator.inject(UsageSnapshot(reading: reading, fetchedAt: env.clock()), for: id, trusted: afterReset,
                                             expecting: sub)
                }
            case .shouldUse(let remaining, let available):
                guard banked[id] === controller else { continue }
                Notifier.post(title: "\(label) is almost out",
                              body: "\(DisplayFormatter.percent(remaining)) left this week, \(available) banked reset\(available == 1 ? "" : "s") available. Use one from RingBar's menu.")
            case .used(let outcome, let manual):
                switch outcome {
                case .reset, .alreadyRedeemed:
                    detector.suppressReset(for: id, until: env.clock().addingTimeInterval(900))
                    if config.celebrations.enabled { Celebrator.play(config.celebrations.bankedReset, settings: config.celebrations) }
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
        menu.removeAllItems()
        si.rowViews = [:]
        si.rowItems = [:]
        menu.autoenablesItems = false

        for issue in loaded.issues {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.attributedTitle = NSAttributedString(string: (issue.isError ? "Config error: " : "Config: ") + issue.message,
                                                      attributes: [.foregroundColor: issue.isError ? NSColor.systemRed : NSColor.secondaryLabelColor,
                                                                   .font: NSFont.menuFont(ofSize: 12)])
            item.isEnabled = false
            menu.addItem(item)
        }
        if !loaded.issues.isEmpty { menu.addItem(.separator()) }

        let now = env.clock()
        for ringID in si.ringIDs {
            guard let ring = config.rings.first(where: { $0.id == ringID }) else { continue }
            menu.addItem(.sectionHeader(title: ring.displayLabel))
            for state in states(for: ringID) {
                let view = SubscriptionRowView(presentation: presentation(for: state, now: now))
                let item = NSMenuItem()
                item.view = view
                item.setAccessibilityLabel(view.presentation.accessibilityLabel)
                item.setAccessibilityHelp("The bar is allowance left. The tick marks where an on-pace week would be.")
                si.rowViews[state.id] = view
                si.rowItems[state.id] = item
                menu.addItem(item)
            }
        }
        let legend = NSMenuItem(title: "Fill is allowance left. The tick on each bar is on pace.", action: nil, keyEquivalent: "")
        legend.isEnabled = false
        menu.addItem(legend)
        menu.addItem(.separator())
        if let message = actionMessage {
            let item = NSMenuItem(title: message, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for (id, summary) in bankedSummaries.sorted(by: { $0.key < $1.key }) where (summary.available ?? 0) > 0 {
            let label = config.rings.flatMap(\.subscriptions).first { $0.id == id }?.label ?? "Codex"
            let use = action("Use a Banked \(label) Reset…", #selector(useBankedReset(_:)))
            use.representedObject = id
            menu.addItem(use)
        }
        let preview = NSMenuItem(title: "Preview Celebration", action: nil, keyEquivalent: "")
        let previews = NSMenu()
        for kind in CelebrationKind.allCases {
            let item = action("\(Celebrator.title(for: kind)) · \(Celebrator.effect(for: kind, in: config.celebrations))",
                              #selector(previewCelebration(_:)))
            item.representedObject = kind.rawValue
            previews.addItem(item)
        }
        preview.submenu = previews
        menu.addItem(preview)
        menu.addItem(action("Refresh Now", #selector(refreshNow), key: "r"))
        let mono = action("Monochrome Icon", #selector(toggleMonochrome))
        mono.state = config.monochrome ? .on : .off
        menu.addItem(mono)
        let open = action("Open Config…", #selector(openConfig))
        if case .demo = mode { open.isEnabled = false }
        menu.addItem(open)
        menu.addItem(action("Reload Config", #selector(reloadConfig)))
        menu.addItem(.separator())
        menu.addItem(action("Quit RingBar", #selector(quit), key: "q"))
    }

    func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard let coordinator else { return }
        Task { await coordinator.menuWillOpen() }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard let si = items.first(where: { $0.menu === menu }) else { return }
        si.rowViews = [:]
        si.rowItems = [:]
        menu.removeAllItems()
        actionMessage = nil
    }

    @objc func refreshNow() {
        guard let coordinator else { return }
        Task { await coordinator.refreshNow() }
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
                if error == .changedOnDisk { applyReload() }
            }
        }
    }

    @objc func previewCelebration(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = CelebrationKind(rawValue: raw) else { return }
        Celebrator.play(Celebrator.effect(for: kind, in: config.celebrations), settings: config.celebrations)
    }

    @objc func useBankedReset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let controller = banked[id] else { return }
        let label = config.rings.flatMap(\.subscriptions).first { $0.id == id }?.label ?? "Codex"
        let available = bankedSummaries[id]?.available ?? 0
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
        guard case .file(let store) = mode, PathGuard.isPersonalPath(store.url) else { return }
        NSWorkspace.shared.open(store.url)
    }

    @objc func reloadConfig() { applyReload() }

    func applyReload() {
        let previousGroups = ringGroups(for: config)
        loadConfig()
        rebuildBanked()
        detector.forgetBaselines()
        output = nil
        if ringGroups(for: config) != previousGroups {
            buildItems()
        } else {
            for si in items {
                si.lastModel = nil
                render(si)
            }
        }
        guard let coordinator else { return }
        let config = config
        reloadToken += 1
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

    func exerciseMenus() {
        for si in items {
            menuNeedsUpdate(si.menu)
            let rows = si.rowViews.values.map { "\($0.presentation.title): \($0.presentation.trailing)" }.sorted()
            print("exercise-menu: \(si.menu.items.count) items, rows \(rows), image \(si.item.button?.image?.size ?? .zero)")
            menuWillOpen(si.menu)
            menuDidClose(si.menu)
            print("exercise-menu: after close \(si.menu.items.count) items")
        }
        fflush(stdout)
    }
}
