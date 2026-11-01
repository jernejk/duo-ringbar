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
    let env = RingBarEnvironment()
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
    var actionMessage: String?

    let exerciseMenu: Bool

    init(options: LaunchOptions) {
        mode = options.demo ? .demo : .file(ConfigStore(url: options.configURL, home: options.home))
        exerciseMenu = options.exerciseMenu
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
        buildItems()
        let coordinator = RefreshCoordinator(config: config, env: env) { [weak self] output in
            Task { @MainActor in self?.receive(output) }
        }
        self.coordinator = coordinator
        Task { await coordinator.start() }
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
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        button.setAccessibilityLabel("RingBar: " + StatusImageFactory.accessibilitySummary(rings.flatMap { $0 }))
        button.toolTip = "RingBar — click for details"
        let model = RingRenderModel(states: rings, appearance: si.isDark ? .dark : .light,
                                    monochrome: config.monochrome, icon: config.icon)
        guard model != si.lastModel else { return }
        si.lastModel = model
        button.image = StatusImageFactory.image(for: model)
    }

    func receive(_ output: CoordinatorOutput) {
        guard output.generation >= minimumGeneration else { return }
        self.output = output
        for si in items {
            render(si)
            guard !si.rowViews.isEmpty else { continue }
            let now = env.clock()
            for state in si.ringIDs.flatMap(states(for:)) {
                si.rowViews[state.id]?.presentation = RowPresenter.present(state, now: now, formatter: formatter)
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let si = items.first(where: { $0.menu === menu }) else { return }
        menu.removeAllItems()
        si.rowViews = [:]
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
                let view = SubscriptionRowView(presentation: RowPresenter.present(state, now: now, formatter: formatter))
                let item = NSMenuItem()
                item.view = view
                si.rowViews[state.id] = view
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        if let message = actionMessage {
            let item = NSMenuItem(title: message, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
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

    @objc func openConfig() {
        guard case .file(let store) = mode else { return }
        NSWorkspace.shared.open(store.url)
    }

    @objc func reloadConfig() { applyReload() }

    func applyReload() {
        let previousGroups = ringGroups(for: config)
        loadConfig()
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
