import AppKit
import RingBarCore
import RingBarDashboard
import RingBarUI

/// `--exercise-menu`: the parts of the app that unit tests can't reach, used the way a person would, with every step printed.
extension AppDelegate {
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
        exerciseOpenMenu()
    }

    /// Opens the first real menu and does what a person would: look, switch to All, switch back, click a row.
    /// Each step prints where the menu is, so a script can photograph that part of the screen and nothing else.
    func exerciseOpenMenu() {
        guard let si = items.first else { return }
        let start = config.insights.tray ?? .starred
        func report(_ step: String) {
            // From the top left of the main screen, like `screencapture -R`.
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let place = si.rowViews.values.compactMap(\.window).first.map {
                [$0.frame.minX, top - $0.frame.maxY, $0.frame.width, $0.frame.height].map { "\(Int($0))" }.joined(separator: ",")
            }
            print("exercise-menu: \(step), \(si.header?.content.profile.rawValue ?? "no header"), \(si.rowViews.count) rows, "
                + "\(si.menu.items.count) items, at \(place ?? "no window")")
            fflush(stdout)
        }
        // From the run loop, like a real click. An open menu holds up whoever opened it, and this method runs in a block of
        // the main queue, which would then have to wait for the menu to close.
        func open() {
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { self?.items.first?.item.button?.performClick(nil) }
            }
        }
        Task { [weak self] in
            // New rows join the menu's window in its next layout pass.
            func pause(_ seconds: Double = 1.5) async { try? await Task.sleep(for: .seconds(seconds)) }
            await pause(8)
            report("open")
            await pause()
            si.header?.onSelect?(.unified)
            await pause()
            report("switched to All")
            await pause()
            si.header?.onSelect?(start)
            await pause()
            report("switched back")
            await pause()
            let row = si.rowViews.keys.sorted().first ?? "nothing"
            si.rowViews[row]?.onOpen?()
            si.menu.cancelTracking()
            await pause()
            let model = self?.dashboard?.model
            print("exercise-menu: closed with \(si.menu.items.count) items; a click on \(row) shows "
                + "\(model?.page.rawValue ?? "no page") for \(model?.selected ?? model?.accountFilter ?? "nothing")")
            fflush(stdout)
            // Once more in the other appearance. The menu normally follows the menu bar, not the app.
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            si.menu.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
            open()
            await pause()
            report(dark ? "in light" : "in dark")
            await pause()
            si.menu.cancelTracking()
            si.menu.appearance = nil
            await pause()
            await self?.exerciseDashboard()
        }
        open()
    }

    /// Walks the dashboard with its shortcuts, and checks that Back returns to the same page at the same height.
    func exerciseDashboard() async {
        guard let window = dashboard?.window, let model = dashboard?.model, let menu = NSApp.mainMenu else { return }
        window.makeKeyAndOrderFront(nil)
        func pause() async { try? await Task.sleep(for: .seconds(1.2)) }
        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) async -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                                         isARepeat: false, keyCode: 0)
            let done = event.map(menu.performKeyEquivalent) ?? false
            await pause()
            return done
        }
        func views(_ root: NSView?) -> [NSView] { root.map { [$0] + $0.subviews.flatMap(views) } ?? [] }
        func scroller() -> NSScrollView? {
            views(window.contentView).compactMap { $0 as? NSScrollView }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        }
        func height() -> Int { Int(scroller()?.contentView.bounds.minY ?? -1) }
        await pause()
        for (i, page) in DashboardPage.listed.enumerated() {
            let done = await press("\(i + 1)")
            print("exercise-dashboard: ⌘\(i + 1) \(done ? "opened" : "did nothing, still on") \(model.page.rawValue)\(model.page == page ? "" : ", expected \(page.rawValue)")")
        }
        _ = await press("2")
        if let scroller = scroller() {
            scroller.contentView.scroll(to: NSPoint(x: 0, y: 150))
            scroller.reflectScrolledClipView(scroller.contentView)
        }
        await pause()
        let before = (page: model.page, height: height())
        if let id = model.firstLimit { model.reveal(id) }
        await pause()
        print("exercise-dashboard: \(before.page.rawValue) at \(before.height), opened \(model.page.rawValue) of \(model.selected ?? "nothing") at \(height())")
        let done = await press("[")
        print("exercise-dashboard: ⌘[ \(done ? "went back" : "did nothing") to \(model.page.rawValue) at \(height())")
        _ = await press(",")
        let field = views(window.contentView).compactMap { $0 as? NSTextField }.first { $0.isEditable }
        window.makeFirstResponder(field)
        let selects = await press("a")
        print("exercise-dashboard: ⌘, opened \(model.page.rawValue); ⌘A in \(field == nil ? "no text field" : "a text field") \(selects ? "works" : "does nothing")")
        let closes = await press("w")
        print("exercise-dashboard: ⌘W \(closes && !window.isVisible ? "closed the window" : "left it open")")
        fflush(stdout)
    }
}
