import AppKit
import RingBarCore

/// RingBar lives in the menu bar and never shows a main menu, but its windows still get their shortcuts from one. Without it
/// not even ⌘C and ⌘V work in a text field, and ⌘W doesn't close the dashboard.
@MainActor
public final class MainMenu: NSObject, NSMenuItemValidation {
    public let menu = NSMenu()
    /// The dashboard, while its window has the keyboard.
    private let dashboard: () -> DashboardModel?
    private let settings: () -> Void
    private let refresh: () -> Void

    public init(dashboard: @escaping () -> DashboardModel?, settings: @escaping () -> Void, refresh: @escaping () -> Void) {
        self.dashboard = dashboard
        self.settings = settings
        self.refresh = refresh
        super.init()
        add("RingBar", [
            standard("About RingBar", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            own("Settings…", #selector(openSettings), ","),
            .separator(),
            standard("Hide RingBar", #selector(NSApplication.hide(_:)), "h"),
            standard("Quit RingBar", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Edit", [
            standard("Undo", Selector(("undo:")), "z"),
            standard("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            standard("Cut", #selector(NSText.cut(_:)), "x"),
            standard("Copy", #selector(NSText.copy(_:)), "c"),
            standard("Paste", #selector(NSText.paste(_:)), "v"),
            standard("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("View", DashboardPage.listed.enumerated().map { i, page in
            let item = own(page.rawValue, #selector(show(_:)), "\(i + 1)")
            item.representedObject = page.rawValue
            return item
        } + [.separator()] + ScopeFilter.allCases.enumerated().map { i, scope in
            let item = own(scope.title, #selector(choose(_:)), "\(i + 1)", [.command, .option])
            item.representedObject = scope.rawValue
            return item
        } + [
            .separator(),
            own("Back", #selector(back), "["),
            own("Refresh Now", #selector(refreshNow), "r"),
        ])
        add("Window", [
            standard("Close", #selector(NSWindow.performClose(_:)), "w"),
            standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
    }

    private func add(_ title: String, _ items: [NSMenuItem]) {
        let holder = NSMenuItem(), submenu = NSMenu(title: title)
        items.forEach(submenu.addItem)
        holder.submenu = submenu
        menu.addItem(holder)
    }

    /// Goes to whatever has the focus.
    private func standard(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private func own(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = standard(title, action, key, modifiers)
        item.target = self
        return item
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(openSettings) { return true }
        guard let model = dashboard() else { return false }
        return item.action != #selector(back) || model.canGoBack
    }

    @objc private func openSettings() { settings() }
    @objc private func refreshNow() { refresh() }
    @objc private func back() { dashboard()?.goBack() }
    @objc private func show(_ item: NSMenuItem) {
        guard let page = (item.representedObject as? String).flatMap(DashboardPage.init(rawValue:)) else { return }
        dashboard()?.open(page)
    }
    @objc private func choose(_ item: NSMenuItem) {
        guard let scope = (item.representedObject as? String).flatMap(ScopeFilter.init(rawValue:)) else { return }
        dashboard()?.scope = scope
    }
}
